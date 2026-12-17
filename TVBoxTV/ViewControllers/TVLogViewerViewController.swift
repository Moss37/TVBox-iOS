import UIKit

/// tvOS 日志查看器 —— 对齐 iOS `LogViewerViewController`:
/// 读 LogManager 内存环缓冲(最近 ~1000 行)即时展示,支持 刷新 / 导出。
/// tvOS 适配:无 UIPasteboard / UIActivityViewController,「复制 / 分享」改为
/// 「导出日志」→ 写入 DownloadManager.downloadsDirectory 的 logs-<时间戳>.txt;
/// 日志文本视图可聚焦(遥控上下滚动),顶部自定义返回栏 + 刷新/导出按钮。
final class TVLogViewerViewController: UIViewController {
    /// 可聚焦的日志文本视图(默认 UITextView 不参与焦点,遥控无法滚动)
    private final class FocusableTextView: UITextView {
        override var canBecomeFocused: Bool { true }
    }

    private let backButton = TVGhostButton(title: " 返回", icon: "chevron.left")
    private let refreshButton = TVGhostButton(title: "刷新", icon: "arrow.clockwise")
    private let exportButton = TVActionButton(title: "导出日志", icon: "square.and.arrow.up")
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 22, weight: .bold)
        l.text = "日志"
        l.textColor = .white
        return l
    }()
    private let textView = FocusableTextView()
    private let emptyLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        LogManager.lifecycle(String(describing: Self.self), #function)
        view.backgroundColor = UIColor(hex: "0d0d1a")
        setupTopBar()
        setupTextView()
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backButton.frame = CGRect(x: 24, y: 16, width: 130, height: 46)
        titleLabel.frame = CGRect(x: backButton.frame.maxX + 20, y: 16, width: 120, height: 46)
        let right: CGFloat = 24
        exportButton.frame = CGRect(x: view.bounds.width - right - 150, y: 16, width: 150, height: 46)
        refreshButton.frame = CGRect(x: exportButton.frame.minX - 20 - 110, y: 16, width: 110, height: 46)
        let top = backButton.frame.maxY + 16
        textView.frame = CGRect(x: 24, y: top, width: view.bounds.width - 48, height: view.bounds.height - top - 24)
        emptyLabel.frame = CGRect(x: 60, y: view.bounds.midY - 20, width: view.bounds.width - 120, height: 40)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [textView] }

    private func setupTopBar() {
        backButton.addTarget(self, action: #selector(goBack), for: .primaryActionTriggered)
        refreshButton.addTarget(self, action: #selector(refreshTapped), for: .primaryActionTriggered)
        exportButton.addTarget(self, action: #selector(exportTapped), for: .primaryActionTriggered)
        view.addSubview(backButton)
        view.addSubview(titleLabel)
        view.addSubview(refreshButton)
        view.addSubview(exportButton)
    }

    private func setupTextView() {
        // tvOS 无 isEditable(文本视图恒为只读);isSelectable 保持可聚焦/可滚
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = UIColor.white.withAlphaComponent(0.9)
        textView.backgroundColor = UIColor(hex: "12121f")
        textView.layer.cornerRadius = 10
        textView.contentInset = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        textView.tintColor = UIColor(hex: "FF8C00")
        view.addSubview(textView)

        emptyLabel.textColor = UIColor.white.withAlphaComponent(0.4)
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textAlignment = .center
        emptyLabel.text = "暂无日志"
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    @objc private func refreshTapped() { refresh() }

    private func refresh() {
        let text = LogManager.currentLogs().joined(separator: "\n")
        emptyLabel.isHidden = !text.isEmpty
        textView.text = text
        if !text.isEmpty {
            let end = NSRange(location: max(0, (text as NSString).length - 1), length: 1)
            textView.scrollRangeToVisible(end)
        }
    }

    @objc private func exportTapped() {
        let text = fullLogText()
        guard !text.isEmpty else {
            showToast("暂无日志可导出")
            return
        }
        LogManager.action(String(describing: Self.self), "导出日志")
        let fm = FileManager.default
        let dir = DownloadManager.downloadsDirectory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Self.logStamp()
        let name = "logs-\(stamp).txt"
        let url = dir.appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            showToast("已导出到 下载/\(name)")
        } catch {
            showToast("导出失败:\n\(error.localizedDescription)")
        }
    }

    /// 优先取最新滚动日志文件全文(更完整);文件不存在时退回内存环。
    private func fullLogText() -> String {
        if let url = LogManager.latestLogFileURL(),
           let s = try? String(contentsOf: url, encoding: .utf8), !s.isEmpty {
            return s
        }
        return LogManager.currentLogs().joined(separator: "\n")
    }

    /// 日志文件名时间戳(本地时间,用于区分多次导出)
    private static func logStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    // MARK: - 轻量 toast

    private func showToast(_ msg: String) {
        let label = UILabel()
        label.text = msg
        label.textColor = .white
        label.font = .systemFont(ofSize: 14)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -32),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
        label.sizeToFit()
        UIView.animate(withDuration: 0.25, delay: 1.6, options: [.curveEaseOut], animations: {
            label.alpha = 0
        }) { _ in label.removeFromSuperview() }
    }
}
