import Foundation
import Compression

// MARK: - 文件直链解析(目录型源通用)

struct ResolvedFileURL {
    let url: String
    let headers: [String: String]
}

extension SourceService {
    /// 取目录型源里一个文件条目的直链:detailContent → playFrom/playUrl(path) → playerContent。
    /// 返回的 header(如 UA/Referer)供音频/图片/阅读/下载复用。
    func resolveFileURL(_ source: SourceBean, video: Movie.Video) async throws -> ResolvedFileURL {
        // 标准路径:detailContent → playFrom/playUrl(path) → playerContent
        if let info = try? await getDetail(source, vodId: video.id),
           let flag = info.playFlags.first,
           let ep = info.currentEpisodes.first,
           let result = try? await getPlay(source, flag: flag, url: ep.url),
           let u = result["url"] as? String, !u.isEmpty {
            return ResolvedFileURL(url: u, headers: Self.headers(from: result))
        }
        // 兜底:文件条目 detail 为空(部分目录源把非媒体文件当文件夹)时,
        // 按 drpy 通用约定「drive$path」直接把 path 交给 playerContent 取直链。
        guard video.tag != "folder", video.tag != "cover" else { throw SourceError.parse("无法解析文件地址") }
        guard let dollar = video.id.firstIndex(of: "$") else { throw SourceError.parse("无法解析文件地址") }
        let flag = String(video.id[..<dollar])
        let path = String(video.id[video.id.index(after: dollar)...])
        guard !flag.isEmpty, !path.isEmpty else { throw SourceError.parse("无法解析文件地址") }
        let result = try await getPlay(source, flag: flag, url: path)
        guard let u = result["url"] as? String, !u.isEmpty else {
            throw SourceError.parse("文件地址为空")
        }
        return ResolvedFileURL(url: u, headers: Self.headers(from: result))
    }

    /// 把 playerContent 返回的 header(UA/Referer 等)转成字典
    private static func headers(from result: [String: Any]) -> [String: String] {
        guard let h = result["header"] as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in h { out[k] = String(describing: v) }
        return out
    }
}

// MARK: - 下载管理(落到 Documents/下载)

/// 下载进度:比例、已下载/总字节数、实时速度(字节/秒)
struct DownloadProgress: Sendable {
    var fraction: Double
    var downloadedBytes: Int64
    var totalBytes: Int64
    var bytesPerSecond: Double
}

final class DownloadManager: NSObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    private final class TaskInfo {
        let name: String
        let progress: (DownloadProgress) -> Void
        let completion: (Result<URL, NSError>) -> Void
        var lastUpdate = Date()
        var lastBytes: Int64 = 0
        var speed: Double = 0
        init(name: String, progress: @escaping (DownloadProgress) -> Void,
             completion: @escaping (Result<URL, NSError>) -> Void) {
            self.name = name; self.progress = progress; self.completion = completion
        }
    }
    private var taskInfos: [Int: TaskInfo] = [:]
    private let lock = NSLock()
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    private override init() { super.init() }

    /// 下载目录 Documents/下载(「文件」App 中为 本机→TVBox→下载)
    static var downloadsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("下载", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 已在下载目录完整存在的文件(供“已下载”判定与分享/重下)
    static func existingDownloadURL(for name: String) -> URL? {
        let url = downloadsDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    func download(name: String, from url: URL, headers: [String: String],
                  progress: @escaping @Sendable (DownloadProgress) -> Void,
                  completion: @escaping @Sendable (Result<URL, NSError>) -> Void) -> URLSessionDownloadTask? {
        let task = session.downloadTask(with: Self.request(url, headers: headers))
        register(task, name: name, progress: progress, completion: completion)
        task.resume()
        return task
    }

    /// 断点续传:用 pause() 取回的 resumeData 恢复下载
    @discardableResult
    func resume(name: String, from url: URL, headers: [String: String], resumeData: Data,
                progress: @escaping @Sendable (DownloadProgress) -> Void,
                completion: @escaping @Sendable (Result<URL, NSError>) -> Void) -> URLSessionDownloadTask? {
        let task = session.downloadTask(withResumeData: resumeData)
        register(task, name: name, progress: progress, completion: completion)
        task.resume()
        return task
    }

    /// 暂停:取回断点数据供继续;同时解除本任务回调(避免把“取消”当成失败)
    func pause(_ task: URLSessionDownloadTask, completion: @escaping @Sendable (Data?) -> Void) {
        let tid = task.taskIdentifier
        lock.lock(); taskInfos.removeValue(forKey: tid); lock.unlock()
        task.cancel { resumeData in completion(resumeData) }
    }

    /// 取消(不再续传)
    func cancel(_ task: URLSessionDownloadTask?) {
        guard let task else { return }
        let tid = task.taskIdentifier
        lock.lock(); taskInfos.removeValue(forKey: tid); lock.unlock()
        task.cancel()
    }

    private func register(_ task: URLSessionDownloadTask, name: String,
                          progress: @escaping @Sendable (DownloadProgress) -> Void,
                          completion: @escaping @Sendable (Result<URL, NSError>) -> Void) {
        lock.lock()
        taskInfos[task.taskIdentifier] = TaskInfo(name: name, progress: progress, completion: completion)
        lock.unlock()
    }

    private static func request(_ url: URL, headers: [String: String]) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        return req
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        guard let info = taskInfos[downloadTask.taskIdentifier] else { lock.unlock(); return }
        let now = Date()
        let dt = now.timeIntervalSince(info.lastUpdate)
        let delta = Double(totalBytesWritten - info.lastBytes)
        if dt >= 0.3, delta >= 0 {
            info.speed = delta / dt
            info.lastUpdate = now
            info.lastBytes = totalBytesWritten
        }
        lock.unlock()
        let frac = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        let p = DownloadProgress(fraction: frac, downloadedBytes: totalBytesWritten,
                                 totalBytes: totalBytesExpectedToWrite, bytesPerSecond: info.speed)
        info.progress(p)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock(); let info = taskInfos[downloadTask.taskIdentifier]; lock.unlock()
        guard let info else { return }
        let fm = FileManager.default
        let dest = Self.downloadsDirectory.appendingPathComponent(info.name)
        do {
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: location, to: dest)
            info.completion(.success(dest))
        } catch {
            info.completion(.failure(error as NSError))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock(); let info = taskInfos[task.taskIdentifier]; lock.unlock()
        guard let info else { return }
        info.completion(.failure(error as NSError))
    }
}

// MARK: - 本地存储源 (csp_Local)

/// 通用本地文件源:type=3 且 api=csp_Local 的源不再转发到 Spider 代理(代理在服务器上,
/// 它访问的是服务器的文件系统),直接浏览本机 Documents/下载。
/// JSON 契约对齐 Android fty.jar 的 com.github.catvod.spider.Local:
/// home → class 列出存储根, category → 目录列表, detail → 播放线路, play → file:// 直链。
/// UI 完全复用现有目录表 + openFile 分发,不特判源。
enum LocalSpider {
    static func isLocalSource(_ source: SourceBean) -> Bool {
        source.type == 3 && (source.api == "csp_Local" || source.api == "csp_LocalFile")
    }

    /// 存储根:下载目录(Documents/下载),与 DownloadManager 落盘位置一致。
    static var rootDir: URL { DownloadManager.downloadsDirectory }

    /// homeContent → {"class":[{存储根}], "list":[]}:首页分类栏出现「本地文件」,
    /// 点进去(非 home tab)才触发目录自动下钻,不会在首页 9 宫格里渲染目录卡片。
    static func homeContent() -> String {
        let root: [String: Any] = ["type_id": rootDir.path, "type_name": "本地文件", "flag": "1"]
        return "{\"class\":\(jsonArray([root])),\"list\":[]}"
    }

    static func homeVideoContent() -> String { listJSON([]) }

    /// categoryContent(tid=路径) → 目录/文件列表;tid 空或 home 时列根目录。
    /// page>1 返回空(本地目录不翻页),pagecount=1 让调用方立即终止分页。
    static func category(tid: String, page: Int) -> String {
        guard page <= 1 else { return listJSON([]) }
        let dir: URL = tid.isEmpty || tid == "home" ? rootDir : URL(fileURLWithPath: tid, isDirectory: true)
        let fm = FileManager.default
        guard let paths = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return listJSON([]) }
        // 目录在前,文件在后;组内按文件名排序(与 Android Local.java 一致)
        func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }
        let dirs = paths.filter(isDir)
        let files = paths.filter { !isDir($0) }
        let sortedByName: (URL, URL) -> Bool = {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let items = (dirs.sorted(by: sortedByName) + files.sorted(by: sortedByName)).map { itemDict($0) }
        return listJSON(items)
    }

    /// detailContent(id=路径) → 单线路「播放」,play_url = 名称$路径(与 Android 一致)。
    static func detail(id: String) -> String {
        let url = URL(fileURLWithPath: id)
        let name = url.lastPathComponent
        let vod: [String: Any] = [
            "vod_id": id, "vod_name": name, "vod_pic": "",
            "vod_play_from": "播放", "vod_play_url": "\(name)$\(id)",
        ]
        return listJSON([vod])
    }

    /// playerContent(flag, id=路径) → file:// 直链。iOS 无 scheme 的裸路径会被
    /// 播放器当下载型占位,所以必须带 file:// 前缀让 AVPlayer/VLC 原生播放。
    static func play(flag: String, id: String) -> String {
        "{\"url\":\"file://\(id)\",\"header\":{},\"parse\":0}"
    }

    // MARK: Helpers

    private static func itemDict(_ url: URL) -> [String: Any] {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
        let isDir = values?.isDirectory ?? false
        let date = values?.contentModificationDate.map(Self.dateFormatter.string(from:)) ?? ""
        let size = values?.fileSize ?? 0
        return [
            "vod_id": url.path,
            "vod_name": url.lastPathComponent,
            "vod_pic": "",
            "vod_time": date,
            "vod_tag": isDir ? "folder" : "file",
            "vod_size": size,
        ]
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return f
    }()

    private static func listJSON(_ list: [[String: Any]]) -> String {
        "{\"list\":\(jsonArray(list)),\"pagecount\":1}"
    }

    private static func jsonArray(_ arr: [[String: Any]]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: arr),
              let s = String(data: d, encoding: .utf8) else { return "[]" }
        return s
    }
}

// MARK: - WebDAV 网盘源 (csp_WebDAV)

/// WebDAV 网盘源:type=3 且 api=csp_WebDAV 的源不再转发 Spider 代理(代理在服务器上,
/// 它没有 WebDAV 客户端),改为 iOS 原生直连。JSON 契约对齐 Android fty.jar 的
/// com.github.catvod.spider.WebDAV:home → 每个 drive 一个分类 + 排序过滤器,
/// category → PROPFIND 列目录,detail → 播放线路,play → 直链。
/// 浏览用 URLSession PROPFIND(Basic 鉴权);文件直链在 URL 内嵌 user:pass@,
/// AVPlayer/VLC/getData/下载统一原生处理 Basic 鉴权与 302 跳转,不特判源。
struct WebDAVDrive: Codable, Hashable, Sendable {
    let name: String
    let server: String
    let user: String?
    let pass: String?
}

struct WebDAVConfig: Codable, Hashable, Sendable {
    let drives: [WebDAVDrive]
}

/// PROPFIND multistatus 里的一项
struct DAVResource: Sendable {
    var href: String        // 服务器绝对路径,如 /dav/mov/a.mp4(可能带 %XX)
    var name: String        // displayname(无则取 href 末段解码)
    var isDirectory: Bool
    var size: Int64
    var modified: Date?
}

enum WebDAVSpider {
    static func isWebDAVSource(_ source: SourceBean) -> Bool {
        source.type == 3 && source.api == "csp_WebDAV"
    }

    // MARK: 配置

    private static let cacheTTL: TimeInterval = 600
    private actor ConfigStore {
        var cache: [String: (date: Date, config: WebDAVConfig)] = [:]
        func get(_ key: String) -> WebDAVConfig? {
            guard let c = cache[key], Date().timeIntervalSince(c.date) < cacheTTL else { return nil }
            return c.config
        }
        func set(_ key: String, _ config: WebDAVConfig) { cache[key] = (Date(), config) }
    }
    private static let store = ConfigStore()

    /// ext → WebDAVConfig。ext 可为 http(s) URL、相对配置基址的 ./path、或直接 JSON 字符串
    /// (对齐 Android init:以 http 开头则下载,否则当 JSON)。
    static func config(_ source: SourceBean) async throws -> WebDAVConfig {
        let raw = (source.ext ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let extKey: String
        if raw.hasPrefix("http") {
            extKey = raw
        } else if raw.hasPrefix("./") || raw.hasPrefix("../") {
            let configBase = await ApiConfig.shared.configUrl
            guard let baseURL = URL(string: configBase) else { throw SourceError.parse("WebDAV 配置基址无效") }
            extKey = URL(string: raw, relativeTo: baseURL.deletingLastPathComponent())?.absoluteString ?? raw
        } else {
            extKey = raw
        }
        if let cached = await store.get(extKey) { return cached }
        let config: WebDAVConfig
        if extKey.hasPrefix("http") {
            let str = try await NetworkManager.shared.getString(extKey)
            guard let data = str.data(using: .utf8) else { throw SourceError.parse("WebDAV 配置解码失败") }
            config = try JSONDecoder().decode(WebDAVConfig.self, from: data)
        } else {
            guard let data = raw.data(using: .utf8) else { throw SourceError.parse("WebDAV 配置无效") }
            config = try JSONDecoder().decode(WebDAVConfig.self, from: data)
        }
        await store.set(extKey, config)
        return config
    }

    /// homeContent → 每个 drive 一个分类 + 排序过滤器,list 为空(与 Android 一致)。
    static func homeContent(_ config: WebDAVConfig) -> String {
        let classes = config.drives.map { drive -> [String: Any] in
            ["type_id": drive.name, "type_name": drive.name, "flag": "1"]
        }
        var filters: [String: Any] = [:]
        for drive in config.drives {
            filters[drive.name] = [
                ["key": "type", "name": "排序類型",
                 "value": [["n": "預設", "v": ""], ["n": "名稱", "v": "name"],
                           ["n": "大小", "v": "size"], ["n": "修改時間", "v": "date"]]],
                ["key": "order", "name": "排序方式",
                 "value": [["n": "預設", "v": ""], ["n": "⬆", "v": "asc"], ["n": "⬇", "v": "desc"]]],
            ]
        }
        return json(["class": classes, "filters": filters, "list": []])
    }

    /// categoryContent(tid=drive名/服务器路径, page, extend{type,order}) → PROPFIND 列目录。
    /// tid 无 "/" 时视为 drive 根。page>1 返回空(不翻页),pagecount=1。
    static func category(_ config: WebDAVConfig, tid: String, page: Int,
                         extend: [String: String]) async throws -> String {
        guard page <= 1, !tid.isEmpty, tid != "home" else { return listJSON([]) }
        let (drive, path) = try driveAndPath(config, tid)
        var resources = try await propfind(drive, path: path)
        // 第一个响应是查询集合本身(对齐 Android list.remove(0))
        if let first = resources.first, first.isDirectory { resources.removeFirst() }
        // 过滤:跳过隐藏文件与无扩展名的非目录项(对齐 Android 只列目录+文件)
        resources = resources.filter { r in
            if r.name.hasPrefix(".") { return false }
            return r.isDirectory || r.name.contains(".")
        }
        let items = sorted(resources, type: extend["type"] ?? "", order: extend["order"] ?? "")
            .map { itemDict(drive, $0) }
        return listJSON(items)
    }

    /// detailContent(id=drive名/服务器路径) → 单线路,play_from=drive 名,play_url=名称$id。
    static func detail(_ config: WebDAVConfig, id: String) throws -> String {
        let (drive, path) = try driveAndPath(config, id)
        let name = lastPathName(path)
        let vod: [String: Any] = [
            "vod_id": id, "vod_name": name, "vod_pic": "",
            "vod_play_from": drive.name, "vod_play_url": "\(name)$\(id)",
        ]
        return listJSON([vod])
    }

    /// playerContent(flag, id=drive名/服务器路径) → 直链:URL 内嵌 user:pass@(播放/下载原生 Basic)。
    static func play(_ config: WebDAVConfig, id: String) throws -> String {
        let (drive, path) = try driveAndPath(config, id)
        return json(["url": fileURL(drive, path: path), "header": [String: String](), "parse": 0])
    }

    // MARK: Helpers

    private static func driveAndPath(_ config: WebDAVConfig, _ tid: String) throws -> (WebDAVDrive, String) {
        let slash = tid.firstIndex(of: "/")
        let name = slash.map { String(tid[..<$0]) } ?? tid
        let path = slash.map { String(tid[$0...]) } ?? ""
        guard let drive = config.drives.first(where: { $0.name == name }) else {
            throw SourceError.parse("WebDAV 驱动器不存在: \(name)")
        }
        return (drive, path)
    }

    private static func lastPathName(_ path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let seg = trimmed.components(separatedBy: "/").last ?? trimmed
        return seg.removingPercentEncoding ?? seg
    }

    /// 直链:scheme://user:pass@host + 服务器路径。href 是服务器给的已编码路径,
    /// 用 URL(string:relativeTo:) 解析避免二次编码;无凭据时不带 userinfo。
    private static func fileURL(_ drive: WebDAVDrive, path: String) -> String {
        guard let hostURL = davHostURL(drive.server) else { return drive.server + path }
        var comps = URLComponents(url: hostURL, resolvingAgainstBaseURL: false)!
        if let user = drive.user, !user.isEmpty {
            comps.user = user
            comps.password = drive.pass ?? ""
        }
        guard let base = comps.url else { return drive.server + path }
        return URL(string: path, relativeTo: base)?.absoluteString ?? drive.server + path
    }

    /// 取服务器 URL 的 scheme://host[:port](去路径),配合服务器绝对路径拼目标地址。
    private static func davHostURL(_ server: String) -> URL? {
        guard var comps = URLComponents(string: server), comps.host != nil else { return nil }
        comps.percentEncodedPath = ""
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    /// PROPFIND Depth:1 列目录,Basic 鉴权,解析 multistatus。
    private static func propfind(_ drive: WebDAVDrive, path: String) async throws -> [DAVResource] {
        let target: String
        if path.isEmpty {
            target = drive.server
        } else {
            guard let hostURL = davHostURL(drive.server),
                  let u = URL(string: path, relativeTo: hostURL) else {
                throw SourceError.parse("WebDAV 地址无效: \(drive.server)\(path)")
            }
            target = u.absoluteString
        }
        guard let url = URL(string: target) else { throw SourceError.parse("WebDAV 地址无效: \(target)") }
        var req = URLRequest(url: url)
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        req.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")
        if let user = drive.user, !user.isEmpty {
            let creds = "\(user):\(drive.pass ?? "")"
            req.setValue("Basic \(creds.data(using: .utf8)?.base64EncodedString() ?? "")", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = Self.propfindBody.data(using: .utf8)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw NetworkError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw NetworkError.httpError(http.statusCode) }
        let delegate = DAVParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { throw SourceError.parse("WebDAV 响应解析失败") }
        return delegate.resources
    }

    private static let propfindBody = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
    """

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: TVBoxSessionDelegate(), delegateQueue: nil)
    }()

    private static func sorted(_ items: [DAVResource], type: String, order: String) -> [DAVResource] {
        var cmp: (DAVResource, DAVResource) -> Bool
        switch type {
        case "name": cmp = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "size": cmp = { $0.size < $1.size }
        case "date": cmp = { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
        default: return items   // 预设:保持服务器顺序(目录在前)
        }
        if order == "desc" { let asc = cmp; cmp = { !asc($0, $1) } }
        let dirs = items.filter(\.isDirectory).sorted(by: cmp)
        let files = items.filter { !$0.isDirectory }.sorted(by: cmp)
        return dirs + files
    }

    private static func itemDict(_ drive: WebDAVDrive, _ r: DAVResource) -> [String: Any] {
        let date = r.modified.map { Self.dateFormatter.string(from: $0) } ?? ""
        return [
            "vod_id": drive.name + r.href,
            "vod_name": r.name,
            "vod_pic": "",
            "vod_time": date,
            "vod_tag": r.isDirectory ? "folder" : "file",
            "vod_size": r.size,
        ]
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return f
    }()

    private static func listJSON(_ list: [[String: Any]]) -> String {
        "{\"list\":\(jsonArray(list)),\"pagecount\":1}"
    }

    private static func jsonArray(_ arr: [[String: Any]]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: arr),
              let s = String(data: d, encoding: .utf8) else { return "[]" }
        return s
    }

    private static func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }
}

/// WebDAV PROPFIND multistatus 的 XML 解析:按 localName 匹配(前缀可能是 d:/D:/无前缀),
/// 一个 response 可能带多个 propstat(200 属性 + 404 缺失),属性只覆盖非空值,
/// 避免 404 propstat 里的空字段把 200 里的真值清掉。
private final class DAVParserDelegate: NSObject, XMLParserDelegate {
    private(set) var resources: [DAVResource] = []
    private var current: DAVResource?
    private var isCollection = false
    private var text = ""
    private var href = ""

    /// XMLParser 的 elementName 是带命名空间前缀的限定名(如 "D:response")。
    /// 服务器前缀不固定(d/D/无),统一剥掉前缀后按本地名匹配。
    private static func localName(_ elementName: String) -> String {
        elementName.components(separatedBy: ":").last ?? elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        text = ""
        switch Self.localName(elementName) {
        case "response":
            current = DAVResource(href: "", name: "", isDirectory: false, size: 0, modified: nil)
            isCollection = false
        case "collection":
            isCollection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        switch Self.localName(elementName) {
        case "href":
            let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { href = v }
        case "displayname":
            let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { current?.name = v }
        case "getcontentlength":
            if let v = Int64(text.trimmingCharacters(in: .whitespaces)), v >= 0 { current?.size = v }
        case "getlastmodified":
            let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { current?.modified = Self.parseDate(v) }
        case "response":
            guard var c = current else { return }
            c.href = href
            c.isDirectory = isCollection
            if c.name.isEmpty {
                // href 末段做兜底名(跳过结尾空段:目录 href 以 "/" 结尾)
                let seg = href.split(separator: "/").reversed().first { !$0.isEmpty }.map(String.init) ?? href
                c.name = seg.removingPercentEncoding ?? seg
            }
            resources.append(c)
            current = nil
            href = ""
        default: break
        }
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()
    private static let isoDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        return f
    }()
    private static let isoDateNoFrac: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return f
    }()

    private static func parseDate(_ s: String) -> Date? {
        guard let d = httpDate.date(from: s) ?? isoDate.date(from: s) ?? isoDateNoFrac.date(from: s) else { return nil }
        // 部分服务器根节点返回 year 0001 的占位时间,过滤掉,避免表格显示远古日期
        return d.timeIntervalSince1970 < 0 ? nil : d
    }
}

// MARK: - 最小 ZIP / gzip(epub 解析、压缩包解压)

enum ZipUnarchiver {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let localOffset: Int
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    enum ZipError: LocalizedError {
        case notAZip, missingCentralDirectory, entryNotFound
        var errorDescription: String? {
            switch self {
            case .notAZip: return "不是有效的 ZIP 文件"
            case .missingCentralDirectory: return "ZIP 缺少中央目录"
            case .entryNotFound: return "ZIP 内找不到指定文件"
            }
        }
    }

    // MARK: 读取

    static func entries(in data: Data) throws -> [Entry] {
        guard data.count > 22 else { throw ZipError.notAZip }
        // 从尾部找 EOCD 签名 PK\x05\x06(允许尾部注释)
        var eocd = -1
        let tail = data.count
        for i in stride(from: tail - 22, through: max(0, tail - 22 - 65535), by: -1) where i + 4 <= tail {
            if data[i] == 0x50, data[i + 1] == 0x4B, data[i + 2] == 0x05, data[i + 3] == 0x06 {
                eocd = i
                break
            }
        }
        guard eocd >= 0 else { throw ZipError.missingCentralDirectory }
        let cdOffset = Int(data.readUInt32(at: eocd + 16))
        let cdSize = Int(data.readUInt32(at: eocd + 12))
        guard cdOffset >= 0, cdOffset + cdSize <= data.count else { throw ZipError.missingCentralDirectory }

        var result: [Entry] = []
        var pos = cdOffset
        let end = cdOffset + cdSize
        while pos + 46 <= end {
            guard data[pos] == 0x50, data[pos + 1] == 0x4B, data[pos + 2] == 0x01, data[pos + 3] == 0x02 else { break }
            let method = data.readUInt16(at: pos + 10)
            let compressedSize = Int(data.readUInt32(at: pos + 20))
            let nameLen = Int(data.readUInt16(at: pos + 28))
            let extraLen = Int(data.readUInt16(at: pos + 30))
            let commentLen = Int(data.readUInt16(at: pos + 32))
            let localOffset = Int(data.readUInt32(at: pos + 42))
            let nameData = data.subdata(in: pos + 46 ..< pos + 46 + nameLen)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            result.append(Entry(name: name, method: method,
                                compressedSize: compressedSize, localOffset: localOffset))
            pos += 46 + nameLen + extraLen + commentLen
        }
        return result
    }

    static func extract(_ data: Data, entry: Entry) throws -> Data {
        let off = entry.localOffset
        guard off >= 0, off + 30 <= data.count,
              data[off] == 0x50, data[off + 1] == 0x4B, data[off + 2] == 0x03, data[off + 3] == 0x04 else {
            throw ZipError.notAZip
        }
        let nameLen = Int(data.readUInt16(at: off + 26))
        let extraLen = Int(data.readUInt16(at: off + 28))
        let start = off + 30 + nameLen + extraLen
        guard start >= 0, start + entry.compressedSize <= data.count else { throw ZipError.entryNotFound }
        let chunk = data.subdata(in: start ..< start + entry.compressedSize)
        switch entry.method {
        case 0: return chunk                      // stored
        case 8:                                   // deflate
            guard let out = inflateDeflate(chunk) else { throw ZipError.entryNotFound }
            return out
        default: throw ZipError.entryNotFound     // 其他压缩算法(bzip2/AES 等)不支持
        }
    }

    static func entry(named name: String, in data: Data) throws -> Data {
        let entries = try entries(in: data)
        guard let e = entries.first(where: { $0.name == name }) else { throw ZipError.entryNotFound }
        return try extract(data, entry: e)
    }

    /// 解压整个 zip 到目录(防路径穿越:跳过含 ".." 段与绝对路径的条目)
    static func unzip(_ data: Data, to directory: URL) throws {
        let fm = FileManager.default
        for e in try entries(in: data) {
            let cleaned = e.name.replacingOccurrences(of: "\\", with: "/")
            guard !cleaned.isEmpty,
                  !cleaned.hasPrefix("/"),
                  !cleaned.components(separatedBy: "/").contains("..") else { continue }
            let dest = directory.appendingPathComponent(cleaned, isDirectory: e.isDirectory)
            if e.isDirectory {
                try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let content = try extract(data, entry: e)
            try content.write(to: dest)
        }
    }

    /// gzip 单文件解压(1F 8B 头 + 裸 deflate + 8 字节 trailer)
    static func decompressGzip(_ data: Data) throws -> Data {
        guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B else { throw ZipError.notAZip }
        let payload = data.subdata(in: 10 ..< data.count - 8)
        guard let out = inflateDeflate(payload) else { throw ZipError.entryNotFound }
        return out
    }

    /// zip 的 deflate 是裸流(RFC1951,无 zlib header),直接交给 COMPRESSION_ZLIB 解压即可——
    /// compression_decode_buffer 原生支持裸 deflate。不要前置 0x78 0x9C 包装:
    /// 包装会让部分流(如 ePUBee 的 container.xml)只解出前半段而截断,导致「zip 内找不到指定文件」。
    static func inflateDeflate(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        var capacity = max(65536, input.count * 4)
        while capacity < 512 * 1024 * 1024 {
            var dst = Data(count: capacity)
            let written = input.withUnsafeBytes { (sptr: UnsafeRawBufferPointer) -> Int in
                dst.withUnsafeMutableBytes { (dptr: UnsafeMutableRawBufferPointer) -> Int in
                    compression_decode_buffer(dptr.bindMemory(to: UInt8.self).baseAddress!,
                                              capacity,
                                              sptr.bindMemory(to: UInt8.self).baseAddress!,
                                              input.count,
                                              nil,
                                              COMPRESSION_ZLIB)
                }
            }
            if written < capacity {
                return dst.prefix(written)
            }
            capacity *= 2
        }
        return nil
    }
}

// MARK: - Data 小端整数读取

private extension Data {
    func readUInt16(at i: Int) -> UInt16 {
        guard i >= 0, i + 2 <= count else { return 0 }
        return UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }
    func readUInt32(at i: Int) -> UInt32 {
        guard i >= 0, i + 4 <= count else { return 0 }
        return UInt32(self[i]) | (UInt32(self[i + 1]) << 8) | (UInt32(self[i + 2]) << 16) | (UInt32(self[i + 3]) << 24)
    }
}
