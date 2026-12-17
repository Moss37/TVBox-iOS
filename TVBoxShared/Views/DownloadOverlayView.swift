import UIKit

/// 应用商店类伪视频(如蜂蜜商店 csp_Market)的下载浮层:
/// 全屏半透明遮罩 + 居中卡片,显示文件名 + 进度条 + 百分比。
/// 用 URLSessionDownloadTask 真下载到临时目录,完成后 onFinished(本地文件 URL),
/// 由调用方吊起系统分享;取消/失败 onFinished(nil)。
final class DownloadOverlayView: UIView, URLSessionDownloadDelegate {

    /// (落地文件URL, 错误消息):成功时 errorMessage 为 nil;失败时 fileURL 为 nil;
    /// 用户主动取消时两者都为 nil。
    var onFinished: ((URL?, String?) -> Void)?

    private let card = UIView()
    private let fileNameLabel = UILabel()
    private let progressView = UIProgressView()
    private let statusLabel = UILabel()
    private let closeBtn = UIButton(type: .system)

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var destURL: URL?
    private var completed = false

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.6)

        card.backgroundColor = .white
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        addSubview(card)

        fileNameLabel.textColor = UIColor(white: 0.2, alpha: 1)
        fileNameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        fileNameLabel.numberOfLines = 2
        fileNameLabel.textAlignment = .center
        card.addSubview(fileNameLabel)

        progressView.progressTintColor = .orange
        progressView.trackTintColor = UIColor(white: 0.9, alpha: 1)
        card.addSubview(progressView)

        statusLabel.textColor = .gray
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textAlignment = .center
        card.addSubview(statusLabel)

        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.tintColor = .white
        closeBtn.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        closeBtn.layer.cornerRadius = 18
        closeBtn.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        addSubview(closeBtn)

        for v in [card, fileNameLabel, progressView, statusLabel, closeBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 280),

            fileNameLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            fileNameLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            fileNameLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            progressView.topAnchor.constraint(equalTo: fileNameLabel.bottomAnchor, constant: 20),
            progressView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            progressView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            statusLabel.topAnchor.constraint(equalTo: progressView.bottomAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),

            closeBtn.topAnchor.constraint(equalTo: topAnchor, constant: 56),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            closeBtn.widthAnchor.constraint(equalToConstant: 36),
            closeBtn.heightAnchor.constraint(equalToConstant: 36),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Start / Dismiss

    /// 开始下载。必须由调用方 addSubview 后调用。destURL 为最终落地路径
    /// (Documents/Downloads/<文件名>),完成后移动到该处并覆盖旧文件。
    func start(url: URL, destURL: URL) {
        self.destURL = destURL
        fileNameLabel.text = destURL.lastPathComponent
        statusLabel.text = "0%"
        progressView.progress = 0
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForResource = 600
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.downloadTask(with: url)
        self.task = task
        task.resume()
    }

    func dismiss() {
        guard !completed else { return }
        completed = true
        task?.cancel()
        session?.invalidateAndCancel()
        UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview() }
    }

    @objc private func cancelTapped() {
        onFinished?(nil, nil)
        dismiss()
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard !completed else { return }
        if totalBytesExpectedToWrite > 0 {
            let p = Float(totalBytesWritten) / Float(totalBytesExpectedToWrite)
            progressView.progress = p
            statusLabel.text = "\(Int(p * 100))% · \(Self.fmt(totalBytesWritten))/\(Self.fmt(totalBytesExpectedToWrite))"
        } else {
            progressView.progress = 0
            statusLabel.text = Self.fmt(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard !completed else { return }
        completed = true
        // 落地到目标路径并保留文件名(覆盖旧文件 = 重新下载删除原应用)
        let dest = destURL ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("download.apk")
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: dest)
            task?.cancel()
            session.invalidateAndCancel()
            UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in
                self.removeFromSuperview()
                self.onFinished?(dest, nil)
            }
        } catch {
            task?.cancel()
            session.invalidateAndCancel()
            UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in
                self.removeFromSuperview()
                self.onFinished?(nil, "保存文件失败:\(error.localizedDescription)")
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !completed else { return }
        if let error, (error as NSError).code != NSURLErrorCancelled {
            completed = true
            self.session?.invalidateAndCancel()
            UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in
                self.removeFromSuperview()
                self.onFinished?(nil, error.localizedDescription)
            }
        }
    }

    private static func fmt(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        return mb >= 1 ? String(format: "%.1f MB", mb) : "\(bytes / 1024) KB"
    }
}
