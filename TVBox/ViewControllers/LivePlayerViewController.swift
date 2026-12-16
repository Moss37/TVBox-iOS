import AVFoundation
import AVKit
import MediaPlayer
import UIKit

final class LivePlayerViewController: UIViewController, AVPictureInPictureControllerDelegate {
    private var channel: LiveChannelItem
    private let engine: PlaybackEngine
    private let playbackInteractionView = UIView()
    private let controlsView = PlayerControlsView()
    private let topLeftPanel = PlayerChromeView()
    private let volumePanel = PlayerChromeView()
    private let transportPanel = PlayerChromeView()
    private let closeButton = UIButton(type: .system)
    private let pipButton = UIButton(type: .system)
    private let rotateButton = UIButton(type: .system)
    private let muteButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let backwardButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let routePicker = AVRoutePickerView()
    private let moreButton = UIButton(type: .system)
    private let progressSlider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let volumeView = MPVolumeView()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private let errorLabel = UILabel()
    private var pictureInPictureController: AVPictureInPictureController?
    private var pictureInPicturePossibleObservation: NSKeyValueObservation?
    private var progressTimer: Timer?
    private var hideControlsWorkItem: DispatchWorkItem?
    private var attemptedSourceIndexes: Set<Int> = []
    private var controlsVisible = true
    private var isFullscreen = false
    private var isScrubbing = false

    init(channel: LiveChannelItem) {
        self.channel = channel
        let selected = PlayerEngine(rawValue: UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)) ?? .system
        switch selected {
        case .system:
            engine = SystemPlaybackEngine()
        case .vlc:
            engine = VLCPlaybackEngine()
        case .ijk:
            engine = IJKPlaybackEngine()
        }
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        navigationController?.setNavigationBarHidden(true, animated: false)
        isFullscreen = view.bounds.width > view.bounds.height
        controlsVisible = !isFullscreen
        configureAudioSession()
        setupEngine()
        setupControls()
        setupGestures()
        playCurrentSource()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let landscape = view.bounds.width > view.bounds.height
        isFullscreen = landscape
        if landscape { setControlsVisible(false, animated: false) }
        engine.play()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        engine.view.frame = view.bounds
        controlsView.frame = view.bounds
        loadingIndicator.center = view.center
        errorLabel.frame = CGRect(x: 30, y: view.bounds.midY + 34,
                                  width: view.bounds.width - 60, height: 56)
        layoutControls()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        isFullscreen = size.width > size.height
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.layoutControls()
            self?.updateControlState()
        }, completion: { [weak self] _ in
            if self?.isFullscreen == true { self?.setControlsVisible(false, animated: true) }
        })
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || navigationController?.isBeingDismissed == true {
            stopPlayback()
            requestOrientation(.portrait)
        }
    }

    deinit { stopPlayback() }

    override var prefersStatusBarHidden: Bool { isFullscreen }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }

    private func setupEngine() {
        engine.view.frame = view.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(engine.view)
        engine.onReady = { [weak self] in
            guard let self else { return }
            self.loadingIndicator.stopAnimating()
            self.engine.play()
            self.startProgressUpdates()
            self.updateControlState()
            self.scheduleControlsHide()
        }
        engine.onFailure = { [weak self] in self?.handlePlaybackFailure() }
        if AVPictureInPictureController.isPictureInPictureSupported(), let layer = engine.pictureInPictureLayer {
            pictureInPictureController = AVPictureInPictureController(playerLayer: layer)
            pictureInPictureController?.delegate = self
            pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline = true
            pictureInPicturePossibleObservation = pictureInPictureController?.observe(
                \.isPictureInPicturePossible, options: [.initial, .new]
            ) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateControlState() }
            }
        }
    }

    private func setupControls() {
        playbackInteractionView.backgroundColor = .clear
        playbackInteractionView.frame = view.bounds
        playbackInteractionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(playbackInteractionView)

        controlsView.backgroundColor = .clear
        view.addSubview(controlsView)
        [topLeftPanel, volumePanel, transportPanel].forEach { controlsView.addSubview($0) }

        configureIconButton(closeButton, symbol: "xmark", action: #selector(closePlayer))
        configureIconButton(pipButton, symbol: "pip.enter", action: #selector(togglePictureInPicture))
        configureIconButton(rotateButton, symbol: "rectangle.landscape.rotate", action: #selector(toggleFullscreen))
        [closeButton, pipButton, rotateButton].forEach { topLeftPanel.contentView.addSubview($0) }

        configureIconButton(muteButton, symbol: "speaker.wave.2.fill", action: #selector(toggleMute))
        volumePanel.contentView.addSubview(muteButton)
        volumeView.showsRouteButton = false
        volumeView.tintColor = .white
        volumePanel.contentView.addSubview(volumeView)

        configureIconButton(playButton, symbol: "pause.fill", action: #selector(togglePlayback))
        configureIconButton(backwardButton, symbol: "gobackward.15", action: #selector(skipBackward))
        configureIconButton(forwardButton, symbol: "goforward.15", action: #selector(skipForward))
        configureIconButton(moreButton, symbol: "ellipsis", action: #selector(showMoreMenu))
        routePicker.tintColor = .white
        routePicker.activeTintColor = .white
        routePicker.prioritizesVideoDevices = true
        [routePicker, backwardButton, playButton, forwardButton, moreButton].forEach {
            transportPanel.contentView.addSubview($0)
        }

        progressSlider.minimumTrackTintColor = .white
        progressSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        progressSlider.setThumbImage(makeSliderThumb(), for: .normal)
        progressSlider.addTarget(self, action: #selector(scrubbingBegan), for: .touchDown)
        progressSlider.addTarget(self, action: #selector(scrubbingChanged), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(scrubbingEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        transportPanel.contentView.addSubview(progressSlider)

        [elapsedLabel, remainingLabel].forEach {
            $0.textColor = UIColor.white.withAlphaComponent(0.9)
            $0.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            transportPanel.contentView.addSubview($0)
        }
        remainingLabel.textAlignment = .right

        loadingIndicator.color = .white
        loadingIndicator.hidesWhenStopped = true
        view.addSubview(loadingIndicator)
        errorLabel.textColor = .lightGray
        errorLabel.font = .systemFont(ofSize: 13)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 2
        errorLabel.isHidden = true
        view.addSubview(errorLabel)
        updateControlState()
        controlsView.alpha = controlsVisible ? 1 : 0
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
        tap.cancelsTouchesInView = false
        playbackInteractionView.addGestureRecognizer(tap)
    }

    private func configureIconButton(_ button: UIButton, symbol: String, action: Selector) {
        let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        button.tintColor = .white
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func layoutControls() {
        let safe = view.safeAreaInsets
        let landscape = view.bounds.width > view.bounds.height
        let side = max(12, safe.left + 10)
        let top = safe.top + 8
        let topHeight: CGFloat = 52
        let leftWidth: CGFloat = 162

        topLeftPanel.frame = CGRect(x: side, y: top, width: leftWidth, height: topHeight)
        let topButtonWidth = leftWidth / 3
        closeButton.frame = CGRect(x: 0, y: 0, width: topButtonWidth, height: topHeight)
        pipButton.frame = CGRect(x: topButtonWidth, y: 0, width: topButtonWidth, height: topHeight)
        rotateButton.frame = CGRect(x: topButtonWidth * 2, y: 0, width: topButtonWidth, height: topHeight)
        topLeftPanel.setVerticalSeparators([topButtonWidth, topButtonWidth * 2])

        if landscape {
            routePicker.transform = .identity
            volumePanel.frame = CGRect(x: view.bounds.width - side - 210, y: top, width: 210, height: topHeight)
            muteButton.frame = CGRect(x: 162, y: 0, width: 48, height: topHeight)
            volumeView.frame = CGRect(x: 14, y: 5, width: 150, height: 42)
            volumeView.isHidden = false

            let bottom = max(12, safe.bottom + 8)
            transportPanel.frame = CGRect(x: side, y: view.bounds.height - bottom - 58,
                                          width: view.bounds.width - side * 2, height: 58)
            layoutLandscapeTransport()
        } else {
            routePicker.transform = .identity
            volumePanel.frame = CGRect(x: view.bounds.width - side - 52, y: top, width: 52, height: topHeight)
            muteButton.frame = volumePanel.bounds
            volumeView.isHidden = true

            let panelWidth = min(view.bounds.width - side * 2, 360)
            transportPanel.frame = CGRect(x: (view.bounds.width - panelWidth) / 2,
                                          y: view.bounds.height - safe.bottom - 190,
                                          width: panelWidth, height: 148)
            layoutPortraitTransport()
            // Scale only the glyph; the original frame remains the hit area.
            routePicker.transform = CGAffineTransform(scaleX: 0.62, y: 0.62)
        }
        [topLeftPanel, volumePanel, transportPanel].forEach { $0.updateCornerRadius() }
    }

    private func layoutLandscapeTransport() {
        let height = transportPanel.bounds.height
        let buttonWidth: CGFloat = 54
        backwardButton.frame = CGRect(x: 4, y: 0, width: buttonWidth, height: height)
        playButton.frame = CGRect(x: 58, y: 0, width: buttonWidth, height: height)
        forwardButton.frame = CGRect(x: 112, y: 0, width: buttonWidth, height: height)
        elapsedLabel.frame = CGRect(x: 178, y: 8, width: 48, height: 42)
        moreButton.frame = CGRect(x: transportPanel.bounds.width - 52, y: 0, width: 48, height: height)
        routePicker.frame = CGRect(x: moreButton.frame.minX - 50, y: 6, width: 44, height: 44)
        remainingLabel.frame = CGRect(x: routePicker.frame.minX - 68, y: 8, width: 62, height: 42)
        progressSlider.frame = CGRect(x: elapsedLabel.frame.maxX + 4, y: 8,
                                      width: remainingLabel.frame.minX - elapsedLabel.frame.maxX - 8,
                                      height: 42)
    }

    private func layoutPortraitTransport() {
        let width = transportPanel.bounds.width
        progressSlider.frame = CGRect(x: 16, y: 12, width: width - 32, height: 24)
        elapsedLabel.frame = CGRect(x: 16, y: 36, width: 70, height: 20)
        remainingLabel.frame = CGRect(x: width - 86, y: 36, width: 70, height: 20)
        let buttonY: CGFloat = 66
        let buttonHeight: CGFloat = 66
        let positions: [CGFloat] = [0, 0.2, 0.4, 0.6, 0.8]
        let buttons: [UIView] = [routePicker, backwardButton, playButton, forwardButton, moreButton]
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: width * positions[index], y: buttonY,
                                  width: width * 0.2, height: buttonHeight)
        }
    }

    private func makeSliderThumb() -> UIImage? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14))
        return renderer.image { context in
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 12, height: 12))
        }
    }

    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback,
                                                          options: [.allowAirPlay])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func playCurrentSource() {
        errorLabel.isHidden = true
        loadingIndicator.startAnimating()
        guard let rawURL = channel.currentUrl, let url = URL(string: rawURL) else {
            handlePlaybackFailure()
            return
        }
        attemptedSourceIndexes.insert(channel.sourceIndex)
        engine.load(url: url)
    }

    private func handlePlaybackFailure() {
        if let nextIndex = channel.channelUrls.indices.first(where: { !attemptedSourceIndexes.contains($0) }) {
            channel.sourceIndex = nextIndex
            playCurrentSource()
            return
        }
        loadingIndicator.stopAnimating()
        errorLabel.text = "当前频道播放失败"
        errorLabel.isHidden = false
        setControlsVisible(true, animated: true)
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
        elapsedLabel.text = seekable ? formatTime(current) : "直播"
        remainingLabel.text = seekable ? "−\(formatTime(max(0, duration - current)))" : "LIVE"
        updateControlState()
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func updateControlState() {
        playButton.setImage(UIImage(systemName: engine.isPlaying ? "pause.fill" : "play.fill"), for: .normal)
        muteButton.setImage(UIImage(systemName: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"), for: .normal)
        rotateButton.setImage(UIImage(systemName: isFullscreen ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate"), for: .normal)
        pipButton.isEnabled = pictureInPictureController?.isPictureInPicturePossible == true
        pipButton.alpha = pipButton.isEnabled ? 1 : 0.45
    }

    private func setControlsVisible(_ visible: Bool, animated: Bool) {
        hideControlsWorkItem?.cancel()
        controlsVisible = visible
        controlsView.isUserInteractionEnabled = visible
        let changes: () -> Void = { [weak self] in self?.controlsView.alpha = visible ? 1 : 0 }
        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState], animations: changes)
        } else {
            changes()
        }
        if visible { scheduleControlsHide() }
    }

    private func scheduleControlsHide() {
        hideControlsWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.setControlsVisible(false, animated: true) }
        hideControlsWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    private func stopPlayback() {
        hideControlsWorkItem?.cancel()
        progressTimer?.invalidate()
        progressTimer = nil
        pictureInPictureController?.stopPictureInPicture()
        engine.stop()
    }

    @objc private func closePlayer() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func togglePlayback() {
        engine.isPlaying ? engine.pause() : engine.play()
        updateControlState()
        scheduleControlsHide()
    }

    @objc private func skipBackward() { engine.seek(to: engine.currentTime - 15) }
    @objc private func skipForward() { engine.seek(to: engine.currentTime + 15) }

    @objc private func toggleMute() {
        engine.isMuted.toggle()
        updateControlState()
        scheduleControlsHide()
    }

    @objc private func togglePictureInPicture() {
        guard let controller = pictureInPictureController else { return }
        guard controller.isPictureInPicturePossible else {
            errorLabel.text = "当前设备不支持悬浮播放"
            errorLabel.isHidden = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.errorLabel.text == "当前设备不支持悬浮播放" {
                    self?.errorLabel.isHidden = true
                }
            }
            return
        }
        controller.isPictureInPictureActive ? controller.stopPictureInPicture() : controller.startPictureInPicture()
    }

    @objc private func toggleFullscreen() {
        isFullscreen.toggle()
        updateControlState()
        requestOrientation(isFullscreen ? .landscapeRight : .portrait)
    }

    @objc private func toggleControls() {
        setControlsVisible(!controlsVisible, animated: true)
    }

    @objc private func scrubbingBegan() {
        isScrubbing = true
        hideControlsWorkItem?.cancel()
    }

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

    @objc private func showMoreMenu() {
        let sheet = UIAlertController(title: channel.channelName, message: "播放线路", preferredStyle: .actionSheet)
        for index in channel.channelUrls.indices {
            let selected = index == channel.sourceIndex ? " ✓" : ""
            sheet.addAction(UIAlertAction(title: "线路 \(index + 1)\(selected)", style: .default) { [weak self] _ in
                guard let self else { return }
                self.channel.sourceIndex = index
                self.attemptedSourceIndexes.removeAll()
                self.playCurrentSource()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = moreButton
            popover.sourceRect = moreButton.bounds
        }
        present(sheet, animated: true)
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        setControlsVisible(false, animated: true)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        updateControlState()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        setControlsVisible(true, animated: true)
        errorLabel.text = "悬浮播放启动失败"
        errorLabel.isHidden = false
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        setControlsVisible(true, animated: true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        updateControlState()
    }

    private func requestOrientation(_ orientation: UIInterfaceOrientation) {
        if #available(iOS 16.0, *) {
            guard let scene = view.window?.windowScene else { return }
            let mask: UIInterfaceOrientationMask = orientation.isLandscape ? .landscape : .portrait
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}

final class PlayerChromeView: UIVisualEffectView {
    private var separatorPositions: [CGFloat] = []
    private var separatorLayers: [CALayer] = []

    init() {
        super.init(effect: UIBlurEffect(style: .systemChromeMaterialDark))
        clipsToBounds = true
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    func setVerticalSeparators(_ positions: [CGFloat]) {
        separatorPositions = positions
        while separatorLayers.count < positions.count {
            let separator = CALayer()
            separator.backgroundColor = UIColor.white.withAlphaComponent(0.1).cgColor
            contentView.layer.addSublayer(separator)
            separatorLayers.append(separator)
        }
        setNeedsLayout()
    }

    func updateCornerRadius() { layer.cornerRadius = min(26, bounds.height / 2) }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, position) in separatorPositions.enumerated() {
            separatorLayers[index].frame = CGRect(x: position, y: 10, width: 0.5, height: bounds.height - 20)
        }
    }
}

final class PlayerControlsView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
