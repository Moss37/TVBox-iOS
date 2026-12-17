import UIKit

/// tvOS 全屏播放器:引擎画面垫底,瞬态可聚焦控制条(播放/±15s/上/下集),顶部标题。
/// - 焦点惯例:控制条可见时焦点在播放键;自动隐藏后焦点落到全屏「视频面代理」,
///   按 select(触摸遥控)唤出控制条;Menu 始终退出(交回 nav pop)。
/// - 无 PiP / 音量滑杆 / 路由选择(平台限制)。
final class TVPlayerViewController: UIViewController {
    enum PresentationMode { case embedded, fullscreen }
    private(set) var presentationMode: PresentationMode = .embedded

    /// 上集/下集回调:由详情页提供剧集切换
    var onPreviousEpisode: (() -> Void)?
    var onNextEpisode: (() -> Void)?

    private var engine: TVPlaybackEngine
    private var pendingURL: URL?
    private var pendingResumeTime: Double = 0
    private var currentHeaders: [String: String] = [:]
    private var engineFallbackUsed = false
    private var retryAction: (() -> Void)?
    private var progressTimer: Timer?
    private var hideTimer: Timer?
    private var controlsVisible = true

    // 引擎画面代理:控制条隐藏时的焦点目标,select 唤出控制条
    private let videoTapProxy = TVFocusableView()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let timeLabel = UILabel()
    private let prevButton = TVPlayerControlButton(symbol: "backward.end.fill")
    private let rewindButton = TVPlayerControlButton(symbol: "gobackward.15")
    private let playButton = TVPlayerControlButton(symbol: "play.fill")
    private let forwardButton = TVPlayerControlButton(symbol: "goforward.15")
    private let nextButton = TVPlayerControlButton(symbol: "forward.end.fill")
    private let errorView = UIView()
    private let retryButton = UIButton(type: .system)

    var currentTime: Double { engine.currentTime }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        // 与 iOS 一致:直播源默认内核落在 system 时强制 VLC(AVPlayer 无法播放 FLV)
        engine = TVPlaybackEngineFactory.make(for: false)
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        setupEngine()
        setupControls()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        engine.view.frame = view.bounds
        videoTapProxy.frame = view.bounds
        loadingIndicator.center = view.center
        errorView.frame = view.bounds
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if !errorView.isHidden && !retryButton.isHidden { return [retryButton] }
        return controlsVisible ? [playButton] : [videoTapProxy]
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presentationMode == .fullscreen, let press = presses.first else {
            super.pressesBegan(presses, with: event)
            return
        }
        switch press.type {
        case .playPause:
            togglePlayback()
            showControls()
            return
        case .leftArrow where !controlsVisible:
            skipBackward()
            showControls()
            return
        case .rightArrow where !controlsVisible:
            skipForward()
            showControls()
            return
        case .upArrow where !controlsVisible, .downArrow where !controlsVisible:
            showControls()
            return
        case .menu where controlsVisible:
            hideControls(animated: true)
            return
        default:
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first, press.type == .menu else {
            return super.pressesEnded(presses, with: event)
        }
        if controlsVisible { return }
        super.pressesEnded(presses, with: event)
    }

    // MARK: - 对外 API(iOS VodPlayerViewController 对齐)

    func load(url: URL, title: String, subtitle: String, resumeAt seconds: Double = 0,
              hasPrevEpisode: Bool = false, hasNextEpisode: Bool = false,
              headers: [String: String] = [:]) {
        loadViewIfNeeded()
        engineFallbackUsed = false
        currentHeaders = headers
        if !headers.isEmpty, engine is TVSystemPlaybackEngine {
            engine.stop()
            engine.view.removeFromSuperview()
            engine = TVPlaybackEngineFactory.fallback(toVLCIfNeeded: engine, headers: headers)
            setupEngine()
        }
        pendingURL = url
        pendingResumeTime = max(0, seconds)
        let reqHeaders = headers
        retryAction = { [weak self] in
            guard let self, let url = self.pendingURL else { return }
            self.showLoading()
            self.engine.load(url: url, headers: reqHeaders)
            self.engine.play()
        }
        titleLabel.text = title
        subtitleLabel.text = subtitle
        prevButton.isHidden = !hasPrevEpisode
        nextButton.isHidden = !hasNextEpisode
        showLoading()
        engine.load(url: url, headers: headers)
        engine.play()
    }

    func setPresentationMode(_ mode: PresentationMode) {
        presentationMode = mode
        loadViewIfNeeded()
        titleLabel.isHidden = mode == .embedded
        subtitleLabel.isHidden = mode == .embedded
        if mode == .fullscreen { hideControls(animated: false) }
        view.setNeedsLayout()
    }

    func pause() { engine.pause(); updateControlState() }

    func reset() {
        hideTimer?.invalidate(); hideTimer = nil
        progressTimer?.invalidate(); progressTimer = nil
        pendingURL = nil
        pendingResumeTime = 0
        retryAction = nil
        engine.stop()
        timeLabel.text = "00:00"
        updateControlState()
        showControls()
    }

    func beginLoading() { loadViewIfNeeded(); showLoading() }

    func showErrorMessage(_ message: String, retry: (() -> Void)? = nil) {
        loadViewIfNeeded()
        retryAction = retry
        showError(message)
    }

    func stop() {
        hideTimer?.invalidate(); hideTimer = nil
        progressTimer?.invalidate(); progressTimer = nil
        engine.stop()
    }

    // MARK: - 引擎

    private func setupEngine() {
        engine.view.frame = view.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // 引擎视图永远垫底(重建引擎时再调 setupEngine,addSubview 会把新视图盖到控制层之上)
        view.insertSubview(engine.view, at: 0)
        engine.onReady = { [weak self] in
            guard let self else { return }
            if self.pendingResumeTime > 0 {
                self.engine.seek(to: self.pendingResumeTime)
                self.pendingResumeTime = 0
            }
            self.loadingIndicator.stopAnimating()
            self.errorView.isHidden = true
            self.engine.play()
            self.startProgressUpdates()
            self.updateControlState()
            self.showControls()
        }
        engine.onFailure = { [weak self] in self?.handleEngineFailure() }
    }

    private func handleEngineFailure() {
        // 每个 URL 只兜底一次:system 失败切 VLC 重试,再失败进错误态
        if !engineFallbackUsed {
            engineFallbackUsed = true
            guard let url = pendingURL else { return }
            let headers = currentHeaders
            engine.stop()
            engine.view.removeFromSuperview()
            engine = TVPlaybackEngineFactory.fallback(toVLCIfNeeded: engine, headers: headers)
            setupEngine()
            showLoading()
            engine.load(url: url, headers: headers)
            engine.play()
            return
        }
        loadingIndicator.stopAnimating()
        showError("播放失败")
    }

    // MARK: - 控制条

    private func setupControls() {
        videoTapProxy.addTarget(self, action: #selector(showControls), for: .primaryActionTriggered)
        view.addSubview(videoTapProxy)

        loadingIndicator.tintColor = .white
        view.addSubview(loadingIndicator)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 30, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        subtitleLabel.font = .systemFont(ofSize: 18)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(subtitleLabel)

        timeLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .medium)
        timeLabel.text = "00:00"
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(timeLabel)

        rewindButton.addTarget(self, action: #selector(skipBackward), for: .primaryActionTriggered)
        playButton.addTarget(self, action: #selector(togglePlayback), for: .primaryActionTriggered)
        forwardButton.addTarget(self, action: #selector(skipForward), for: .primaryActionTriggered)
        prevButton.addTarget(self, action: #selector(previousEpisode), for: .primaryActionTriggered)
        nextButton.addTarget(self, action: #selector(nextEpisode), for: .primaryActionTriggered)

        let transport = UIStackView(arrangedSubviews: [prevButton, rewindButton, playButton, forwardButton, nextButton])
        transport.axis = .horizontal
        transport.spacing = 42
        transport.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(transport)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 80),
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 60),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -80),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),

            transport.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            transport.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -70),
            timeLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            timeLabel.bottomAnchor.constraint(equalTo: transport.topAnchor, constant: -16),
        ])

        setupErrorView()
    }

    private func setupErrorView() {
        errorView.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        errorView.isHidden = true
        errorView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorView)

        let label = UILabel()
        label.textColor = .white
        label.font = .systemFont(ofSize: 26, weight: .semibold)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        errorView.addSubview(label)

        retryButton.setTitle("重试", for: .normal)
        retryButton.setTitleColor(.white, for: .normal)
        retryButton.backgroundColor = UIColor(hex: "1890FF")
        retryButton.titleLabel?.font = .systemFont(ofSize: 22, weight: .bold)
        retryButton.layer.cornerRadius = 12
        retryButton.addTarget(self, action: #selector(retryTapped), for: .primaryActionTriggered)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        errorView.addSubview(retryButton)

        NSLayoutConstraint.activate([
            errorView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            errorView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            errorView.topAnchor.constraint(equalTo: view.topAnchor),
            errorView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            label.centerXAnchor.constraint(equalTo: errorView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: errorView.centerYAnchor, constant: -40),
            retryButton.centerXAnchor.constraint(equalTo: errorView.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 30),
            retryButton.widthAnchor.constraint(equalToConstant: 200),
            retryButton.heightAnchor.constraint(equalToConstant: 56),
        ])
    }

    private func showError(_ message: String) {
        hideTimer?.invalidate(); hideTimer = nil
        if let label = errorView.subviews.compactMap({ $0 as? UILabel }).first {
            label.text = message
        }
        errorView.isHidden = false
        retryButton.isHidden = retryAction == nil
        controlsVisible = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    @objc private func retryTapped() { retryAction?() }

    private func showLoading() {
        errorView.isHidden = true
        loadingIndicator.startAnimating()
    }

    @objc private func showControls() {
        controlsVisible = true
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            self?.hideControls(animated: true)
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func hideControls(animated: Bool) {
        controlsVisible = false
        hideTimer?.invalidate(); hideTimer = nil
        if animated {
            UIView.animate(withDuration: 0.25) { [weak self] in
                self?.titleLabel.alpha = 0
                self?.subtitleLabel.alpha = 0
                self?.timeLabel.alpha = 0
            }
        } else {
            titleLabel.alpha = 0
            subtitleLabel.alpha = 0
            timeLabel.alpha = 0
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    // MARK: - 播放控制

    @objc private func togglePlayback() {
        if engine.isPlaying {
            engine.pause()
        } else {
            engine.play()
        }
        updateControlState()
        hideTimer?.invalidate()
    }

    private var stepSeconds: Double {
        let s = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TIME_STEP)
        return Double(s > 0 ? s : 10)
    }

    @objc private func skipBackward() { seek(by: -stepSeconds) }
    @objc private func skipForward() { seek(by: stepSeconds) }

    private func seek(by delta: Double) {
        engine.seek(to: engine.currentTime + delta)
        updateTimeLabel()
    }

    @objc private func previousEpisode() { onPreviousEpisode?() }
    @objc private func nextEpisode() { onNextEpisode?() }

    private func updateControlState() {
        playButton.setSymbol(engine.isPlaying ? "pause.fill" : "play.fill")
    }

    private func startProgressUpdates() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateTimeLabel()
        }
    }

    private func updateTimeLabel() {
        let t = engine.currentTime
        let total = engine.duration
        if total > 0 {
            timeLabel.text = String(format: "%02d:%02d / %02d:%02d", Int(t) / 60, Int(t) % 60, Int(total) / 60, Int(total) % 60)
        } else {
            timeLabel.text = String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60)
        }
    }
}

/// 控制条圆形按钮:TVFocusableView + SF Symbol,焦点放大 + 橙色描边。
private final class TVPlayerControlButton: TVFocusableView {
    private let symbolView = UIImageView()

    init(symbol: String) {
        super.init(frame: .zero)
        focusScale = 1.15
        focusShadowRadius = 16
        layer.cornerRadius = 44
        backgroundColor = UIColor.white.withAlphaComponent(0.18)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 88).isActive = true
        heightAnchor.constraint(equalToConstant: 88).isActive = true

        symbolView.image = UIImage(systemName: symbol)
        symbolView.tintColor = .white
        symbolView.contentMode = .scaleAspectFit
        symbolView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(symbolView)
        NSLayoutConstraint.activate([
            symbolView.centerXAnchor.constraint(equalTo: centerXAnchor),
            symbolView.centerYAnchor.constraint(equalTo: centerYAnchor),
            symbolView.widthAnchor.constraint(equalToConstant: 38),
            symbolView.heightAnchor.constraint(equalToConstant: 38),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.backgroundColor = focused ? .orange : UIColor.white.withAlphaComponent(0.18)
            self.layer.borderColor = focused ? UIColor.orange.cgColor : UIColor.clear.cgColor
            self.layer.borderWidth = focused ? 2 : 0
        }
    }

    func setSymbol(_ symbol: String) {
        symbolView.image = UIImage(systemName: symbol)
    }

    override var canBecomeFocused: Bool { !isHidden }
}
