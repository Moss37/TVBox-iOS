import UIKit

/// 应用内日志查看器:读 LogManager 内存环缓冲(最近 ~1000 行)即时展示,
/// 支持 刷新 / 复制 / 分享(取最新滚动日志文件内容)。iOS + Pad 复用。
final class LogViewerViewController: UIViewController {
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        LogManager.lifecycle(String(describing: Self.self), #function)
        title = "日志"
        view.backgroundColor = .systemBackground
        setupTextView()
        setupToolbar()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    private func setupTextView() {
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .label
        textView.backgroundColor = .systemBackground
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    private func setupToolbar() {
        setToolbarItems([
            UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(refreshTapped)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "复制", style: .plain, target: self, action: #selector(copyTapped)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareTapped)),
        ], animated: false)
        navigationController?.setToolbarHidden(false, animated: false)
    }

    @objc private func refreshTapped() { refresh() }

    private func refresh() {
        let text = LogManager.currentLogs().joined(separator: "\n")
        if text != textView.text {
            textView.text = text.isEmpty ? "暂无日志" : text
        }
        if !text.isEmpty {
            let end = NSRange(location: max(0, (text as NSString).length - 1), length: 1)
            textView.scrollRangeToVisible(end)
        }
    }

    @objc private func copyTapped() {
        UIPasteboard.general.string = fullLogText()
        showToast("已复制日志")
    }

    @objc private func shareTapped() {
        LogManager.action(String(describing: Self.self), "分享日志")
        let vc = UIActivityViewController(activityItems: [fullLogText()], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = view   // iPad 需要 popover 锚点
        vc.popoverPresentationController?.sourceRect = view.bounds
        present(vc, animated: true)
    }

    /// 优先取最新滚动日志文件全文(更完整);文件不存在时退回内存环。
    private func fullLogText() -> String {
        if let url = LogManager.latestLogFileURL(),
           let s = try? String(contentsOf: url, encoding: .utf8), !s.isEmpty {
            return s
        }
        return LogManager.currentLogs().joined(separator: "\n")
    }

    // MARK: - 轻量 toast(查看器自用,不依赖各端私有实现)

    private func showToast(_ msg: String) {
        let label = UILabel()
        label.text = msg
        label.textColor = .white
        label.font = .systemFont(ofSize: 14)
        label.textAlignment = .center
        label.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
        label.sizeToFit()
        UIView.animate(withDuration: 0.25, delay: 1.2, options: [.curveEaseOut], animations: {
            label.alpha = 0
        }) { _ in label.removeFromSuperview() }
    }
}
