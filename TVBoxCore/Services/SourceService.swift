import Foundation
import CommonCrypto
#if canImport(WebKit)
import WebKit
#endif

actor SourceService {
    static let shared = SourceService()
    private let net = NetworkManager.shared
    /// 首页数据源切换/加载总超时(秒):超时直接抛失败,防止源或网关卡死时无限等待。
    private static let homeLoadTimeout: TimeInterval = 60
    /// 内置 Android 虚拟机冷启动期间的首页加载超时（需覆盖 VM 首次启动耗时）。
    private static let vmBootHomeLoadTimeout: TimeInterval = 300

    /// 当前生效的全源搜索并发数：0=自动（内置虚拟机默认 10、远程代理默认 16），自定义安全钳制在 1...32。
    static var defaultSearchConcurrency: Int {
        LocalSpiderVMManager.currentMode == .embeddedVM ? 10 : 16
    }

    static var effectiveSearchConcurrency: Int {
        let saved = UserDefaults.standard.integer(forKey: HawkConfig.SEARCH_CONCURRENCY)
        guard saved > 0 else { return defaultSearchConcurrency }
        return min(max(saved, 1), 32)
    }

    private static func fmt(_ t: TimeInterval) -> String { String(format: "%.2f", t) }

    // MARK: - Sort (homeContent)

    /// 首页数据源加载(带统一超时):切源/首载共用,超时由调用方 catch 直接报失败。
    func getSort(_ source: SourceBean) async throws -> (sorts: [MovieSort.SortData], homeVideos: [Movie.Video]) {
        let timeout = (LocalSpiderVMManager.currentMode == .embeddedVM && !LocalSpiderVMManager.shared.state.isRunning)
            ? Self.vmBootHomeLoadTimeout
            : Self.homeLoadTimeout
        return try await withTimeout(timeout) {
            try await self.loadSort(source)
        }
    }

    /// getSort 实际实现(被超时包装包裹;独立命名避免与公开入口混淆)。
    /// 日志包装:首页加载 开始/成功/失败 + 耗时 + 数量。
    private func loadSort(_ source: SourceBean) async throws -> (sorts: [MovieSort.SortData], homeVideos: [Movie.Video]) {
        let start = Date()
        LogManager.logDebug("首页加载开始 [\(source.name)] key=\(source.key)")
        do {
            let r = try await performLoadSort(source)
            LogManager.logDebug("首页加载成功 [\(source.name)] 分类=\(r.sorts.count) 推荐=\(r.homeVideos.count) (\(Self.fmt(Date().timeIntervalSince(start)))s)")
            return r
        } catch {
            LogManager.logDebug("首页加载失败 [\(source.name)] \(Self.fmt(Date().timeIntervalSince(start)))s: \(error)")
            throw error
        }
    }

    private func performLoadSort(_ source: SourceBean) async throws -> (sorts: [MovieSort.SortData], homeVideos: [Movie.Video]) {
        guard !source.api.isEmpty else { throw SourceError.emptyApi }

        // 本地存储源(csp_Local):不转发网关,直接从本机目录取,JSON 契约同构
        if LocalSpider.isLocalSource(source) {
            return try parseSortJSON(LocalSpider.homeContent(), source: source)
        }

        // WebDAV 网盘源:原生 PROPFIND 浏览,不走代理
        if WebDAVSpider.isWebDAVSource(source) {
            let config = try await WebDAVSpider.config(source)
            return try parseSortJSON(WebDAVSpider.homeContent(config), source: source)
        }

        // type=3 → Spider 代理（api 是类名不是 URL，必须跳过 isHttpApi 检查）
        if source.type == 3 {
            let json = try await resolveSpider(source, method: "homeContent")
            var result = parseSortJSON(json, source: source)
            // 与 Android SourceViewModel 一致：drpy2 的 home() 只返回 class/filters，不带推荐 list。
            // homeContent 的 list 为空时，额外请求 homeVideoContent（JS homeVod）补充推荐视频。
            if result.homeVideos.isEmpty,
               let homeJson = try? await resolveSpider(source, method: "homeVideoContent"),
               let videos = try? parseVideoList(homeJson, sourceKey: source.key) {
                result.homeVideos = videos
            }
            return result
        }

        guard source.isHttpApi else { throw SourceError.invalidApi(source.api) }

        let jsonStr: String
        if source.type == 0 {
            jsonStr = try await net.getString(source.api)
        } else if source.type == 4 {
            jsonStr = try await net.getString(buildURL(source.api, params: ["filter":"true"]))
        } else {
            // type=1: Android 直接 GET {api}，不加任何参数
            jsonStr = try await net.getString(source.api)
        }
        return parseSortJSON(jsonStr, source: source)
    }

    // MARK: - 豆瓣热播榜(首页无推荐位 / 未配置接口时的兜底榜单)
    //
    // 对齐 Android `UserFragment.setDouBanData()/loadHots()`:同一个 new_search_subjects 端点、
    // 同样的 year_range=<今年>,<今年>,同样把封面拼上 @User-Agent/@Referer 后缀交给图片加载器带 Referer。
    // 返回的条目 id 置空(无真实源 id):点按时上层据此走「按名字搜索」拿真实播放源(与安卓一致)。
    // 仅供 iPad/Mac 首页在没有推荐位时调用;iOS 手机端不调用,行为不受影响。
    func getDoubanHot() async throws -> [Movie.Video] {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let url = "https://movie.douban.com/j/new_search_subjects?sort=U&range=0,10&tags=&playable=1&start=0&year_range=\(year),\(year)"
        let json = try await net.getString(url, headers: [
            "User-Agent": Self.doubanUA,
            "Referer": "https://movie.douban.com/",
        ])
        return parseDoubanHot(json)
    }

    private static let doubanUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

    private func parseDoubanHot(_ jsonStr: String) -> [Movie.Video] {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let title = d["title"] as? String, !title.isEmpty else { return nil }
            var v = Movie.Video(id: "", name: title, sourceKey: "csp_douban")
            let rate: String
            if let s = d["rate"] as? String { rate = s }
            else if let n = d["rate"] as? NSNumber { rate = n.stringValue }
            else { rate = "" }
            v.note = rate.isEmpty ? "" : "\(rate) 分"
            if let cover = d["cover"] as? String, !cover.isEmpty {
                v.pic = cover + "@User-Agent=" + Self.doubanUA + "@Referer=https://www.douban.com/"
            }
            v.tag = "douban_hot"   // 卡片据此显示「豆瓣热播」角标
            return v
        }
    }

    // MARK: - Category

    func getCategoryList(_ source: SourceBean, sort: MovieSort.SortData, page: Int = 1,
                         filters: [String:String]? = nil) async throws -> (videos: [Movie.Video], pagecount: Int) {
        let start = Date()
        LogManager.logDebug("分类列表开始 [\(source.name)] tid=\(sort.id) page=\(page)")
        do {
            let r = try await categoryListBody(source, sort: sort, page: page, filters: filters)
            LogManager.logDebug("分类列表成功 [\(source.name)] tid=\(sort.id) 条=\(r.videos.count) pagecount=\(r.pagecount) (\(Self.fmt(Date().timeIntervalSince(start)))s)")
            return r
        } catch {
            LogManager.logDebug("分类列表失败 [\(source.name)] tid=\(sort.id) (\(Self.fmt(Date().timeIntervalSince(start)))s): \(error)")
            throw error
        }
    }

    private func categoryListBody(_ source: SourceBean, sort: MovieSort.SortData, page: Int = 1,
                         filters: [String:String]? = nil) async throws -> (videos: [Movie.Video], pagecount: Int) {
        guard !source.api.isEmpty else { throw SourceError.emptyApi }

        // 本地存储源:直接列本机目录(tid=路径),不走代理
        if LocalSpider.isLocalSource(source) {
            let json = LocalSpider.category(tid: sort.id, page: page)
            let videos = try parseVideoList(json, sourceKey: source.key)
            return (videos, Self.extractPagecount(json))
        }

        // WebDAV 网盘源:PROPFIND 列目录,带排序过滤器
        if WebDAVSpider.isWebDAVSource(source) {
            let config = try await WebDAVSpider.config(source)
            let defaultFilters = sort.filters.reduce(into: [String: String]()) { result, filter in
                guard !filter.key.isEmpty, let first = filter.values.first else { return }
                result[filter.key] = first.v
            }
            let json = try await WebDAVSpider.category(config, tid: sort.id, page: page,
                                                       extend: filters ?? defaultFilters)
            let videos = try parseVideoList(json, sourceKey: source.key)
            return (videos, Self.extractPagecount(json))
        }

        let jsonStr: String
        if source.type == 3 {
            let defaultFilters = sort.filters.reduce(into: [String: String]()) { result, filter in
                guard !filter.key.isEmpty, let first = filter.values.first else { return }
                result[filter.key] = first.v
            }
            jsonStr = try await resolveSpider(source, method: "categoryContent",
                extra: ["tid": sort.id, "pg": "\(page)", "filter": true,
                        "extend": filters ?? defaultFilters])
        } else {
            guard source.isHttpApi else { throw SourceError.invalidApi(source.api) }

            let p: [String:String]
            if source.type == 4 {
                var ps = ["ac":"detail", "filter":"true", "t":sort.id, "pg":"\(page)"]
                if let f = filters, let d = try? JSONSerialization.data(withJSONObject: f) {
                    ps["ext"] = Data(d).base64EncodedString()
                }
                p = ps
            } else {
                // Android type=1: ac=detail（不是 videolist）
                var ps = ["ac": "detail", "t": sort.id, "pg": "\(page)"]
                filters?.forEach { ps[$0] = $1 }
                p = ps
            }
            jsonStr = try await net.getString(buildURL(source.api, params: p))
        }
        let videos = try parseVideoList(jsonStr, sourceKey: source.key)
        // Android(GridFragment) 以 pagecount 终止分页：page >= pagecount 即无更多。
        // pagecount 缺失/为 0 时由调用方按空列表判断（兼容旧源）。
        let pagecount = Self.extractPagecount(jsonStr)
        return (videos, pagecount)
    }

    /// 从 categoryContent 响应里取 pagecount；缺失或非整数返回 0。
    private static func extractPagecount(_ jsonStr: String) -> Int {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
        if let n = obj["pagecount"] as? Int { return n }
        if let n = obj["pagecount"] as? NSNumber { return n.intValue }
        if let s = obj["pagecount"] as? String { return Int(s) ?? 0 }
        return 0
    }

    // MARK: - Detail

    func getDetail(_ source: SourceBean, vodId: String) async throws -> VodInfo? {
        let start = Date()
        LogManager.logDebug("详情开始 [\(source.name)] id=\(vodId)")
        do {
            let r = try await detailBody(source, vodId: vodId)
            LogManager.logDebug("详情成功 [\(source.name)] id=\(vodId) 播放线路=\(r?.playFlags.count ?? 0) (\(Self.fmt(Date().timeIntervalSince(start)))s)")
            return r
        } catch {
            LogManager.logDebug("详情失败 [\(source.name)] id=\(vodId) (\(Self.fmt(Date().timeIntervalSince(start)))s): \(error)")
            throw error
        }
    }

    private func detailBody(_ source: SourceBean, vodId: String) async throws -> VodInfo? {
        guard !source.api.isEmpty else { throw SourceError.emptyApi }

        // 本地存储源:detail 直接返回本机文件路径的播放线路
        if LocalSpider.isLocalSource(source) {
            return try parseDetail(LocalSpider.detail(id: vodId), sourceKey: source.key)
        }

        // WebDAV 网盘源:detail 直接返回服务器路径的播放线路
        if WebDAVSpider.isWebDAVSource(source) {
            let config = try await WebDAVSpider.config(source)
            return try parseDetail(WebDAVSpider.detail(config, id: vodId), sourceKey: source.key)
        }

        if source.type == 3 {
            let json = try await resolveSpider(source, method: "detailContent", extra: ["ids": [vodId]])
            return try parseDetail(json, sourceKey: source.key)
        }

        guard source.isHttpApi else { throw SourceError.invalidApi(source.api) }

        let str = try await net.getString(buildURL(source.api, params: ["ac": source.type == 0 ? "videolist" : "detail", "ids": vodId]))
        return try parseDetail(str, sourceKey: source.key)
    }

    // MARK: - Search

    func search(_ source: SourceBean, keyword: String) async throws -> [Movie.Video] {
        let start = Date()
        LogManager.logDebug("搜索开始 [\(source.name)] 关键字=\(keyword)")
        do {
            let r = try await searchBody(source, keyword: keyword)
            LogManager.logDebug("搜索成功 [\(source.name)] 结果=\(r.count) (\(Self.fmt(Date().timeIntervalSince(start)))s)")
            return r
        } catch {
            LogManager.logDebug("搜索失败 [\(source.name)] 关键字=\(keyword) (\(Self.fmt(Date().timeIntervalSince(start)))s): \(error)")
            throw error
        }
    }

    private func searchBody(_ source: SourceBean, keyword: String) async throws -> [Movie.Video] {
        guard !source.api.isEmpty else { throw SourceError.emptyApi }

        // 本地存储源无搜索能力
        if LocalSpider.isLocalSource(source) { return [] }

        // WebDAV 网盘源无搜索能力(Android 无 searchContent 覆盖,默认返回空)
        if WebDAVSpider.isWebDAVSource(source) { return [] }

        if source.type == 3 {
            let json = try await resolveSpider(source, method: "searchContent", extra: ["keyword": keyword, "quick": false])
            return try parseVideoList(json, sourceKey: source.key)
        }

        guard source.isHttpApi else { throw SourceError.invalidApi(source.api) }

        // Android: type=1 搜索加 ac=detail, type=4 加 ac=detail&quick=false
        var params = ["wd": keyword, "ac": "detail"]
        if source.type == 4 { params["quick"] = "false" }
        let str = try await net.getString(buildURL(source.api, params: params))
        return try parseVideoList(str, sourceKey: source.key)
    }

    /// 多源流式搜索 — 每搜完一个源立即通过 AsyncStream 回传结果。
    ///
    /// `sourceKeys` 是搜索页「指定搜索源」用的白名单:非空时只搜这些 key 对应的源。
    /// 默认 nil = 全部可搜源,老调用点(首页 msearch / 详情二次搜索)行为不变。
    func searchAllStream(keyword: String, sourceKeys: [String]? = nil) -> AsyncStream<[Movie.Video]> {
        AsyncStream { continuation in
            let searchTask = Task {
                let allSources = await ApiConfig.shared.sourceBeanList
                var wanted: Set<String>?
                if let keys = sourceKeys, !keys.isEmpty { wanted = Set(keys) }
                let sources = allSources.filter {
                    // Android's SearchActivity searches CSP sources as well as
                    // HTTP APIs. This is required for msearch cards emitted by
                    // the DouDou category tabs to reach a real detail source.
                    if let wanted, !wanted.contains($0.key) { return false }
                    return $0.isSearchable && ($0.type == 3 || (($0.type == 1 || $0.type == 4 || $0.type == 0) && $0.isHttpApi))
                }
                guard !sources.isEmpty else {
                    continuation.finish()
                    return
                }

                let maxConcurrency = Self.effectiveSearchConcurrency
                await withTaskGroup(of: (String, [Movie.Video]).self) { group in
                    var nextIndex = 0
                    let initialCount = min(maxConcurrency, sources.count)
                    while nextIndex < initialCount {
                        let s = sources[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            guard !Task.isCancelled else { return (s.name, []) }
                            let v = (try? await self.search(s, keyword: keyword)) ?? []
                            return (s.name, v)
                        }
                    }
                    for await (_, videos) in group {
                        if !videos.isEmpty { continuation.yield(videos) }
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        if nextIndex < sources.count {
                            let s = sources[nextIndex]
                            nextIndex += 1
                            group.addTask {
                                guard !Task.isCancelled else { return (s.name, []) }
                                let v = (try? await self.search(s, keyword: keyword)) ?? []
                                return (s.name, v)
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                searchTask.cancel()
            }
        }
    }

    // MARK: - Play

    func getPlay(_ source: SourceBean, flag: String, url: String) async throws -> [String: Any] {
        let start = Date()
        LogManager.logDebug("取播放开始 [\(source.name)] flag=\(flag)")
        do {
            let r = try await playBody(source, flag: flag, url: url)
            LogManager.logDebug("取播放成功 [\(source.name)] flag=\(flag) url=\(LogManager.redact(r["url"] as? String ?? "")) (\(Self.fmt(Date().timeIntervalSince(start)))s)")
            return r
        } catch {
            LogManager.logDebug("取播放失败 [\(source.name)] flag=\(flag) (\(Self.fmt(Date().timeIntervalSince(start)))s): \(error)")
            throw error
        }
    }

    private func playBody(_ source: SourceBean, flag: String, url: String) async throws -> [String: Any] {
        // 本地存储源:直接返回 file:// 直链,不走代理
        if LocalSpider.isLocalSource(source) {
            let json = LocalSpider.play(flag: flag, id: url)
            if let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        // WebDAV 网盘源:返回内嵌凭据的直链,不走代理
        if WebDAVSpider.isWebDAVSource(source) {
            let config = try await WebDAVSpider.config(source)
            let json = try WebDAVSpider.play(config, id: url)
            if let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        var playObj: [String: Any] = ["parse": 0, "url": url, "flag": flag]
        if source.type == 3 {
            let json = try await resolveSpider(source, method: "playerContent", extra: ["flag": flag, "id": url, "vipFlags": [String]()])
            if let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                playObj = obj
            } else {
                // Spider playerContent 返回空或非 JSON：若原始 id 不是完整流 URL，则清空 url 避免误把视频 ID 当播放地址
                let lower = url.lowercased()
                let isDirectStream = lower.hasPrefix("http://") || lower.hasPrefix("https://")
                    || lower.hasPrefix("rtmp://") || lower.hasPrefix("rtsp://") || lower.hasPrefix("file://")
                playObj = ["parse": 0, "url": isDirectStream ? url : "", "flag": flag]
            }
        }

        // 若返回 parse == 1，优先使用 iOS 原生隐藏 WKWebView 嗅探真实媒体流（适配纯 ART 无头虚拟机且零 Guest 内存开销），
        // 未命中时再按需回退至 Android Chromium WebView 嗅探接口。
        let needSniff: Bool = {
            if let p = playObj["parse"] as? Int { return p == 1 }
            if let p = playObj["parse"] as? String { return p == "1" }
            return false
        }()
        if needSniff,
           let pageUrl = playObj["url"] as? String,
           pageUrl.hasPrefix("http://") || pageUrl.hasPrefix("https://") {
            let playHeaders = playObj["header"] as? [String: String]
            var sniffed: (url: String, headers: [String: String])? = await IOSWebViewSniffer.sniff(url: pageUrl, headers: playHeaders, timeout: 12)
            if sniffed == nil && LocalSpiderVMManager.currentMode == .embeddedVM {
                sniffed = await sniffViaAndroidWebView(url: pageUrl, headers: playHeaders)
            }
            if let sniffed {
                playObj["url"] = sniffed.url
                playObj["parse"] = 0
                if !sniffed.headers.isEmpty {
                    var merged = playHeaders ?? [:]
                    for (k, v) in sniffed.headers { merged[k] = v }
                    playObj["header"] = merged
                }
            }
        }

        // 特殊协议（thunder:// / magnet: / ed2k:// / tvbox-xg: / jianpian://）交由内置虚拟机协议解析器处理
        if let rawPlayUrl = playObj["url"] as? String,
           Self.isSpecialMediaProtocol(rawPlayUrl),
           LocalSpiderVMManager.currentMode == .embeddedVM {
            if let resolved = await resolveSpecialProtocol(url: rawPlayUrl) {
                if let resolvedUrl = resolved.url, !resolvedUrl.isEmpty {
                    playObj["url"] = resolvedUrl
                    playObj["parse"] = 0
                } else if let errMsg = resolved.error, !errMsg.isEmpty {
                    playObj["error"] = errMsg
                }
            }
        }

        return playObj
    }

    private static func isSpecialMediaProtocol(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("thunder://")
            || lower.hasPrefix("magnet:")
            || lower.hasPrefix("ed2k://")
            || lower.hasPrefix("tvbox-xg:")
            || lower.hasPrefix("jianpian://")
            || lower.hasPrefix("xg://")
            || lower.hasPrefix("xgplay://")
    }

    /// 调用内置 Android 虚拟机 Chromium WebView 嗅探接口（POST /api/sniff）。
    private func sniffViaAndroidWebView(url: String, headers: [String: String]?) async -> (url: String, headers: [String: String])? {
        try? await LocalSpiderVMManager.shared.ensureRunning()
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        let endpoint = "\(base)/api/sniff"
        var body: [String: Any] = ["url": url, "timeoutMs": 12000]
        if let headers, !headers.isEmpty {
            body["headers"] = headers
        }
        tvboxLog("SpiderVM[Sniff]: 开始 Android WebView 嗅探 -> \(url.truncated(100))")
        guard let respStr = try? await net.postJSON(endpoint, body: body),
              let data = respStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let hitUrl = obj["url"] as? String, !hitUrl.isEmpty else {
            tvboxLog("SpiderVM[Sniff]: 未命中媒体流或超时")
            return nil
        }
        let hitHeaders = (obj["headers"] as? [String: String]) ?? [:]
        tvboxLog("SpiderVM[Sniff]: 命中媒体流 -> \(hitUrl.truncated(100))")
        return (hitUrl, hitHeaders)
    }

    /// 调用内置 Android 虚拟机特殊协议解析接口（POST /api/protocol/resolve）。
    private func resolveSpecialProtocol(url: String) async -> (url: String?, error: String?)? {
        try? await LocalSpiderVMManager.shared.ensureRunning()
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        let endpoint = "\(base)/api/protocol/resolve"
        guard let respStr = try? await net.postJSON(endpoint, body: ["url": url]),
              let data = respStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if (obj["ok"] as? Bool) == true, let resolvedUrl = obj["url"] as? String {
            tvboxLog("SpiderVM[Protocol]: 解析成功 -> \(resolvedUrl.truncated(100))")
            return (resolvedUrl, nil)
        }
        let err = obj["error"] as? String
        if let err { tvboxLog("SpiderVM[Protocol]: \(err)") }
        return (nil, err)
    }

    // MARK: - Parse Helpers

    private func parseSortJSON(_ jsonStr: String, source: SourceBean) -> (sorts: [MovieSort.SortData], homeVideos: [Movie.Video]) {
        var sorts: [MovieSort.SortData] = [.home()]
        var homeVideos: [Movie.Video] = []
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (sorts, homeVideos) }
        if let cl = obj["class"] as? [[String: Any]] {
            for c in cl {
                let id = c["type_id"].map { $0 is Int ? String($0 as! Int) : $0 as? String ?? "" } ?? ""
                var sort = MovieSort.SortData(id: id, name: c["type_name"] as? String ?? "")
                if let allFilters = obj["filters"] as? [String: Any],
                   let groups = allFilters[id] as? [[String: Any]] {
                    sort.filters = groups.compactMap { group in
                        guard let key = group["key"] as? String else { return nil }
                        let values = (group["value"] as? [[String: Any]] ?? []).map {
                            MovieSort.SortFilter.FilterValue(
                                n: $0["n"] as? String ?? "",
                                v: $0["v"].map { String(describing: $0) } ?? ""
                            )
                        }
                        return MovieSort.SortFilter(key: key,
                                                    name: group["name"] as? String ?? "",
                                                    values: values)
                    }
                }
                sorts.append(sort)
            }
        }
        if let list = obj["list"] as? [[String: Any]] {
            homeVideos = list.compactMap { videoFromDict($0, sourceKey: source.key) }
        }
        return (sorts, homeVideos)
    }

    private func parseVideoList(_ jsonStr: String, sourceKey: String) throws -> [Movie.Video] {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { videoFromDict($0, sourceKey: sourceKey) }
    }

    private func parseDetail(_ jsonStr: String, sourceKey: String) throws -> VodInfo? {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["list"] as? [[String: Any]], let first = list.first,
              let video = videoFromDict(first, sourceKey: sourceKey) else { return nil }
        let pf = first["vod_play_from"] as? String ?? ""
        let pu = first["vod_play_url"] as? String ?? ""
        var info = VodInfo.from(video: video, playFrom: pf, playUrl: pu)
        // 响应级 msg:jar 用它在安卓端 Toast + showEmpty(功能卡结果消息)。iOS 对齐。
        info.msg = (obj["msg"] as? String) ?? ""
        return info
    }

    private func videoFromDict(_ dict: [String: Any], sourceKey: String) -> Movie.Video? {
        guard let dictData = try? JSONSerialization.data(withJSONObject: dict),
              var video = try? JSONDecoder().decode(Movie.Video.self, from: dictData) else { return nil }
        video.sourceKey = sourceKey
        return video
    }

    private func buildURL(_ base: String, params: [String:String]) -> String {
        guard var c = URLComponents(string: base) else { return base }
        var existing = Set(c.queryItems?.map(\.name) ?? [])
        var items = c.queryItems ?? []
        for (k, v) in params where !existing.contains(k) {
            items.append(URLQueryItem(name: k, value: v))
            existing.insert(k)
        }
        c.queryItems = items
        return c.url?.absoluteString ?? base
    }

    // MARK: - Spider Proxy

    private func resolveSpider(_ source: SourceBean, method: String, extra: [String: Any] = [:]) async throws -> String {
        let mode = LocalSpiderVMManager.currentMode
        if mode == .embeddedVM {
            try await LocalSpiderVMManager.shared.ensureRunning()
        }
        let proxyUrl = LocalSpiderVMManager.effectiveSpiderProxyURL
        guard !proxyUrl.isEmpty else {
            throw SourceError.parse("type=3 (JAR/Spider) 源需要配置 Spider 代理地址\n请在 设置 → Spider代理地址 中填入代理服务 URL，或切换为内置 Android 虚拟机模式")
        }

        // Android semantics: jar is the executable JAR URL; ext is only the
        // Spider extension payload and must never be used as jarUrl.
        var rawJar = source.jar ?? ""
        if rawJar.isEmpty {
            rawJar = await ApiConfig.shared.globalSpiderUrl
        }
        // Resolve relative path
        let configBase = await ApiConfig.shared.configUrl
        if !rawJar.isEmpty && (rawJar.hasPrefix("./") || rawJar.hasPrefix("../") || (!rawJar.hasPrefix("http") && rawJar.contains(".jar"))) {
            rawJar = Self.resolveRelativeURL(rawJar, against: configBase)
        }
        // 处理 Android 格式 "url;md5;hash" → 取 URL 部分
        let jarUrl = rawJar.components(separatedBy: ";md5;").first?.trimmingCharacters(in: .whitespaces) ?? rawJar

        // 相对路径展开（支持含中文的文件名如 ./dr/js/360影视.js，避免 URL(string:) 因未编码返回 nil）
        var spiderExt = source.ext ?? ""
        if spiderExt.hasPrefix("./") || spiderExt.hasPrefix("../") {
            spiderExt = Self.resolveRelativeURL(spiderExt, against: configBase)
        }
        var spiderApi = source.api
        if spiderApi.hasPrefix("./") || spiderApi.hasPrefix("../") {
            spiderApi = Self.resolveRelativeURL(spiderApi, against: configBase)
        }
        // Ali 家族 token jar 的源把 ext 直接当 token 用(jar 里 Ali.init: f13.f225 = ext.trim())。
        // 通用识别:jar 是 Token.jar(覆盖 csp_Ali / csp_KungFu404 及该 jar 内所有源),
        // 兜底再认已知 Ali 家族 api 名,避免 jar 地址变动导致回归。
        let apiName = source.api.replacingOccurrences(of: "csp_", with: "")
        let isAliTokenJar = jarUrl.lowercased().contains("token.jar")
        if (apiName == "Ali" || apiName == "KungFu404" || isAliTokenJar),
           let token = UserDefaults.standard.string(forKey: HawkConfig.ALI_TOKEN), !token.isEmpty {
            spiderExt = token
        }

        let body: [String: Any] = [
            "jarUrl": jarUrl,
            "sourceKey": source.key,
            "api": spiderApi,
            "ext": spiderExt
        ].merging(extra) { $1 }

        let endpoint = "\(proxyUrl)/api/spider/\(method)"
        tvboxLog("Spider代理请求: \(method) -> \(endpoint)")
        tvboxLog("  参数: sourceKey=\(source.key), api=\(spiderApi.truncated(80)), ext=\(spiderExt.truncated(80))")
        var resp: String
        do {
            resp = try await net.postJSON(endpoint, body: body)
            if LocalSpiderVMManager.currentMode == .embeddedVM {
                LocalSpiderVMManager.shared.markHealthy()
            }
        } catch {
            if LocalSpiderVMManager.currentMode == .embeddedVM {
                let nsErr = error as NSError
                let isConnectionDrop = nsErr.domain == NSURLErrorDomain && (
                    nsErr.code == NSURLErrorNetworkConnectionLost ||
                    nsErr.code == NSURLErrorCannotConnectToHost ||
                    nsErr.code == NSURLErrorTimedOut
                )
                if isConnectionDrop {
                    LocalSpiderVMManager.shared.invalidateHealthCache()
                }
                // 高优交互请求（详情/播放/首页/分类）遇到连接中断时，先抓日志再热拉活重试
                if isConnectionDrop && method != "searchContent" {
                    await LocalSpiderVMManager.shared.dumpGuestWorkerLogs(reason: "\(method)-drop")
                    tvboxLog("Spider代理请求: \(method) 连接中断(\(nsErr.code))，尝试热拉活内置 Worker 后重试")
                    if (try? await LocalSpiderVMManager.shared.ensureRunning(timeout: 30)) != nil,
                       let recovered = try? await net.postJSON(endpoint, body: body) {
                        LocalSpiderVMManager.shared.markHealthy()
                        return recovered
                    }
                }
                await LocalSpiderVMManager.shared.dumpGuestWorkerLogs(reason: "\(method)-err")
            }
            throw error
        }
        // 抢跑启动期间若 Guest 外网/配置尚未就绪导致返回空响应，短间隔快速退避重试（0.5s / 1s / 1.5s / 2s）
        if resp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && method == "homeContent" && LocalSpiderVMManager.currentMode == .embeddedVM {
            for (idx, delaySec) in [0.5, 1.0, 1.5, 2.0].enumerated() {
                tvboxLog(String(format: "Spider代理请求: homeContent 返回空，%.1fs 后快速重试 (%d/4)", delaySec, idx + 1))
                try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                if let retryResp = try? await net.postJSON(endpoint, body: body), !retryResp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resp = retryResp
                    break
                }
            }
            if resp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await LocalSpiderVMManager.shared.dumpGuestWorkerLogs(reason: "homeContent=0B")
            }
        }
        return resp
    }

    /// 将相对路径（如 `./dr/js/360影视.js`）基于配置地址展开为绝对 URL，自动处理中文/空格编码。
    private static func resolveRelativeURL(_ raw: String, against configBase: String) -> String {
        guard let baseURL = URL(string: configBase) else { return raw }
        let baseDir = baseURL.deletingLastPathComponent()
        if let direct = URL(string: raw, relativeTo: baseDir)?.absoluteString {
            return direct
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "/:?&=#+%.-_~")
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed),
           let resolved = URL(string: encoded, relativeTo: baseDir)?.absoluteString {
            return resolved
        }
        return raw
    }
}

// MARK: - jar 授权推送(jarUrl 解析 / md5 jarKey)

extension SourceService {
    /// 解析 jar 源的 jarUrl,镜像 resolveSpider 的解析逻辑(source.jar ?? 全局 jar,相对路径按 config 目录展开)。
    /// 授权推送浮层用 _jar=<md5(jarUrl)> 把 do=input 路由到对应 jar。
    func spiderJarURL(for source: SourceBean) async -> String {
        var rawJar = source.jar ?? ""
        if rawJar.isEmpty {
            rawJar = await ApiConfig.shared.globalSpiderUrl
        }
        if !rawJar.isEmpty && (rawJar.hasPrefix("./") || rawJar.hasPrefix("../") || (!rawJar.hasPrefix("http") && rawJar.contains(".jar"))) {
            let configBase = await ApiConfig.shared.configUrl
            if let baseURL = URL(string: configBase),
               let resolved = URL(string: rawJar, relativeTo: baseURL.deletingLastPathComponent())?.absoluteString {
                rawJar = resolved
            }
        }
        return rawJar.components(separatedBy: ";md5;").first?.trimmingCharacters(in: .whitespaces) ?? rawJar
    }

    /// md5 小写 hex(与 worker/网关 MD5.string2MD5 一致),jarKey 用。
    static func md5Hex(_ s: String) -> String {
        let data = Data(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
            _ = CC_MD5(ptr.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 阿里云盘 Token 同步 / worker 缓存清理

extension SourceService {
    /// 同步阿里云盘 Token 到网关(token.txt),与设置页"配置阿里云盘 Token"一致。
    static func syncAliToken(_ token: String) {
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        guard let url = URL(string: base + "/api/token") else { return }
        var request = URLRequest(url: url); request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        URLSession.shared.dataTask(with: request).resume()
    }

    /// 清空 worker 的 spider 缓存。jar 的 spider 按 sourceKey 缓存、`init` 只跑一次,
    /// 扫码拿到新 token 后必须清一次,下一次请求才会用带 token 的 ext 重新 init。
    static func clearSpiderCache() {
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        guard let url = URL(string: base + "/api/spider/clear") else { return }
        var request = URLRequest(url: url); request.httpMethod = "POST"
        URLSession.shared.dataTask(with: request).resume()
    }
}

enum SourceError: LocalizedError {
    case emptyApi, invalidApi(String), parse(String)
    var errorDescription: String? {
        switch self {
        case .emptyApi: return "API地址为空"
        case .invalidApi(let u): return "无效地址: \(u)"
        case .parse(let m): return "解析错误: \(m)"
        }
    }
}

// MARK: - iOS 原生隐藏 WKWebView 媒体流嗅探器（替代无头镜像中移除的 Chromium WebView）

private final class IOSWebViewSniffer: NSObject {
    static func sniff(url: String, headers: [String: String]?, timeout: TimeInterval = 12) async -> (url: String, headers: [String: String])? {
        #if canImport(WebKit) && (os(iOS) || os(macOS))
        guard let targetURL = URL(string: url) else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                let runner = WKSniffSession(targetURL: targetURL, headers: headers, timeout: timeout)
                runner.start { result in
                    continuation.resume(returning: result)
                }
            }
        }
        #else
        return nil
        #endif
    }
}

#if canImport(WebKit) && (os(iOS) || os(macOS))
@MainActor
private final class WKSniffSession: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private static let messageName = "tvboxSniff"
    private static let mediaPattern = try! NSRegularExpression(
        pattern: #"(?i)(\.m3u8|\.mp4|\.flv|\.mpd|\.m4v|\.mkv)(\?|$|#)|/hls/|playlist\.m3u8|index\.m3u8"#,
        options: []
    )
    private static let ignorePattern = try! NSRegularExpression(
        pattern: #"(?i)\.(js|css|png|jpg|jpeg|gif|webp|svg|ico|woff2?|ttf|eot|json|html?)(\?|$|#)"#,
        options: []
    )

    private let targetURL: URL
    private let headers: [String: String]?
    private let timeout: TimeInterval
    private var webView: WKWebView?
    private var timer: Timer?
    private var completion: (((url: String, headers: [String: String])?) -> Void)?
    private var selfRetain: WKSniffSession?
    private var finished = false

    init(targetURL: URL, headers: [String: String]?, timeout: TimeInterval) {
        self.targetURL = targetURL
        self.headers = headers
        self.timeout = timeout
        super.init()
    }

    func start(completion: @escaping ((url: String, headers: [String: String])?) -> Void) {
        self.completion = completion
        self.selfRetain = self
        tvboxLog("WKSniffer: 开始嗅探 -> \(targetURL.absoluteString.truncated(100))")

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        #endif

        let hookJS = """
        (function() {
            if (window.__tvboxSniffInstalled) return;
            window.__tvboxSniffInstalled = true;
            function report(u) {
                try {
                    if (!u || typeof u !== 'string') return;
                    var abs = new URL(u, location.href).href;
                    window.webkit.messageHandlers.\(Self.messageName).postMessage(abs);
                } catch(e) {}
            }
            var origFetch = window.fetch;
            if (origFetch) {
                window.fetch = function(input) {
                    try { report(typeof input === 'string' ? input : (input && input.url)); } catch(e) {}
                    return origFetch.apply(this, arguments);
                };
            }
            var origOpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function(method, url) {
                try { report(url); } catch(e) {}
                return origOpen.apply(this, arguments);
            };
            var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
            if (desc && desc.set) {
                Object.defineProperty(HTMLMediaElement.prototype, 'src', {
                    get: desc.get,
                    set: function(v) { report(v); return desc.set.call(this, v); }
                });
            }
            setInterval(function() {
                try {
                    var els = document.querySelectorAll('video, source');
                    for (var i = 0; i < els.length; i++) {
                        if (els[i].src) report(els[i].src);
                        if (els[i].currentSrc) report(els[i].currentSrc);
                    }
                } catch(e) {}
            }, 600);
        })();
        """
        let userScript = WKUserScript(source: hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(self, name: Self.messageName)

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.navigationDelegate = self
        if let ua = headers?.first(where: { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame })?.value {
            wv.customUserAgent = ua
        }
        self.webView = wv

        var req = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let headers {
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        wv.load(req)

        timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                tvboxLog("WKSniffer: 嗅探超时未命中")
                self?.finish(with: nil)
            }
        }
    }

    private func isCandidateMediaURL(_ raw: String) -> Bool {
        guard raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return false }
        let range = NSRange(raw.startIndex..., in: raw)
        if Self.ignorePattern.firstMatch(in: raw, options: [], range: range) != nil {
            return false
        }
        return Self.mediaPattern.firstMatch(in: raw, options: [], range: range) != nil
    }

    private func handleHit(_ mediaURL: String) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        tvboxLog("WKSniffer: 命中媒体流 -> \(mediaURL.truncated(120))")

        var outHeaders: [String: String] = [
            "Referer": targetURL.absoluteString
        ]
        if let ua = webView?.customUserAgent, !ua.isEmpty {
            outHeaders["User-Agent"] = ua
        }
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore,
              let hitURL = URL(string: mediaURL) else {
            deliver((mediaURL, outHeaders))
            return
        }
        store.getAllCookies { [weak self] cookies in
            let host = hitURL.host?.lowercased() ?? ""
            let matched = cookies.filter { c in
                let d = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                return host == d || host.hasSuffix("." + d)
            }
            if !matched.isEmpty {
                outHeaders["Cookie"] = matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
            Task { @MainActor in
                self?.deliver((mediaURL, outHeaders))
            }
        }
    }

    private func finish(with result: (url: String, headers: [String: String])?) {
        guard !finished else { return }
        finished = true
        deliver(result)
    }

    private func deliver(_ result: (url: String, headers: [String: String])?) {
        timer?.invalidate()
        timer = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageName)
        webView?.navigationDelegate = nil
        webView = nil
        let cb = completion
        completion = nil
        selfRetain = nil
        cb?(result)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let urlStr = message.body as? String, isCandidateMediaURL(urlStr) else { return }
        handleHit(urlStr)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let urlStr = navigationAction.request.url?.absoluteString, isCandidateMediaURL(urlStr) {
            decisionHandler(.cancel)
            handleHit(urlStr)
            return
        }
        decisionHandler(.allow)
    }
}
#endif
