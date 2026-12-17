import UIKit
import TVVLCKit

/// tvOS 音频播放器 —— 对齐 iOS `AudioPlayerViewController`:
/// VLC(TVVLCKit)通吃 wma/ogg/opus/ape 等 AVPlayer 不支持的格式;顶部封面 + 标题,
/// 进度条 + 时间标签,底部 上一曲/播放暂停/下一曲 三个可聚焦按钮。
/// tvOS 适配:无 AVAudioSession(系统自动管理音频会话);控件按钮改 TVActionButton
/// + `.primaryActionTriggered`;焦点引擎落在播放按钮上。
final class TVAudioPlayerViewController: TVFileBaseViewController, VLCMediaPlayerDelegate {
    private let playlist: [Movie.Video]
    private var index: Int
    private let player = VLCMediaPlayer()
    /// 是否已真正开始播放。WMA/ASF 等流在播放中可能再次收到 .buffering/.esAdded
    /// (非真实卡顿),一旦播放过就不再回退到 loading 状态,避免「在播却显示加载中」。
    private var hasStartedPlaying = false

    private let artworkView = UIImageView()
    private let titleLabel = UILabel()
    private let indexLabel = UILabel()
    // tvOS 无 UISlider:进度条只读展示,快退/快进用 ±15s 按钮(tvOS 惯例)
    private let progressView = UIProgressView()
    private let currentTimeLabel = UILabel()
    private let totalTimeLabel = UILabel()
    private let seekBackButton = TVGhostButton(title: "", icon: "gobackward.15")
    private let prevButton = TVActionButton(title: "", icon: "backward.fill")
    private let playButton = TVActionButton(title: "", icon: "pause.fill")
    private let nextButton = TVActionButton(title: "", icon: "forward.fill")
    private let seekForwardButton = TVGhostButton(title: "", icon: "goforward.15")
    private let spinner = UIActivityIndicatorView(style: .large)
    private let loadingLabel = UILabel()
    private let errorLabel = UILabel()

    /// 播放音频用的浏览器 UA(VLC 默认 LibVLC UA 部分 CDN 会拒流)
    private static let browserUA = "Mozilla/5.0 (Linux; Android 10; SM-G960F) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.120 Mobile Safari/537.36"

    init(source: SourceBean, video: Movie.Video, playlist: [Movie.Video], index: Int) {
        self.playlist = playlist.isEmpty ? [video] : playlist
        self.index = index >= 0 && index < self.playlist.count ? index : 0
        super.init(source: source, video: video)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        player.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        player.delegate = self
        setupUI()
        loadCurrent()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [playButton] }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        let w = view.bounds.width
        let artSize = min(w - 100, 260)
        artworkView.frame = CGRect(x: (w - artSize) / 2, y: top + 20, width: artSize, height: artSize)
        titleLabel.frame = CGRect(x: 24, y: artworkView.frame.maxY + 20, width: w - 48, height: 30)
        indexLabel.frame = CGRect(x: 24, y: titleLabel.frame.maxY + 6, width: w - 48, height: 20)
        spinner.center = artworkView.center
        loadingLabel.frame = CGRect(x: 24, y: artworkView.frame.midY + 60, width: w - 48, height: 20)
        errorLabel.frame = CGRect(x: 40, y: artworkView.frame.midY - 40, width: w - 80, height: 80)

        let barY = indexLabel.frame.maxY + 28
        progressView.frame = CGRect(x: 60, y: barY, width: w - 120, height: 6)
        currentTimeLabel.frame = CGRect(x: 60, y: barY + 10, width: 60, height: 16)
        totalTimeLabel.frame = CGRect(x: w - 120, y: barY + 10, width: 60, height: 16)

        // 控制行:[上一曲] [快退15s] [播放/暂停] [快进15s] [下一曲]
        let controlsY = barY + 56
        let btn: CGFloat = 56
        let seekW: CGFloat = 52
        let playW: CGFloat = 68
        let spacing: CGFloat = 52
        let total = btn + seekW + playW + seekW + btn + spacing * 4
        let x0 = (w - total) / 2
        var cx = x0
        prevButton.frame = CGRect(x: cx, y: controlsY, width: btn, height: btn); cx += btn + spacing
        seekBackButton.frame = CGRect(x: cx, y: controlsY, width: seekW, height: btn); cx += seekW + spacing
        playButton.frame = CGRect(x: cx, y: controlsY - 6, width: playW, height: playW); cx += playW + spacing
        seekForwardButton.frame = CGRect(x: cx, y: controlsY, width: seekW, height: btn); cx += seekW + spacing
        nextButton.frame = CGRect(x: cx, y: controlsY, width: btn, height: btn)
    }

    private func setupUI() {
        artworkView.layer.cornerRadius = 18
        artworkView.clipsToBounds = true
        artworkView.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        artworkView.tintColor = .white
        artworkView.image = UIImage(systemName: "music.note")
        artworkView.contentMode = .scaleAspectFit
        view.addSubview(artworkView)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        view.addSubview(titleLabel)

        indexLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        indexLabel.font = .systemFont(ofSize: 14)
        indexLabel.textAlignment = .center
        view.addSubview(indexLabel)

        progressView.progressTintColor = UIColor(hex: "FF8C00")
        progressView.trackTintColor = UIColor.white.withAlphaComponent(0.2)
        view.addSubview(progressView)

        currentTimeLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        currentTimeLabel.font = .systemFont(ofSize: 12)
        currentTimeLabel.textAlignment = .left
        totalTimeLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        totalTimeLabel.font = .systemFont(ofSize: 12)
        totalTimeLabel.textAlignment = .right
        view.addSubview(currentTimeLabel)
        view.addSubview(totalTimeLabel)

        seekBackButton.addTarget(self, action: #selector(seekBack), for: .primaryActionTriggered)
        prevButton.addTarget(self, action: #selector(prevTrack), for: .primaryActionTriggered)
        playButton.addTarget(self, action: #selector(togglePlay), for: .primaryActionTriggered)
        nextButton.addTarget(self, action: #selector(nextTrack), for: .primaryActionTriggered)
        seekForwardButton.addTarget(self, action: #selector(seekForward), for: .primaryActionTriggered)
        view.addSubview(seekBackButton)
        view.addSubview(prevButton)
        view.addSubview(playButton)
        view.addSubview(nextButton)
        view.addSubview(seekForwardButton)

        spinner.tintColor = .orange
        view.addSubview(spinner)

        loadingLabel.text = "加载中…"
        loadingLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        loadingLabel.font = .systemFont(ofSize: 15)
        loadingLabel.textAlignment = .center
        loadingLabel.isHidden = true
        view.addSubview(loadingLabel)

        errorLabel.textColor = .gray
        errorLabel.font = .systemFont(ofSize: 15)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        view.addSubview(errorLabel)
    }

    // MARK: VLCMediaPlayerDelegate(状态/时间通知)

    /// VLC 状态即播放状态:opening/buffering → 加载中,playing/paused → 就绪,
    /// error → 报错,ended → 下一曲。切曲时的 stop() 会短暂触发 .stopped,保持当前 loading 不动。
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch self.player.state {
            case .playing:
                tvboxLog("VLC 状态 → playing")
                self.hasStartedPlaying = true
                self.setLoading(false)
                self.setPlayIcon(paused: false)
            case .paused:
                self.setLoading(false)
                self.setPlayIcon(paused: true)
            case .error:
                self.hasStartedPlaying = false
                self.failLoading("无法播放该音频格式")
            case .ended:
                self.nextTrack()
            case .opening:
                tvboxLog("VLC 状态 → opening")
                self.setLoading(true)
            case .buffering:
                tvboxLog("VLC 状态 → buffering (hasStartedPlaying=\(self.hasStartedPlaying))")
                // 真实缓冲发生在首次起播前;播放中再来的 buffering 多为流抖动,不回退 loading
                if !self.hasStartedPlaying { self.setLoading(true) }
            case .esAdded:
                break   // 附加音轨等事件,不代表加载状态
            case .stopped:
                break
            @unknown default:
                break
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let cur = (self.player.time.value?.doubleValue ?? 0) / 1000
            // 部分流(VLC 状态停在 buffering/esAdded 而不报 .playing)实际已在播放:
            // 播放时间一旦前进即视为已起播,清除 loading,避免「在播却一直加载中」。
            if cur > 0.3, !self.hasStartedPlaying {
                tvboxLog("音频时间前进,判定已起播 cur=\(Int(cur))s")
                self.hasStartedPlaying = true
                self.setLoading(false)
            }
            self.updateProgress()
        }
    }

    // MARK: 播放

    /// 加载中:禁用全部播放按钮与进度条,并显示 loading 提示;单曲列表时 prev/next 恒禁用
    private func setLoading(_ loading: Bool) {
        loading ? spinner.startAnimating() : spinner.stopAnimating()
        loadingLabel.isHidden = !loading
        playButton.isEnabled = !loading
        seekBackButton.isEnabled = !loading
        prevButton.isEnabled = !loading && playlist.count > 1
        nextButton.isEnabled = !loading && playlist.count > 1
        seekForwardButton.isEnabled = !loading
    }

    /// 加载失败:禁用播放/进度条,但保留 prev/next 让用户能跳过坏曲目
    private func failLoading(_ msg: String) {
        spinner.stopAnimating()
        loadingLabel.isHidden = true
        errorLabel.isHidden = false
        errorLabel.text = msg
        playButton.isEnabled = false
        seekBackButton.isEnabled = false
        seekForwardButton.isEnabled = false
        prevButton.isEnabled = playlist.count > 1
        nextButton.isEnabled = playlist.count > 1
    }

    private func loadCurrent() {
        guard playlist.indices.contains(index) else { return }
        let item = playlist[index]
        titleLabel.text = item.name
        indexLabel.text = "\(index + 1) / \(playlist.count)"
        progressView.progress = 0
        currentTimeLabel.text = "00:00"
        totalTimeLabel.text = "00:00"
        errorLabel.isHidden = true
        hasStartedPlaying = false
        setLoading(true)
        setPlayIcon(paused: false)
        player.stop()

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await SourceService.shared.resolveFileURL(self.source, video: item)
                guard let u = URL(string: resolved.url) else { throw SourceError.parse("无效的音频地址") }
                // VLC 通吃 wma/ogg/opus 等 AVPlayer 不支持的格式;UA 用浏览器 UA 避免 CDN 拒流
                let media = VLCMedia(url: u)
                media.addOption(":network-caching=1500")
                media.addOption(":http-user-agent=\(Self.browserUA)")
                if let ref = resolved.headers["Referer"] ?? resolved.headers["referer"] {
                    media.addOption(":http-referrer=\(ref)")
                }
                await MainActor.run {
                    self.player.media = media
                    self.player.play()
                }
            } catch {
                await MainActor.run {
                    self.failLoading("加载失败:\n\(error.localizedDescription)")
                }
            }
        }
    }

    private func setPlayIcon(paused: Bool) {
        playButton.configuration?.image = UIImage(systemName: paused ? "play.fill" : "pause.fill")
    }

    private func updateProgress() {
        let total = (player.media?.length.value?.doubleValue ?? 0) / 1000
        let cur = (player.time.value?.doubleValue ?? 0) / 1000
        progressView.progress = total > 0 ? Float(cur / total) : 0
        currentTimeLabel.text = Self.formatTime(cur)
        totalTimeLabel.text = Self.formatTime(total)
    }

    @objc private func togglePlay() {
        LogManager.action(String(describing: Self.self), "播放/暂停: \(player.isPlaying ? "暂停" : "播放")")
        if player.isPlaying {
            player.pause()
            setPlayIcon(paused: true)
        } else {
            player.play()
            setPlayIcon(paused: false)
        }
    }

    /// 快退 15s(VLC 自带跳转,按秒计)
    @objc private func seekBack() {
        LogManager.action(String(describing: Self.self), "快退 15s")
        player.jumpBackward(15)
    }

    /// 快进 15s
    @objc private func seekForward() {
        LogManager.action(String(describing: Self.self), "快进 15s")
        player.jumpForward(15)
    }

    @objc private func prevTrack() {
        guard playlist.count > 0 else { return }
        index = (index - 1 + playlist.count) % playlist.count
        loadCurrent()
    }

    @objc private func nextTrack() {
        guard playlist.count > 0 else { return }
        LogManager.action(String(describing: Self.self), "下一曲: \(playlist[(index + 1) % playlist.count].name)")
        index = (index + 1) % playlist.count
        loadCurrent()
    }

    static func formatTime(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let total = Int(s)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
