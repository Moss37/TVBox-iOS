import Foundation

final class TVBoxSessionDelegate: NSObject, URLSessionDataDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        // DoH IP 直连时信任证书
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

actor NetworkManager {
    static let shared = NetworkManager()
    private let session: URLSession

    private static let dohServers = [
        "https://doh.pub/dns-query",
        "https://dns.alidns.com/resolve",
    ]
    private static let retryBase: TimeInterval = 0.5; private static let retryMax: TimeInterval = 8
    static let defaultRetries = 2

    private let dohSession = URLSession(configuration: {
        let c = URLSessionConfiguration.default; c.timeoutIntervalForRequest = 5; return c
    }())

    private init() {
        let delegate = TVBoxSessionDelegate()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 5; config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    var useDoH = true

    // MARK: - Public

    func getString(_ urlString: String, headers: [String:String]? = nil, retries: Int = defaultRetries) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        // 本地文件(file://):直接从磁盘读,URLSession 只回 URLResponse 没有 HTTPURLResponse
        if isFileURL(trimmed) {
            let data = try Data(contentsOf: urlFromFile(trimmed))
            guard let s = String(data: data, encoding: .utf8) else {
                LogManager.logDebug("本地读取失败 decode \(urlFromFile(trimmed).path)")
                throw NetworkError.decoding("text decode failed")
            }
            LogManager.logDebug("本地读取 \(urlFromFile(trimmed).path) \(data.count)B")
            return s
        }
        let (url, origHost) = try await resolveIfNeeded(trimmed)
        var req = URLRequest(url: url); req.httpMethod = "GET"
        req.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")
        if let origHost { req.setValue(origHost, forHTTPHeaderField: "Host") }
        headers?.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, resp) = try await perform(req, retries: retries)
        guard let str = Self.decodeString(data: data, response: resp) else { throw NetworkError.decoding("text decode failed") }
        return str
    }

    /// 原始字节下载(电子书 txt/epub、图片等),带 UA/DoH/重试。调用方自行解码。
    func getData(_ urlString: String, headers: [String:String]? = nil, retries: Int = defaultRetries) async throws -> Data {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        // 本地文件(file://):直接从磁盘读,URLSession 只回 URLResponse 没有 HTTPURLResponse
        if isFileURL(trimmed) {
            let data = try Data(contentsOf: urlFromFile(trimmed))
            LogManager.logDebug("本地读取 \(urlFromFile(trimmed).path) \(data.count)B")
            return data
        }
        let (url, origHost) = try await resolveIfNeeded(trimmed)
        var req = URLRequest(url: url); req.httpMethod = "GET"
        req.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")
        if let origHost { req.setValue(origHost, forHTTPHeaderField: "Host") }
        headers?.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, _) = try await perform(req, retries: retries)
        return data
    }

    func getJSON<T: Decodable>(_ url: String, type: T.Type, headers: [String:String]? = nil, retries: Int = defaultRetries) async throws -> T {
        let str = try await getString(url, headers: headers, retries: retries)
        guard let data = str.data(using: .utf8) else { throw NetworkError.decoding("String->Data") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func postJSON(_ url: String, body: [String: Any], timeout: TimeInterval = 120) async throws -> String {
        let (resolvedUrl, origHost) = try await resolveIfNeeded(url)
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { throw NetworkError.decoding("JSON encode") }
        var req = URLRequest(url: resolvedUrl); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")
        if let origHost { req.setValue(origHost, forHTTPHeaderField: "Host") }
        // 默认 120s:jar 源首次访问要在 worker 侧下载 jar + 初始化 spider(可能几十秒),
        // 过短的客户端超时会比 worker 的 90s 加载预算更早掐断,导致首次永远加载不出。
        req.httpBody = data; req.timeoutInterval = timeout
        let (respData, resp) = try await perform(req, retries: 1)
        guard let str = Self.decodeString(data: respData, response: resp) else { throw NetworkError.decoding("text decode failed") }
        return str
    }

    // MARK: - 本地文件读取(file://)

    /// 本地文件源(csp_Local)的直链是 file:// 绝对路径,阅读器/图片/下载都走 getData/getString。
    /// URLSession 的 file:// 响应只有 URLResponse 没有 HTTPURLResponse,perform() 会判非法,
    /// 所以在这里直接从磁盘读,对调用方透明。
    private func isFileURL(_ s: String) -> Bool { s.lowercased().hasPrefix("file://") }
    private func urlFromFile(_ s: String) -> URL {
        guard let u = URL(string: s) else { return URL(fileURLWithPath: String(s.dropFirst("file://".count))) }
        return u
    }

    // MARK: - DoH (HTTP only — HTTPS TLS SNI requires real hostname)

    /// DoH 解析后把 host 换成 IP(直连规避 DNS 污染)。
    /// 返回 (改写后的 URL, 原始 host):当发生 IP 直连时必须把原始 host 补回 Host 头,
    /// 否则 vhost 型服务器(nginx/共享 CDN)按 IP 找不到站点,直接 404。
    private func resolveIfNeeded(_ urlString: String) async throws -> (URL, String?) {
        guard let originalURL = URL(string: urlString) else { throw NetworkError.invalidURL(urlString) }
        guard let host = originalURL.host else { return (originalURL, nil) }
        if host.components(separatedBy: ".").allSatisfy({ Int($0) != nil }) { return (originalURL, nil) }
        // HTTPS 不走 DoH：IP 直连会导致 TLS SNI 不匹配，Cloudflare 等 CDN 会拒绝握手
        if originalURL.scheme?.lowercased() != "http" { return (originalURL, nil) }
        guard useDoH else { return (originalURL, nil) }

        for doh in Self.dohServers {
            if let ip = await resolveDoH(host: host, dohURL: doh),
               var c = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) {
                c.host = ip
                if let resolved = c.url {
                    LogManager.logDebug("DoH \(host) → \(ip) (\(doh))")
                    return (resolved, host)
                }
                break
            }
        }
        LogManager.logDebug("DoH \(host) 无结果,直连")
        return (originalURL, nil)
    }

    private func resolveDoH(host: String, dohURL: String) async -> String? {
        guard let url = URL(string: "\(dohURL)?name=\(host)&type=A") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        do {
            let (data, _) = try await dohSession.data(for: req)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ans = json["Answer"] as? [[String: Any]] else { return nil }
            for a in ans { if a["type"] as? Int == 1, let ip = a["data"] as? String { return ip } }
        } catch {}
        return nil
    }

    // MARK: - Core

    private func perform(_ request: URLRequest, retries: Int) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let url = request.url?.absoluteString ?? ""
        let total = max(1, retries + 1)
        let start = Date()
        var lastErr: Error = NetworkError.invalidResponse
        for attempt in 0..<total {
            do {
                let (data, resp) = try await session.data(for: request)
                guard let http = resp as? HTTPURLResponse else { throw NetworkError.invalidResponse }
                guard (200...299).contains(http.statusCode) else {
                    let e = NetworkError.httpError(http.statusCode)
                    if Self.isRetryable(http.statusCode) && attempt < retries {
                        lastErr = e
                        LogManager.requestFailed(method: method, url: url, error: "HTTP \(http.statusCode)", duration: Date().timeIntervalSince(start), attempt: attempt + 1, total: total)
                        try await Self.delay(attempt); continue
                    }
                    LogManager.requestFailed(method: method, url: url, error: "HTTP \(http.statusCode)", duration: Date().timeIntervalSince(start), attempt: attempt + 1, total: total)
                    throw e
                }
                LogManager.request(method: method, url: url, status: http.statusCode, bytes: data.count, duration: Date().timeIntervalSince(start), attempt: attempt + 1, total: total)
                return (data, http)
            } catch is CancellationError { throw CancellationError() }
            catch {
                lastErr = error
                if Self.isRetryableErr(error) && attempt < retries {
                    LogManager.requestFailed(method: method, url: url, error: Self.errorDesc(error), duration: Date().timeIntervalSince(start), attempt: attempt + 1, total: total)
                    try await Self.delay(attempt); continue
                }
                LogManager.requestFailed(method: method, url: url, error: Self.errorDesc(error), duration: Date().timeIntervalSince(start), attempt: attempt + 1, total: total)
                throw error
            }
        }
        throw lastErr
    }

    private static func errorDesc(_ e: Error) -> String {
        if let le = e as? LocalizedError, let d = le.errorDescription, !d.isEmpty { return d }
        return (e as NSError).localizedDescription
    }

    private static func delay(_ attempt: Int) async throws {
        let d = min(retryBase * pow(2, Double(attempt)) + Double.random(in: 0...0.5), retryMax)
        try await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
    }
    private static func isRetryable(_ code: Int) -> Bool { [408,429,500,502,503,504].contains(code) }
    private static func isRetryableErr(_ e: Error) -> Bool {
        let ns = e as NSError
        return ns.domain == NSURLErrorDomain && [
            NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet,
            NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted
        ].contains(ns.code)
    }

    private static let charsets: [String.Encoding] = [.utf8, .ascii, .isoLatin1, .japaneseEUC, .shiftJIS, .windowsCP1252, .macOSRoman]
    private static func decodeString(data: Data, response: HTTPURLResponse) -> String? {
        if let encName = response.textEncodingName,
           let enc = encodingFromIANA(encName),
           let s = String(data: data, encoding: enc) { return s }
        for enc in charsets { if let s = String(data: data, encoding: enc) { return s } }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }
    private static func encodingFromIANA(_ name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}

enum NetworkError: LocalizedError {
    case invalidURL(String), invalidResponse, httpError(Int), decoding(String), timeout
    var errorDescription: String? {
        switch self {
        case .invalidURL(let u): return "invalid url: \(u)"
        case .invalidResponse: return "invalid response"
        case .httpError(let c): return "HTTP \(c)"
        case .decoding(let m): return "decode error: \(m)"
        case .timeout: return "加载超时(30 秒)\n请检查网络后重试"
        }
    }
}

// MARK: - 超时包装(配置加载 / 首页数据源切换加载共用:最多等 N 秒,超时直接报失败)

/// 给异步操作套统一超时:op 先完成 → 返回其结果;计时器先到 → 抛 .timeout 并取消 op。
/// 用于「配置加载 / 首页数据源切换加载」的 30 秒上限,防止网络卡死时无限等待。
/// URLSession.data(for:) 会响应任务取消,超时后底层请求随即中断,不会在后台继续占连接。
func withTimeout<T>(_ seconds: TimeInterval, _ op: @escaping () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await op() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw NetworkError.timeout
        }
        guard let first = try await group.next() else { throw NetworkError.timeout }
        group.cancelAll()   // 取消计时任务
        return first
    }
}
