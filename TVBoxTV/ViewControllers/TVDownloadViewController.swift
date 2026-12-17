import UIKit

/// tvOS 下载进度页 —— 对齐 iOS `DownloadViewController`:
/// 解析直链 → DownloadManager 下载,进度条/百分比/大小/速度/状态,支持暂停(断点续传)/
/// 取消;完成后 zip/gzip 可一键解压到「下载/文件名/」。
/// tvOS 适配:无分享按钮(UIActivityViewController 不可用),「可在文件 App 中查看」
/// 文案改为「已保存到「下载」」;按钮改 TVActionButton(橙主操作)/ TVGhostButton(次级)
/// + `.primaryActionTriggered`,焦点落在暂停按钮上。
final class TVDownloadViewController: TVFileBaseViewController {
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let percentLabel = UILabel()
    private let sizeLabel = UILabel()
    private let speedLabel = UILabel()
    private let statusLabel = UILabel()
    private let pauseButton = TVGhostButton(title: "暂停", icon: "pause.fill")
    private let cancelButton = TVGhostButton(title: "取消", icon: "xmark")
    private let actionButton = TVActionButton(title: "解压", icon: "doc.zipper")
    private let redownloadButton = TVGhostButton(title: "重新下载", icon: "arrow.clockwise")
    private let spinner = UIActivityIndicatorView(style: .large)
    private var downloadTask: URLSessionDownloadTask?
    private var downloadedURL: URL?
    private var resolvedURL: URL?
    private var resolvedHeaders: [String: String] = [:]
    private var resumeData: Data?
    private var totalBytes: Int64 = 0
    private var isFinished = false
    private var isPaused = false

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        startDownload()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [pauseButton, cancelButton, actionButton, redownloadButton].filter { !$0.isHidden }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        let w = view.bounds.width
        spinner.center = CGPoint(x: w / 2, y: top + 40)
        progressView.frame = CGRect(x: 60, y: top + 100, width: w - 120, height: 6)
        percentLabel.frame = CGRect(x: 0, y: progressView.frame.maxY + 16, width: w, height: 24)
        sizeLabel.frame = CGRect(x: 60, y: percentLabel.frame.maxY + 8, width: w - 120, height: 20)
        speedLabel.frame = CGRect(x: 60, y: sizeLabel.frame.maxY + 8, width: w - 120, height: 20)
        statusLabel.frame = CGRect(x: 60, y: speedLabel.frame.maxY + 16, width: w - 120, height: 48)
        layoutButtons(rowY: statusLabel.frame.maxY + 24, width: w)
    }

    private func setupUI() {
        progressView.progressTintColor = UIColor(hex: "FF8C00")
        progressView.trackTintColor = UIColor.white.withAlphaComponent(0.2)
        view.addSubview(progressView)

        percentLabel.textColor = .white
        percentLabel.font = .systemFont(ofSize: 17, weight: .medium)
        percentLabel.text = "0%"
        percentLabel.textAlignment = .center
        view.addSubview(percentLabel)

        sizeLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        sizeLabel.font = .systemFont(ofSize: 14)
        sizeLabel.textAlignment = .center
        sizeLabel.text = "已下载 0 B"
        view.addSubview(sizeLabel)

        speedLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        speedLabel.font = .systemFont(ofSize: 14)
        speedLabel.textAlignment = .center
        speedLabel.text = "速度 --"
        view.addSubview(speedLabel)

        statusLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        statusLabel.font = .systemFont(ofSize: 14)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.text = "正在准备下载…"
        view.addSubview(statusLabel)

        pauseButton.addTarget(self, action: #selector(togglePause), for: .primaryActionTriggered)
        view.addSubview(pauseButton)

        cancelButton.addTarget(self, action: #selector(cancelDownload), for: .primaryActionTriggered)
        view.addSubview(cancelButton)

        actionButton.isHidden = true
        actionButton.addTarget(self, action: #selector(primaryAction), for: .primaryActionTriggered)
        view.addSubview(actionButton)

        redownloadButton.isHidden = true
        redownloadButton.addTarget(self, action: #selector(redownload), for: .primaryActionTriggered)
        view.addSubview(redownloadButton)

        spinner.tintColor = .orange
        view.addSubview(spinner)
    }

    private func startDownload() {
        spinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await SourceService.shared.resolveFileURL(self.source, video: self.video)
                guard let u = URL(string: resolved.url) else { throw SourceError.parse("无效的下载地址") }
                await MainActor.run {
                    self.resolvedURL = u
                    self.resolvedHeaders = resolved.headers
                    self.spinner.stopAnimating()
                    self.beginDownload(resumeData: nil)
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { self.failDownload(msg) }
            }
        }
    }

    private func beginDownload(resumeData: Data?) {
        guard let url = resolvedURL else { return }
        let name = video.name
        let progressCb: @Sendable (DownloadProgress) -> Void = { [weak self] p in
            Task { @MainActor in self?.updateProgress(p) }
        }
        let completionCb: @Sendable (Result<URL, NSError>) -> Void = { [weak self] r in
            Task { @MainActor in self?.handleCompletion(r) }
        }
        if let rd = resumeData {
            downloadTask = DownloadManager.shared.resume(name: name, from: url, headers: resolvedHeaders,
                                                         resumeData: rd, progress: progressCb, completion: completionCb)
        } else {
            downloadTask = DownloadManager.shared.download(name: name, from: url, headers: resolvedHeaders,
                                                           progress: progressCb, completion: completionCb)
        }
    }

    private func updateProgress(_ p: DownloadProgress) {
        guard !isFinished else { return }
        totalBytes = p.totalBytes
        progressView.setProgress(Float(p.fraction), animated: true)
        percentLabel.text = "\(Int(p.fraction * 100))%"
        sizeLabel.text = "已下载 \(Self.formatBytes(Double(p.downloadedBytes)))"
            + (p.totalBytes > 0 ? " / 共 \(Self.formatBytes(Double(p.totalBytes)))" : "")
        speedLabel.text = "速度 \(Self.formatBytes(p.bytesPerSecond))/s"
        statusLabel.text = "正在下载 \(video.name)"
    }

    private func handleCompletion(_ result: Result<URL, NSError>) {
        switch result {
        case .success(let url):
            isFinished = true
            downloadedURL = url
            resumeData = nil
            progressView.setProgress(1, animated: true)
            percentLabel.text = "100%"
            sizeLabel.text = "已下载 \(Self.formatBytes(Double(totalBytes)))"
            speedLabel.text = ""
            pauseButton.isHidden = true
            cancelButton.isHidden = true
            let lower = url.lastPathComponent.lowercased()
            if lower.hasSuffix(".zip") || lower.hasSuffix(".gz") || lower.hasSuffix(".gzip") {
                statusLabel.text = "下载完成,已保存到「下载」"
                actionButton.configuration?.title = "解压"
                actionButton.isHidden = false
            } else {
                statusLabel.text = "下载完成,已保存到「下载」"
            }
            redownloadButton.isHidden = false
            view.setNeedsLayout()
        case .failure(let e):
            failDownload(e.localizedDescription)
        }
    }

    private func failDownload(_ message: String) {
        spinner.stopAnimating()
        statusLabel.text = "下载失败:\n\(message)"
        pauseButton.isHidden = true
        cancelButton.setTitle("返回", for: .normal)
    }

    @objc private func togglePause() {
        guard let task = downloadTask else { return }
        LogManager.action(String(describing: Self.self), "下载\(isPaused ? "继续" : "暂停")")
        if isPaused {
            // 继续:用断点数据恢复
            isPaused = false
            pauseButton.setTitle("暂停", for: .normal)
            statusLabel.text = "正在下载 \(video.name)"
            beginDownload(resumeData: resumeData)
        } else {
            isPaused = true
            pauseButton.setTitle("继续", for: .normal)
            statusLabel.text = "已暂停"
            speedLabel.text = "速度 --"
            downloadTask = nil
            DownloadManager.shared.pause(task) { [weak self] data in
                Task { @MainActor in self?.resumeData = data }
            }
        }
    }

    @objc private func cancelDownload() {
        if !isFinished { DownloadManager.shared.cancel(downloadTask) }
        navigationController?.popViewController(animated: true)
    }

    @objc private func redownload() {
        // 重新下载:复位到下载中状态,重新解析直链再下载(覆盖旧文件)
        isFinished = false
        isPaused = false
        downloadedURL = nil
        resumeData = nil
        totalBytes = 0
        actionButton.isHidden = true
        redownloadButton.isHidden = true
        pauseButton.isHidden = false
        cancelButton.isHidden = false
        cancelButton.setTitle("取消", for: .normal)
        pauseButton.setTitle("暂停", for: .normal)
        progressView.setProgress(0, animated: false)
        percentLabel.text = "0%"
        sizeLabel.text = "已下载 0 B"
        speedLabel.text = "速度 --"
        statusLabel.text = "正在准备下载…"
        resolvedURL = nil
        startDownload()
    }

    @objc private func primaryAction() {
        guard isFinished, let downloadedURL else { return }
        actionButton.configuration?.title = "解压中…"
        // 解压是重 IO,放后台执行,避免卡主线程
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let folderName = try TVArchiveExtractor.extract(at: downloadedURL)
                await MainActor.run {
                    guard let self else { return }
                    self.actionButton.configuration?.title = "解压完成"
                    self.statusLabel.text = "已解压到「下载/\(folderName)/」"
                    self.presentAlert("解压完成", "已解压到:\n下载/\(folderName)/")
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    guard let self else { return }
                    self.actionButton.configuration?.title = "重试解压"
                    self.statusLabel.text = "解压失败:\n\(msg)"
                }
            }
        }
    }

    private func layoutButtons(rowY: CGFloat, width: CGFloat) {
        let gap: CGFloat = 20
        let visible = [pauseButton, cancelButton].filter { !$0.isHidden }
        if !visible.isEmpty {
            let bw: CGFloat = 140
            let total = CGFloat(visible.count) * bw + CGFloat(visible.count - 1) * gap
            var x = (width - total) / 2
            for b in visible {
                b.frame = CGRect(x: x, y: rowY, width: bw, height: 48)
                x += bw + gap
            }
        }
        let visible2 = [actionButton, redownloadButton].filter { !$0.isHidden }
        guard !visible2.isEmpty else { return }
        let bw2: CGFloat = 140
        let gap2: CGFloat = 16
        let total2 = CGFloat(visible2.count) * bw2 + CGFloat(visible2.count - 1) * gap2
        var x = (width - total2) / 2
        let y = rowY + 60
        for b in visible2 {
            b.frame = CGRect(x: x, y: y, width: bw2, height: 48)
            x += bw2 + gap2
        }
    }

    private func presentAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    static func formatBytes(_ n: Double) -> String {
        if n < 1024 { return String(format: "%.0f B", n) }
        if n < 1024 * 1024 { return String(format: "%.1f KB", n / 1024) }
        if n < 1024 * 1024 * 1024 { return String(format: "%.1f MB", n / (1024 * 1024)) }
        return String(format: "%.2f GB", n / (1024 * 1024 * 1024))
    }
}

/// 本地压缩包解压(zip / gzip)—— 下载页完成后的「解压」按钮与目录页「已下载」菜单共用。
///
/// tvOS 没有「文件」App,解压结果只能由内置目录页去读,所以两个入口必须落在同一套目录规则上:
/// 一律解到 `下载/<去掉扩展名的文件名>/`,重复解压先清旧目录。
enum TVArchiveExtractor {
    static func isSupported(_ name: String) -> Bool {
        let l = name.lowercased()
        return l.hasSuffix(".zip") || l.hasSuffix(".gz") || l.hasSuffix(".gzip")
    }

    /// 重 IO,调用方应放到 `Task.detached` 里。
    /// - Returns: 解出的文件夹名(位于 `DownloadManager.downloadsDirectory` 下)
    static func extract(at url: URL) throws -> String {
        let name = url.lastPathComponent
        let folderName = (name as NSString).deletingPathExtension
        let destDir = DownloadManager.downloadsDirectory.appendingPathComponent(folderName, isDirectory: true)
        let data = try Data(contentsOf: url)
        try? FileManager.default.removeItem(at: destDir)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        if name.lowercased().hasSuffix(".zip") {
            try ZipUnarchiver.unzip(data, to: destDir)
        } else {
            // gzip 是单文件流:解出的内容要落成目录里的同名文件。
            // (手机端把它 write 到目录 URL 上,必然抛错 —— tvOS 这里按正确行为实现。)
            let out = try ZipUnarchiver.decompressGzip(data)
            try out.write(to: destDir.appendingPathComponent(folderName))
        }
        return folderName
    }
}

