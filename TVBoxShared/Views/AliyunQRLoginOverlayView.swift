import UIKit

/// 阿里云盘扫码登录浮层 — 对齐 Android(Token.jar detailContent case 0)的
/// AlertDialog:全屏半透明遮罩 + 屏幕中间二维码 + 二维码下方提示文案。
///
/// 提示文案是 toast(显示几秒自动隐藏,与 jar 的 `Toast.makeText(..., LENGTH_SHORT)` 一致),
/// 二维码本体常驻直到扫码成功或用户关闭。自持 generate→展示→轮询→取 token 全流程,
/// 成功后 `onSuccess(refreshToken)` 交回控制器,关闭时 `onCancel`。
final class AliyunQRLoginOverlayView: UIView {

    var onSuccess: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let service = AliyunQRService()
    private var pollTask: Task<Void, Never>?
    private var toastWork: DispatchWorkItem?

    private let card = UIView()
    private let qrView = UIImageView()
    private let statusLabel = UILabel()
    private let toastLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.6)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTapOutside(_:)))
        addGestureRecognizer(tap)

        card.backgroundColor = .white
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        addSubview(card)

        qrView.contentMode = .scaleAspectFit
        qrView.backgroundColor = .white
        card.addSubview(qrView)

        statusLabel.textColor = UIColor(white: 0.35, alpha: 1)
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        statusLabel.text = "正在生成二维码…"
        card.addSubview(statusLabel)

        spinner.color = .orange
        spinner.startAnimating()
        card.addSubview(spinner)

        toastLabel.textColor = .white
        toastLabel.font = .systemFont(ofSize: 15, weight: .medium)
        toastLabel.textAlignment = .center
        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        toastLabel.layer.cornerRadius = 18
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        addSubview(toastLabel)

        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.tintColor = .white
        closeBtn.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        closeBtn.layer.cornerRadius = 18
        closeBtn.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        addSubview(closeBtn)

        for v in [card, qrView, statusLabel, toastLabel, closeBtn, spinner] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 280),

            qrView.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            qrView.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            qrView.widthAnchor.constraint(equalToConstant: 220),
            qrView.heightAnchor.constraint(equalToConstant: 220),

            statusLabel.topAnchor.constraint(equalTo: qrView.bottomAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            toastLabel.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 28),
            toastLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            toastLabel.heightAnchor.constraint(equalToConstant: 36),
            toastLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            toastLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            closeBtn.topAnchor.constraint(equalTo: topAnchor, constant: 56),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            closeBtn.widthAnchor.constraint(equalToConstant: 36),
            closeBtn.heightAnchor.constraint(equalToConstant: 36),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    /// 生成二维码并开始轮询。必须由调用方 addSubview 后调用。
    func start() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let info = try await self.service.generate()
                self.spinner.stopAnimating()
                if let img = self.service.makeQRImage(content: info.codeContent) {
                    self.qrView.image = img
                    self.statusLabel.text = "等待扫码"
                    self.showToast("请使用阿里云盘扫描二维码")
                    self.startPolling(t: info.t, ck: info.ck)
                } else {
                    self.statusLabel.text = "二维码生成失败"
                    self.showToast("二维码生成失败,请重试")
                }
            } catch {
                self.spinner.stopAnimating()
                self.statusLabel.text = "生成二维码失败"
                self.showToast("生成二维码失败:\(error.localizedDescription)")
                self.dismiss(afterDelay: 1.2)
            }
        }
    }

    func dismiss() {
        pollTask?.cancel()
        toastWork?.cancel()
        UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in
            self.removeFromSuperview()
        }
    }

    private func dismiss(afterDelay d: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.dismiss() }
    }

    // MARK: - Polling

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
            showToast("已扫码,请在手机上确认")
        case .confirmed:
            // CONFIRMED 但本轮还没带出 bizExt:不静默,提示正在获取,继续下一轮
            // (jar 的 m214 同样是「CONFIRMED 且 bizExt 非空」才算成功)
            if result.refreshToken == nil, statusLabel.text != "扫码已确认,正在获取凭证…" {
                statusLabel.text = "扫码已确认,正在获取凭证…"
                tvboxLog("阿里云盘扫码已确认,继续等待 bizExt")
            }
        case .expired:
            statusLabel.text = "二维码已过期"
            showToast("二维码已过期,请关闭后重新进入")
        }
        if let token = result.refreshToken {
            statusLabel.text = "登录成功"
            dismiss()
            onSuccess?(token)
        }
    }

    // MARK: - Toast

    /// 文案 toast:淡入显示 duration 秒后自动隐藏(对齐 jar 的 Toast.makeText LENGTH_SHORT)。
    private func showToast(_ text: String, duration: TimeInterval = 3) {
        toastLabel.text = text
        toastWork?.cancel()
        toastLabel.alpha = 0
        UIView.animate(withDuration: 0.25) { self.toastLabel.alpha = 1 }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.toastLabel.alpha = 0 }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        onCancel?()
        dismiss()
    }

    @objc private func handleTapOutside(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if !card.frame.contains(p) {
            onCancel?()
            dismiss()
        }
    }
}
