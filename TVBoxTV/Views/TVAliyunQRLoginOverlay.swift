import UIKit

/// 阿里云盘扫码登录浮层(tvOS) — 对齐 Android(Token.jar detailContent case 0)的
/// AlertDialog:全屏半透明遮罩 + 屏幕中间二维码 + 二维码下方状态文案 + 可聚焦关闭按钮。
/// 以模态 VC 呈现(overFullScreen),焦点引擎落在关闭按钮上,无点外关闭(tvOS 无指针语义)。
/// 自持 generate→展示→轮询→取 token 全流程,成功后 `onSuccess(refreshToken)` 交回控制器,关闭时 `onCancel`。
final class TVAliyunQRLoginOverlay: UIViewController {

    var onSuccess: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let service = AliyunQRService()
    private var pollTask: Task<Void, Never>?

    private let card = UIView()
    private let qrView = UIImageView()
    private let statusLabel = UILabel()
    private lazy var closeButton = TVActionButton(title: "关闭", icon: "xmark")
    private let spinner = UIActivityIndicatorView(style: .large)

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [closeButton] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.72)

        card.backgroundColor = .white
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        qrView.contentMode = .scaleAspectFit
        qrView.backgroundColor = .white
        qrView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(qrView)

        statusLabel.textColor = UIColor(white: 0.35, alpha: 1)
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        statusLabel.text = "正在生成二维码…"
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(statusLabel)

        spinner.color = .orange
        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(spinner)

        closeButton.addTarget(self, action: #selector(closeTapped), for: .primaryActionTriggered)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 300),

            qrView.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            qrView.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            qrView.widthAnchor.constraint(equalToConstant: 220),
            qrView.heightAnchor.constraint(equalToConstant: 220),

            spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: qrView.bottomAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            closeButton.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 28),
            closeButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            closeButton.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: - 生成 → 展示 → 轮询

    private func start() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let info = try await self.service.generate()
                self.spinner.stopAnimating()
                if let img = self.service.makeQRImage(content: info.codeContent) {
                    self.qrView.image = img
                    self.statusLabel.text = "等待扫码"
                    self.startPolling(t: info.t, ck: info.ck)
                } else {
                    self.statusLabel.text = "二维码生成失败"
                }
            } catch {
                self.spinner.stopAnimating()
                self.statusLabel.text = "生成二维码失败:\(error.localizedDescription)"
            }
        }
    }

    private func startPolling(t: String, ck: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if Task.isCancelled { break }
                do {
                    let result = try await self.service.poll(t: t, ck: ck)
                    if Task.isCancelled { break }
                    await MainActor.run { self.handlePoll(result) }
                    if result.refreshToken != nil { break }
                } catch {
                    // 单次轮询失败(断网等)静默重试,不打断扫码
                }
            }
        }
    }

    @MainActor
    private func handlePoll(_ result: AliyunQRService.PollResult) {
        switch result.state {
        case .new:
            if statusLabel.text != "等待扫码" { statusLabel.text = "等待扫码" }
        case .scanned:
            statusLabel.text = "已扫码,请在手机上确认"
        case .confirmed:
            // CONFIRMED 但本轮还没带出 bizExt:不静默,提示正在获取,继续下一轮
            if result.refreshToken == nil, statusLabel.text != "扫码已确认,正在获取凭证…" {
                statusLabel.text = "扫码已确认,正在获取凭证…"
                tvboxLog("阿里云盘扫码已确认,继续等待 bizExt")
            }
        case .expired:
            statusLabel.text = "二维码已过期"
        }
        if let token = result.refreshToken {
            statusLabel.text = "登录成功"
            dismiss(animated: true) { [weak self] in self?.onSuccess?(token) }
        }
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        pollTask?.cancel()
        dismiss(animated: true) { [weak self] in self?.onCancel?() }
    }
}
