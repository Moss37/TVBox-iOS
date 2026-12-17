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
    var onPrevEpisode: (() -> Void)?
    var onNextEpisode: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onReplay: (() -> Void)?
    var onSelectEpisode: ((Int) -> Void)?
    var onSelectParse: ((Int) -> Void)?

    private let isLive: Bool
    private var currentEngineType: PlayerEngine
    private var engine: PlaybackEngine

    // ── 手势与全屏影视仓风格控制层 ──
    private let interactionView = UIView()
    private let controlsView = UIView()

    // 顶部信息栏（左上：剧名+分辨率，右上：时钟+网速）
    private let topBarContainer = UIView()
    private let titleLabel = UILabel()
    private let resolutionLabel = UILabel()
    private let clockLabel = UILabel()
    private let topSpeedLabel = UILabel()

    // 屏幕中央暂停/进度胶囊（确认键暂停样式：空心圆播放/暂停图标 + 01:01 / 45:33）
    private let centerPauseCard = UIButton(type: .custom)
    private let centerPauseIcon = UIImageView()
    private let centerPauseTimeLabel = UILabel()

    // 底部两行功能条 + 进度条（完全对齐影视仓）
    private let bottomPanel = UIView()
    private let actionScroll = UIScrollView()
    private let actionStack = UIStackView()
    private let parseScroll = UIScrollView()
    private let parseStack = UIStackView()
    private let progressSlider = UISlider()
    private let elapsedLabel = UILabel()
    private let totalLabel = UILabel()

    // 底部功能按钮引用（用于动态刷新文字状态）
    private let nextBtn = VodControlTileButton(title: "下集", highlighted: true)
    private let prevBtn = VodControlTileButton(title: "上集")
    private let refreshBtn = VodControlTileButton(title: "刷新")
    private let replayBtn = VodControlTileButton(title: "重播")
    private let episodesBtn = VodControlTileButton(title: "选集")
    private let speedBtn = VodControlTileButton(title: "x1.0")
    private let engineBtn = VodControlTileButton(title: "系统")
    private let decodeBtn = VodControlTileButton(title: "硬解")
    private let danmakuBtn = VodControlTileButton(title: "弹幕开")
    private let danmakuSettingsBtn = VodControlTileButton(title: "弹幕设置")
    private let introBtn = VodControlTileButton(title: "片头00:00")
    private let outroBtn = VodControlTileButton(title: "片尾00:00")
    private let scaleBtn = VodControlTileButton(title: "默认")
    private let exitFullBtn = VodControlTileButton(title: "退出全屏")

    // 全屏选集浮层
    private let episodePickerOverlay = UIView()
    private let episodePickerGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 8
        l.minimumLineSpacing = 8
        l.sectionInset = UIEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(FullscreenEpisodeCell.self, forCellWithReuseIdentifier: "ep")
        return cv
    }()
    private let episodePickerTitle = UILabel()

    // 播放区 Loading（居中白色大菊花 + 提示文案 + 实时网速）
    private let danmakuView = DanmakuOverlayView()
    private var danmakuTask: Task<Void, Never>?
    private var dashResolveTask: Task<Void, Never>?
    private var pendingAudioSlaveURL: URL?
    private let loadingStack = UIStackView()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private let loadingTipLabel = UILabel()
    private let loadingSpeedLabel = UILabel()

    // 错误提示层
    private let errorView = UIView()
    private let errorIconView = UIImageView()
    private let errorLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let errorExitButton = UIButton(type: .system)
    private let errorBackButton = UIButton(type: .system)

    // 播放状态与数据上下文
    private var pictureInPictureController: AVPictureInPictureController?
    private var pictureInPictureObservation: NSKeyValueObservation?
    private var progressTimer: Timer?
    private var speedTimer: Timer?
    private var lastRxBytes: UInt64 = 0
    private var currentSpeedText: String = "0K/s"
    private var hideControlsWorkItem: DispatchWorkItem?
    private var pendingURL: URL?
    private var retryAction: (() -> Void)?
    private var pendingResumeTime: Double = 0
    private var engineFallbackUsed = false
    private var currentHeaders: [String: String] = [:]
    private var controlsVisible = false
    private var isScrubbing = false
    private var lastObservedTime: Double = -1
    private var stallTickCount = 0
    private var userPaused = false
    private var hasNextEp = false
    private var hasPrevEp = false
    private var episodeTitles: [String] = []
    private var selectedEpisodeIndex: Int = 0
    private var parseNames: [String] = []
    private var selectedParseIndex: Int = 0

    // 播放参数状态（真实生效）
    private let rateOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    private var rateIndex: Int = 2 // 1.0
    private let scaleOptions: [String] = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
    private var scaleIndex: Int = 0
    private var hardwareDecode: Bool = true
    private var introSkipSec: Double = 0
    private var outroSkipSec: Double = 0
    private var didAutoSkipOutro = false

    private(set) var presentationMode: PresentationMode = .embedded
    var currentTime: Double { engine.currentTime }
    var hasLoadedMedia: Bool { pendingURL != nil }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard presentationMode == .fullscreen else { return nil }
        return [
            UIKeyCommand(input: " ", modifierFlags: [], action: #selector(handleConfirmPauseKey)),
            UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleConfirmPauseKey)),
            UIKeyCommand(input: "m", modifierFlags: [], action: #selector(handleMenuKey)),
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(skipBackward)),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(skipForward)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscapeKey)),
        ]
    }

    init(isLive: Bool = false) {
        self.isLive = isLive
        var selected = PlayerEngine(rawValue: UserDefaults.standard.integer(forKey: isLive ? HawkConfig.PLAY_TYPE_LIVE : HawkConfig.PLAY_TYPE_VOD)) ?? .system
        if isLive && selected == .system { selected = .vlc }
        self.currentEngineType = selected
        self.engine = Self.makeEngine(selected)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func makeEngine(_ type: PlayerEngine) -> PlaybackEngine {
        switch type {
        case .system: return SystemPlaybackEngine()
        case .vlc: return VLCPlaybackEngine()
        case .ijk: return IJKPlaybackEngine()
        }
    }

    private static func engineDisplayName(_ type: PlayerEngine) -> String {
        switch type {
        case .system: return "系统"
        case .vlc: return "VLC"
        case .ijk: return "IJK"
        }
    }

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
        danmakuView.frame = view.bounds
        layoutControls()
        let stackSize = loadingStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        loadingStack.frame = CGRect(
            x: (view.bounds.width - max(180, stackSize.width)) / 2,
            y: (view.bounds.height - stackSize.height) / 2,
            width: max(180, stackSize.width),
            height: stackSize.height
        )
        errorView.frame = view.bounds
        episodePickerOverlay.frame = view.bounds
        layoutEpisodePicker()
    }

    // MARK: - Public API

    func configureContext(
        episodes: [String],
        selectedEpisodeIndex: Int,
        parses: [String],
        selectedParseIndex: Int
    ) {
        loadViewIfNeeded()
        self.episodeTitles = episodes
        self.selectedEpisodeIndex = selectedEpisodeIndex
        self.hasPrevEp = selectedEpisodeIndex > 0
        self.hasNextEp = selectedEpisodeIndex + 1 < episodes.count
        self.parseNames = parses
        self.selectedParseIndex = selectedParseIndex
        prevBtn.isEnabled = hasPrevEp
        prevBtn.alpha = hasPrevEp ? 1 : 0.45
        nextBtn.isEnabled = hasNextEp
        nextBtn.alpha = hasNextEp ? 1 : 0.45
        rebuildParseRow()
        episodePickerGrid.reloadData()
    }

    func load(url: URL, title: String, subtitle: String, resumeAt seconds: Double = 0, hasNextEpisode: Bool = false, headers: [String: String] = [:], danmakuURL: URL? = nil) {
        loadViewIfNeeded()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        engineFallbackUsed = false
        didAutoSkipOutro = false
        userPaused = false
        loadDanmaku(url: danmakuURL, headers: headers)

        let lower = url.absoluteString.lowercased()
        let isDash = url.pathExtension.lowercased() == "mpd" || lower.contains(".mpd") || lower.contains("type=mpd")

        pendingResumeTime = max(seconds, introSkipSec)
        lastObservedTime = -1
        stallTickCount = 0
        hasNextEp = hasNextEpisode
        nextBtn.isEnabled = hasNextEp
        nextBtn.alpha = hasNextEp ? 1 : 0.45
        titleLabel.text = subtitle.isEmpty ? title : "\(title) \(subtitle)"
        resolutionLabel.text = ""
        showLoading(tip: "正在缓冲…")

        if isDash {
            if !(engine is VLCPlaybackEngine) {
                switchEngine(to: .vlc, reloadCurrent: false)
            }
            currentHeaders = headers
            pendingURL = url
            retryAction = { [weak self] in
                guard let self else { return }
                self.load(url: url, title: title, subtitle: subtitle, resumeAt: self.pendingResumeTime, hasNextEpisode: hasNextEpisode, headers: headers, danmakuURL: danmakuURL)
            }
            dashResolveTask = Task { [weak self] in
                guard let self else { return }
                let tracks = await LocalMediaStreamProxy.shared.resolveDashTracks(from: url, headers: headers)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let tracks else {
                        self.showErrorMessage("播放失败，请检查线路或切换播放器内核", retry: self.retryAction)
                        return
                    }
                    self.pendingURL = tracks.video
                    self.pendingAudioSlaveURL = tracks.audio
                    self.currentHeaders = [:]
                    self.applyEngineSettings()
                    if let vlc = self.engine as? VLCPlaybackEngine {
                        vlc.load(url: tracks.video, headers: [:], audioSlaveURL: tracks.audio)
                    } else {
                        self.engine.load(url: tracks.video, headers: [:])
                    }
                    self.engine.play()
                }
            }
            return
        }

        let resolved = LocalMediaStreamProxy.shared.proxiedURLIfNeeded(for: url, headers: headers)
        let playURL = resolved.url
        let playHeaders = resolved.headers
        currentHeaders = playHeaders
        ensureEngineForStream(url: playURL, headers: playHeaders)
        pendingURL = playURL

        let reqHeaders = playHeaders
        retryAction = { [weak self] in
            guard let self, let url = self.pendingURL else { return }
            self.showLoading(tip: "正在缓冲…")
            self.engine.load(url: url, headers: reqHeaders)
            self.engine.play()
        }
        applyEngineSettings()
        engine.load(url: playURL, headers: playHeaders)
        engine.play()
    }

    func setPresentationMode(_ mode: PresentationMode) {
        presentationMode = mode
        loadViewIfNeeded()
        // 对齐影视仓：详情页小窗预览态不显示播放控制条，点击小窗直接进入全屏；全屏态才展示完整控制条
        controlsView.isHidden = mode == .embedded
        episodePickerOverlay.isHidden = true
        errorBackButton.isHidden = mode == .embedded
        errorExitButton.isHidden = mode == .embedded
        if mode == .fullscreen {
            startSpeedMonitor()
            becomeFirstResponder()
            setControlsVisible(false, animated: false)
            updateCenterPauseCardVisibility()
        } else {
            hideControlsWorkItem?.cancel()
            controlsVisible = false
            controlsView.alpha = 0
            controlsView.isUserInteractionEnabled = false
            centerPauseCard.isHidden = true
            if loadingStack.isHidden { stopSpeedMonitor() }
        }
        view.setNeedsLayout()
    }

    func pause() {
        userPaused = true
        engine.pause()
        updateControlState()
    }

    func reset() {
        hideControlsWorkItem?.cancel()
        progressTimer?.invalidate()
        progressTimer = nil
        danmakuTask?.cancel()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        danmakuView.reset()
        stopLoadingOverlay()
        errorView.isHidden = true
        episodePickerOverlay.isHidden = true
        pendingURL = nil
        pendingResumeTime = 0
        retryAction = nil
        userPaused = false
        engine.stop()
        progressSlider.value = 0
        elapsedLabel.text = "00:00"
        totalLabel.text = "00:00"
        centerPauseTimeLabel.text = "00:00 / 00:00"
        updateControlState()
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
        danmakuTask?.cancel()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        danmakuView.reset()
        stopSpeedMonitor()
        pictureInPictureController?.stopPictureInPicture()
        engine.stop()
    }

    #if DEBUG
    /// 模拟器预览验证辅助：直接展示影视仓全屏控制面板与暂停胶囊样式。
    func previewShowFullscreenMenuAndPause(elapsed: Double = 61, total: Double = 2733, resolution: String = "[ 1920 X 800 ]") {
        loadViewIfNeeded()
        danmakuTask?.cancel()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        danmakuView.reset()
        stopLoadingOverlay()
        userPaused = true
        resolutionLabel.text = resolution
        elapsedLabel.text = formatTime(elapsed)
        totalLabel.text = formatTime(total)
        progressSlider.value = total > 0 ? Float(elapsed / total) : 0
        centerPauseTimeLabel.text = "\(formatTime(elapsed)) / \(formatTime(total))"
        centerPauseIcon.image = UIImage(systemName: "play.circle")
        updateClockAndSpeedLabels()
        setControlsVisible(true, animated: false)
        hideControlsWorkItem?.cancel()
        centerPauseCard.isHidden = false
    }
    #endif

    // MARK: - Engine Management

    private func ensureEngineForStream(url: URL, headers: [String: String]) {
        let lower = url.absoluteString.lowercased()
        let isDash = url.pathExtension.lowercased() == "mpd" || lower.contains(".mpd") || lower.contains("type=mpd")
        if isDash {
            // MPEG-DASH (如 B 站音视频分离 mpd) 由 VLC 原生合流支持最好，AVPlayer 与默认 IJK 均不支持
            if !(engine is VLCPlaybackEngine) {
                switchEngine(to: .vlc, reloadCurrent: false)
            }
            return
        }
        guard !headers.isEmpty else { return }
        let hasCookie = headers.keys.contains { $0.caseInsensitiveCompare("Cookie") == .orderedSame }
        if hasCookie {
            // 夸克/UC 等网盘流必须携带 Cookie（Video-Auth/__puus），AVPlayer 忽略 Cookie、libvlc 3.x 不支持 :http-cookie，
            // 统一交由 IJK(ffmpeg) 完整透传 Cookie + Referer + User-Agent。
            if !(engine is IJKPlaybackEngine) {
                switchEngine(to: .ijk, reloadCurrent: false)
            }
        } else if engine is SystemPlaybackEngine {
            switchEngine(to: .vlc, reloadCurrent: false)
        }
    }

    private func switchEngine(to targetType: PlayerEngine, reloadCurrent: Bool) {
        let resume = max(engine.currentTime, pendingResumeTime)
        pictureInPictureController?.stopPictureInPicture()
        pictureInPictureController = nil
        pictureInPictureObservation = nil
        engine.stop()
        engine.view.removeFromSuperview()
        currentEngineType = targetType
        engine = Self.makeEngine(targetType)
        engineBtn.setTitle(Self.engineDisplayName(targetType), for: .normal)
        setupEngine()
        applyEngineSettings()
        if reloadCurrent, let url = pendingURL {
            pendingResumeTime = resume
            showLoading(tip: "正在切换内核…")
            engine.load(url: url, headers: currentHeaders)
            engine.play()
        }
    }

    private func applyEngineSettings() {
        engine.playbackRate = rateOptions[rateIndex]
        engine.hardwareDecode = hardwareDecode
        let scale = scaleOptions[scaleIndex]
        engine.aspectRatio = (scale == "默认") ? nil : scale
        speedBtn.setTitle(String(format: "x%.2g", rateOptions[rateIndex]), for: .normal)
        engineBtn.setTitle(Self.engineDisplayName(currentEngineType), for: .normal)
        decodeBtn.setTitle(hardwareDecode ? "硬解" : "软解", for: .normal)
        danmakuBtn.setTitle(DanmakuConfig.isEnabled ? "弹幕开" : "弹幕关", for: .normal)
        danmakuView.isDanmakuEnabled = DanmakuConfig.isEnabled
        danmakuView.playbackRate = rateOptions[rateIndex]
        danmakuView.applyStyleConfig()
        scaleBtn.setTitle(scale, for: .normal)
    }

    private func setupEngine() {
        engine.view.frame = view.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(engine.view, at: 0)
        engine.onReady = { [weak self] in
            guard let self else { return }
            if self.pendingResumeTime > 0 {
                self.engine.seek(to: self.pendingResumeTime)
                self.pendingResumeTime = 0
            }
            self.stopLoadingOverlay()
            self.errorView.isHidden = true
            self.applyEngineSettings()
            if !self.userPaused {
                self.engine.play()
            }
            self.startProgressUpdates()
            self.updateControlState()
        }
        engine.onFailure = { [weak self] in self?.handleEngineFailure() }
        engine.onBufferingChanged = { [weak self] buffering in
            guard let self else { return }
            if buffering {
                guard !self.userPaused, self.errorView.isHidden else { return }
                self.showLoading(tip: "正在缓冲…")
            } else if self.errorView.isHidden {
                self.stallTickCount = 0
                self.stopLoadingOverlay()
            }
        }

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

    // MARK: - Controls Setup（对照影视仓全屏控制与暂停样式）

    private func setupControls() {
        interactionView.backgroundColor = .clear
        interactionView.frame = view.bounds
        interactionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(interactionView)

        controlsView.backgroundColor = .clear
        controlsView.alpha = 0
        controlsView.isUserInteractionEnabled = false
        view.addSubview(controlsView)

        // 1. 顶部信息栏
        topBarContainer.backgroundColor = .clear
        controlsView.addSubview(topBarContainer)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        topBarContainer.addSubview(titleLabel)

        resolutionLabel.textColor = UIColor.white.withAlphaComponent(0.9)
        resolutionLabel.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .regular)
        topBarContainer.addSubview(resolutionLabel)

        clockLabel.textColor = .white
        clockLabel.font = .monospacedDigitSystemFont(ofSize: 15.5, weight: .medium)
        clockLabel.textAlignment = .right
        topBarContainer.addSubview(clockLabel)

        topSpeedLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        topSpeedLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        topSpeedLabel.textAlignment = .right
        topBarContainer.addSubview(topSpeedLabel)

        // 2. 屏幕正中央暂停/进度胶囊（即使收起底部菜单，暂停态也独立显示！）
        centerPauseCard.backgroundColor = UIColor.black.withAlphaComponent(0.52)
        centerPauseCard.layer.cornerRadius = 10
        centerPauseCard.clipsToBounds = true
        centerPauseCard.isHidden = true
        centerPauseCard.addTarget(self, action: #selector(togglePlayback), for: .touchUpInside)
        view.addSubview(centerPauseCard)

        let iconCfg = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        centerPauseIcon.image = UIImage(systemName: "play.circle", withConfiguration: iconCfg)
        centerPauseIcon.tintColor = .white
        centerPauseIcon.contentMode = .scaleAspectFit
        centerPauseIcon.isUserInteractionEnabled = false
        centerPauseCard.addSubview(centerPauseIcon)

        centerPauseTimeLabel.text = "00:00 / 00:00"
        centerPauseTimeLabel.textColor = .white
        centerPauseTimeLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        centerPauseTimeLabel.isUserInteractionEnabled = false
        centerPauseCard.addSubview(centerPauseTimeLabel)

        // 3. 底部控制面板（半透明黑底 + 2行横滑按钮 + 蓝色进度条）
        bottomPanel.backgroundColor = UIColor.black.withAlphaComponent(0.76)
        controlsView.addSubview(bottomPanel)

        actionScroll.showsHorizontalScrollIndicator = false
        actionStack.axis = .horizontal
        actionStack.spacing = 6
        actionStack.alignment = .fill
        actionScroll.addSubview(actionStack)
        bottomPanel.addSubview(actionScroll)

        nextBtn.addTarget(self, action: #selector(nextEpisode), for: .touchUpInside)
        prevBtn.addTarget(self, action: #selector(prevEpisode), for: .touchUpInside)
        refreshBtn.addTarget(self, action: #selector(refreshEpisode), for: .touchUpInside)
        replayBtn.addTarget(self, action: #selector(replayEpisode), for: .touchUpInside)
        episodesBtn.addTarget(self, action: #selector(openEpisodePicker), for: .touchUpInside)
        speedBtn.addTarget(self, action: #selector(cyclePlaybackRate), for: .touchUpInside)
        engineBtn.addTarget(self, action: #selector(cyclePlayerEngine), for: .touchUpInside)
        decodeBtn.addTarget(self, action: #selector(toggleHardwareDecode), for: .touchUpInside)
        danmakuBtn.addTarget(self, action: #selector(toggleDanmaku), for: .touchUpInside)
        danmakuSettingsBtn.addTarget(self, action: #selector(openDanmakuSettings), for: .touchUpInside)
        introBtn.addTarget(self, action: #selector(toggleIntroSkip), for: .touchUpInside)
        outroBtn.addTarget(self, action: #selector(toggleOutroSkip), for: .touchUpInside)
        scaleBtn.addTarget(self, action: #selector(cycleAspectRatio), for: .touchUpInside)
        exitFullBtn.addTarget(self, action: #selector(toggleFullscreen), for: .touchUpInside)

        [nextBtn, prevBtn, refreshBtn, replayBtn, episodesBtn, speedBtn,
         engineBtn, decodeBtn, danmakuBtn, danmakuSettingsBtn, introBtn, outroBtn, scaleBtn, exitFullBtn].forEach {
            actionStack.addArrangedSubview($0)
        }

        parseScroll.showsHorizontalScrollIndicator = false
        parseStack.axis = .horizontal
        parseStack.spacing = 6
        parseStack.alignment = .fill
        parseScroll.addSubview(parseStack)
        bottomPanel.addSubview(parseScroll)

        progressSlider.minimumTrackTintColor = UIColor(hex: "1E88E5")
        progressSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.28)
        progressSlider.thumbTintColor = UIColor(hex: "1E88E5")
        progressSlider.addTarget(self, action: #selector(scrubbingBegan), for: .touchDown)
        progressSlider.addTarget(self, action: #selector(scrubbingChanged), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(scrubbingEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        bottomPanel.addSubview(progressSlider)

        elapsedLabel.text = "00:00"
        elapsedLabel.textColor = .white
        elapsedLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        bottomPanel.addSubview(elapsedLabel)

        totalLabel.text = "00:00"
        totalLabel.textColor = .white
        totalLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        totalLabel.textAlignment = .right
        bottomPanel.addSubview(totalLabel)

        // 弹幕层：盖在视频画面上、控制栏之下，不拦截手势
        view.insertSubview(danmakuView, belowSubview: controlsView)

        // 4. 全屏选集浮层
        episodePickerOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.86)
        episodePickerOverlay.isHidden = true
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(closeEpisodePicker))
        dismissTap.cancelsTouchesInView = false
        episodePickerOverlay.addGestureRecognizer(dismissTap)
        view.addSubview(episodePickerOverlay)

        episodePickerTitle.text = "选集"
        episodePickerTitle.textColor = .white
        episodePickerTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        episodePickerOverlay.addSubview(episodePickerTitle)

        episodePickerGrid.dataSource = self
        episodePickerGrid.delegate = self
        episodePickerOverlay.addSubview(episodePickerGrid)

        // 5. Loading 层（白色大菊花 + 提示文案 + 实时网速）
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

        // 6. 错误层
        errorView.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        errorView.isHidden = true
        let errorTap = UITapGestureRecognizer(target: self, action: #selector(handleErrorViewTap))
        errorTap.cancelsTouchesInView = false
        errorView.addGestureRecognizer(errorTap)
        view.addSubview(errorView)

        let backCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        errorBackButton.setImage(UIImage(systemName: "chevron.left", withConfiguration: backCfg), for: .normal)
        errorBackButton.tintColor = .white
        errorBackButton.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        errorBackButton.layer.cornerRadius = 18
        errorBackButton.clipsToBounds = true
        errorBackButton.isHidden = true
        errorBackButton.addTarget(self, action: #selector(toggleFullscreen), for: .touchUpInside)
        errorView.addSubview(errorBackButton)

        let warnCfg = UIImage.SymbolConfiguration(pointSize: 28, weight: .light)
        errorIconView.image = UIImage(systemName: "exclamationmark.triangle", withConfiguration: warnCfg)
        errorIconView.tintColor = UIColor.white.withAlphaComponent(0.9)
        errorIconView.contentMode = .scaleAspectFit
        errorView.addSubview(errorIconView)

        errorLabel.textColor = .white
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 3
        errorLabel.font = .systemFont(ofSize: 14)
        errorView.addSubview(errorLabel)
        retryButton.setTitle("重试", for: .normal)
        retryButton.setTitleColor(.white, for: .normal)
        retryButton.backgroundColor = UIColor(hex: "007AFF")
        retryButton.layer.cornerRadius = 6
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        errorView.addSubview(retryButton)

        errorExitButton.setTitle("退出全屏", for: .normal)
        errorExitButton.setTitleColor(.white, for: .normal)
        errorExitButton.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        errorExitButton.layer.cornerRadius = 6
        errorExitButton.isHidden = true
        errorExitButton.addTarget(self, action: #selector(toggleFullscreen), for: .touchUpInside)
        errorView.addSubview(errorExitButton)

        applyEngineSettings()
        updateControlState()
    }

    private func setupGestures() {
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.cancelsTouchesInView = false
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        singleTap.require(toFail: doubleTap)
        interactionView.addGestureRecognizer(singleTap)
        interactionView.addGestureRecognizer(doubleTap)
    }

    private func rebuildParseRow() {
        parseStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (idx, name) in parseNames.enumerated() {
            let btn = VodControlTileButton(title: name, isParseSelected: idx == selectedParseIndex)
            btn.tag = idx
            btn.addTarget(self, action: #selector(parseButtonTapped(_:)), for: .touchUpInside)
            parseStack.addArrangedSubview(btn)
        }
        parseScroll.isHidden = parseNames.isEmpty
        view.setNeedsLayout()
    }

    private func layoutControls() {
        let safe = view.safeAreaInsets
        let side = max(16, safe.left + 8)
        let rightSide = max(16, safe.right + 8)
        let top = max(10, safe.top + 6)
        let W = view.bounds.width
        let H = view.bounds.height

        // 顶部栏
        topBarContainer.frame = CGRect(x: 0, y: top, width: W, height: 48)
        let clockW: CGFloat = 110
        titleLabel.frame = CGRect(x: side, y: 0, width: max(120, W - side - rightSide - clockW - 12), height: 22)
        resolutionLabel.frame = CGRect(x: side, y: 23, width: titleLabel.frame.width, height: 18)
        clockLabel.frame = CGRect(x: W - rightSide - clockW, y: 0, width: clockW, height: 22)
        topSpeedLabel.frame = CGRect(x: W - rightSide - clockW, y: 23, width: clockW, height: 18)

        // 中央暂停/进度胶囊
        let timeW = (centerPauseTimeLabel.text as NSString?)?.size(withAttributes: [.font: centerPauseTimeLabel.font!]).width ?? 100
        let cardW = max(168, 20 + 26 + 10 + ceil(timeW) + 20)
        let cardH: CGFloat = 54
        centerPauseCard.frame = CGRect(x: (W - cardW) / 2, y: (H - cardH) / 2, width: cardW, height: cardH)
        centerPauseIcon.frame = CGRect(x: 18, y: (cardH - 26) / 2, width: 26, height: 26)
        centerPauseTimeLabel.frame = CGRect(x: centerPauseIcon.frame.maxX + 10, y: 0, width: cardW - centerPauseIcon.frame.maxX - 24, height: cardH)

        // 底部面板
        let hasParses = !parseNames.isEmpty
        let rowH: CGFloat = 32
        let sliderRowH: CGFloat = 28
        let bottomPad = max(8, safe.bottom + 4)
        let panelH: CGFloat = 10 + rowH + (hasParses ? (6 + rowH) : 0) + 8 + sliderRowH + bottomPad
        bottomPanel.frame = CGRect(x: 0, y: H - panelH, width: W, height: panelH)

        var y: CGFloat = 10
        actionScroll.frame = CGRect(x: side, y: y, width: W - side - rightSide, height: rowH)
        let actionSize = actionStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        actionStack.frame = CGRect(x: 0, y: 0, width: actionSize.width, height: rowH)
        actionScroll.contentSize = CGSize(width: actionSize.width, height: rowH)
        y += rowH

        if hasParses {
            y += 6
            parseScroll.frame = CGRect(x: side, y: y, width: W - side - rightSide, height: rowH)
            let parseSize = parseStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            parseStack.frame = CGRect(x: 0, y: 0, width: parseSize.width, height: rowH)
            parseScroll.contentSize = CGSize(width: parseSize.width, height: rowH)
            y += rowH
        }

        y += 8
        let timeColW: CGFloat = 52
        elapsedLabel.frame = CGRect(x: side, y: y, width: timeColW, height: sliderRowH)
        totalLabel.frame = CGRect(x: W - rightSide - timeColW, y: y, width: timeColW, height: sliderRowH)
        progressSlider.frame = CGRect(
            x: elapsedLabel.frame.maxX + 8,
            y: y,
            width: max(40, totalLabel.frame.minX - elapsedLabel.frame.maxX - 16),
            height: sliderRowH
        )

        errorBackButton.frame = CGRect(x: side, y: top, width: 36, height: 36)
        let hasBtn = !retryButton.isHidden || presentationMode == .fullscreen
        let iconSize: CGFloat = 30
        let iconY = hasBtn ? (H / 2 - 58) : (H / 2 - 34)
        errorIconView.frame = CGRect(x: (W - iconSize) / 2, y: iconY, width: iconSize, height: iconSize)
        errorLabel.frame = CGRect(x: 20, y: errorIconView.frame.maxY + 8, width: W - 40, height: 44)
        let btnY = errorLabel.frame.maxY + 8
        let isFS = presentationMode == .fullscreen
        errorBackButton.isHidden = !isFS
        errorExitButton.isHidden = !isFS
        if isFS {
            if retryButton.isHidden {
                errorExitButton.frame = CGRect(x: W / 2 - 48, y: btnY, width: 96, height: 34)
            } else {
                let gap: CGFloat = 14
                let rw: CGFloat = 76
                let ew: CGFloat = 96
                let startX = (W - (rw + gap + ew)) / 2
                retryButton.frame = CGRect(x: startX, y: btnY, width: rw, height: 34)
                errorExitButton.frame = CGRect(x: startX + rw + gap, y: btnY, width: ew, height: 34)
            }
        } else {
            retryButton.frame = CGRect(x: W / 2 - 38, y: btnY, width: 76, height: 34)
        }
    }

    private func layoutEpisodePicker() {
        let safe = view.safeAreaInsets
        let side = max(24, safe.left + 16)
        let W = view.bounds.width
        let H = view.bounds.height
        episodePickerTitle.frame = CGRect(x: side, y: max(16, safe.top + 10), width: W - side * 2, height: 26)
        episodePickerGrid.frame = CGRect(
            x: side - 16,
            y: episodePickerTitle.frame.maxY + 8,
            width: W - (side - 16) * 2,
            height: max(80, H - episodePickerTitle.frame.maxY - 20)
        )
    }

    // MARK: - Loading / Speed / Error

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
        if presentationMode == .embedded { stopSpeedMonitor() }
        loadingIndicator.stopAnimating()
        loadingStack.isHidden = true
    }

    private func startSpeedMonitor() {
        if speedTimer != nil { return }
        lastRxBytes = Self.currentInterfaceRxBytes()
        currentSpeedText = "0K/s"
        updateClockAndSpeedLabels()
        speedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Self.currentInterfaceRxBytes()
            let delta = now >= self.lastRxBytes ? (now - self.lastRxBytes) : 0
            self.lastRxBytes = now
            self.currentSpeedText = Self.formatSpeed(bytesPerSec: delta)
            self.updateClockAndSpeedLabels()
        }
    }

    private func stopSpeedMonitor() {
        speedTimer?.invalidate()
        speedTimer = nil
    }

    private func updateClockAndSpeedLabels() {
        loadingSpeedLabel.text = currentSpeedText
        topSpeedLabel.text = currentSpeedText
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        clockLabel.text = df.string(from: Date())
        let sz = engine.videoSize
        if sz.width > 0 && sz.height > 0 {
            resolutionLabel.text = "[ \(Int(sz.width)) X \(Int(sz.height)) ]"
        }
    }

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
        if kb >= 1024.0 { return String(format: "%.1fM/s", kb / 1024.0) }
        return String(format: "%.0fK/s", kb)
    }

    private func showError(_ message: String) {
        danmakuTask?.cancel()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        danmakuView.reset()
        stopLoadingOverlay()
        errorLabel.text = message
        retryButton.isHidden = retryAction == nil
        errorView.isHidden = false
        view.bringSubviewToFront(errorView)
    }

    private func handleEngineFailure() {
        guard let url = pendingURL, !engineFallbackUsed else {
            showError("播放失败，请检查线路或切换播放器内核")
            return
        }
        let target: PlayerEngine
        let hasCookie = currentHeaders.keys.contains { $0.caseInsensitiveCompare("Cookie") == .orderedSame }
        if engine is IJKPlaybackEngine {
            target = currentHeaders.isEmpty ? .system : .vlc
        } else if engine is SystemPlaybackEngine {
            target = hasCookie ? .ijk : .vlc
        } else {
            target = .ijk
        }
        engineFallbackUsed = true
        tvboxLog("播放器兜底切换", "\(type(of: engine)) → \(target) (\(url.lastPathComponent))")
        switchEngine(to: target, reloadCurrent: true)
    }

    // MARK: - Progress Updates

    private func startProgressUpdates() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshProgress()
        }
    }

    private func refreshProgress() {
        let current = engine.currentTime
        let duration = engine.duration
        onProgress?(current)
        danmakuView.isPaused = userPaused || !loadingStack.isHidden
        danmakuView.playbackRate = rateOptions[rateIndex]
        danmakuView.sync(playbackTime: current)

        // 兜底卡顿检测：未暂停且无错误时，若播放进度连续 1.5s 未推进则显示「正在缓冲…」，恢复推进立即隐藏
        if pendingURL != nil, !userPaused, errorView.isHidden, !isScrubbing,
           (duration <= 0 || current < duration - 1.0) {
            if lastObservedTime >= 0, abs(current - lastObservedTime) < 0.05 {
                stallTickCount += 1
                if stallTickCount >= 3 && loadingStack.isHidden {
                    showLoading(tip: "正在缓冲…")
                }
            } else {
                if stallTickCount > 0 && !loadingStack.isHidden && loadingTipLabel.text == "正在缓冲…" {
                    danmakuTask?.cancel()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        danmakuView.reset()
        stopLoadingOverlay()
                }
                stallTickCount = 0
            }
            lastObservedTime = current
        } else {
            stallTickCount = 0
            lastObservedTime = current
        }

        if !isScrubbing {
            progressSlider.value = duration > 0 ? Float(min(1, max(0, current / duration))) : 0
            elapsedLabel.text = formatTime(current)
            totalLabel.text = duration > 0 ? formatTime(duration) : "00:00"
            centerPauseTimeLabel.text = "\(formatTime(current)) / \(duration > 0 ? formatTime(duration) : "00:00")"
        }
        updateClockAndSpeedLabels()
        updateControlState()

        // 片尾自动跳过并切下一集
        if outroSkipSec > 0 && duration > outroSkipSec + 5 && !didAutoSkipOutro && hasNextEp {
            if duration - current <= outroSkipSec {
                didAutoSkipOutro = true
                onNextEpisode?()
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = total / 3600
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func updateControlState() {
        let playing = engine.isPlaying && !userPaused
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
        centerPauseIcon.image = UIImage(systemName: playing ? "pause.circle" : "play.circle", withConfiguration: iconCfg)
        updateCenterPauseCardVisibility()
    }

    private func updateCenterPauseCardVisibility() {
        guard presentationMode == .fullscreen else {
            centerPauseCard.isHidden = true
            return
        }
        // 暂停态或菜单展开态均显示中央暂停/进度胶囊（对齐影视仓）
        let show = (userPaused || controlsVisible) && loadingStack.isHidden && errorView.isHidden && episodePickerOverlay.isHidden
        centerPauseCard.isHidden = !show
        if show {
            view.bringSubviewToFront(centerPauseCard)
            view.setNeedsLayout()
        }
    }

    private func setControlsVisible(_ visible: Bool, animated: Bool) {
        hideControlsWorkItem?.cancel()
        controlsVisible = visible
        controlsView.isUserInteractionEnabled = visible
        if visible { updateClockAndSpeedLabels() }
        let changes: () -> Void = { [weak self] in self?.controlsView.alpha = visible ? 1 : 0 }
        animated
            ? UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState], animations: changes)
            : changes()
        updateCenterPauseCardVisibility()
        if visible && !userPaused { scheduleControlsHide() }
    }

    private func scheduleControlsHide() {
        hideControlsWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.setControlsVisible(false, animated: true) }
        hideControlsWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: workItem)
    }

    // MARK: - Actions & Gestures

    @objc private func handleSingleTap() {
        if presentationMode == .embedded {
            onToggleFullscreen?()
            return
        }
        setControlsVisible(!controlsVisible, animated: true)
    }

    @objc private func handleDoubleTap() {
        guard presentationMode == .fullscreen else {
            onToggleFullscreen?()
            return
        }
        togglePlayback()
    }

    @objc private func handleMenuKey() {
        guard presentationMode == .fullscreen else { return }
        if !episodePickerOverlay.isHidden {
            closeEpisodePicker()
            return
        }
        setControlsVisible(!controlsVisible, animated: true)
    }

    @objc private func handleConfirmPauseKey() {
        guard presentationMode == .fullscreen else { return }
        togglePlayback()
    }

    @objc private func handleEscapeKey() {
        if !episodePickerOverlay.isHidden {
            closeEpisodePicker()
        } else if controlsVisible {
            setControlsVisible(false, animated: true)
        } else {
            onToggleFullscreen?()
        }
    }

    @objc private func togglePlayback() {
        guard pendingURL != nil else {
            onPlayRequested?()
            return
        }
        if engine.isPlaying && !userPaused {
            userPaused = true
            engine.pause()
            hideControlsWorkItem?.cancel()
            LogManager.action(String(describing: Self.self), "播放/暂停: 暂停")
        } else {
            userPaused = false
            engine.play()
            if controlsVisible { scheduleControlsHide() }
            LogManager.action(String(describing: Self.self), "播放/暂停: 播放")
        }
        updateControlState()
    }

    @objc private func skipBackward() {
        engine.seek(to: max(0, engine.currentTime - 15))
        if presentationMode == .fullscreen { setControlsVisible(true, animated: true) }
    }

    @objc private func skipForward() {
        let target = engine.duration > 0 ? min(engine.duration, engine.currentTime + 15) : (engine.currentTime + 15)
        engine.seek(to: target)
        if presentationMode == .fullscreen { setControlsVisible(true, animated: true) }
    }

    @objc private func nextEpisode() {
        guard hasNextEp else { return }
        LogManager.action(String(describing: Self.self), "下一集")
        onNextEpisode?()
        scheduleControlsHide()
    }

    @objc private func prevEpisode() {
        guard hasPrevEp else { return }
        LogManager.action(String(describing: Self.self), "上一集")
        onPrevEpisode?()
        scheduleControlsHide()
    }

    @objc private func refreshEpisode() {
        LogManager.action(String(describing: Self.self), "刷新播放")
        onRefresh?()
        scheduleControlsHide()
    }

    @objc private func replayEpisode() {
        LogManager.action(String(describing: Self.self), "重播")
        if let onReplay {
            onReplay()
        } else {
            engine.seek(to: 0)
            userPaused = false
            engine.play()
        }
        scheduleControlsHide()
    }

    @objc private func openEpisodePicker() {
        guard !episodeTitles.isEmpty else { return }
        setControlsVisible(false, animated: false)
        episodePickerOverlay.isHidden = false
        view.bringSubviewToFront(episodePickerOverlay)
        episodePickerGrid.reloadData()
    }

    @objc private func closeEpisodePicker() {
        episodePickerOverlay.isHidden = true
        updateCenterPauseCardVisibility()
    }

    @objc private func cyclePlaybackRate() {
        rateIndex = (rateIndex + 1) % rateOptions.count
        applyEngineSettings()
        scheduleControlsHide()
    }

    @objc private func cyclePlayerEngine() {
        let order: [PlayerEngine] = [.system, .vlc, .ijk]
        let curIdx = order.firstIndex(of: currentEngineType) ?? 0
        let next = order[(curIdx + 1) % order.count]
        UserDefaults.standard.set(next.rawValue, forKey: isLive ? HawkConfig.PLAY_TYPE_LIVE : HawkConfig.PLAY_TYPE_VOD)
        switchEngine(to: next, reloadCurrent: true)
        scheduleControlsHide()
    }

    @objc private func toggleHardwareDecode() {
        hardwareDecode.toggle()
        applyEngineSettings()
        if let url = pendingURL {
            pendingResumeTime = engine.currentTime
            showLoading(tip: "正在切换解码…")
            engine.load(url: url, headers: currentHeaders)
            engine.play()
        }
        scheduleControlsHide()
    }

    private func loadDanmaku(url: URL?, headers: [String: String]) {
        danmakuTask?.cancel()
        dashResolveTask?.cancel()
        dashResolveTask = nil
        pendingAudioSlaveURL = nil
        danmakuView.reset()
        guard let url else { return }
        tvboxLog("弹幕", "开始加载弹幕: \(url.absoluteString.truncated(120))")
        danmakuTask = Task { [weak self] in
            let items = await DanmakuLoader.fetch(url: url, headers: headers)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                tvboxLog("弹幕", "加载完成: \(items.count) 条")
                self.danmakuView.setItems(items)
                self.danmakuView.isDanmakuEnabled = DanmakuConfig.isEnabled
            }
        }
    }

    @objc private func toggleDanmaku() {
        DanmakuConfig.isEnabled.toggle()
        danmakuBtn.setTitle(DanmakuConfig.isEnabled ? "弹幕开" : "弹幕关", for: .normal)
        danmakuView.isDanmakuEnabled = DanmakuConfig.isEnabled
        scheduleControlsHide()
    }

    @objc private func openDanmakuSettings() {
        hideControlsWorkItem?.cancel()
        let fontNames = ["小", "中", "大"]
        let speedNames = ["慢", "中", "快"]
        let alphaNames = ["50%", "78%", "100%"]
        let areaNames = ["1/4屏", "半屏", "满屏"]

        let alert = UIAlertController(title: "弹幕设置", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "弹幕开关：\(DanmakuConfig.isEnabled ? "开" : "关")", style: .default) { [weak self] _ in
            self?.toggleDanmaku()
        })
        alert.addAction(UIAlertAction(title: "字号：\(fontNames[DanmakuConfig.fontScaleIndex])（点击切换）", style: .default) { [weak self] _ in
            DanmakuConfig.fontScaleIndex = (DanmakuConfig.fontScaleIndex + 1) % 3
            self?.danmakuView.applyStyleConfig()
            self?.openDanmakuSettings()
        })
        alert.addAction(UIAlertAction(title: "速度：\(speedNames[DanmakuConfig.speedIndex])（点击切换）", style: .default) { [weak self] _ in
            DanmakuConfig.speedIndex = (DanmakuConfig.speedIndex + 1) % 3
            self?.openDanmakuSettings()
        })
        alert.addAction(UIAlertAction(title: "透明度：\(alphaNames[DanmakuConfig.alphaIndex])（点击切换）", style: .default) { [weak self] _ in
            DanmakuConfig.alphaIndex = (DanmakuConfig.alphaIndex + 1) % 3
            self?.danmakuView.applyStyleConfig()
            self?.openDanmakuSettings()
        })
        alert.addAction(UIAlertAction(title: "显示区域：\(areaNames[DanmakuConfig.areaIndex])（点击切换）", style: .default) { [weak self] _ in
            DanmakuConfig.areaIndex = (DanmakuConfig.areaIndex + 1) % 3
            self?.openDanmakuSettings()
        })
        alert.addAction(UIAlertAction(title: "完成", style: .cancel) { [weak self] _ in
            self?.scheduleControlsHide()
        })
        if let pop = alert.popoverPresentationController {
            pop.sourceView = danmakuSettingsBtn
            pop.sourceRect = danmakuSettingsBtn.bounds
        }
        present(alert, animated: true)
    }

    @objc private func toggleIntroSkip() {
        if introSkipSec > 0 {
            introSkipSec = 0
        } else {
            introSkipSec = max(0, engine.currentTime)
        }
        introBtn.setTitle("片头\(formatTime(introSkipSec))", for: .normal)
        view.setNeedsLayout()
        scheduleControlsHide()
    }

    @objc private func toggleOutroSkip() {
        if outroSkipSec > 0 {
            outroSkipSec = 0
        } else if engine.duration > engine.currentTime {
            outroSkipSec = max(0, engine.duration - engine.currentTime)
        }
        outroBtn.setTitle("片尾\(formatTime(outroSkipSec))", for: .normal)
        view.setNeedsLayout()
        scheduleControlsHide()
    }

    @objc private func cycleAspectRatio() {
        scaleIndex = (scaleIndex + 1) % scaleOptions.count
        applyEngineSettings()
        scheduleControlsHide()
    }

    @objc private func parseButtonTapped(_ sender: UIButton) {
        selectedParseIndex = sender.tag
        rebuildParseRow()
        onSelectParse?(sender.tag)
        scheduleControlsHide()
    }

    @objc private func toggleFullscreen() { onToggleFullscreen?() }
    @objc private func retry() { retryAction?() }
    @objc private func handleErrorViewTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: errorView)
        if (!retryButton.isHidden && retryButton.frame.contains(pt))
            || (!errorExitButton.isHidden && errorExitButton.frame.contains(pt))
            || (!errorBackButton.isHidden && errorBackButton.frame.contains(pt)) {
            return
        }
        onToggleFullscreen?()
    }
    @objc private func scrubbingBegan() { isScrubbing = true; hideControlsWorkItem?.cancel() }
    @objc private func scrubbingChanged() {
        let target = engine.duration * Double(progressSlider.value)
        elapsedLabel.text = formatTime(target)
        centerPauseTimeLabel.text = "\(formatTime(target)) / \(formatTime(engine.duration))"
    }
    @objc private func scrubbingEnded() {
        isScrubbing = false
        engine.seek(to: engine.duration * Double(progressSlider.value))
        if !userPaused { scheduleControlsHide() }
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        setControlsVisible(false, animated: true)
    }
}

// MARK: - 全屏选集网格 DataSource / Delegate

extension VodPlayerViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { episodeTitles.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "ep", for: indexPath) as! FullscreenEpisodeCell
        cell.configure(title: episodeTitles[indexPath.item], selected: indexPath.item == selectedEpisodeIndex)
        return cell
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let cols: CGFloat = 6
        let totalSpacing = 16 * 2 + 8 * (cols - 1)
        let w = floor((cv.bounds.width - totalSpacing) / cols)
        return CGSize(width: max(60, w), height: 38)
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        selectedEpisodeIndex = indexPath.item
        closeEpisodePicker()
        onSelectEpisode?(indexPath.item)
    }
}

// MARK: - 影视仓全屏底部控制按钮与选集 Cell

private final class VodControlTileButton: UIButton {
    init(title: String, highlighted: Bool = false, isParseSelected: Bool = false) {
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        layer.cornerRadius = 5
        clipsToBounds = true
        contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        if highlighted {
            backgroundColor = UIColor(hex: "007AFF")
            setTitleColor(.white, for: .normal)
        } else {
            backgroundColor = UIColor(white: 0.17, alpha: 0.92)
            setTitleColor(isParseSelected ? UIColor(hex: "17C5C5") : .white, for: .normal)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

private final class FullscreenEpisodeCell: UICollectionViewCell {
    private let titleLabel = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.16, alpha: 0.95)
        contentView.layer.cornerRadius = 6
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = UIColor.clear.cgColor
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.textAlignment = .center
        titleLabel.frame = contentView.bounds
        titleLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(titleLabel)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, selected: Bool) {
        titleLabel.text = title
        titleLabel.textColor = selected ? UIColor(hex: "17C5C5") : .white
        contentView.layer.borderColor = selected ? UIColor.white.cgColor : UIColor.clear.cgColor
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
        } completion: { [weak self] _ in
            self?.playerViewController.becomeFirstResponder()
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
