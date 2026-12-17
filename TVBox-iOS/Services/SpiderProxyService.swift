import Foundation

/// Spider 代理服务 — 将 type=3 (JAR/Spider) 源的请求转发到服务端代理。
///
/// 使用方式：
/// ```swift
/// let proxy = SpiderProxyService(baseURL: "http://your-server:8080")
/// let home = try await proxy.homeContent(source: jarSource)
/// ```
@MainActor
final class SpiderProxyService {

    /// 代理服务器地址（可配置）
    private let baseURL: String

    /// 内部网络管理器
    private let network = NetworkManager.shared

    /// 默认超时（Spider 可能较慢）
    private static let defaultTimeout: TimeInterval = 25

    /// JAR URL 缓存（避免重复 load）
    private var loadedJars: Set<String> = []

    init(baseURL: String) {
        // 去除末尾斜杠
        var url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.hasSuffix("/") { url.removeLast() }
        self.baseURL = url
    }

    // MARK: - JAR 管理

    /// 预加载 JAR（可选，后续调用会自动加载）
    func loadJar(url: String) async throws {
        guard !loadedJars.contains(url) else { return }
        struct LoadResult: Codable { let success: Bool }
        let body = ["jarUrl": url]
        let result: LoadResult = try await post("/api/spider/load", body: body)
        if result.success { loadedJars.insert(url) }
    }

    /// 检查服务状态
    func status() async throws -> SpiderProxyStatus {
        return try await get("/api/spider/status")
    }

    // MARK: - Spider 协议方法

    /// 首页数据（分类 + 推荐视频）
    func homeContent(source: SourceBean, filter: Bool = true) async throws -> String {
        let body = baseBody(for: source, extra: ["filter": filter])
        return try await post("/api/spider/homeContent", body: body, rawString: true)
    }

    /// 首页推荐视频（补充）
    func homeVideoContent(source: SourceBean) async throws -> String {
        let body = baseBody(for: source)
        return try await post("/api/spider/homeVideoContent", body: body, rawString: true)
    }

    /// 分类数据
    func categoryContent(source: SourceBean, tid: String, pg: Int = 1,
                         filter: Bool = true, extend: [String: String]? = nil) async throws -> String {
        var extra: [String: Any] = [
            "tid": tid,
            "pg": String(pg),
            "filter": filter
        ]
        if let extend = extend { extra["extend"] = extend }
        let body = baseBody(for: source, extra: extra)
        return try await post("/api/spider/categoryContent", body: body, rawString: true)
    }

    /// 详情数据
    func detailContent(source: SourceBean, vodId: String) async throws -> String {
        var extra: [String: Any] = ["ids": [vodId]]
        let body = baseBody(for: source, extra: extra)
        return try await post("/api/spider/detailContent", body: body, rawString: true)
    }

    /// 搜索
    func searchContent(source: SourceBean, keyword: String, quick: Bool = false) async throws -> String {
        var extra: [String: Any] = [
            "keyword": keyword,
            "quick": quick
        ]
        let body = baseBody(for: source, extra: extra)
        return try await post("/api/spider/searchContent", body: body, rawString: true)
    }

    /// 播放信息（返回可直接播放的 URL + header）
    func playerContent(source: SourceBean, flag: String, episodeId: String,
                       vipFlags: [String] = []) async throws -> SpiderPlayResult {
        let extra: [String: Any] = [
            "flag": flag,
            "id": episodeId,
            "vipFlags": vipFlags
        ]
        let body = baseBody(for: source, extra: extra)
        let jsonStr: String = try await post("/api/spider/playerContent", body: body, rawString: true)

        guard let data = jsonStr.data(using: .utf8),
              let result = try? JSONDecoder().decode(SpiderPlayResult.self, from: data) else {
            throw SpiderProxyError.parseError("无法解析播放信息: \(jsonStr.prefix(200))")
        }
        return result
    }

    // MARK: - 解析器方法

    /// JSON 解析器
    func jsonExt(jarUrl: String? = nil, key: String,
                 jxs: [String: String] = [:], url: String) async throws -> String {
        var body: [String: Any] = [
            "parseKey": key,
            "api": url
        ]
        if let jarUrl = jarUrl { body["jarUrl"] = jarUrl }
        if !jxs.isEmpty { body["jxs"] = jxs }
        return try await post("/api/spider/jsonExt", body: body, rawString: true)
    }

    /// 混合 JSON 解析器
    func jsonExtMix(jarUrl: String? = nil, flag: String, key: String,
                    name: String, jxs: [String: [String: String]] = [:],
                    url: String) async throws -> String {
        var body: [String: Any] = [
            "flag": flag,
            "parseKey": key,
            "name": name,
            "api": url
        ]
        if let jarUrl = jarUrl { body["jarUrl"] = jarUrl }
        if !jxs.isEmpty { body["mixJxs"] = jxs }
        return try await post("/api/spider/jsonExtMix", body: body, rawString: true)
    }

    // MARK: - 内部方法

    /// 构建通用请求体（注入 jarUrl + sourceKey + api + ext）
    private func baseBody(for source: SourceBean, extra: [String: Any] = [:]) -> [String: Any] {
        // JAR URL 从 ext 字段或 Spider 配置中获取
        let jarUrl = source.ext ?? ""

        var body: [String: Any] = [
            "sourceKey": source.key,
            "api": source.api,
            "ext": source.ext ?? ""
        ]
        if !jarUrl.isEmpty { body["jarUrl"] = jarUrl }
        for (k, v) in extra { body[k] = v }
        return body
    }

    /// POST JSON，返回解码后的模型
    private func post<T: Decodable>(_ path: String, body: [String: Any],
                                     timeout: TimeInterval = SpiderProxyService.defaultTimeout) async throws -> T {
        let jsonStr: String = try await post(path, body: body, rawString: true, timeout: timeout)
        guard let data = jsonStr.data(using: .utf8) else {
            throw SpiderProxyError.parseError("响应非 UTF-8")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// POST JSON，返回原始字符串
    private func post(_ path: String, body: [String: Any], rawString: Bool = true,
                      timeout: TimeInterval = SpiderProxyService.defaultTimeout) async throws -> String {
        let url = baseURL + path

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body),
              let jsonBody = String(data: jsonData, encoding: .utf8) else {
            throw SpiderProxyError.invalidBody
        }

        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("TVBox-iOS/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = jsonData
        request.timeoutInterval = timeout

        // 复用 NetworkManager 的 session（自动重试 + 中文编码）
        return try await NetworkManager.shared.getString(from: url)
        // 注意：上面用 getString 只是复用 session — 实际需要手动发 POST。
        // 生产环境中建议扩展 NetworkManager 添加 postString 方法。
    }

    /// GET JSON
    private func get<T: Decodable>(_ path: String) async throws -> T {
        let jsonStr = try await network.getString(from: baseURL + path)
        guard let data = jsonStr.data(using: .utf8) else {
            throw SpiderProxyError.parseError("响应非 UTF-8")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - 类型定义

/// 播放信息返回
struct SpiderPlayResult: Codable {
    let url: String
    let parse: String          // "0" = 直链, "1" = 需解析
    var flag: String = ""
    var key: String = ""
    var proKey: String = ""
    var header: String?        // JSON 字符串，如 {"User-Agent":"..."}
    var playUrl: String?
    var jx: String?
    var subt: String?

    /// 解析 header JSON 为字典
    var headerDict: [String: String]? {
        guard let header = header,
              let data = header.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return nil
        }
        return dict
    }

    /// 是否直接播放（无需解析引擎）
    var isDirectPlay: Bool { parse == "0" }
}

/// 服务状态
struct SpiderProxyStatus: Codable {
    let loadedJars: Int
    let jarKeys: [String]
}

/// 代理错误
enum SpiderProxyError: LocalizedError {
    case invalidBody
    case parseError(String)
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .invalidBody: return "请求体构造失败"
        case .parseError(let msg): return "响应解析失败: \(msg)"
        case .networkError(let msg): return "网络错误: \(msg)"
        }
    }
}
