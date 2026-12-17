import AVFoundation
import MobileVLCKit
import UIKit

/// 直播 CDN(虎牙等)会识别并封杀播放器默认 UA(ffmpeg/Lavf 直接 403、VLC 某些边缘会几秒后踢流)。
/// 播放器统一携带浏览器 UA,与代理端 JsSpider.BROWSER_UA 及站点规则 header 保持一致。
private let playbackBrowserUserAgent = "Mozilla/5.0 (Linux; Android 10; SM-G960F) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.120 Mobile Safari/537.36"

protocol PlaybackEngine: AnyObject {
    var view: UIView { get }
    var isPlaying: Bool { get }
    var isMuted: Bool { get set }
    var currentTime: Double { get }
    var duration: Double { get }
    var pictureInPictureLayer: AVPlayerLayer? { get }
    /// 直播画面比例(安卓 LivePlayerManager sc 取值:默认/16:9/4:3/填充/原始/裁剪)。
    /// 系统引擎映射 AVPlayerLayer.videoGravity,VLC 映射 videoAspectRatio,IJK 映射 scalingMode;nil = 引擎默认。
    var aspectRatio: String? { get set }
    /// 当前视频画面尺寸(点);未知为 .zero。用于直播左上角分辨率显示。
    var videoSize: CGSize { get }
    /// 当前下载速度(字节/秒);未知为 0。用于直播右下角网速显示。
    var downloadSpeed: Double { get }
    var onReady: (() -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    /// headers: 需要自定义 HTTP 头(如网盘 CDN 的 Video-Auth cookie / Referer)的流;
    /// 空则引擎自带 UA。AVPlayer 无法携带自定义头,需要 header 的流由上层切到 VLC(见 VodPlayerViewController)。
    func load(url: URL, headers: [String: String])
    func play()
    func pause()
    func seek(to seconds: Double)
    func stop()
}

extension PlaybackEngine {
    /// 无自定义 header 的流:单参便利方法,转发到 load(url:headers:)(协议方法不能带默认参数)。
    func load(url: URL) { load(url: url, headers: [:]) }
}

final class SystemPlaybackEngine: PlaybackEngine {
    private let surfaceView = PlayerSurfaceView()
    var view: UIView { surfaceView }
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?

    var isPlaying: Bool { player?.timeControlStatus == .playing }
    var isMuted: Bool {
        get { player?.isMuted ?? false }
        set { player?.isMuted = newValue }
    }
    var currentTime: Double { player?.currentTime().seconds.finiteValue ?? 0 }
    var duration: Double { player?.currentItem?.duration.seconds.finiteValue ?? 0 }
    var pictureInPictureLayer: AVPlayerLayer? { surfaceView.playerLayer }

    /// AVPlayerItem.presentationSize:视频当前渲染尺寸(HLS 随档位变化),未知时为 .zero。
    var videoSize: CGSize { player?.currentItem?.presentationSize ?? .zero }
    /// 最近一次 access log 的 observedBitrate(bits/s)→ 字节/s;未知为 0。
    var downloadSpeed: Double {
        guard let event = player?.currentItem?.accessLog()?.events.last else { return 0 }
        let bps = event.observedBitrate
        return bps.isFinite && bps > 0 ? bps / 8 : 0
    }

    var aspectRatio: String? {
        get { aspectRatioValue }
        set {
            aspectRatioValue = newValue
            applyAspectRatio()
        }
    }
    private var aspectRatioValue: String?

    /// 画面比例 → AVPlayerLayer.videoGravity(裁剪≈填充,原始=不拉伸,其余等比)。
    private func applyAspectRatio() {
        switch aspectRatioValue {
        case "填充", "裁剪": surfaceView.playerLayer.videoGravity = .resizeAspectFill
        case "原始": surfaceView.playerLayer.videoGravity = .resize
        default: surfaceView.playerLayer.videoGravity = .resizeAspect
        }
    }

    func load(url: URL, headers: [String: String] = [:]) {
        // AVPlayerItem 不支持自定义 HTTP header;需要 header 的流由上层切到 VLC 承载
        // (VodPlayerViewController.ensureEngineForHeaders),这里忽略 headers 保持纯 AVPlayer。
        statusObservation = nil
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        self.player = player
        surfaceView.playerLayer.player = player
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                switch item.status {
                case .readyToPlay: self?.onReady?()
                case .failed: self?.onFailure?()
                default: break
                }
            }
        }
    }

    func play() { player?.play() }
    func pause() { player?.pause() }
    func seek(to seconds: Double) {
        player?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func stop() {
        statusObservation = nil
        player?.pause()
        player = nil
        surfaceView.playerLayer.player = nil
    }
}

final class VLCPlaybackEngine: NSObject, PlaybackEngine, VLCMediaPlayerDelegate {
    let view: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    private let mediaPlayer = VLCMediaPlayer()
    private var didBecomeReady = false
    /// 用户播放意图:play() 置真 / pause() stop() 置假。VLC 对直播流常在 .buffering 状态下持续渲染,
    /// 此时 isPlaying(文档原文 "whether the stream will play")会返回 NO,直接拿它当"正在播放"
    /// 判断,图标就会一直显示成播放按钮。播放/暂停图标用意图 + 渲染信号综合判断。
    private var wantsPlayback = false

    override init() {
        super.init()
        mediaPlayer.delegate = self
        mediaPlayer.drawable = view
    }

    var isPlaying: Bool {
        switch mediaPlayer.state {
        case .playing:
            return true
        case .buffering:
            // 直播流缓冲时仍在持续渲染:只要用户点了播放且时间在推进,就算在播
            // (否则缓冲的瞬间图标会闪成播放按钮)
            return wantsPlayback && (mediaPlayer.time.value?.doubleValue ?? 0) > 0
        case .stopped, .ended, .error, .opening, .paused, .esAdded:
            return false
        @unknown default:
            return false
        }
    }
    var isMuted: Bool {
        get { mediaPlayer.audio?.isMuted ?? false }
        set { mediaPlayer.audio?.isMuted = newValue }
    }
    var currentTime: Double { (mediaPlayer.time.value?.doubleValue ?? 0) / 1000 }
    var duration: Double { (mediaPlayer.media?.length.value?.doubleValue ?? 0) / 1000 }
    var pictureInPictureLayer: AVPlayerLayer? { nil }

    var videoSize: CGSize { mediaPlayer.videoSize }
    /// libVLC 输入当前比特率(bits/s)→ 字节/s;缓冲满时可能为 0。
    var downloadSpeed: Double {
        let bps = mediaPlayer.media?.statistics.inputBitrate ?? 0
        return bps > 0 ? Double(bps) / 8 : 0
    }

    var aspectRatio: String? {
        get { aspectRatioValue }
        set {
            aspectRatioValue = newValue
            // videoAspectRatio 是 char*(nullable),libVLC 内部会拷贝,strdup 缓冲保留到下次替换时释放。
            switch newValue {
            case "16:9"?, "4:3"?:
                if let newValue { applyVLCAspect(newValue) }
            default:
                mediaPlayer.videoAspectRatio = nil
                freeVLCAspect()
            }
        }
    }
    private var aspectRatioValue: String?
    private var vlcAspectCString: UnsafeMutablePointer<CChar>?

    private func applyVLCAspect(_ aspect: String) {
        freeVLCAspect()
        let c = strdup(aspect)
        vlcAspectCString = c
        mediaPlayer.videoAspectRatio = c
    }

    private func freeVLCAspect() {
        vlcAspectCString?.deallocate()
        vlcAspectCString = nil
    }

    deinit {
        freeVLCAspect()
    }

    func load(url: URL, headers: [String: String] = [:]) {
        didBecomeReady = false
        wantsPlayback = false
        mediaPlayer.stop()
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1000")
        media.addOption(":http-user-agent=\(playbackBrowserUserAgent)")
        // 网盘 CDN(UC/Quark 等)要求带认证 cookie + Referer 才返回 206,缺一即 403/412。
        // VLC option 值遇空格会截断,把 "; " 压缩成 ";"(HTTP cookie 允许无空格分隔)。
        if let cookie = headers["Cookie"] {
            media.addOption(":http-cookie=\(cookie.replacingOccurrences(of: "; ", with: ";"))")
        }
        if let referer = headers["Referer"] ?? headers["referer"] {
            media.addOption(":http-referrer=\(referer)")
        }
        mediaPlayer.media = media
    }

    func play() { wantsPlayback = true; mediaPlayer.play() }
    func pause() { wantsPlayback = false; mediaPlayer.pause() }
    func seek(to seconds: Double) {
        let total = duration
        guard total > 0 else { return }
        mediaPlayer.position = Float(max(0, min(1, seconds / total)))
    }
    func stop() { wantsPlayback = false; mediaPlayer.stop() }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch self.mediaPlayer.state {
            case .playing:
                self.markReadyIfNeeded()
            case .error:
                self.onFailure?()
            case .stopped, .ended:
                self.wantsPlayback = false
            default:
                break
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            // 直播流可能长期停在 .buffering 却持续渲染;时间推进(>0)是"已经开播"的最可靠信号。
            // 只依赖 .playing 状态的话,loading 会一直转、永远不进入就绪回调。
            if (self?.mediaPlayer.time.value?.doubleValue ?? 0) > 0 {
                self?.markReadyIfNeeded()
            }
        }
    }

    private func markReadyIfNeeded() {
        guard !didBecomeReady else { return }
        didBecomeReady = true
        onReady?()
    }
}

final class IJKPlaybackEngine: PlaybackEngine {
    let view: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    private var mediaPlayer: IJKFFMoviePlayerController?
    private var notificationTokens: [NSObjectProtocol] = []
    private var muted = false

    var isPlaying: Bool { mediaPlayer?.isPlaying() ?? false }
    var isMuted: Bool {
        get { muted }
        set {
            muted = newValue
            mediaPlayer?.playbackVolume = newValue ? 0 : 1
        }
    }
    var currentTime: Double { mediaPlayer?.currentPlaybackTime.finiteValue ?? 0 }
    var duration: Double { mediaPlayer?.duration.finiteValue ?? 0 }
    var pictureInPictureLayer: AVPlayerLayer? { nil }

    var videoSize: CGSize { mediaPlayer?.naturalSize ?? .zero }
    /// numberOfBytesTransferred 是累计字节,用相邻两次取样的差值 / 时间差估速(秒级轮询)。
    private var lastBytes: Int64 = 0
    private var lastSampleTime: TimeInterval = 0
    var downloadSpeed: Double {
        let now = Date().timeIntervalSinceReferenceDate
        let bytes = mediaPlayer?.numberOfBytesTransferred ?? 0
        let dt = now - lastSampleTime
        defer { lastBytes = bytes; lastSampleTime = now }
        guard dt > 0, bytes >= lastBytes else { return 0 }
        return Double(bytes - lastBytes) / dt
    }

    var aspectRatio: String? {
        get { aspectRatioValue }
        set {
            aspectRatioValue = newValue
            applyAspectRatio()
        }
    }
    private var aspectRatioValue: String?

    /// 画面比例 → IJKScalingMode(填充/裁剪≈aspectFill,原始=fill 拉伸,其余等比)。
    private func applyAspectRatio() {
        switch aspectRatioValue {
        case "填充", "裁剪": mediaPlayer?.scalingMode = .aspectFill
        case "原始": mediaPlayer?.scalingMode = .fill
        default: mediaPlayer?.scalingMode = .aspectFit
        }
    }

    func load(url: URL, headers: [String: String] = [:]) {
        releasePlayer()
        // 原子日志:播放器实际收到的 URL 与认证 header(诊断拉流失败的关键)
        LogManager.logDebug("[IJK] load url=\(url.absoluteString) headers=\(headers)")
        let options = IJKFFOptions.byDefault()
        let decodeMode = VideoDecodeMode(rawValue: UserDefaults.standard.integer(forKey: HawkConfig.PLAY_DECODE_MODE)) ?? .auto
        options?.setPlayerOptionIntValue(decodeMode == .software ? 0 : 1, forKey: "videotoolbox")
        options?.setPlayerOptionIntValue(1, forKey: "packet-buffering")
        options?.setFormatOptionIntValue(10_000_000, forKey: "timeout")
        // IJK 底层是 ffmpeg,默认发 Lavf/<version> UA,虎牙 CDN 会直接 403 或发几秒后踢流
        options?.setFormatOptionValue(playbackBrowserUserAgent, forKey: "user-agent")
        // ffmpeg http protocol 的 headers 选项携带网盘 CDN 认证(形如 "Cookie: x\r\nReferer: y")
        if !headers.isEmpty {
            let headerLine = headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n")
            options?.setFormatOptionValue(headerLine, forKey: "headers")
        }

        guard let player = IJKFFMoviePlayerController(contentURL: url, with: options) else {
            onFailure?()
            return
        }
        mediaPlayer = player
        player.shouldAutoplay = false
        applyAspectRatio()   // 画面比例:load 前设置的 aspectRatio 在这里落到真实 player 上
        player.allowsMediaAirPlay = true
        player.setPauseInBackground(false)
        player.view.frame = view.bounds
        player.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(player.view)
        observe(player)
        player.prepareToPlay()
    }

    func play() { mediaPlayer?.play() }
    func pause() { mediaPlayer?.pause() }
    func seek(to seconds: Double) { mediaPlayer?.currentPlaybackTime = max(0, seconds) }
    func stop() { releasePlayer() }

    private func observe(_ player: IJKFFMoviePlayerController) {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: .IJKMPMediaPlaybackIsPreparedToPlayDidChange,
            object: player, queue: .main
        ) { [weak self] _ in self?.onReady?() })
        notificationTokens.append(center.addObserver(
            forName: .IJKMPMoviePlayerPlaybackDidFinish,
            object: player, queue: .main
        ) { [weak self] notification in
            let value = notification.userInfo?[IJKMPMoviePlayerPlaybackDidFinishReasonUserInfoKey] as? NSNumber
            if value?.intValue == IJKMPMovieFinishReason.playbackError.rawValue {
                self?.onFailure?()
            }
        })
    }

    private func releasePlayer() {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens.removeAll()
        mediaPlayer?.stop()
        mediaPlayer?.shutdown()
        mediaPlayer?.view.removeFromSuperview()
        mediaPlayer = nil
    }

    deinit { releasePlayer() }
}

private final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError() }
}

private extension Double {
    var finiteValue: Double { isFinite && !isNaN ? self : 0 }
}
