import Foundation

@MainActor
class ApiConfig: ObservableObject {
    static let shared = ApiConfig()
    private static let maxDepth = 6; private static let cacheTTL: TimeInterval = 20
    /// 配置加载总超时(秒):含多仓候选/跳转链所有请求,超时直接抛失败,防止一直卡住。
    private static let configLoadTimeout: TimeInterval = 30

    @Published var sourceBeanList: [SourceBean] = []
    @Published var homeSourceBean: SourceBean?
    @Published var parseBeanList: [ParseBean] = []
    @Published var liveChannelGroupList: [LiveChannelGroup] = []
    @Published var wallpaper: String = ""
    @Published var configUrl: String = ""
    @Published var liveConfigUrl: String = ""
    @Published var discoveredLiveUrls: [String] = [] // live URLs found in VOD config
    /// 当前配置的直播源选项(按 config.lives 顺序,name+url;设置页「直播接口地址」用,首条为默认)。
    @Published var liveSourceOptions: [LiveSourceOption] = []
    @Published var globalSpiderUrl: String = ""
    @Published var isLoaded = false
    @Published var multiRepoList: [MultiRepoEntry] = []   // 多仓线路列表(当前配置展开;线路弹窗用)
    @Published var activeRepoUrl: String = ""             // 实际生效的配置 URL(=loadedFrom;线路弹窗标当前)
    @Published var isSwitchingRepo = false                // 配置/线路切换中(首页全屏 loading)
    var configDidLoad = false                             // 启动配置加载是否已出结果(成功或失败;首页据此收启动 loading)

    private let net = NetworkManager.shared
    private var rawCache: [String: (content: String, time: Date)] = [:]
    private var didResolveMulti = false   // 本次加载是否命中多仓入口(命中则多仓条目已写入 multiRepoList)

    private init() {}

    // MARK: - Load Config

    func loadConfigs(vodApiUrl: String, liveApiUrl: String) async throws {
        let vod = vodApiUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        tvboxLog("══════ 开始加载配置 ══════")
        tvboxLog("点播地址: \(vod)")
        guard !vod.isEmpty else { throw ConfigError.parse("点播接口地址为空") }
        configUrl = vod
        loadPersistedMultiRepos()
        didResolveMulti = false

        let r = try await withTimeout(Self.configLoadTimeout) {
            try await self.fetchConfig(from: vod)
        }
        tvboxLog("✅ 配置加载成功, 来源: \(r.loadedFrom)")
        tvboxLog("sites: \(r.config.sites?.count ?? 0) 个")
        tvboxLog("parses: \(r.config.parses?.count ?? 0) 个")
        tvboxLog("lives: \(r.config.lives?.count ?? 0) 个")
        parseSites(r.config); parseParses(r.config)
        wallpaper = r.config.wallpaper ?? ""
        globalSpiderUrl = r.config.spider ?? ""
        activeRepoUrl = r.loadedFrom
        finalizeMultiRepoList(requested: vod, loadedFrom: r.loadedFrom)

        // 直播源选项(同步构建,设置页默认值/选择器立即可用)+ 配置切换回落
        liveSourceOptions = buildLiveSourceOptions(lives: r.config.lives ?? [], base: r.loadedFrom)
        reconcileLiveSelection(configUrl: vod)
        let live = UserDefaults.standard.string(forKey: HawkConfig.LIVE_API_URL)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedLive = live.isEmpty ? vod : live
        liveConfigUrl = resolvedLive
        tvboxLog("直播地址: \(live.isEmpty ? "跟随点播" : live)")

        Task { [weak self] in
            guard let self else { return }
            var groups = await self.parseLives(r.config, apiUrl: r.loadedFrom)
            // 显式直播地址是配置 lives 之外的独立源才额外拉取;是配置内某条则 parseLives 已合并,不重复拉。
            let isConfigLive = self.liveSourceOptions.contains { $0.url == resolvedLive }
            LogManager.logDebug("loadConfigs Task: resolvedLive='\(resolvedLive)' vod='\(vod)' isConfigLive=\(isConfigLive) 需额外拉取=\(resolvedLive != vod && !isConfigLive)")
            if resolvedLive != vod, !isConfigLive {
                if let raw = try? await self.net.getString(resolvedLive) {
                    LogManager.logDebug("  额外拉取显式源 OK len=\(raw.count)")
                    let extra = self.parseLiveContent(raw)
                    LogManager.logDebug("  额外拉取解析分组=\(extra.count) [\(extra.map { $0.groupName }.joined(separator: ", "))]")
                    var merged: [String: LiveChannelGroup] = [:]
                    for g in groups { merged[g.groupName] = g }
                    self.mergeLiveGroups(extra, into: &merged)
                    groups = self.sortedGroups(merged)
                    self.liveChannelGroupList = groups
                    NotificationCenter.default.post(name: .liveChannelsDidLoad, object: nil)
                } else {
                    LogManager.logDebug("  额外拉取显式源 FAIL")
                }
            }
            // 兜底最终发布(parseLives 已增量发布;此处保证额外拉取/最终态也 broadcast)
            self.liveChannelGroupList = groups
            tvboxLog("直播分组: \(groups.count) 个")
            LogManager.logDebug("loadConfigs Task 结束: liveChannelGroupList=\(groups.count) 个")
            NotificationCenter.default.post(name: .liveChannelsDidLoad, object: nil)
        }
        recordLoadedSiteName(for: vod)
        isLoaded = true
        tvboxLog("══════ 配置加载完成: \(sourceBeanList.count) 个源, \(liveChannelGroupList.count) 个直播分组 ══════")
    }

    /// 配置切换后,原记住的直播源失效 → 回落当前配置 lives 第一条(无 lives → 跟随点播)。
    /// 同一配置重载(含重启)保留记住的选择。
    private func reconcileLiveSelection(configUrl: String) {
        let defaults = UserDefaults.standard
        let norm = ApiConfig.normalizeUrl(configUrl)
        guard defaults.string(forKey: HawkConfig.LIVE_API_URL_FOR) != norm else { return }
        if let first = liveSourceOptions.first?.url {
            defaults.set(first, forKey: HawkConfig.LIVE_API_URL)
        } else {
            defaults.removeObject(forKey: HawkConfig.LIVE_API_URL)
        }
        defaults.set(norm, forKey: HawkConfig.LIVE_API_URL_FOR)
    }

    /// 当前配置的直播源选项:按 config.lives 顺序,只取 url 非空的条目;名称回退为地址。
    private func buildLiveSourceOptions(lives: [AppConfigData.LiveConfig], base: String) -> [LiveSourceOption] {
        lives.compactMap { live in
            guard let raw = live.url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            let url = resolveLiveUrl(raw, base: base)
            let name = live.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return LiveSourceOption(name: name.isEmpty ? url : name, url: url)
        }
    }

    /// 用户明确切换直播源:记住选择并绑定到当前配置(切配置后自动失效)。url 为空 = 跟随点播。
    func setLiveSource(_ url: String) {
        let defaults = UserDefaults.standard
        let value = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            defaults.removeObject(forKey: HawkConfig.LIVE_API_URL)
        } else {
            defaults.set(value, forKey: HawkConfig.LIVE_API_URL)
        }
        defaults.set(ApiConfig.normalizeUrl(configUrl), forKey: HawkConfig.LIVE_API_URL_FOR)
    }

    // MARK: - 多仓线路(配置/线路弹窗)

    private func loadPersistedMultiRepos() {
        guard let s = UserDefaults.standard.string(forKey: HawkConfig.MULTI_REPOS),
              let d = s.data(using: .utf8),
              let list = try? JSONDecoder().decode([MultiRepoEntry].self, from: d),
              !list.isEmpty else { return }
        multiRepoList = list
    }

    private func persistMultiRepos() {
        guard let d = try? JSONEncoder().encode(multiRepoList),
              let s = String(data: d, encoding: .utf8) else { return }
        UserDefaults.standard.set(s, forKey: HawkConfig.MULTI_REPOS)
    }

    /// 单仓配置加载完后的线路列表维护:多仓条目的写入发生在 fetchConfig;单仓时若「请求的地址
    /// 本就是现有线路之一」说明是线路切换/启动恢复,保留列表,否则视为应用了新地址,重置成单条。
    private func finalizeMultiRepoList(requested: String, loadedFrom: String) {
        if !didResolveMulti {
            let req = Self.normalizeUrl(requested).lowercased()
            let isLine = multiRepoList.contains { Self.normalizeUrl($0.url).lowercased() == req }
            if !isLine {
                multiRepoList = [MultiRepoEntry(name: Self.friendlyRepoName(for: loadedFrom), url: loadedFrom)]
            }
        }
        persistMultiRepos()
    }

    private static func friendlyRepoName(for url: String) -> String {
        if let u = URL(string: url), let host = u.host, !host.isEmpty { return host }
        return url
    }

    /// 当前在「配置（仓库）」弹窗中选中的仓库地址（与当前激活的子线路 `activeRepoUrl` 分离）。
    var activeConfigUrl: String {
        get {
            let saved = UserDefaults.standard.string(forKey: "active_config_url") ?? ""
            if !saved.isEmpty { return saved }
            return UserDefaults.standard.string(forKey: HawkConfig.API_URL) ?? ""
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "active_config_url")
        }
    }

    /// 首页「配置（仓库）」切换：写入仓库历史 + 可选自定义名称 + 设为当前激活仓库，并展开该仓库下的线路列表。
    func applyConfig(url: String, name: String? = nil) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isSwitchingRepo else { return }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Self.setHistoryName(name, for: trimmed)
        }
        LogManager.action("ApiConfig", "切换配置仓库: \(trimmed)")
        activeConfigUrl = trimmed
        UserDefaults.standard.set(trimmed, forKey: HawkConfig.API_URL)
        recordApiHistory(trimmed)
        let live = UserDefaults.standard.string(forKey: HawkConfig.LIVE_API_URL) ?? trimmed
        Task { @MainActor in
            await performRepoSwitch(vodApiUrl: trimmed, liveApiUrl: live)
        }
    }

    /// 首页「线路」切换：仅在当前仓库展开的多条线路之间切换，不污染「配置（仓库）」历史列表，保留兄弟线路列表。
    func applyRoute(url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isSwitchingRepo else { return }
        LogManager.action("ApiConfig", "切换子线路: \(trimmed)")
        UserDefaults.standard.set(trimmed, forKey: HawkConfig.API_URL)
        let live = UserDefaults.standard.string(forKey: HawkConfig.LIVE_API_URL) ?? trimmed
        Task { @MainActor in
            await performRepoSwitch(vodApiUrl: trimmed, liveApiUrl: live)
        }
    }

    /// 兼容既有调用方（如设置页）：等同于切换配置仓库。
    func applyRepo(url: String) {
        applyConfig(url: url, name: nil)
    }

    /// 判断仓库地址是否为「配置」弹窗当前选中项。
    func isActiveConfig(_ url: String) -> Bool {
        let norm = Self.normalizeUrl(url).lowercased()
        if norm == Self.normalizeUrl(activeConfigUrl).lowercased() { return true }
        return norm == Self.normalizeUrl(activeRepoUrl).lowercased()
    }

    /// 实际切换:开全屏 loading → 清空当前配置 → 加载 → 无论成败都收掉 loading 并广播刷新。
    @MainActor
    private func performRepoSwitch(vodApiUrl: String, liveApiUrl: String) async {
        let start = Date()
        isSwitchingRepo = true
        resetConfigState()
        do {
            try await loadConfigs(vodApiUrl: vodApiUrl, liveApiUrl: liveApiUrl)
            LogManager.logDebug("配置切换成功 [\(vodApiUrl)] (\(LogManager.fmtDuration(Date().timeIntervalSince(start)))s)")
        } catch {
            tvboxLog("配置加载失败: \(error.localizedDescription)")
            LogManager.logDebug("配置切换失败 [\(vodApiUrl)] (\(LogManager.fmtDuration(Date().timeIntervalSince(start)))s): \(error)")
            resetConfigState()   // 失败:保持未配置空态
        }
        isSwitchingRepo = false
        NotificationCenter.default.post(name: .configDidReload, object: nil)
    }

    /// 清空当前配置状态,使首页回到「未设置配置」空态(源列表空 → 源菜单/分类/内容都空)。
    /// 保留 multiRepoList:线路切换失败时线路列表仍在,用户可切回原线路。
    private func resetConfigState() {
        sourceBeanList = []
        homeSourceBean = nil
        parseBeanList = []
        liveChannelGroupList = []
        wallpaper = ""
        globalSpiderUrl = ""
        activeRepoUrl = ""
    }

    /// 去重 + 前置插入 + cap 20(与设置页各平台 recordApiHistory 一致)。
    private func recordApiHistory(_ url: String) {
        var h = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        h.removeAll { $0 == url }
        h.insert(url, at: 0)
        if h.count > 20 { h = Array(h.prefix(20)) }
        UserDefaults.standard.set(h, forKey: "api_history")
    }

    // MARK: - 配置历史名称(配置/线路弹窗显示:自定义名 > 自动站点名 > 域名)

    /// 配置历史条目的当前显示名:自定义名 > 已记录的站点名 > 域名 > 原 url。
    static func configDisplayName(for url: String) -> String {
        let key = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = historyName(for: key), !n.isEmpty { return n }
        return friendlyRepoName(for: key)
    }

    /// 自定义名称(无则 nil;自动站点名也算已记录)。
    static func historyName(for url: String) -> String? {
        let names = UserDefaults.standard.dictionary(forKey: HawkConfig.API_HISTORY_NAMES) as? [String: String] ?? [:]
        return names[url.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// 设置/清除自定义名称:空 → 删除(回退自动站点名或域名)。
    static func setHistoryName(_ name: String, for url: String) {
        let key = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var names = UserDefaults.standard.dictionary(forKey: HawkConfig.API_HISTORY_NAMES) as? [String: String] ?? [:]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { names.removeValue(forKey: key) } else { names[key] = trimmed }
        UserDefaults.standard.set(names, forKey: HawkConfig.API_HISTORY_NAMES)
    }

    /// 配置加载成功后:把加载到的站点名记为自动名称(已有自定义名/站点名则不动)。
    /// 这样新加的配置在配置弹窗里直接显示站点名(如「小苹果」),用户仍可手动改名。
    private func recordLoadedSiteName(for url: String) {
        let key = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var names = UserDefaults.standard.dictionary(forKey: HawkConfig.API_HISTORY_NAMES) as? [String: String] ?? [:]
        if let cur = names[key], !cur.isEmpty { return }
        guard let n = homeSourceBean?.name ?? sourceBeanList.first?.name, !n.isEmpty else { return }
        names[key] = n
        UserDefaults.standard.set(names, forKey: HawkConfig.API_HISTORY_NAMES)
    }

    /// 地址是否为当前生效线路(标准化比较,容忍尾部斜杠/大小写差异)。
    func isActiveRepo(_ url: String) -> Bool {
        Self.normalizeUrl(url).lowercased() == Self.normalizeUrl(activeRepoUrl).lowercased()
    }

    private func parseSites(_ cfg: AppConfigData) {
        var srcs: [SourceBean] = []
        for s in cfg.sites ?? [] {
            let bean = SourceBean(key: s.key ?? UUID().uuidString, name: s.name ?? "未命名",
                                  api: s.api ?? "", searchable: s.searchable?.value ?? 1,
                                  filterable: s.filterable?.value ?? 1, quickSearch: s.quickSearch?.value ?? 0,
                                  playerType: s.playerType?.value ?? 0, type: s.type?.value ?? 1,
                                  ext: s.ext?.value, jar: s.jar)
            srcs.append(bean)
        }
        sourceBeanList = srcs
        Task { await SourceNameCache.shared.reload() }
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "home_api"), let found = srcs.first(where: { $0.key == saved }) {
            homeSourceBean = found
        } else {
            // 默认首页源：优先选不需要代理的（type≠3），配置了代理（含内置 VM）后才选 type=3
            let hasProxy = LocalSpiderVMManager.hasAvailableProxy
            // Always prefer non-Spider sources; fall back to type=3 only if proxy is available
            let preferred = srcs.first(where: { $0.type != 3 }) ?? (hasProxy ? srcs.first(where: { $0.type == 3 }) : nil) ?? srcs.first
            homeSourceBean = preferred
        }
    }

    private func parseParses(_ cfg: AppConfigData) {
        parseBeanList = (cfg.parses ?? []).map { ParseBean(name: $0.name ?? "", url: $0.url ?? "", type: $0.type?.value ?? 0) }
    }

    // MARK: - Fetch with redirect (DEBUG 增强版)

    private func fetchConfig(from url: String, visited: Set<String> = [], depth: Int = 0) async throws -> (config: AppConfigData, loadedFrom: String) {
        let indent = String(repeating: "  ", count: depth)
        tvboxLog("\(indent)→ [depth=\(depth)] 请求: \(url)")

        guard depth <= Self.maxDepth else { throw ConfigError.parse("跳转层级过深(\(depth))") }
        let norm = Self.normalizeUrl(url)
        guard !norm.isEmpty else { throw ConfigError.parse("地址为空") }
        let key = norm.lowercased()
        guard !visited.contains(key) else { throw ConfigError.parse("循环引用: \(norm)") }
        var nextVisited = visited; nextVisited.insert(key)

        // 1. 获取原始文本
        let rawText: String
        do {
            rawText = try await fetchText(norm)
        } catch {
            tvboxLog("\(indent)✗ 网络请求失败: \(error.localizedDescription)")
            throw error
        }
        tvboxLog("\(indent)  原始响应 (\(rawText.count) chars)", rawText)

        // 2. 检测二进制/图片响应（常见于失效的免费域名）
        if rawText.hasPrefix("\u{FF}\u{D8}") || rawText.hasPrefix("GIF8") || rawText.hasPrefix("\u{89}PNG") {
            tvboxLog("\(indent)✗ 响应是图片文件, 非 JSON 配置")
            throw ConfigError.parse("此配置地址已失效\n返回的是图片而非 JSON 数据\n请更换配置地址")
        }
        if rawText.hasPrefix("<!DOCTYPE") || rawText.hasPrefix("<html") || rawText.hasPrefix("<HTML") {
            tvboxLog("\(indent)✗ 响应是 HTML 页面, 非 JSON 配置")
            throw ConfigError.parse("此配置地址返回的是网页\n请确认 URL 正确指向 JSON 配置文件")
        }

        // 3. 去除注释
        let cleaned = Self.stripComments(rawText)
        if cleaned != rawText {
            tvboxLog("\(indent)  去除注释后 (\(cleaned.count) chars)", cleaned)
        }

        guard let data = cleaned.data(using: .utf8) else {
            tvboxLog("\(indent)✗ UTF-8 编码失败")
            throw ConfigError.parse("无法解析数据: UTF-8 编码失败")
        }

        // 3. 尝试解析为 AppConfigData
        let decoder = JSONDecoder()
        if let cfg = try? decoder.decode(AppConfigData.self, from: data) {
            let hasSites = cfg.sites?.isEmpty == false
            let hasLives = cfg.lives?.isEmpty == false
            let hasParses = cfg.parses?.isEmpty == false
            tvboxLog("\(indent)  AppConfigData 解析成功: sites=\(cfg.sites?.count ?? 0)(hasSites=\(hasSites)), lives=\(cfg.lives?.count ?? 0)(hasLives=\(hasLives)), parses=\(cfg.parses?.count ?? 0)(hasParses=\(hasParses))")

            if hasSites || hasLives || hasParses {
                tvboxLog("\(indent)  ✅ 有效配置!")
                return (cfg, norm)
            } else {
                tvboxLog("\(indent)  AppConfigData 无可用内容, 尝试其他解析方式...")
            }
        } else {
            // 打印 JSON 解码失败的原因
            do {
                let _ = try decoder.decode(AppConfigData.self, from: data)
            } catch {
                tvboxLog("\(indent)  AppConfigData 解析失败: \(error)")
                if let decodingError = error as? DecodingError {
                    switch decodingError {
                    case .keyNotFound(let key, let ctx):
                        tvboxLog("\(indent)   缺少字段: \(key.stringValue), path: \(ctx.codingPath.map(\.stringValue))")
                    case .typeMismatch(let type, let ctx):
                        tvboxLog("\(indent)   类型不匹配: 期望 \(type), path: \(ctx.codingPath.map(\.stringValue))")
                    case .dataCorrupted(let ctx):
                        tvboxLog("\(indent)   数据损坏: \(ctx.debugDescription)")
                    default:
                        tvboxLog("\(indent)   解码错误: \(decodingError)")
                    }
                }
            }
        }

        // 4. 尝试解析为多仓库入口
        if let multi = try? decoder.decode(MultiRepoConfigData.self, from: data) {
            tvboxLog("\(indent)  MultiRepoConfigData 解析成功: \(multi.urls?.count ?? 0) 个候选")
            // 捕获全部线路条目(线路弹窗数据源;候选失败也保留列表,可手动切换重试)
            didResolveMulti = true
            let entries = (multi.urls ?? []).compactMap { e -> MultiRepoEntry? in
                guard let u = e.url?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty else { return nil }
                return MultiRepoEntry(name: e.name ?? "", url: u)
            }
            if !entries.isEmpty { multiRepoList = entries }
            let cands = Array(Set(multi.candidateUrls.map(Self.normalizeUrl))).filter { !$0.isEmpty }
            tvboxLog("\(indent)  候选地址: \(cands)")
            var lastErr: Error?
            for (i, c) in cands.enumerated() where i < 20 {
                do {
                    tvboxLog("\(indent)  尝试 #\(i+1)/\(cands.count): \(c)")
                    return try await fetchConfig(from: c, visited: nextVisited, depth: depth + 1)
                } catch {
                    tvboxLog("\(indent)    #\(i+1) 失败: \(error.localizedDescription)")
                    lastErr = error
                }
            }
            if let e = lastErr { throw ConfigError.parse("多仓库全部失败: \(e.localizedDescription)") }
            throw ConfigError.parse("多仓库无可用地址")
        }

        // 5. 尝试 HTML 跳转
        let redirects = Self.extractRedirects(cleaned).filter { $0.lowercased() != key && !nextVisited.contains($0.lowercased()) }
        tvboxLog("\(indent)  提取到 \(redirects.count) 个跳转候选")
        if !redirects.isEmpty {
            for (i, r) in redirects.enumerated() where i < 20 {
                do {
                    tvboxLog("\(indent)  尝试跳转 #\(i+1): \(r)")
                    return try await fetchConfig(from: r, visited: nextVisited, depth: depth + 1)
                } catch { continue }
            }
        }

        tvboxLog("\(indent)✗ 所有解析方式均失败")
        tvboxLog("\(indent)  原始内容前 1000 字符:", String(cleaned.prefix(1000)))
        throw ConfigError.parse("配置格式不受支持\n(已加载 \(rawText.count) 字节, HTTP 200)\n请在日志中查看原始响应内容")
    }

    private func fetchText(_ url: String) async throws -> String {
        let key = url.lowercased(); let now = Date()
        if let e = rawCache[key], now.timeIntervalSince(e.time) <= Self.cacheTTL {
            tvboxLog("  使用缓存: \(url.truncated(60))")
            return e.content
        }
        rawCache.removeValue(forKey: key)
        let text = try await net.getString(url)
        rawCache[key] = (text, now)
        return text
    }

    // MARK: - URL Normalization

    static func normalizeUrl(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return t }
        var s = t.replacingOccurrences(of: "^https:/(?!/)", with: "https://", options: .regularExpression)
        s = s.replacingOccurrences(of: "^http:/(?!/)", with: "http://", options: .regularExpression)
        if let raw = convertGitHubBlob(s) { return raw }
        return s
    }

    private static func convertGitHubBlob(_ url: String) -> String? {
        guard let c = URLComponents(string: url), let host = c.host?.lowercased(),
              host == "github.com" || host == "www.github.com" else { return nil }
        let parts = c.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 5, parts[2] == "blob" else { return nil }
        let path = parts.dropFirst(4).joined(separator: "/")
        return "https://raw.githubusercontent.com/\(parts[0])/\(parts[1])/\(parts[3])/\(path)"
    }

    private static func extractRedirects(_ content: String) -> [String] {
        let patterns = [#""url"\s*:\s*"([^"]+)""#, #"https?://[^\s"'<>\\]+"#]
        var urls: [String] = []
        for p in patterns {
            guard let regex = try? NSRegularExpression(pattern: p, options: .caseInsensitive) else { continue }
            let range = NSRange(content.startIndex..., in: content)
            for m in regex.matches(in: content, range: range) {
                if m.numberOfRanges >= 2, let r = Range(m.range(at: 1), in: content) {
                    urls.append(String(content[r]))
                }
            }
        }
        return urls.map(normalizeUrl).filter { !$0.isEmpty }
    }

    // MARK: - Live Parsing


    private func parseLives(_ cfg: AppConfigData, apiUrl: String) async -> [LiveChannelGroup] {
        let lives = cfg.lives ?? []
        var urls: [String] = []
        for live in lives {
            if let url = live.url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                urls.append(resolveLiveUrl(url, base: apiUrl))
            }
        }
        discoveredLiveUrls = urls
        LogManager.logDebug("parseLives 开始: lives=\(lives.count), apiUrl=\(apiUrl), urls=\(urls)")

        var groups: [String: LiveChannelGroup] = [:]
        // 并行拉取每个 live:快的先合并先发布,慢源不阻塞整体;
        // 直播页监听 .liveChannelsDidLoad 增量刷新(否则单个源卡住时直播页一直空)。
        await withTaskGroup(of: (index: Int, groups: [LiveChannelGroup], debug: String).self) { group in
            for (i, live) in lives.enumerated() {
                group.addTask { @MainActor [weak self] in
                    guard let self else { return (i, [], "self 释放") }
                    var parsed: [LiveChannelGroup] = []
                    var debugParts: [String] = []
                    if let url = live.url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let resolved = self.resolveLiveUrl(url, base: apiUrl)
                        do {
                            let content = try await self.net.getString(resolved)
                            let p = self.parseLiveContent(content, logoTemplate: live.logo ?? "")
                            parsed.append(contentsOf: p)
                            debugParts.append("getString OK len=\(content.count) 解析分组=\(p.count) [\(p.map { $0.groupName }.joined(separator: ", "))]")
                        } catch {
                            debugParts.append("getString FAIL: \(error)")
                        }
                    }
                    if let chs = live.channels {
                        let p = self.parseInlineChannels(chs, logoTemplate: live.logo ?? "")
                        parsed.append(contentsOf: p)
                        debugParts.append("内联 channels=\(chs.count) 分组=\(p.count)")
                    }
                    if debugParts.isEmpty { debugParts.append("无 url 无内联") }
                    return (i, parsed, debugParts.joined(separator: "; "))
                }
            }
            for await item in group {
                LogManager.logDebug("  live[\(item.index)] \(item.debug)")
                mergeLiveGroups(item.groups, into: &groups)
                // 增量发布:每完成一个源直播页即可刷新,不等全部
                liveChannelGroupList = sortedGroups(groups)
                NotificationCenter.default.post(name: .liveChannelsDidLoad, object: nil)
            }
        }
        let sorted = sortedGroups(groups)
        LogManager.logDebug("parseLives 结束: 总分组=\(sorted.count) [\(sorted.map { $0.groupName }.joined(separator: ", "))]")
        return sorted
    }

    private func parseLiveContent(_ content: String, logoTemplate: String = "") -> [LiveChannelGroup] {
        var groups: [String: LiveChannelGroup] = [:]
        var currentGroup = "默认"
        let lines = content.components(separatedBy: .newlines)
        let isM3U = lines.first?.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("#EXTM3U") == true

        if isM3U {
            var name = ""; var grp = "默认"; var channelLogo = ""
            for line in lines {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("#EXTINF:") {
                    if let r = t.range(of: ",", options: .backwards) { name = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
                    grp = "默认"
                    channelLogo = Self.m3uAttribute("tvg-logo", in: t) ?? ""
                    if let m = t.range(of: "group-title=\"") {
                        let after = t[m.upperBound...]
                        if let end = after.firstIndex(of: "\"") { grp = String(after[..<end]) }
                    }
                } else if Self.isStreamUrl(t) {
                    if !name.isEmpty {
                        let logo = channelLogo.isEmpty ? Self.resolveLogoTemplate(logoTemplate, channelName: name) : channelLogo
                        appendChannel(name, urls: [t], logo: logo, to: grp, in: &groups)
                        name = ""; channelLogo = ""
                    }
                }
            }
        } else {
            for line in lines {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { continue }
                if t.hasSuffix(",#genre#") || t.hasSuffix("，#genre#") {
                    currentGroup = t.replacingOccurrences(of: ",#genre#", with: "").replacingOccurrences(of: "，#genre#", with: "")
                    continue
                }
                let parts = t.components(separatedBy: ",")
                if parts.count >= 2 {
                    let nm = parts[0].trimmingCharacters(in: .whitespaces)
                    let url = parts[1...].joined(separator: ",").trimmingCharacters(in: .whitespaces)
                    if !nm.isEmpty && Self.isStreamUrl(url) {
                        let logo = Self.resolveLogoTemplate(logoTemplate, channelName: nm)
                        appendChannel(nm, urls: [url], logo: logo, to: currentGroup, in: &groups)
                    }
                }
            }
        }
        return sortedGroups(groups)
    }

    private func parseInlineChannels(_ chs: [AppConfigData.LiveConfig.LiveChannelConfig], logoTemplate: String = "") -> [LiveChannelGroup] {
        var groups: [String: LiveChannelGroup] = [:]
        for ch in chs {
            let name = ch.name ?? ""
            let logo = (ch.logo?.isEmpty == false) ? (ch.logo ?? "") : Self.resolveLogoTemplate(logoTemplate, channelName: name)
            appendChannel(name, urls: ch.urls ?? [], logo: logo, to: ch.group ?? "其他", in: &groups)
        }
        return sortedGroups(groups)
    }

    private func appendChannel(_ name: String, urls: [String], logo: String = "", to groupName: String, in groups: inout [String: LiveChannelGroup]) {
        let nm = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let gn = groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "默认" : groupName
        let validUrls = urls.filter { Self.isStreamUrl($0) }
        guard !nm.isEmpty, !validUrls.isEmpty else { return }

        var grp = groups[gn] ?? LiveChannelGroup(groupName: gn, groupIndex: groups.count)
        if let idx = grp.channels.firstIndex(where: { $0.channelName == nm }) {
            var ch = grp.channels[idx]
            let exUrls = Set(ch.channelUrls)
            for u in validUrls where !exUrls.contains(u) { ch.channelUrls.append(u) }
            if ch.logo.isEmpty && !logo.isEmpty { ch.logo = logo }
            grp.channels[idx] = ch
        } else {
            var ch = LiveChannelItem(channelName: nm, channelIndex: grp.channels.count)
            ch.channelUrls = validUrls; ch.logo = logo; grp.channels.append(ch)
        }
        groups[gn] = grp
    }

    private func mergeLiveGroups(_ incoming: [LiveChannelGroup], into groups: inout [String: LiveChannelGroup]) {
        for g in incoming {
            for ch in g.channels { appendChannel(ch.channelName, urls: ch.channelUrls, logo: ch.logo, to: g.groupName, in: &groups) }
        }
    }

    private func sortedGroups(_ groups: [String: LiveChannelGroup]) -> [LiveChannelGroup] {
        groups.values.sorted { $0.groupIndex < $1.groupIndex }
    }

    private func resolveLiveUrl(_ url: String, base: String) -> String {
        let t = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: t), u.scheme != nil { return ApiConfig.normalizeUrl(t) }
        guard let baseUrl = URL(string: base), let resolved = URL(string: t, relativeTo: baseUrl) else { return t }
        return ApiConfig.normalizeUrl(resolved.absoluteString)
    }

    private static func isStreamUrl(_ url: String) -> Bool {
        let l = url.lowercased()
        return l.hasPrefix("http://") || l.hasPrefix("https://") || l.hasPrefix("rtmp://") || l.hasPrefix("rtsp://")
    }

    private static func m3uAttribute(_ name: String, in line: String) -> String? {
        let marker = "\(name)=\""
        guard let start = line.range(of: marker, options: .caseInsensitive) else { return nil }
        let value = line[start.upperBound...]
        guard let end = value.firstIndex(of: "\"") else { return nil }
        return String(value[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveLogoTemplate(_ template: String, channelName: String) -> String {
        let value = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        guard value.contains("{name}") else { return value }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        let encodedName = channelName.addingPercentEncoding(withAllowedCharacters: allowed) ?? channelName
        return value.replacingOccurrences(of: "{name}", with: encodedName)
    }

    // MARK: - JSON Comment Stripping

    static func stripComments(_ json: String) -> String {
        var result: [String] = []
        for line in json.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("//") { continue }
            result.append(removeInlineComment(line))
        }
        var joined = result.joined(separator: "\n")
        joined = joined.replacingOccurrences(of: ",\\s*([\\]\\}])", with: "$1", options: .regularExpression)
        return joined
    }

    private static func removeInlineComment(_ line: String) -> String {
        var inStr = false; var esc = false; let chars = Array(line)
        for i in 0..<chars.count {
            let c = chars[i]
            if esc { esc = false; continue }
            if c == "\\" && inStr { esc = true; continue }
            if c == "\"" { inStr.toggle(); continue }
            // Only treat // as comment when it's NOT part of a URL (://)
            if !inStr && c == "/" && i + 1 < chars.count && chars[i+1] == "/" && (i == 0 || chars[i-1] != ":") {
                return String(chars[0..<i])
            }
        }
        return line
    }

    func getSource(key: String) -> SourceBean? { sourceBeanList.first { $0.key == key } }
    func setHomeSource(_ s: SourceBean) { homeSourceBean = s; UserDefaults.standard.set(s.key, forKey: "home_api") }
}

/// 直播源选项:name 为 config.lives 条目名(url 为空时回退为地址),url 为解析后的直播地址。
struct LiveSourceOption: Equatable {
    var name: String
    var url: String
}

enum ConfigError: LocalizedError {
    case parse(String), network(String)
    var errorDescription: String? {
        switch self { case .parse(let m): return "配置错误: \(m)"; case .network(let m): return "网络错误: \(m)" }
    }
}

extension String {
    func truncated(_ maxLen: Int) -> String {
        count <= maxLen ? self : String(prefix(maxLen)) + "…"
    }
}
