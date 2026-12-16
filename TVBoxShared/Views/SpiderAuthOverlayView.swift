import UIKit
import CoreImage

/// authPoll 单次轮询结果:waiting=未扫到继续 / ok=扫码完成(cookie) / error=停止并提示。
struct AuthPollResult {
    enum Status { case waiting, ok, error }
    let status: Status
    let message: String
    let cookie: String

    static let waiting = AuthPollResult(status: .waiting, message: "", cookie: "")
}

/// jar 源授权弹窗 — 系统样式(UIAlertController),catvod 通用 `do=input` 契约。
///
/// 对齐 Android 的原生 AlertDialog:标题 + Cookie 输入框 + 3 个动作
/// (扫码授权 / 取消 / 确定)。文案与按钮名、二维码链接、推送参数全部由 worker
/// 反射 jar 的字符串表动态获取(authData 接口),本端不写死任何源特有内容。
///
/// 交互:
/// - 确定 → 把 Cookie 推送到 worker:`GET {proxy}/proxy?do={push.do}&type=input&{cookieParam}=<cookie>&_jar=<md5>`。
///   HTTP 200 视为成功(自动收起并重试播放),400/失败弹回弹窗提示,可改后重试。
/// - 扫码授权 → 收起弹窗,全屏遮罩二维码(CoreImage 生成)+ 动态说明文字;关闭后回到弹窗(保留已输入 Cookie)。
/// - 取消 → 收起。
final class SpiderAuthAlert {

    /// 当前是否已有授权弹窗在展示(详情页避免恢复续播 + 详情自动弹双重弹窗)。
    static var isActive: Bool { active != nil }
    private static var active: SpiderAuthAlert?

    // ──── 授权记录(对齐 Android:登录过会记录,详情页就不再自动弹) ────
    // 过期不在这里判——客户端无法预知网盘 cookie 何时失效,由播放路径兜底:
    // playerContent 返回空 url 时 play() 照常重弹授权,登录过期后一播放就会再次弹窗。
    private static let authKeyPrefix = "SpiderAuthAuthorized_"

    /// 该源推送 Cookie 成功后调用,持久化记录(重启不丢)。
    static func markAuthorized(sourceKey: String) {
        UserDefaults.standard.set(true, forKey: authKeyPrefix + sourceKey)
    }

    /// 该源是否已记录过授权(仅用于抑制详情页自动弹,播放路径不受影响)。
    static func isAuthorized(sourceKey: String) -> Bool {
        UserDefaults.standard.bool(forKey: authKeyPrefix + sourceKey)
    }

    /// 清除所有网盘源的本地授权记录（用于设置页「清理网盘 Cookie」后重新扫码换号）。
    static func clearAllAuthorized() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(authKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    // ──── 请求参数(由控制器传入) ────
    private let proxyUrl: String
    private let jarUrl: String
    private let jarKey: String
    private let sourceKey: String
    private let api: String
    private let ext: String
    private let playUrl: String
    private weak var presenter: UIViewController?
    private var onDone: (() -> Void)?
    private var onCancel: (() -> Void)?

    // ──── 动态数据(authData 返回,不写死) ────
    private var dialogTitle = "网盘 Cookie 授权"
    private var scanButtonTitle = "扫码授权"
    private var cancelButtonTitle = "取消"
    private var okButtonTitle = "确定"
    private var pushDo = ""
    private var pushType = "input"
    private var cookieParam = ""
    private var qrText = ""
    private var qrUrl = ""
    private var token = ""
    private var isDirectScan = false

    // ──── 弹窗状态 ────
    /// 当前 Cookie 弹窗(强引用:系统 dismiss 后仍需读取输入框内容 / 失败后重弹)。
    private var presentedAlert: UIAlertController?
    private var presentedQR: SpiderAuthQRViewController?
    private var cookieText = ""
    private var isSubmitting = false

    /// 展示授权弹窗。若已有弹窗在展示则忽略(避免双重弹窗)。
    static func present(from presenter: UIViewController,
                        proxyUrl: String, jarUrl: String, jarKey: String,
                        sourceKey: String, api: String, ext: String, playUrl: String,
                        onDone: (() -> Void)?, onCancel: (() -> Void)?) {
        guard active == nil else { return }
        let flow = SpiderAuthAlert(proxyUrl: proxyUrl, jarUrl: jarUrl, jarKey: jarKey,
                                   sourceKey: sourceKey, api: api, ext: ext, playUrl: playUrl,
                                   presenter: presenter, onDone: onDone, onCancel: onCancel)
        active = flow
        flow.loadAuthData()
    }

    /// 详情页退栈等场景收尾(清掉 active,避免泄漏)。
    static func dismissActive() {
        active?.teardown()
    }

    private init(proxyUrl: String, jarUrl: String, jarKey: String,
                 sourceKey: String, api: String, ext: String, playUrl: String,
                 presenter: UIViewController, onDone: (() -> Void)?, onCancel: (() -> Void)?) {
        self.proxyUrl = proxyUrl; self.jarUrl = jarUrl; self.jarKey = jarKey
        self.sourceKey = sourceKey; self.api = api; self.ext = ext; self.playUrl = playUrl
        self.presenter = presenter; self.onDone = onDone; self.onCancel = onCancel
    }

    // MARK: - authData 获取(动态文案,不写死)

    private func loadAuthData() {
        let body: [String: Any] = [
            "jarUrl": jarUrl, "sourceKey": sourceKey, "api": api, "ext": ext, "playUrl": playUrl,
        ]
        let endpoint = "\(proxyUrl)/api/spider/authData"
        tvboxLog("授权弹窗", "POST \(endpoint) playUrl=\(playUrl.truncated(60))")
        Task {
            do {
                let jsonStr = try await NetworkManager.shared.postJSON(endpoint, body: body)
                await MainActor.run { self.applyAuthData(jsonStr) }
            } catch {
                await MainActor.run { self.fail("获取授权信息失败: \(error.localizedDescription)") }
            }
        }
    }

    private func applyAuthData(_ jsonStr: String) {
        guard let data = jsonStr.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            fail("授权信息解析失败")
            return
        }
        if let error = obj["error"] as? String, !error.isEmpty {
            fail(error)
            return
        }
        let push = obj["push"] as? [String: Any] ?? [:]
        pushDo = push["do"] as? String ?? ""
        pushType = push["type"] as? String ?? "input"
        cookieParam = push["cookieParam"] as? String ?? ""
        qrUrl = obj["qrUrl"] as? String ?? ""
        qrText = obj["qrText"] as? String ?? ""
        token = obj["token"] as? String ?? ""
        dialogTitle = obj["title"] as? String ?? "网盘 Cookie 授权"
        scanButtonTitle = obj["scanButton"] as? String ?? "扫码授权"
        cancelButtonTitle = obj["cancelButton"] as? String ?? "取消"
        okButtonTitle = obj["okButton"] as? String ?? "确定"
        isDirectScan = (obj["directScan"] as? Bool) == true
        if isDirectScan && !qrUrl.isEmpty {
            scanTapped()
        } else {
            presentCookieAlert(message: nil)
        }
    }

    // MARK: - 弹窗

    private func presentCookieAlert(message: String?) {
        guard let presenter else { teardown(); return }
        let alert = UIAlertController(title: dialogTitle, message: message, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text = self?.cookieText
            tf.placeholder = "请输入 Cookie 后点击确定"
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: scanButtonTitle, style: .default) { [weak self] _ in
            self?.scanTapped()
        })
        alert.addAction(UIAlertAction(title: cancelButtonTitle, style: .cancel) { [weak self] _ in
            self?.finish(completed: false)
        })
        alert.addAction(UIAlertAction(title: okButtonTitle, style: .default) { [weak self] _ in
            self?.okTapped()
        })
        presentedAlert = alert
        presentFromPresenter(alert)
    }

    /// presenter 可能还在 push/全屏转场中，或上方已盖有全屏播放器：
    /// 始终沿着 presentedViewController 链找到最顶层可用宿主弹出；若已离开窗口则必须 teardown 释放 active 锁。
    private func presentFromPresenter(_ vc: UIViewController, retryCount: Int = 0) {
        guard let base = presenter else {
            teardown()
            return
        }
        var top = base
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        if top.view.window == nil || top.isBeingPresented || top.isBeingDismissed || top.presentedViewController != nil {
            if retryCount < 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.presentFromPresenter(vc, retryCount: retryCount + 1)
                }
            } else {
                teardown()
            }
            return
        }
        top.present(vc, animated: true)
    }

    /// 取当前输入框内容并缓存(弹窗已被系统 dismiss 后仍可读,供扫码回来 / 失败重弹保留)。
    private func currentCookie() -> String {
        if let tf = presentedAlert?.textFields?.first, let t = tf.text {
            cookieText = t
        }
        return cookieText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Actions

    private func scanTapped() {
        _ = currentCookie()
        guard let presenter else { teardown(); return }
        guard let qr = Self.qrImage(from: qrUrl) else {
            presentCookieAlert(message: "二维码生成失败,请稍后重试")
            return
        }
        let vc = SpiderAuthQRViewController(qrImage: qr, caption: qrText)
        vc.onClose = { [weak self] in self?.qrClosed() }
        vc.onAuthed = { [weak self] cookie in self?.qrAuthed(cookie) }
        vc.pollBlock = { [weak self] in await self?.pollOnce() ?? .waiting }
        presentedQR = vc
        presentFromPresenter(vc)
    }

    /// 关闭二维码遮罩：通用直扫模式直接结束；普通模式回到 Cookie 弹窗(保留已输入内容)。
    private func qrClosed() {
        presentedQR = nil
        guard SpiderAuthAlert.active === self else { return }
        if isDirectScan {
            finish(completed: false)
        } else {
            presentCookieAlert(message: nil)
        }
    }

    /// 扫码完成(轮询命中) → 记录授权；通用直扫模式由 worker 在 authPoll 中已持久化注入，直接完成重试播放；
    /// 否则走确定按钮同一条推送路径。
    private func qrAuthed(_ cookie: String) {
        guard SpiderAuthAlert.active === self else { return }
        presentedQR?.dismiss(animated: true) { [weak self] in
            guard let self, SpiderAuthAlert.active === self else { return }
            self.presentedQR = nil
            SpiderAuthAlert.markAuthorized(sourceKey: self.sourceKey)
            if self.isDirectScan {
                tvboxLog("授权弹窗", "通用扫码完成，跳过 /proxy 推送直接重试播放 (cookieLen=\(cookie.count))")
                self.finish(completed: true)
            } else {
                self.isSubmitting = true
                self.pushCookie(cookie)
            }
        }
    }

    // MARK: - authPoll 轮询(扫码完成检测,2s 一拍)

    /// 单次轮询。二维码遮罩展示期间每 ~2s 调一次;ok 即收尾,error 提示后停。
    private func pollOnce() async -> AuthPollResult {
        guard !token.isEmpty else {
            return AuthPollResult(status: .error, message: "缺少登录 token,请关闭重试", cookie: "")
        }
        let body: [String: Any] = [
            "jarUrl": jarUrl, "sourceKey": sourceKey, "api": api, "ext": ext,
            "playUrl": playUrl, "token": token,
        ]
        let endpoint = "\(proxyUrl)/api/spider/authPoll"
        do {
            let jsonStr = try await NetworkManager.shared.postJSON(endpoint, body: body, timeout: 30)
            return Self.parsePoll(jsonStr)
        } catch {
            return AuthPollResult(status: .error, message: "轮询失败: \(error.localizedDescription)", cookie: "")
        }
    }

    private static func parsePoll(_ jsonStr: String) -> AuthPollResult {
        guard let data = jsonStr.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return AuthPollResult(status: .error, message: "轮询响应解析失败", cookie: "")
        }
        switch obj["status"] as? String {
        case "ok":
            return AuthPollResult(status: .ok, message: "", cookie: obj["cookie"] as? String ?? "")
        case "error":
            return AuthPollResult(status: .error, message: obj["message"] as? String ?? "授权失败", cookie: "")
        default:
            return AuthPollResult(status: .waiting, message: "", cookie: "")
        }
    }

    private func okTapped() {
        guard !isSubmitting else { return }
        let cookie = currentCookie()
        guard !cookie.isEmpty else {
            presentCookieAlert(message: "请输入 Cookie")
            return
        }
        guard !pushDo.isEmpty else {
            presentCookieAlert(message: "推送参数缺失,请重新打开")
            return
        }
        isSubmitting = true
        pushCookie(cookie)
    }

    /// 推送 Cookie 到 worker:GET {proxy}/proxy?do={push.do}&type=input&{cookieParam}=<cookie>&_jar=<md5>
    /// HTTP 200 = 接受(自动重试播放),400 = 拒绝(弹回弹窗提示)。
    private func pushCookie(_ cookie: String) {
        var comps = URLComponents(string: proxyUrl + "/proxy")
        var items = [
            URLQueryItem(name: "do", value: pushDo),
            URLQueryItem(name: "type", value: pushType),
            URLQueryItem(name: cookieParam, value: cookie),
        ]
        if !jarKey.isEmpty { items.append(URLQueryItem(name: "_jar", value: jarKey)) }
        comps?.queryItems = items
        guard let url = comps?.url else {
            isSubmitting = false
            presentCookieAlert(message: "推送地址构造失败")
            return
        }
        tvboxLog("授权推送", "GET \(url.absoluteString) do=\(pushDo)")
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        URLSession.shared.dataTask(with: request) { [weak self] _, resp, error in
            DispatchQueue.main.async {
                guard let self, SpiderAuthAlert.active === self else { return }
                self.isSubmitting = false
                if let error {
                    self.presentCookieAlert(message: "推送失败: \(error.localizedDescription)")
                    return
                }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 {
                    SpiderAuthAlert.markAuthorized(sourceKey: self.sourceKey)
                    self.finish(completed: true)
                } else {
                    self.presentCookieAlert(message: "Cookie 被拒 (HTTP \(code)),请检查是否正确")
                }
            }
        }.resume()
    }

    // MARK: - 收尾

    private func fail(_ message: String) {
        guard let presenter else { teardown(); return }
        let alert = UIAlertController(title: "授权不可用", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in self?.teardown() })
        presentFromPresenter(alert)
    }

    private func finish(completed: Bool) {
        let done = onDone
        let cancel = onCancel
        teardown()
        if completed { done?() } else { cancel?() }
    }

    private func teardown() {
        presentedAlert?.dismiss(animated: false)
        presentedQR?.dismiss(animated: false)
        if SpiderAuthAlert.active === self { SpiderAuthAlert.active = nil }
        presentedAlert = nil; presentedQR = nil
        onDone = nil; onCancel = nil
    }

    // MARK: - QR 生成

    /// 通用二维码生成(CIFilter CIQRCodeGenerator,M 纠错)。静态:推送授权卡
    /// (pushCk 的 do=input 二维码)等其他地方也复用,不依赖弹窗实例。
    static func qrImage(from string: String) -> UIImage? {
        guard !string.isEmpty, let data = string.data(using: .utf8) else { return nil }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ciImage = filter.outputImage else { return nil }
        let scale = UIScreen.main.scale * 6
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return UIImage(ciImage: scaled)
    }
}

/// 扫码授权遮罩:全屏深色遮罩 + 二维码卡片 + 动态说明文字 + 关闭按钮。
/// 由 SpiderAuthAlert 管理;展示期间每 ~2s 轮询 authPoll,扫码完成后自动收起。
/// 关闭后回到 Cookie 弹窗。
final class SpiderAuthQRViewController: UIViewController {

    private let qrImage: UIImage
    private let caption: String
    var onClose: (() -> Void)?
    /// 扫码完成(拿到 cookie)后回传,由 SpiderAuthAlert 推送 + 收尾 + 重试播放。
    var onAuthed: ((String) -> Void)?
    /// 单次轮询请求(由 SpiderAuthAlert 实现,本 VC 只负责节奏:waiting 继续/ok 完成/error 停)。
    var pollBlock: (() async -> AuthPollResult)?

    private var pollTask: Task<Void, Never>?
    private let imgView = UIImageView()
    private let captionLabel = UILabel()
    private let successCheck = UILabel()
    private let successLabel = UILabel()

    init(qrImage: UIImage, caption: String) {
        self.qrImage = qrImage
        self.caption = caption
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.72)

        let card = UIView()
        card.backgroundColor = .white
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        imgView.image = qrImage
        imgView.contentMode = .scaleAspectFit
        imgView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(imgView)

        captionLabel.text = caption
        captionLabel.font = .systemFont(ofSize: 14, weight: .medium)
        captionLabel.textAlignment = .center
        captionLabel.textColor = .black
        captionLabel.numberOfLines = 0
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(captionLabel)

        // 扫码成功指示(默认隐藏):绿色 ✓ + “登录成功”,覆盖在二维码上
        successCheck.text = "✓"
        successCheck.font = .systemFont(ofSize: 56, weight: .bold)
        successCheck.textColor = UIColor(hex: "27AE60")
        successCheck.textAlignment = .center
        successCheck.isHidden = true
        successCheck.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(successCheck)

        successLabel.text = "登录成功"
        successLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        successLabel.textAlignment = .center
        successLabel.textColor = UIColor(hex: "27AE60")
        successLabel.isHidden = true
        successLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(successLabel)

        let close = UIButton(type: .system)
        close.setTitle("关闭", for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        close.setTitleColor(UIColor(hex: "2E86DE"), for: .normal)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(close)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 300),
            card.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),

            imgView.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            imgView.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            imgView.widthAnchor.constraint(equalToConstant: 220),
            imgView.heightAnchor.constraint(equalToConstant: 220),

            captionLabel.topAnchor.constraint(equalTo: imgView.bottomAnchor, constant: 14),
            captionLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            captionLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            successCheck.centerXAnchor.constraint(equalTo: imgView.centerXAnchor),
            successCheck.centerYAnchor.constraint(equalTo: imgView.centerYAnchor),
            successLabel.topAnchor.constraint(equalTo: successCheck.bottomAnchor, constant: 8),
            successLabel.centerXAnchor.constraint(equalTo: imgView.centerXAnchor),

            close.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 16),
            close.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            close.heightAnchor.constraint(equalToConstant: 36),
            close.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling() {
        guard pollBlock != nil else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let result = await (self.pollBlock?() ?? .waiting)
                guard !Task.isCancelled else { break }
                switch result.status {
                case .ok:
                    self.showSuccess()
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    guard !Task.isCancelled else { break }
                    self.onAuthed?(result.cookie)
                    return
                case .error:
                    await MainActor.run {
                        self.captionLabel.text = result.message
                    }
                    return // 停轮询,用户可关闭后重试
                case .waiting:
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
    }

    /// 扫码成功:绿色 ✓ + “登录成功”覆盖二维码,短暂停留后由调用方收起。
    private func showSuccess() {
        successCheck.isHidden = false
        successLabel.isHidden = false
    }

    @objc private func closeTapped() {
        pollTask?.cancel()
        dismiss(animated: true) { [weak self] in self?.onClose?() }
    }
}
