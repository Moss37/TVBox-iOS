import AVFoundation
import AVKit
import Darwin
import MediaPlayer
import UIKit

final class VodPlayerViewController: UIViewController, AVPictureInPictureControllerDelegate {
    enum PresentationMode { case embedded, fullscreen }

    var onToggleFullscreen: (() -> Void)?
    var onPlayRequested: (() -> Void)?
    var onProgress: ((Double) -> Void)?
    var onNextEpisode: (() -> Void)?

    private var engine: PlaybackEngine
    private let interactionView = UIView()
    private let controlsView = PlayerControlsView()
    private let topPanel = PlayerChromeView()
    private let transportPanel = PlayerChromeView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let pipButton = UIButton(type: .system)
    private let fullscreenButton = UIButton(type: .system)
    private let routePicker = AVRoutePickerView()
    private let backwardButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let progressSlider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let loadingStack = UIStackView()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private let loadingTipLabel = UILabel()
    private let loadingSpeedLabel = UILabel()
    private var speedTimer: Timer?
    private var lastRxBytes: UInt64 = 0
    private let errorView = UIView()
    private let errorLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private var pictureInPictureController: AVPictureInPictureController?
    private var pictureInPictureObservation: NSKeyValueObservation?
    private var progressTimer: Timer?
    private var hideControlsWorkItem: DispatchWorkItem?
    private var pendingURL: URL?
    private var retryAction: (() -> Void)?
    private var pendingResumeTime: Double = 0
    /// 引擎失败后是否已自动换引擎重试过(每个 URL 只兜底一次,防循环)
    private var engineFallbackUsed = false
    /// 最近一次 load 的 headers,失败兜底换引擎时原样带上
    private var currentHeaders: [String: String] = [:]
    private var controlsVisible = true
    private var isScrubbing = false
    private(set) var presentationMode: PresentationMode = .embedded

    var currentTime: Double { engine.currentTime }

    /// isLive: 直播类源（虎牙直播js 等）从首页/详情进来时，播放器容器仍是点播播放器，
    /// 但内容是直播流，播放内核应跟随「直播播放器」设置（PLAY_TYPE_LIVE），否则切了直播内核不生效。
    init(isLive: Bool = false) {
        var selected = PlayerEngine(rawValue: UserDefaults.standard.integer(forKey: isLive ? HawkConfig.PLAY_TYPE_LIVE : HawkConfig.PLAY_TYPE_VOD)) ?? .system
        // AVPlayer 无法播放 FLV 直播流：直播源默认内核若落在 system，退回 VLC
        if isLive && selected == .system { selected = .vlc }
        switch selected {
        case .system: engine = SystemPlaybackEngine()
        case .vlc: engine = VLCPlaybackEngine()
        case .ijk: engine = IJKPlaybackEngine()
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        setupEngine()
        setupControls()
        setupGestures()
        setPresentationMode(.embedded)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        engine.view.frame = view.bounds
        controlsView.frame = view.bounds
        layoutControls()
        let stackSize = loadingStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        loadingStack.frame = CGRect(
            x: (view.bounds.width - max(180, stackSize.width)) / 2,
            y: (view.bounds.height - stackSize.height) / 2,
            width: max(180, stackSize.width),
            height: stackSize.height
        )
        errorView.frame = view.bounds
    }

    func load(url: URL, title: String, subtitle: String, resumeAt seconds: Double = 0, hasNextEpisode: Bool = false, headers: [String: String] = [:]) {
        loadViewIfNeeded()
        engineFallbackUsed = false
        currentHeaders = headers
        ensureEngineForHeaders(headers)
        pendingURL = url
        pendingResumeTime = max(0, seconds)
        let reqHeaders = headers
        retryAction = { [weak self] in
            guard let self, let url = self.pendingURL else { return }
            self.showLoading(tip: "正在缓冲…")
            self.engine.load(url: url, headers: reqHeaders)
            self.engine.play()
        }
        titleLabel.text = title
        subtitleLabel.text = subtitle
        nextButton.isHidden = !hasNextEpisode
        showLoading(tip: "正在缓冲…")
        engine.load(url: url, headers: headers)
        engine.play()
    }

    /// 需要自定义 HTTP header 的流(如网盘 CDN 的 Video-Auth cookie / Referer)AVPlayer 无法携带,
    /// 通用规则:这类流一律切到 VLC 承载(VLC 支持 http-cookie / http-referrer),不特判任何源。
    private func ensureEngineForHeaders(_ headers: [String: String]) {
        guard !headers.isEmpty, engine is SystemPlaybackEngine else { return }
        pictureInPictureController?.stopPictureInPicture()
        pictureInPictureController = nil
        pictureInPictureObservation = nil
        engine.stop()
        engine.view.removeFromSuperview()
        engine = VLCPlaybackEngine()
        setupEngine()
    }

    func setPresentationMode(_ mode: PresentationMode) {
        presentationMode = mode
        loadViewIfNeeded()
        fullscreenButton.setImage(
            UIImage(systemName: mode == .fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"),
            for: .normal
        )
        titleLabel.isHidden = mode == .embedded
        subtitleLabel.isHidden = mode == .embedded
        // 对齐影视仓：详情页小窗预览态不显示播放控制条，点击小窗直接进入全屏；全屏态才展示完整控制条
        controlsView.isHidden = mode == .embedded
        if mode == .fullscreen {
            setControlsVisible(false, animated: false)
        } else {
            hideControlsWorkItem?.cancel()
            controlsVisible = false
            controlsView.alpha = 0
            controlsView.isUserInteractionEnabled = false
        }
        view.setNeedsLayout()
    }

    func pause() { engine.pause(); updateControlState() }

    func reset() {
        hideControlsWorkItem?.cancel()
        progressTimer?.invalidate()
        progressTimer = nil
        stopLoadingOverlay()
        errorView.isHidden = true
        pendingURL = nil
        pendingResumeTime = 0
        retryAction = nil
        engine.stop()
        progressSlider.value = 0
        elapsedLabel.text = "00:00"
        remainingLabel.text = "--:--"
        updateControlState()
        if presentationMode == .fullscreen {
            setControlsVisible(true, animated: true)
        }
    }

    func beginLoading(tip: String = "正在获取播放信息") {
        loadViewIfNeeded()
        showLoading(tip: tip)
    }

    func updateLoadingTip(_ tip: String) {
        loadViewIfNeeded()
        loadingTipLabel.text = tip
        view.setNeedsLayout()
    }

    func showErrorMessage(_ message: String, retry: (() -> Void)? = nil) {
        loadViewIfNeeded()
        retryAction = retry
        showError(message)
    }

    func stop() {
        hideControlsWorkItem?.cancel()
        progressTimer?.invalidate()
        progressTimer = nil
        stopSpeedMonitor()
        pictureInPictureController?.stopPictureInPicture()
        engine.stop()
    }

    private func setupEngine() {
        engine.view.frame = view.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // 引擎视图永远垫底:首次 viewDidLoad 时 addSubview 等价,但 ensureEngineForHeaders / handleEngineFailure
        // 会在运行时重建引擎再调 setupEngine,若用 addSubview 会把新引擎视图盖到 interactionView/controlsView
        // 之上,吞掉点按手势与按钮事件(控制菜单出不来、点了没用)。插到最底层保证控制层永远可点。
        view.insertSubview(engine.view, at: 0)
        engine.onReady = { [weak self] in
            guard let self else { return }
            if self.pendingResumeTime > 0 {
                self.engine.seek(to: self.pendingResumeTime)
                self.pendingResumeTime = 0
            }
            self.stopLoadingOverlay()
            self.errorView.isHidden = true
            self.engine.play()
            self.startProgressUpdates()
            self.updateControlState()
            if self.presentationMode == .fullscreen {
                self.setControlsVisible(true, animated: true)
            }
        }
        engine.onFailure = { [weak self] in self?.handleEngineFailure() }

        if AVPictureInPictureController.isPictureInPictureSupported(), let layer = engine.pictureInPictureLayer {
            pictureInPictureController = AVPictureInPictureController(playerLayer: layer)
            pictureInPictureController?.delegate = self
            pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline = true
            pictureInPictureObservation = pictureInPictureController?.observe(
                \.isPictureInPicturePossible, options: [.initial, .new]
            ) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateControlState() }
            }
        }
    }

    private func setupControls() {
        interactionView.backgroundColor = .clear
        interactionView.frame = view.bounds
        interactionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(interactionView)

        controlsView.backgroundColor = .clear
        view.addSubview(controlsView)
        controlsView.addSubview(topPanel)
        controlsView.addSubview(transportPanel)

        configureButton(pipButton, symbol: "pip.enter", action: #selector(togglePictureInPicture))
        configureButton(fullscreenButton, symbol: "arrow.up.left.and.arrow.down.right", action: #selector(toggleFullscreen))
        topPanel.contentView.addSubview(pipButton)
        topPanel.contentView.addSubview(fullscreenButton)
        topPanel.setVerticalSeparators([52])

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        controlsView.addSubview(titleLabel)
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        controlsView.addSubview(subtitleLabel)

        configureButton(backwardButton, symbol: "gobackward.15", action: #selector(skipBackward))
        configureButton(playButton, symbol: "play.fill", action: #selector(togglePlayback))
        configureButton(forwardButton, symbol: "goforward.15", action: #selector(skipForward))
        configureButton(nextButton, symbol: "forward.end.fill", action: #selector(nextEpisode))
        routePicker.tintColor = .white
        routePicker.activeTintColor = .white
        routePicker.prioritizesVideoDevices = true
        [routePicker, backwardButton, playButton, forwardButton, nextButton].forEach {
            transportPanel.contentView.addSubview($0)
        }

        progressSlider.minimumTrackTintColor = .white
        progressSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        progressSlider.addTarget(self, action: #selector(scrubbingBegan), for: .touchDown)
        progressSlider.addTarget(self, action: #selector(scrubbingChanged), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(scrubbingEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        transportPanel.contentView.addSubview(progressSlider)
        [elapsedLabel, remainingLabel].forEach {
            $0.textColor = UIColor.white.withAlphaComponent(0.9)
            $0.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            transportPanel.contentView.addSubview($0)
        }
        remainingLabel.textAlignment = .right

        loadingStack.axis = .vertical
        loadingStack.alignment = .center
        loadingStack.spacing = 6
        loadingStack.isHidden = true
        loadingStack.isUserInteractionEnabled = false

        loadingIndicator.color = .white
        loadingIndicator.hidesWhenStopped = false

        loadingTipLabel.text = "正在获取播放信息"
        loadingTipLabel.textColor = UIColor.white.withAlphaComponent(0.92)
        loadingTipLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        loadingTipLabel.textAlignment = .center

        loadingSpeedLabel.text = "0K/s"
        loadingSpeedLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        loadingSpeedLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        loadingSpeedLabel.textAlignment = .center

        loadingStack.addArrangedSubview(loadingIndicator)
        loadingStack.addArrangedSubview(loadingTipLabel)
        loadingStack.addArrangedSubview(loadingSpeedLabel)
        view.addSubview(loadingStack)

        errorView.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        errorView.isHidden = true
        view.addSubview(errorView)
        errorLabel.textColor = .white
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 2
        errorLabel.font = .systemFont(ofSize: 13)
        errorView.addSubview(errorLabel)
        retryButton.setTitle("重试", for: .normal)
        retryButton.setTitleColor(.white, for: .normal)
        retryButton.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        retryButton.layer.cornerRadius = 6
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        errorView.addSubview(retryButton)
        updateControlState()
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
        tap.cancelsTouchesInView = false
        interactionView.addGestureRecognizer(tap)
    }

    private func configureButton(_ button: UIButton, symbol: String, action: Selector) {
        let configuration = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        button.setImage(UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
        button.tintColor = .white
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func layoutControls() {
        let safe = view.safeAreaInsets
        let side = max(10, safe.left + 8)
        let top = max(8, safe.top + 6)
        let panelHeight: CGFloat = 48
        topPanel.frame = CGRect(x: side, y: top, width: 104, height: panelHeight)
        pipButton.frame = CGRect(x: 0, y: 0, width: 52, height: panelHeight)
        fullscreenButton.frame = CGRect(x: 52, y: 0, width: 52, height: panelHeight)
        topPanel.updateCornerRadius()

        titleLabel.frame = CGRect(x: topPanel.frame.maxX + 12, y: top + 4,
                                  width: max(0, view.bounds.width - topPanel.frame.maxX - side - 12), height: 20)
        subtitleLabel.frame = CGRect(x: titleLabel.frame.minX, y: titleLabel.frame.maxY,
                                     width: titleLabel.frame.width, height: 17)

        let bottom = max(8, safe.bottom + 6)
        let height: CGFloat = presentationMode == .fullscreen ? 86 : 76
        transportPanel.frame = CGRect(x: side, y: view.bounds.height - bottom - height,
                                      width: view.bounds.width - side * 2, height: height)
        transportPanel.updateCornerRadius()

        let width = transportPanel.bounds.width
        // 时长可能带小时(如 "-2:43:00"),48pt 会截断显示省略号;加宽到 64pt 容纳 "H:MM:SS" 完整值
        elapsedLabel.frame = CGRect(x: 12, y: 5, width: 64, height: 22)
        remainingLabel.frame = CGRect(x: width - 76, y: 5, width: 64, height: 22)
        progressSlider.frame = CGRect(x: 80, y: 4, width: max(0, width - 160), height: 24)
        let buttonY: CGFloat = 29
        let buttonHeight = height - buttonY
        let buttonWidth = width / 5
        [routePicker, backwardButton, playButton, forwardButton, nextButton].enumerated().forEach { index, button in
            button.frame = CGRect(x: CGFloat(index) * buttonWidth, y: buttonY,
                                  width: buttonWidth, height: buttonHeight)
        }

        errorLabel.frame = CGRect(x: 24, y: view.bounds.midY - 38, width: view.bounds.width - 48, height: 42)
        retryButton.frame = CGRect(x: view.bounds.midX - 38, y: view.bounds.midY + 10, width: 76, height: 34)
    }

    private func showLoading(tip: String = "正在获取播放信息") {
        errorView.isHidden = true
        loadingTipLabel.text = tip
        loadingStack.isHidden = false
        loadingIndicator.startAnimating()
        startSpeedMonitor()
        view.bringSubviewToFront(loadingStack)
        view.setNeedsLayout()
        if presentationMode == .fullscreen {
            setControlsVisible(false, animated: false)
        }
    }

    private func stopLoadingOverlay() {
        stopSpeedMonitor()
        loadingIndicator.stopAnimating()
        loadingStack.isHidden = true
    }

    private func startSpeedMonitor() {
        lastRxBytes = Self.currentInterfaceRxBytes()
        loadingSpeedLabel.text = "0K/s"
        speedTimer?.invalidate()
        speedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Self.currentInterfaceRxBytes()
            let delta = now >= self.lastRxBytes ? (now - self.lastRxBytes) : 0
            self.lastRxBytes = now
            self.loadingSpeedLabel.text = Self.formatSpeed(bytesPerSec: delta)
        }
    }

    private func stopSpeedMonitor() {
        speedTimer?.invalidate()
        speedTimer = nil
    }

    /// 统计当前设备非回环网卡的累计接收字节数，用于计算实时加载网速（对齐影视仓 `39K/s` / `1.2M/s` 显示）。
    private static func currentInterfaceRxBytes() -> UInt64 {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return 0 }
        defer { freeifaddrs(ifaddr) }
        var total: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let data = cur.pointee.ifa_data {
                let netData = data.assumingMemoryBound(to: if_data.self).pointee
                total &+= UInt64(netData.ifi_ibytes)
            }
            ptr = cur.pointee.ifa_next
        }
        return total
    }

    private static func formatSpeed(bytesPerSec: UInt64) -> String {
        let kb = Double(bytesPerSec) / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1fM/s", kb / 1024.0)
        }
        return String(format: "%.0fK/s", kb)
    }

    private func showError(_ message: String) {
        stopLoadingOverlay()
        errorLabel.text = message
        retryButton.isHidden = retryAction == nil
        errorView.isHidden = false
        view.bringSubviewToFront(errorView)
    }

    /// 引擎失败通用兜底:IJK 的 ffmpeg 未编入 crypto 协议,AES-128 HLS 段会按 crypto+https:// 打开而失败;
    /// AVPlayer/VLC 原生支持 AES-128 HLS。当前引擎播 m3u8 失败时,换一个能播的引擎重试一次,不特判任何源。
    /// 有自定义 header 时退 VLC(AVPlayer 无法携带,见 ensureEngineForHeaders),无 header 退系统播放器。
    private func handleEngineFailure() {
        guard let url = pendingURL, !engineFallbackUsed else {
            showError("播放失败，请检查线路或切换播放器内核")
            return
        }
        let path = url.pathExtension.lowercased()
        let isHLS = path == "m3u8" || path == "m3u" || url.absoluteString.contains(".m3u8")
        guard isHLS else {
            showError("播放失败，请检查线路或切换播放器内核")
            return
        }
        let target: PlaybackEngine
        if engine is IJKPlaybackEngine {
            target = currentHeaders.isEmpty ? SystemPlaybackEngine() : VLCPlaybackEngine()
        } else if engine is SystemPlaybackEngine {
            target = VLCPlaybackEngine()
        } else {
            // VLC 已是最全的兜底,不再换
            showError("播放失败，请检查线路或切换播放器内核")
            return
        }
        engineFallbackUsed = true
        pictureInPictureController?.stopPictureInPicture()
        pictureInPictureController = nil
        pictureInPictureObservation = nil
        engine.stop()
        engine.view.removeFromSuperview()
        engine = target
        setupEngine()
        showLoading()
        engine.load(url: url, headers: currentHeaders)
        engine.play()
    }

    private func startProgressUpdates() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateProgress()
        }
        updateProgress()
    }

    private func updateProgress() {
        guard !isScrubbing else { return }
        let duration = engine.duration
        let current = engine.currentTime
        let seekable = duration > 0
        progressSlider.isEnabled = seekable
        progressSlider.value = seekable ? Float(min(1, current / duration)) : 0
        elapsedLabel.text = formatTime(current)
        remainingLabel.text = seekable ? "−\(formatTime(max(0, duration - current)))" : "--:--"
        onProgress?(current)
        updateControlState()
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = total / 3600
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func updateControlState() {
        playButton.setImage(UIImage(systemName: engine.isPlaying ? "pause.fill" : "play.fill"), for: .normal)
        pipButton.isEnabled = pictureInPictureController?.isPictureInPicturePossible == true
        pipButton.alpha = pipButton.isEnabled ? 1 : 0.42
    }

    private func setControlsVisible(_ visible: Bool, animated: Bool) {
        hideControlsWorkItem?.cancel()
        controlsVisible = visible
        controlsView.isUserInteractionEnabled = visible
        let changes: () -> Void = { [weak self] in self?.controlsView.alpha = visible ? 1 : 0 }
        animated
            ? UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState], animations: changes)
            : changes()
        if visible { scheduleControlsHide() }
    }

    private func scheduleControlsHide() {
        hideControlsWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.setControlsVisible(false, animated: true) }
        hideControlsWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    @objc private func toggleControls() {
        if presentationMode == .embedded {
            onToggleFullscreen?()
            return
        }
        setControlsVisible(!controlsVisible, animated: true)
    }
    @objc private func togglePlayback() {
        LogManager.action(String(describing: Self.self), "播放/暂停: \(engine.isPlaying ? "暂停" : "播放")")
        guard pendingURL != nil else {
            onPlayRequested?()
            return
        }
        engine.isPlaying ? engine.pause() : engine.play()
        updateControlState()
        scheduleControlsHide()
    }
    @objc private func skipBackward() { engine.seek(to: engine.currentTime - 15); scheduleControlsHide() }
    @objc private func skipForward() { engine.seek(to: engine.currentTime + 15); scheduleControlsHide() }
    @objc private func nextEpisode() {
        LogManager.action(String(describing: Self.self), "下一集")
        onNextEpisode?(); scheduleControlsHide()
    }
    @objc private func toggleFullscreen() { onToggleFullscreen?() }
    @objc private func retry() {
        retryAction?()
    }
    @objc private func scrubbingBegan() { isScrubbing = true; hideControlsWorkItem?.cancel() }
    @objc private func scrubbingChanged() {
        let target = engine.duration * Double(progressSlider.value)
        elapsedLabel.text = formatTime(target)
        remainingLabel.text = "−\(formatTime(max(0, engine.duration - target)))"
    }
    @objc private func scrubbingEnded() {
        isScrubbing = false
        engine.seek(to: engine.duration * Double(progressSlider.value))
        scheduleControlsHide()
    }
    @objc private func togglePictureInPicture() {
        guard let controller = pictureInPictureController, controller.isPictureInPicturePossible else { return }
        LogManager.action(String(describing: Self.self), "画中画: \(controller.isPictureInPictureActive ? "关闭" : "开启")")
        controller.isPictureInPictureActive ? controller.stopPictureInPicture() : controller.startPictureInPicture()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        setControlsVisible(false, animated: true)
    }
}

final class VodPlayerFullscreenHostViewController: UIViewController {
    private let playerViewController: VodPlayerViewController
    private let returnOrientation: UIInterfaceOrientation
    private let sourceFrame: CGRect
    private let targetFrameProvider: () -> CGRect
    private var didAnimateIn = false
    var onReturn: ((VodPlayerViewController) -> Void)?

    init(
        playerViewController: VodPlayerViewController,
        returnOrientation: UIInterfaceOrientation,
        sourceFrame: CGRect,
        targetFrameProvider: @escaping () -> CGRect
    ) {
        self.playerViewController = playerViewController
        self.returnOrientation = returnOrientation
        self.sourceFrame = sourceFrame
        self.targetFrameProvider = targetFrameProvider
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }

    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        returnOrientation.isLandscape ? .landscape : .portrait
    }
    override var shouldAutorotate: Bool { false }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .clear
        addChild(playerViewController)
        playerViewController.view.frame = sourceFrame
        playerViewController.view.autoresizingMask = []
        view.addSubview(playerViewController.view)
        playerViewController.didMove(toParent: self)
        playerViewController.setPresentationMode(.fullscreen)
        playerViewController.onToggleFullscreen = { [weak self] in self?.exitFullscreen() }
    }

    override func viewDidAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidAppear(animated)
        // 模态 overFullScreen 呈现后强制重估状态栏外观(否则部分机型/iPad 上 prefersStatusBarHidden 不生效)。
        setNeedsStatusBarAppearanceUpdate()
        guard !didAnimateIn else { return }
        didAnimateIn = true
        animateIntoFullscreen()
    }

    private func animateIntoFullscreen() {
        let playerView = playerViewController.view!
        let rotatesToLandscape = !returnOrientation.isLandscape
        let targetBounds = rotatesToLandscape
            ? CGRect(origin: .zero, size: CGSize(width: view.bounds.height, height: view.bounds.width))
            : view.bounds
        UIView.animate(
            withDuration: 0.42,
            delay: 0,
            usingSpringWithDamping: 0.9,
            initialSpringVelocity: 0.25,
            options: [.beginFromCurrentState, .curveEaseInOut]
        ) {
            self.view.backgroundColor = .black
            playerView.bounds = targetBounds
            playerView.center = CGPoint(x: self.view.bounds.midX, y: self.view.bounds.midY)
            playerView.transform = rotatesToLandscape ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            playerView.layoutIfNeeded()
        }
    }

    private func exitFullscreen() {
        LogManager.action(String(describing: Self.self), "退出全屏")
        let targetFrame = targetFrameProvider()
        let playerView = playerViewController.view!
        playerViewController.setPresentationMode(.embedded)
        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseInOut]
        ) {
            self.view.backgroundColor = .clear
            playerView.transform = .identity
            playerView.frame = targetFrame
            playerView.layoutIfNeeded()
        } completion: { [weak self] _ in
            guard let self else { return }
            self.playerViewController.willMove(toParent: nil)
            self.playerViewController.view.removeFromSuperview()
            self.playerViewController.removeFromParent()
            self.dismiss(animated: false) {
                self.onReturn?(self.playerViewController)
            }
        }
    }
}
