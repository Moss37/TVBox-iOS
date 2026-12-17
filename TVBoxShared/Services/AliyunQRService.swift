import Foundation
import UIKit
import CoreImage

/// 阿里云盘扫码登录 — 复刻 Token.jar(csp_KungFu404「设置Token」detailContent case 0)
/// 的 passport 二维码流程:generate.do 生成会话 → 展示二维码 → query.do 轮询 →
/// 出现 bizExt 时 Base64 解码取 `pds_login_result.refreshToken`。
///
/// 为什么在 iOS 侧独立实现:jar 在 tvbox-worker 的 headless Android 里跑,
/// 它内部的 AlertDialog 弹不到 iOS 屏幕上,所以生成/轮询/取 token 全在这边做,
/// 拿到 token 后经 ext 注入回 jar(Ali.init 里 `f13.f225 = ext.trim()`)。
/// 对应 jar 侧:com.github.catvod.spider.merge.C0163.m336 / m213 / m214。
enum AliyunQRServiceError: LocalizedError {
    case parse
    case tokenExtractionFailed
    case expired
    var errorDescription: String? {
        switch self {
        case .parse: return "阿里云盘接口返回异常"
        case .tokenExtractionFailed: return "扫码成功但获取登录凭证失败,请重试"
        case .expired: return "二维码已过期,请关闭后重新进入"
        }
    }
}

struct AliyunQRService {
    struct QRInfo { let t: String; let codeContent: String; let ck: String }
    enum State { case new, scanned, confirmed, expired }
    struct PollResult { let state: State; let refreshToken: String? }

    private let genURL = URL(string: "https://passport.aliyundrive.com/newlogin/qrcode/generate.do")!
    private let pollURL = URL(string: "https://passport.aliyundrive.com/newlogin/qrcode/query.do?appName=aliyun_drive&fromSite=52&_bx-v=2.2.3")!

    /// 浏览器 UA + Origin/Referer,缺了阿里会拒绝或返回异常(与 curl 实测一致)。
    private let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private func formRequest(_ url: URL, _ body: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.aliyundrive.com", forHTTPHeaderField: "Origin")
        req.setValue("https://www.aliyundrive.com/", forHTTPHeaderField: "Referer")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = body.data(using: .utf8)
        return req
    }

    private func postForm(_ url: URL, _ body: String) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(for: formRequest(url, body))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AliyunQRServiceError.parse
        }
        return obj
    }

    /// 生成二维码会话,返回 t / codeContent(二维码内容) / ck。
    /// 对齐 jar 里 `https://passport.aliyundrive.com/newlogin/qrcode/generate.do`
    /// 的 POST 表单(实测 `t` 可能是数字或字符串,统一转 String)。
    func generate() async throws -> QRInfo {
        let body = "appName=aliyun_drive&appEntrance=web&isMobile=false&lang=zh_CN&returnUrl="
        let obj = try await postForm(genURL, body)
        guard let content = obj["content"] as? [String: Any],
              let d = content["data"] as? [String: Any],
              let code = d["codeContent"] as? String, !code.isEmpty,
              let ck = d["ck"] as? String, !ck.isEmpty else {
            throw AliyunQRServiceError.parse
        }
        let t: String
        if let s = d["t"] as? String { t = s }
        else if let n = d["t"] as? NSNumber { t = n.stringValue }
        else { throw AliyunQRServiceError.parse }
        return QRInfo(t: t, codeContent: code, ck: ck)
    }

    /// 轮询扫码状态。jar 侧判断「是否登录成功」是 `m209().length() > 0`(bizExt 非空),
    /// 这里同样以 bizExt 为准;qrCodeStatus 只用于 UI 提示(NEW→SCANNED→CONFIRMED)。
    ///
    /// CONFIRMED 但暂未带出 bizExt:与 jar 一致继续轮询(jar 的 m214 是
    /// `qrCodeStatus==CONFIRMED && bizExt.length()>0` 才判定成功),但会把
    /// 解码/解析失败的具体原因打进 tvboxLog,方便扫码无响应时定位。
    func poll(t: String, ck: String) async throws -> PollResult {
        let body = "navlanguage=zh-CN&appEntrance=web&appName=aliyun_drive&fromSite=52"
            + "&t=\(t)&navPlatform=MacIntel&bizParams=&ck=\(ck)"
        let obj = try await postForm(pollURL, body)
        guard let content = obj["content"] as? [String: Any],
              let d = content["data"] as? [String: Any] else {
            tvboxLog("阿里云盘轮询响应缺少 content.data", jsonSnippet(obj))
            throw AliyunQRServiceError.parse
        }
        let status = d["qrCodeStatus"] as? String ?? ""
        let state: State = status == "CONFIRMED" ? .confirmed
            : status == "SCANNED" ? .scanned
            : status == "EXPIRED" || status == "INVALID" ? .expired
            : .new
        if state != .new && state != .confirmed {
            tvboxLog("阿里云盘扫码状态", status)
        }
        // bizExt 非空 → 登录成功,解码取 refreshToken
        if let bizExt = d["bizExt"] as? String, !bizExt.isEmpty {
            if let token = extractToken(fromBizExt: bizExt) {
                return PollResult(state: .confirmed, refreshToken: token)
            }
            // 解码/解析失败:不静默,记录原始数据供排查
            tvboxLog("阿里云盘 CONFIRMED 但 refreshToken 解析失败",
                     "qrCodeStatus=\(status) bizExt=\(truncate(bizExt, 300))")
        }
        return PollResult(state: state, refreshToken: nil)
    }

    /// 从 bizExt 里取 `pds_login_result.refreshToken`,与 jar 完全一致
    /// (`Base64.decode(bizExt,0)` → JSON → `pds_login_result` → `refreshToken`)。
    ///
    /// 实测 bizExt 的 `userData.EncourageDesc` 等中文提示值是 GBK 字节混在 UTF-8 JSON 里,
    /// `JSONSerialization`(要求严格 UTF-8)会直接抛,jar 的 Gson(new String() 容错替换)却能解析。
    /// 因此这里三级兜底:严格 JSON → 容错 UTF-8 解析 → 正则直接抠 refreshToken。
    private func extractToken(fromBizExt bizExt: String) -> String? {
        guard let raw = decodeBase64(bizExt) else {
            tvboxLog("阿里云盘 bizExt base64 解码失败", truncate(bizExt, 120))
            return nil
        }
        // 1) 严格 JSON(正常的 bizExt 走这里)
        if let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let t = tokenFrom(json: json) { return t }
        // 2) 容错解析:把非法 UTF-8 字节替换成 U+FFFD(对齐 JVM new String() 的行为)
        let lossy = String(decoding: raw, as: UTF8.self)
        if lossy.utf8.count != raw.count || lossy.contains("\u{FFFD}") {
            tvboxLog("阿里云盘 bizExt 含非 UTF-8 字节,走容错解析", truncate(lossy, 200))
        }
        if let json = try? JSONSerialization.jsonObject(with: Data(lossy.utf8)) as? [String: Any],
           let t = tokenFrom(json: json) { return t }
        // 3) 正则兜底:直接从字节里抠 refreshToken(即使别处 JSON 被破坏也不影响)
        if let t = regexToken(from: raw), !t.isEmpty { return t }
        tvboxLog("阿里云盘 bizExt 内没有 refreshToken", truncate(lossy, 400))
        return nil
    }

    private func tokenFrom(json: [String: Any]) -> String? {
        // 结构 1:pds_login_result 是对象(公开接口标准形态,jar 的 C0080 同款)
        if let obj = json["pds_login_result"] as? [String: Any],
           let t = obj["refreshToken"] as? String, !t.isEmpty { return t }
        // 结构 2:平铺 refreshToken
        if let t = json["refreshToken"] as? String, !t.isEmpty { return t }
        // 结构 3:pds_login_result 是 JSON 字符串(双重编码)
        if let s = json["pds_login_result"] as? String,
           let d2 = s.data(using: .utf8),
           let j2 = try? JSONSerialization.jsonObject(with: d2) as? [String: Any],
           let t = j2["refreshToken"] as? String, !t.isEmpty { return t }
        return nil
    }

    /// 正则兜底:`"refreshToken":"..."`。refreshToken 是纯 ASCII 令牌,
    /// 不受 bizExt 里其他字段乱码影响。
    private func regexToken(from raw: Data) -> String? {
        let s = String(decoding: raw, as: UTF8.self)
        guard let range = s.range(of: "\"refreshToken\"\\s*:\\s*\"", options: .regularExpression) else {
            return nil
        }
        let rest = s[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let t = String(rest[..<end]).replacingOccurrences(of: "\\", with: "")
        return t.isEmpty ? nil : t
    }

    /// 标准 base64 优先(对齐 Android `Base64.decode(str, 0)`),再试 URL-safe 变体
    /// 与补 padding;先去空白(换行/空格)避免 iOS 严格模式直接返回 nil。
    private func decodeBase64(_ s: String) -> Data? {
        let cleaned = s.filter { !$0.isWhitespace }
        if cleaned.isEmpty { return nil }
        if let d = Data(base64Encoded: cleaned) { return d }
        let urlSafe = cleaned
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        if let d = Data(base64Encoded: urlSafe) { return d }
        let pad = String(repeating: "=", count: (4 - urlSafe.count % 4) % 4)
        return Data(base64Encoded: urlSafe + pad)
    }

    private func truncate(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n)) + "…"
    }

    private func jsonSnippet(_ obj: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return "\(obj.count) keys" }
        return truncate(String(data: d, encoding: .utf8) ?? "", 300)
    }

    /// 用 CoreImage 生成二维码图片(content 就是 generate 返回的 codeContent)。
    func makeQRImage(content: String, size: CGFloat = 220) -> UIImage? {
        guard let data = content.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage else { return nil }
        let scale = size / ci.extent.width
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
