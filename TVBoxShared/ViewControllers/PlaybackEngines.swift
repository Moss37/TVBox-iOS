import AVFoundation
import MobileVLCKit
import Network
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
    /// 系统引擎映射 AVPlayerLayer.videoGravity+比例容器,VLC 映射 videoAspectRatio/videoCropGeometry,IJK 映射 scalingMode+比例容器;nil = 引擎默认。
    var aspectRatio: String? { get set }
    /// 是否启用硬件解码（VLC avcodec-hw / IJK videotoolbox）；默认 true。
    var hardwareDecode: Bool { get set }
    /// 播放倍速（0.5 ~ 2.0）；默认 1.0。
    var playbackRate: Float { get set }
    /// 当前视频画面尺寸(点);未知为 .zero。用于直播左上角分辨率显示。
    var videoSize: CGSize { get }
    /// 当前视频帧率(FPS);未知为 0。用于直播左下角 FPS 显示。
    var videoFPS: Double { get }
    /// 当前下载速度(字节/秒);未知为 0。用于直播右下角网速显示。
    var downloadSpeed: Double { get }
    var onReady: (() -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    /// 播放中二次缓冲/卡顿状态变更回调：true = 开始卡顿缓冲，false = 恢复流畅播放。
    var onBufferingChanged: ((Bool) -> Void)? { get set }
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
    private let containerView = AspectContainerView()
    private let surfaceView = PlayerSurfaceView()
    var view: UIView { containerView }
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var hardwareDecode: Bool = true
    var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying { player?.rate = playbackRate }
        }
    }
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var didBecomeReady = false

    init() {
        containerView.backgroundColor = .black
        containerView.clipsToBounds = true
        containerView.addSubview(surfaceView)
        containerView.onLayout = { [weak self] in self?.applyAspectRatio() }
    }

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
    var videoFPS: Double {
        guard let track = player?.currentItem?.tracks.first(where: { $0.assetTrack?.mediaType == .video }) else { return 0 }
        let cur = Double(track.currentVideoFrameRate)
        if cur > 0 { return cur }
        return Double(track.assetTrack?.nominalFrameRate ?? 0)
    }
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

    /// 画面比例 6 档完整生效（默认 / 16:9 / 4:3 / 填充 / 原始 / 裁剪）。
    private func applyAspectRatio() {
        let bounds = containerView.bounds
        switch aspectRatioValue {
        case "16:9":
            surfaceView.frame = AspectContainerView.fittedRect(in: bounds, ratio: 16.0 / 9.0)
            surfaceView.playerLayer.videoGravity = .resize
        case "4:3":
            surfaceView.frame = AspectContainerView.fittedRect(in: bounds, ratio: 4.0 / 3.0)
            surfaceView.playerLayer.videoGravity = .resize
        case "填充":
            surfaceView.frame = bounds
            surfaceView.playerLayer.videoGravity = .resize
        case "裁剪":
            surfaceView.frame = bounds
            surfaceView.playerLayer.videoGravity = .resizeAspectFill
        default: // 默认 / 原始
            surfaceView.frame = bounds
            surfaceView.playerLayer.videoGravity = .resizeAspect
        }
    }

    func load(url: URL, headers: [String: String] = [:]) {
        // AVPlayerItem 不支持自定义 HTTP header;需要 header 的流由上层切到 VLC 承载
        // (VodPlayerViewController.ensureEngineForHeaders),这里忽略 headers 保持纯 AVPlayer。
        statusObservation = nil
        timeControlObservation = nil
        didBecomeReady = false
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        self.player = player
        surfaceView.playerLayer.player = player
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.didBecomeReady = true
                    self.onReady?()
                case .failed:
                    self.onFailure?()
                default:
                    break
                }
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self, self.didBecomeReady else { return }
                switch player.timeControlStatus {
                case .waitingToPlayAtSpecifiedRate:
                    self.onBufferingChanged?(true)
                case .playing, .paused:
                    self.onBufferingChanged?(false)
                @unknown default:
                    break
                }
            }
        }
    }

    func play() {
        player?.play()
        if playbackRate != 1.0 { player?.rate = playbackRate }
    }
    func pause() { player?.pause() }
    func seek(to seconds: Double) {
        player?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func stop() {
        statusObservation = nil
        timeControlObservation = nil
        didBecomeReady = false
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
    var onBufferingChanged: ((Bool) -> Void)?
    var hardwareDecode: Bool = true
    var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying { mediaPlayer.rate = playbackRate }
        }
    }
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
    var videoFPS: Double {
        guard let tracks = mediaPlayer.media?.tracksInformation as? [[String: Any]] else { return 0 }
        for info in tracks {
            if (info[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo {
                let num = (info[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue ?? 0
                let den = (info[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue ?? 1
                if num > 0 && den > 0 {
                    let fps = num / den
                    if fps > 0 && fps < 240 { return fps }
                }
            }
        }
        return 0
    }
    /// libVLC 输入当前比特率(bits/s)→ 字节/s;缓冲满时可能为 0。
    var downloadSpeed: Double {
        let bps = mediaPlayer.media?.statistics.inputBitrate ?? 0
        return bps > 0 ? Double(bps) / 8 : 0
    }

    var aspectRatio: String? {
        get { aspectRatioValue }
        set {
            aspectRatioValue = newValue
            applyVLCAspectMode()
        }
    }
    private var aspectRatioValue: String?
    private var vlcAspectCString: UnsafeMutablePointer<CChar>?
    private var vlcCropCString: UnsafeMutablePointer<CChar>?

    private func applyVLCAspectMode() {
        freeVLCAspect()
        freeVLCCrop()
        let w = max(1, Int(view.bounds.width.rounded()))
        let h = max(1, Int(view.bounds.height.rounded()))
        switch aspectRatioValue {
        case "16:9":
            mediaPlayer.videoCropGeometry = nil
            applyVLCAspect("16:9")
        case "4:3":
            mediaPlayer.videoCropGeometry = nil
            applyVLCAspect("4:3")
        case "填充":
            mediaPlayer.videoCropGeometry = nil
            applyVLCAspect("\(w):\(h)")
        case "裁剪":
            mediaPlayer.videoAspectRatio = nil
            applyVLCCrop("\(w):\(h)")
        default: // 默认 / 原始
            mediaPlayer.videoAspectRatio = nil
            mediaPlayer.videoCropGeometry = nil
        }
    }

    private func applyVLCAspect(_ aspect: String) {
        freeVLCAspect()
        let c = strdup(aspect)
        vlcAspectCString = c
        mediaPlayer.videoAspectRatio = c
    }

    private func applyVLCCrop(_ crop: String) {
        freeVLCCrop()
        let c = strdup(crop)
        vlcCropCString = c
        mediaPlayer.videoCropGeometry = c
    }

    private func freeVLCAspect() {
        vlcAspectCString?.deallocate()
        vlcAspectCString = nil
    }

    private func freeVLCCrop() {
        vlcCropCString?.deallocate()
        vlcCropCString = nil
    }

    deinit {
        freeVLCAspect()
        freeVLCCrop()
    }

    func load(url: URL, headers: [String: String] = [:]) {
        didBecomeReady = false
        wantsPlayback = false
        mediaPlayer.stop()
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1000")
        media.addOption(hardwareDecode ? ":avcodec-hw=any" : ":avcodec-hw=none")
        let ua = headers.first(where: { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame })?.value
        media.addOption(":http-user-agent=\(ua ?? playbackBrowserUserAgent)")
        // 网盘 CDN(UC/Quark 等)要求带认证 cookie + Referer 才返回 206,缺一即 403/412。
        // VLC option 值遇空格会截断,把 "; " 压缩成 ";"(HTTP cookie 允许无空格分隔)。
        if let cookie = headers.first(where: { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame })?.value {
            media.addOption(":http-cookie=\(cookie.replacingOccurrences(of: "; ", with: ";"))")
        }
        if let referer = headers.first(where: { $0.key.caseInsensitiveCompare("Referer") == .orderedSame })?.value {
            media.addOption(":http-referrer=\(referer)")
        }
        mediaPlayer.media = media
    }

    func play() {
        wantsPlayback = true
        mediaPlayer.play()
        if playbackRate != 1.0 { mediaPlayer.rate = playbackRate }
    }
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
                self.onBufferingChanged?(false)
            case .buffering:
                if self.didBecomeReady && self.wantsPlayback {
                    self.onBufferingChanged?(true)
                }
            case .error:
                self.onFailure?()
            case .stopped, .ended:
                self.wantsPlayback = false
                self.onBufferingChanged?(false)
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
                self?.onBufferingChanged?(false)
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
    private let containerView = AspectContainerView()
    var view: UIView { containerView }
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var hardwareDecode: Bool = true
    var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying { mediaPlayer?.playbackRate = playbackRate }
        }
    }
    private var mediaPlayer: IJKFFMoviePlayerController?
    private var notificationTokens: [NSObjectProtocol] = []
    private var muted = false
    private var wantsPlayback = false

    init() {
        containerView.backgroundColor = .black
        containerView.clipsToBounds = true
        containerView.onLayout = { [weak self] in self?.applyAspectRatio() }
    }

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
    var videoFPS: Double {
        let outFps = Double(mediaPlayer?.fpsAtOutput ?? 0)
        if outFps > 0 { return outFps }
        return Double(mediaPlayer?.fpsInMeta ?? 0)
    }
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

    /// 画面比例 6 档完整生效（默认 / 16:9 / 4:3 / 填充 / 原始 / 裁剪）。
    private func applyAspectRatio() {
        guard let player = mediaPlayer else { return }
        let bounds = containerView.bounds
        switch aspectRatioValue {
        case "16:9":
            player.view.frame = AspectContainerView.fittedRect(in: bounds, ratio: 16.0 / 9.0)
            player.scalingMode = .fill
        case "4:3":
            player.view.frame = AspectContainerView.fittedRect(in: bounds, ratio: 4.0 / 3.0)
            player.scalingMode = .fill
        case "填充":
            player.view.frame = bounds
            player.scalingMode = .fill
        case "裁剪":
            player.view.frame = bounds
            player.scalingMode = .aspectFill
        default: // 默认 / 原始
            player.view.frame = bounds
            player.scalingMode = .aspectFit
        }
    }

    func load(url: URL, headers: [String: String] = [:]) {
        releasePlayer()
        // 原子日志:播放器实际收到的 URL 与认证 header(诊断拉流失败的关键)
        LogManager.logDebug("[IJK] load url=\(url.absoluteString) hw=\(hardwareDecode) headers=\(headers)")
        let options = IJKFFOptions.byDefault()
        options?.setPlayerOptionIntValue(hardwareDecode ? 1 : 0, forKey: "videotoolbox")
        options?.setPlayerOptionIntValue(1, forKey: "packet-buffering")
        options?.setPlayerOptionIntValue(1, forKey: "framedrop")
        options?.setPlayerOptionIntValue(1, forKey: "start-on-prepared")
        options?.setFormatOptionIntValue(1, forKey: "dns_cache_clear")
        options?.setFormatOptionIntValue(1, forKey: "reconnect")
        options?.setFormatOptionIntValue(1, forKey: "reconnect_streamed")
        options?.setFormatOptionIntValue(2, forKey: "reconnect_delay_max")
        options?.setFormatOptionIntValue(10_000_000, forKey: "timeout")
        options?.setFormatOptionValue("crypto,file,http,https,tcp,tls,udp,hls,applehttp", forKey: "protocol_whitelist")
        // IJK 底层是 ffmpeg,默认发 Lavf/<version> UA；优先用流指定的 User-Agent，其余 header 拼接并确保以 \r\n 结尾
        let customUA = headers.first(where: { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame })?.value
        options?.setFormatOptionValue(customUA ?? playbackBrowserUserAgent, forKey: "user-agent")
        // ffmpeg http protocol 的 headers 选项携带网盘 CDN 认证(形如 "Cookie: x\r\nReferer: y\r\n")，末尾必须带 \r\n
        let extraHeaders = headers.filter { $0.key.caseInsensitiveCompare("User-Agent") != .orderedSame }
        if !extraHeaders.isEmpty {
            let headerLine = extraHeaders.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n") + "\r\n"
            options?.setFormatOptionValue(headerLine, forKey: "headers")
        }

        guard let player = IJKFFMoviePlayerController(contentURL: url, with: options) else {
            onFailure?()
            return
        }
        mediaPlayer = player
        wantsPlayback = true
        player.shouldAutoplay = true
        player.allowsMediaAirPlay = true
        player.setPauseInBackground(false)
        player.view.autoresizingMask = []
        containerView.addSubview(player.view)
        applyAspectRatio()   // 画面比例:load 前设置的 aspectRatio 在这里落到真实 player 上
        observe(player)
        player.prepareToPlay()
    }

    func play() {
        wantsPlayback = true
        mediaPlayer?.play()
        if playbackRate != 1.0 { mediaPlayer?.playbackRate = playbackRate }
    }
    func pause() {
        wantsPlayback = false
        mediaPlayer?.pause()
    }
    func seek(to seconds: Double) { mediaPlayer?.currentPlaybackTime = max(0, seconds) }
    func stop() {
        wantsPlayback = false
        releasePlayer()
    }

    private func observe(_ player: IJKFFMoviePlayerController) {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: .IJKMPMediaPlaybackIsPreparedToPlayDidChange,
            object: player, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.wantsPlayback {
                self.mediaPlayer?.play()
                if self.playbackRate != 1.0 { self.mediaPlayer?.playbackRate = self.playbackRate }
            }
            self.onReady?()
        })
        notificationTokens.append(center.addObserver(
            forName: .IJKMPMoviePlayerLoadStateDidChange,
            object: player, queue: .main
        ) { [weak self] _ in
            guard let self, let mp = self.mediaPlayer else { return }
            let st = mp.loadState
            if st.contains(.stalled) && self.wantsPlayback {
                self.onBufferingChanged?(true)
            } else if st.contains(.playable) || st.contains(.playthroughOK) {
                self.onBufferingChanged?(false)
            }
        })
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
        guard let player = mediaPlayer else { return }
        mediaPlayer = nil
        // IJKFFMoviePlayerController.stop()/shutdown() 内部会调用 UIApplication.setIdleTimerDisabled
        // 触发 BSServiceMainRunLoopQueue 主线程断言，必须在主线程执行。
        let cleanup = {
            player.stop()
            player.shutdown()
            player.view.removeFromSuperview()
        }
        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    deinit { releasePlayer() }
}

private final class AspectContainerView: UIView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
    static func fittedRect(in bounds: CGRect, ratio: CGFloat) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, ratio > 0 else { return bounds }
        let containerRatio = bounds.width / bounds.height
        if containerRatio > ratio {
            let h = bounds.height
            let w = h * ratio
            return CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: h)
        } else {
            let w = bounds.width
            let h = w / ratio
            return CGRect(x: 0, y: (bounds.height - h) / 2, width: w, height: h)
        }
    }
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

// MARK: - 本地短链流转发代理（解决 IJK/ffmpeg >1024B 超长 URL 截断及 AVPlayer/VLC 不支持 Cookie 问题）

final class LocalMediaStreamProxy: NSObject, URLSessionDataDelegate {
    static let shared = LocalMediaStreamProxy()

    private struct StreamTarget {
        let url: URL
        let headers: [String: String]
    }

    private let queue = DispatchQueue(label: "com.tvbox.localMediaProxy", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var targets: [String: StreamTarget] = [:]
    private var targetOrder: [String] = []
    private var activeConnections: [Int: NWConnection] = [:]
    private var activeTasks: [Int: URLSessionDataTask] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600 * 6
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    /// 当直链 URL 超过 900 字节（避开 IJK/ffmpeg 1024B 截断）或携带 Cookie 请求头时，
    /// 映射为 127.0.0.1 短链，完整透传 Range / Cookie / Referer / User-Agent，使三大内核均可流畅播放。
    func proxiedURLIfNeeded(for url: URL, headers: [String: String]) -> (url: URL, headers: [String: String]) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return (url, headers)
        }
        if url.host == "127.0.0.1" || url.host == "localhost" {
            return (url, headers)
        }
        let lower = url.absoluteString.lowercased()
        let isManifest = url.pathExtension.lowercased() == "m3u8"
            || url.pathExtension.lowercased() == "m3u"
            || url.pathExtension.lowercased() == "mpd"
            || lower.contains(".m3u8")
            || lower.contains(".mpd")
            || lower.contains("type=mpd")
        if isManifest {
            return (url, headers)
        }
        let hasCookie = headers.keys.contains { $0.caseInsensitiveCompare("Cookie") == .orderedSame }
        let isLongURL = url.absoluteString.count > 900
        guard hasCookie || isLongURL else {
            return (url, headers)
        }
        guard ensureStarted(), port > 0 else {
            return (url, headers)
        }

        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        lock.lock()
        targets[token] = StreamTarget(url: url, headers: headers)
        targetOrder.append(token)
        if targetOrder.count > 20 {
            let old = targetOrder.removeFirst()
            targets.removeValue(forKey: old)
        }
        let p = port
        lock.unlock()

        if let localURL = URL(string: "http://127.0.0.1:\(p)/s/\(token).\(ext)") {
            LogManager.logDebug("[MediaProxy] 映射短链 \(localURL.absoluteString) <- len=\(url.absoluteString.count) hasCookie=\(hasCookie)")
            return (localURL, [:])
        }
        return (url, headers)
    }

    private func ensureStarted() -> Bool {
        lock.lock()
        if listener != nil && port > 0 {
            lock.unlock()
            return true
        }
        lock.unlock()

        let sema = DispatchSemaphore(value: 0)
        var started = false
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let assigned = l.port?.rawValue, assigned > 0 {
                        self.lock.lock()
                        self.port = assigned
                        self.listener = l
                        self.lock.unlock()
                        started = true
                    }
                    sema.signal()
                case .failed, .cancelled:
                    self.lock.lock()
                    self.port = 0
                    self.listener = nil
                    self.lock.unlock()
                    sema.signal()
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            l.start(queue: queue)
            _ = sema.wait(timeout: .now() + 2.0)
        } catch {
            return false
        }
        return started
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        readHTTPRequest(on: conn, buffer: Data())
    }

    private func readHTTPRequest(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil {
                conn.cancel()
                return
            }
            var acc = buffer
            if let data { acc.append(data) }
            if let range = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = acc.subdata(in: 0..<range.lowerBound)
                self.dispatchRequest(headerData: headerData, on: conn)
                return
            }
            if isComplete || acc.count > 32768 {
                conn.cancel()
                return
            }
            self.readHTTPRequest(on: conn, buffer: acc)
        }
    }

    private func dispatchRequest(headerData: Data, on conn: NWConnection) {
        guard let reqStr = String(data: headerData, encoding: .utf8) else {
            conn.cancel()
            return
        }
        let lines = reqStr.components(separatedBy: "\r\n")
        guard let first = lines.first else { conn.cancel(); return }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { conn.cancel(); return }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        guard path.hasPrefix("/s/") else {
            sendSimpleError(conn, status: "404 Not Found")
            return
        }
        let tail = String(path.dropFirst(3))
        let token = tail.split(separator: ".").first.map(String.init) ?? tail

        lock.lock()
        let target = targets[token]
        lock.unlock()
        guard let target else {
            sendSimpleError(conn, status: "404 Not Found")
            return
        }

        var clientRange: String?
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].trimmingCharacters(in: .whitespaces)
                if key.caseInsensitiveCompare("Range") == .orderedSame {
                    clientRange = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }

        var upstreamReq = URLRequest(url: target.url)
        upstreamReq.httpMethod = (method == "HEAD") ? "HEAD" : "GET"
        upstreamReq.cachePolicy = .reloadIgnoringLocalCacheData
        var hasUA = false
        for (k, v) in target.headers {
            upstreamReq.setValue(v, forHTTPHeaderField: k)
            if k.caseInsensitiveCompare("User-Agent") == .orderedSame { hasUA = true }
        }
        if !hasUA {
            upstreamReq.setValue(playbackBrowserUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if let r = clientRange, !r.isEmpty {
            upstreamReq.setValue(r, forHTTPHeaderField: "Range")
        }

        let task = session.dataTask(with: upstreamReq)
        let tid = task.taskIdentifier
        lock.lock()
        activeConnections[tid] = conn
        activeTasks[tid] = task
        lock.unlock()

        conn.stateUpdateHandler = { [weak self] st in
            switch st {
            case .cancelled, .failed:
                self?.cleanup(taskId: tid, cancelTask: true, closeConn: false)
            default:
                break
            }
        }
        task.resume()
    }

    private func sendSimpleError(_ conn: NWConnection, status: String) {
        let resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
    }

    private func cleanup(taskId: Int, cancelTask: Bool, closeConn: Bool) {
        lock.lock()
        let conn = activeConnections.removeValue(forKey: taskId)
        let task = activeTasks.removeValue(forKey: taskId)
        lock.unlock()
        if cancelTask { task?.cancel() }
        if closeConn { conn?.cancel() }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let tid = dataTask.taskIdentifier
        lock.lock()
        let conn = activeConnections[tid]
        lock.unlock()
        guard let conn, let http = response as? HTTPURLResponse else {
            cleanup(taskId: tid, cancelTask: false, closeConn: true)
            completionHandler(.cancel)
            return
        }
        let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        var headerText = "HTTP/1.1 \(http.statusCode) \(reason)\r\n"
        let passKeys = ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "ETag"]
        for k in passKeys {
            if let val = http.value(forHTTPHeaderField: k), !val.isEmpty {
                headerText += "\(k): \(val)\r\n"
            }
        }
        headerText += "Connection: close\r\n\r\n"
        conn.send(content: Data(headerText.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil {
                self?.cleanup(taskId: tid, cancelTask: true, closeConn: true)
            }
        })
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tid = dataTask.taskIdentifier
        lock.lock()
        let conn = activeConnections[tid]
        lock.unlock()
        guard let conn else {
            dataTask.cancel()
            return
        }
        conn.send(content: data, completion: .contentProcessed { [weak self] err in
            if err != nil {
                self?.cleanup(taskId: tid, cancelTask: true, closeConn: true)
            }
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let tid = task.taskIdentifier
        lock.lock()
        let conn = activeConnections.removeValue(forKey: tid)
        activeTasks.removeValue(forKey: tid)
        lock.unlock()
        if let conn {
            conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }
}

private extension Double {
    var finiteValue: Double { isFinite && !isNaN ? self : 0 }
}
