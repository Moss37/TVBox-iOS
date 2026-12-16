import AVFoundation
import Compression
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
    private var sawLoadingState = false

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
    private var sawLoadingState = false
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
        load(url: url, headers: headers, audioSlaveURL: nil)
    }

    func load(url: URL, headers: [String: String] = [:], audioSlaveURL: URL?) {
        didBecomeReady = false
        wantsPlayback = false
        sawLoadingState = false
        mediaPlayer.stop()
        LogManager.logDebug("[VLC] load url=\(url.absoluteString) slave=\(audioSlaveURL?.absoluteString ?? "none") hw=\(hardwareDecode) headers=\(Array(headers.keys))")
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1000")
        media.addOption(hardwareDecode ? ":avcodec-hw=any" : ":avcodec-hw=none")
        if let slave = audioSlaveURL {
            media.addOption(":input-slave=\(slave.absoluteString)")
        }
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
            let st = self.mediaPlayer.state
            if st != .buffering || !self.didBecomeReady {
                LogManager.logDebug("[VLC] state=\(st.rawValue) ready=\(self.didBecomeReady) wants=\(self.wantsPlayback) sawLoad=\(self.sawLoadingState)")
            }
            switch st {
            case .opening:
                self.sawLoadingState = true
            case .playing:
                self.sawLoadingState = true
                self.markReadyIfNeeded()
                self.onBufferingChanged?(false)
            case .buffering:
                self.sawLoadingState = true
                if self.didBecomeReady && self.wantsPlayback {
                    self.onBufferingChanged?(true)
                }
            case .error:
                LogManager.logDebug("[VLC] state=.error")
                self.onFailure?()
            case .stopped, .ended:
                let failedBeforeReady = !self.didBecomeReady && self.wantsPlayback && self.sawLoadingState
                if failedBeforeReady {
                    LogManager.logDebug("[VLC] state=.stopped/.ended before ready -> failure")
                    self.wantsPlayback = false
                    self.onFailure?()
                } else if self.didBecomeReady {
                    self.wantsPlayback = false
                    self.onBufferingChanged?(false)
                }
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
    private var sawLoadingState = false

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

    /// 1) DASH MPD（含 B 站 `/proxy?do=bili...&type=mpd`）：映射为 `/m/<token>.mpd`，实时重写 `<BaseURL>` 指向本代理，
    ///    确保 libvlc adaptive 模块拉取 `.m4s` 音视频分片时 100% 透传 Referer/Origin/User-Agent/Cookie 与 Range。
    /// 2) 当直链 URL 超过 900 字节（避开 IJK/ffmpeg 1024B 截断）或携带 Cookie 请求头时，
    ///    映射为 127.0.0.1 短链 `/s/<token>.<ext>`，使三大内核均可流畅播放。
    func proxiedURLIfNeeded(for url: URL, headers: [String: String]) -> (url: URL, headers: [String: String]) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return (url, headers)
        }
        let lower = url.absoluteString.lowercased()
        let isDash = url.pathExtension.lowercased() == "mpd"
            || lower.contains(".mpd")
            || lower.contains("type=mpd")
        if isDash {
            guard ensureStarted(), port > 0 else { return (url, headers) }
            let token = registerTarget(url: url, headers: headers)
            lock.lock()
            let p = port
            lock.unlock()
            if let localURL = URL(string: "http://127.0.0.1:\(p)/m/\(token).mpd") {
                LogManager.logDebug("[MediaProxy] 映射 DASH MPD \(localURL.absoluteString) <- \(url.absoluteString.prefix(120))")
                return (localURL, [:])
            }
            return (url, headers)
        }
        if url.host == "127.0.0.1" || url.host == "localhost" {
            return (url, headers)
        }
        let isHLS = url.pathExtension.lowercased() == "m3u8"
            || url.pathExtension.lowercased() == "m3u"
            || lower.contains(".m3u8")
        if isHLS {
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

        let token = registerTarget(url: url, headers: headers)
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        lock.lock()
        let p = port
        lock.unlock()

        if let localURL = URL(string: "http://127.0.0.1:\(p)/s/\(token).\(ext)") {
            LogManager.logDebug("[MediaProxy] 映射短链 \(localURL.absoluteString) <- len=\(url.absoluteString.count) hasCookie=\(hasCookie)")
            return (localURL, [:])
        }
        return (url, headers)
    }

    /// 解析 B 站等单文件 SegmentBase DASH MPD，将其中的视频轨与音频轨 `<BaseURL>` 分别映射为本机 `/s/<token>.m4s` 短链，
    /// 供 VLC 通过 `:input-slave` 原生合流播放（绕过 MobileVLCKit 3.x adaptive 模块不支持 SegmentBase MPD 的限制）。
    func resolveDashTracks(from mpdURL: URL, headers: [String: String]) async -> (video: URL, audio: URL?)? {
        guard ensureStarted(), port > 0 else { return nil }
        var req = URLRequest(url: mpdURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code), let xml = String(data: data, encoding: .utf8), !xml.isEmpty else {
                LogManager.logDebug("[MediaProxy] resolveDashTracks HTTP \(code) bytes=\(data.count)")
                return nil
            }
            var videoRaw: String?
            var audioRaw: String?
            let setRegex = try NSRegularExpression(pattern: #"<AdaptationSet\b([^>]*)>([\s\S]*?)</AdaptationSet>"#, options: [.caseInsensitive])
            let baseRegex = try NSRegularExpression(pattern: #"<BaseURL>([^<]+)</BaseURL>"#, options: [.caseInsensitive])
            let ns = xml as NSString
            let sets = setRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
            for m in sets {
                let attrs = ns.substring(with: m.range(at: 1)).lowercased()
                let body = ns.substring(with: m.range(at: 2))
                let bodyNS = body as NSString
                guard let bm = baseRegex.firstMatch(in: body, range: NSRange(location: 0, length: bodyNS.length)) else { continue }
                let raw = bodyNS.substring(with: bm.range(at: 1))
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                if attrs.contains("video") && videoRaw == nil {
                    videoRaw = raw
                } else if attrs.contains("audio") && audioRaw == nil {
                    audioRaw = raw
                }
            }
            // 兜底：若 AdaptationSet 属性未显式标注 video/audio，按所有 BaseURL 顺序取首尾
            if videoRaw == nil {
                let allBases = baseRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map {
                    ns.substring(with: $0.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
                videoRaw = allBases.first
                if allBases.count > 1 { audioRaw = allBases.last }
            }
            guard let vStr = videoRaw, let vOrig = URL(string: vStr) else {
                LogManager.logDebug("[MediaProxy] resolveDashTracks 未找到视频轨 bytes=\(data.count)")
                return nil
            }
            lock.lock()
            let p = port
            lock.unlock()
            let vToken = registerTarget(url: vOrig, headers: headers)
            guard let vProxy = URL(string: "http://127.0.0.1:\(p)/s/\(vToken).m4s") else { return nil }
            var aProxy: URL?
            if let aStr = audioRaw, let aOrig = URL(string: aStr) {
                let aToken = registerTarget(url: aOrig, headers: headers)
                aProxy = URL(string: "http://127.0.0.1:\(p)/s/\(aToken).m4s")
            }
            LogManager.logDebug("[MediaProxy] resolveDashTracks 成功 video=\(vProxy.absoluteString) audio=\(aProxy?.absoluteString ?? "none")")
            return (vProxy, aProxy)
        } catch {
            LogManager.logDebug("[MediaProxy] resolveDashTracks 异常: \(error.localizedDescription)")
            return nil
        }
    }

    private func registerTarget(url: URL, headers: [String: String]) -> String {
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        lock.lock()
        targets[token] = StreamTarget(url: url, headers: headers)
        targetOrder.append(token)
        if targetOrder.count > 80 {
            let old = targetOrder.removeFirst()
            targets.removeValue(forKey: old)
        }
        lock.unlock()
        return token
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
        LogManager.logDebug("[MediaProxy] REQ \(method) \(path)")
        let isDashManifest = path.hasPrefix("/m/")
        guard isDashManifest || path.hasPrefix("/s/") else {
            sendSimpleError(conn, status: "404 Not Found")
            return
        }
        let tail = String(path.dropFirst(3))
        let token = tail.split(separator: ".").first.map(String.init) ?? tail

        lock.lock()
        let target = targets[token]
        let listenPort = port
        lock.unlock()
        guard let target else {
            sendSimpleError(conn, status: "404 Not Found")
            return
        }

        if isDashManifest {
            handleDashManifestRequest(target: target, listenPort: listenPort, on: conn)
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

    private func handleDashManifestRequest(target: StreamTarget, listenPort: UInt16, on conn: NWConnection) {
        var req = URLRequest(url: target.url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        for (k, v) in target.headers { req.setValue(v, forHTTPHeaderField: k) }

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { conn.cancel(); return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error == nil, let data, !data.isEmpty, (200..<300).contains(code),
                  var xml = String(data: data, encoding: .utf8) else {
                LogManager.logDebug("[MediaProxy] MPD 拉取失败 status=\(code) err=\(error?.localizedDescription ?? "empty")")
                self.sendSimpleError(conn, status: "502 Bad Gateway")
                return
            }

            // 将 MPD 内的每个 <BaseURL>https?://...</BaseURL> 替换为本机代理短链，完整透传 Referer/UA/Origin/Cookie
            var rewrittenCount = 0
            if let regex = try? NSRegularExpression(pattern: #"<BaseURL>([^<]+)</BaseURL>"#, options: [.caseInsensitive]) {
                let ns = xml as NSString
                let matches = regex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
                for m in matches.reversed() {
                    let rawURL = ns.substring(with: m.range(at: 1))
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let segURL = URL(string: rawURL),
                          let scheme = segURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                        continue
                    }
                    let subToken = self.registerTarget(url: segURL, headers: target.headers)
                    let ext = segURL.pathExtension.isEmpty ? "m4s" : segURL.pathExtension
                    let proxied = "http://127.0.0.1:\(listenPort)/s/\(subToken).\(ext)"
                    xml = (xml as NSString).replacingCharacters(in: m.range(at: 1), with: proxied)
                    rewrittenCount += 1
                }
            }
            LogManager.logDebug("[MediaProxy] MPD 就绪 bytes=\(data.count) rewrittenBaseURLs=\(rewrittenCount)")
            let body = Data(xml.utf8)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/dash+xml\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            var resp = Data(header.utf8)
            resp.append(body)
            conn.send(content: resp, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }.resume()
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
        LogManager.logDebug("[MediaProxy] /s resp status=\(http.statusCode) ct=\(http.value(forHTTPHeaderField: "Content-Type") ?? "-") cr=\(http.value(forHTTPHeaderField: "Content-Range") ?? "-") cl=\(http.value(forHTTPHeaderField: "Content-Length") ?? "-")")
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

// MARK: - 原生弹幕引擎（对齐影视仓：支持 B 站 deflate XML、标准 XML 及 JSON 弹幕，60fps 防重叠轨道渲染）

struct DanmakuItem {
    enum Mode: Int {
        case scroll = 1   // 右向左滚动
        case bottom = 4   // 底部居中固定
        case top = 5      // 顶部居中固定
    }
    let time: Double
    let mode: Mode
    let color: UIColor
    let text: String
}

enum DanmakuConfig {
    private static let kEnabled = "tvbox_danmaku_enabled"
    private static let kFontScale = "tvbox_danmaku_font_scale"   // 0=小(14) 1=中(17) 2=大(20)
    private static let kSpeedIdx = "tvbox_danmaku_speed_idx"     // 0=慢 1=中 2=快
    private static let kAlphaIdx = "tvbox_danmaku_alpha_idx"     // 0=50% 1=75% 2=100%
    private static let kAreaIdx = "tvbox_danmaku_area_idx"       // 0=1/4屏 1=半屏 2=满屏

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: kEnabled) == nil { return true }
            return UserDefaults.standard.bool(forKey: kEnabled)
        }
        set { UserDefaults.standard.set(newValue, forKey: kEnabled) }
    }

    static var fontScaleIndex: Int {
        get {
            if UserDefaults.standard.object(forKey: kFontScale) == nil { return 1 }
            return max(0, min(2, UserDefaults.standard.integer(forKey: kFontScale)))
        }
        set { UserDefaults.standard.set(max(0, min(2, newValue)), forKey: kFontScale) }
    }

    static var speedIndex: Int {
        get {
            if UserDefaults.standard.object(forKey: kSpeedIdx) == nil { return 1 }
            return max(0, min(2, UserDefaults.standard.integer(forKey: kSpeedIdx)))
        }
        set { UserDefaults.standard.set(max(0, min(2, newValue)), forKey: kSpeedIdx) }
    }

    static var alphaIndex: Int {
        get {
            if UserDefaults.standard.object(forKey: kAlphaIdx) == nil { return 1 }
            return max(0, min(2, UserDefaults.standard.integer(forKey: kAlphaIdx)))
        }
        set { UserDefaults.standard.set(max(0, min(2, newValue)), forKey: kAlphaIdx) }
    }

    static var areaIndex: Int {
        get {
            if UserDefaults.standard.object(forKey: kAreaIdx) == nil { return 1 }
            return max(0, min(2, UserDefaults.standard.integer(forKey: kAreaIdx)))
        }
        set { UserDefaults.standard.set(max(0, min(2, newValue)), forKey: kAreaIdx) }
    }

    static var fontSize: CGFloat { [14, 17, 20][fontScaleIndex] }
    static var baseDuration: Double { [9.5, 7.2, 5.2][speedIndex] }
    static var opacity: CGFloat { [0.5, 0.78, 1.0][alphaIndex] }
    static var areaFraction: CGFloat { [0.28, 0.52, 0.85][areaIndex] }
}

enum DanmakuLoader {
    /// 拉取并解析远程弹幕（自动处理 B 站 raw deflate 压缩的 list.so、明文 XML 及 JSON 弹幕）。
    static func fetch(url: URL, headers: [String: String] = [:]) async -> [DanmakuItem] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        var hasUA = false
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
            if k.caseInsensitiveCompare("User-Agent") == .orderedSame { hasUA = true }
        }
        if !hasUA {
            req.setValue(playbackBrowserUserAgent, forHTTPHeaderField: "User-Agent")
        }
        do {
            let (rawData, _) = try await URLSession.shared.data(for: req)
            guard !rawData.isEmpty else { return [] }
            let text = decodeText(from: rawData)
            guard !text.isEmpty else { return [] }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                return parseJSON(trimmed).sorted { $0.time < $1.time }
            }
            return parseXML(trimmed).sorted { $0.time < $1.time }
        } catch {
            LogManager.logDebug("[Danmaku] 拉取失败: \(error.localizedDescription)")
            return []
        }
    }

    private static func decodeText(from data: Data) -> String {
        // 先尝试直接按 UTF-8 解析明文（XML 或 JSON）
        if let s = String(data: data, encoding: .utf8),
           (s.contains("<d ") || s.contains("<i>") || s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") || s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")) {
            return s
        }
        // B 站 list.so 返回 raw deflate（RFC 1951），使用 Apple Compression 框架解压
        if let inflated = inflateRawDeflate(data), let s = String(data: inflated, encoding: .utf8) {
            return s
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func inflateRawDeflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let dstCapacity = max(65536, min(data.count * 12, 8 * 1024 * 1024))
        var dst = Data(count: dstCapacity)
        let decodedSize: Int = data.withUnsafeBytes { srcBuf in
            guard let srcPtr = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return dst.withUnsafeMutableBytes { dstBuf in
                guard let dstPtr = dstBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(dstPtr, dstCapacity, srcPtr, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedSize > 0 else { return nil }
        dst.count = decodedSize
        return dst
    }

    private static func parseXML(_ xml: String) -> [DanmakuItem] {
        // 匹配 <d p="time,mode,size,color,...">content</d>
        guard let regex = try? NSRegularExpression(pattern: #"<d\s+p="([^"]+)"[^>]*>([^<]+)</d>"#, options: []) else {
            return []
        }
        let ns = xml as NSString
        let matches = regex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        var out: [DanmakuItem] = []
        out.reserveCapacity(matches.count)
        for m in matches where m.numberOfRanges >= 3 {
            let pStr = ns.substring(with: m.range(at: 1))
            let rawText = ns.substring(with: m.range(at: 2))
            let parts = pStr.split(separator: ",")
            guard parts.count >= 4, let time = Double(parts[0]) else { continue }
            let modeInt = Int(parts[1]) ?? 1
            let mode: DanmakuItem.Mode = (modeInt == 4) ? .bottom : (modeInt == 5 ? .top : .scroll)
            let rgb = Int(parts[3]) ?? 0xFFFFFF
            let text = unescapeXML(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            out.append(DanmakuItem(time: time, mode: mode, color: colorFromRGB(rgb), text: text))
        }
        return out
    }

    private static func parseJSON(_ json: String) -> [DanmakuItem] {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var out: [DanmakuItem] = []

        func parseTupleArray(_ arr: [Any]) {
            for entry in arr {
                guard let row = entry as? [Any], row.count >= 5 else { continue }
                let time = (row[0] as? Double) ?? Double("\(row[0])") ?? 0
                let posStr = "\(row[1])".lowercased()
                let mode: DanmakuItem.Mode = posStr == "top" || posStr == "5" ? .top : (posStr == "bottom" || posStr == "4" ? .bottom : .scroll)
                let colorStr = "\(row[2])"
                let color = parseColorString(colorStr)
                let text = "\(row[4])".trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    out.append(DanmakuItem(time: time, mode: mode, color: color, text: text))
                }
            }
        }

        if let dict = root as? [String: Any] {
            if let arr = dict["danmuku"] as? [Any] ?? dict["danmaku"] as? [Any] {
                parseTupleArray(arr)
            }
            if let comments = dict["comments"] as? [[String: Any]] {
                for c in comments {
                    guard let p = c["p"] as? String, let m = c["m"] as? String else { continue }
                    let parts = p.split(separator: ",")
                    guard parts.count >= 3, let time = Double(parts[0]) else { continue }
                    let modeInt = Int(parts[1]) ?? 1
                    let mode: DanmakuItem.Mode = (modeInt == 4) ? .bottom : (modeInt == 5 ? .top : .scroll)
                    let rgb = Int(parts[2]) ?? 0xFFFFFF
                    let text = m.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        out.append(DanmakuItem(time: time, mode: mode, color: colorFromRGB(rgb), text: text))
                    }
                }
            }
            if let list = dict["data"] as? [[String: Any]] {
                for item in list {
                    let time = (item["time"] as? Double) ?? Double("\(item["time"] ?? 0)") ?? 0
                    let text = ((item["text"] as? String) ?? (item["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let color = parseColorString("\(item["color"] ?? "#FFFFFF")")
                    out.append(DanmakuItem(time: time, mode: .scroll, color: color, text: text))
                }
            }
        } else if let arr = root as? [Any] {
            parseTupleArray(arr)
        }
        return out
    }

    private static func colorFromRGB(_ rgb: Int) -> UIColor {
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    private static func parseColorString(_ str: String) -> UIColor {
        let s = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#"), let v = Int(s.dropFirst(), radix: 16) {
            return colorFromRGB(v)
        }
        if let v = Int(s) {
            return colorFromRGB(v)
        }
        return .white
    }

    private static func unescapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
         .replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&apos;", with: "'")
    }
}

/// 60fps 原生弹幕渲染浮层（支持滚动/顶部/底部弹幕、轨道防重叠、Label 复用、暂停/倍速/Seek 精准同步）。
final class DanmakuOverlayView: UIView {
    private final class ActiveSprite {
        let label: UILabel
        let mode: DanmakuItem.Mode
        let track: Int
        var speed: CGFloat        // pt/s（滚动弹幕用）
        var remaining: Double     // 剩余存活秒数（顶部/底部固定弹幕用）
        init(label: UILabel, mode: DanmakuItem.Mode, track: Int, speed: CGFloat, remaining: Double) {
            self.label = label; self.mode = mode; self.track = track
            self.speed = speed; self.remaining = remaining
        }
    }

    private var items: [DanmakuItem] = []
    private var cursor = 0
    private var lastPlaybackTime: Double = -1
    private var active: [ActiveSprite] = []
    private var pool: [UILabel] = []
    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    var isPaused = false
    var playbackRate: Float = 1.0
    var isDanmakuEnabled: Bool = DanmakuConfig.isEnabled {
        didSet {
            isHidden = !isDanmakuEnabled
            if !isDanmakuEnabled { clearActiveSprites() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
        isHidden = !isDanmakuEnabled
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { stopDisplayLink() }

    func setItems(_ newItems: [DanmakuItem]) {
        clearActiveSprites()
        items = newItems
        cursor = 0
        lastPlaybackTime = -1
        if !items.isEmpty { startDisplayLink() } else { stopDisplayLink() }
    }

    func reset() {
        clearActiveSprites()
        items = []
        cursor = 0
        lastPlaybackTime = -1
        stopDisplayLink()
    }

    func applyStyleConfig() {
        alpha = DanmakuConfig.opacity
        let font = UIFont.systemFont(ofSize: DanmakuConfig.fontSize, weight: .semibold)
        for sp in active {
            sp.label.font = font
        }
    }

    /// 播放器进度推进时调用（0.5s 拍）：自动检测 Seek 跳跃并按时间窗发射弹幕。
    func sync(playbackTime: Double) {
        guard isDanmakuEnabled, !isPaused, !items.isEmpty, bounds.width > 40, bounds.height > 40 else {
            return
        }
        alpha = DanmakuConfig.opacity
        // 检测 Seek 回退或大幅前跳（>2.5s）：清屏并二分重定位游标
        if lastPlaybackTime < 0 || playbackTime < lastPlaybackTime - 0.8 || playbackTime > lastPlaybackTime + 2.5 {
            clearActiveSprites()
            cursor = lowerBound(for: max(0, playbackTime - 0.2))
        }
        lastPlaybackTime = playbackTime

        // 每次最多发射 6 条，防止高能瞬间卡顿或满屏堆叠
        var emitted = 0
        while cursor < items.count && items[cursor].time <= playbackTime + 0.15 {
            let item = items[cursor]
            cursor += 1
            if playbackTime - item.time <= 1.2, emitted < 6 {
                emit(item)
                emitted += 1
            }
        }
    }

    private func lowerBound(for time: Double) -> Int {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func emit(_ item: DanmakuItem) {
        let fontSize = DanmakuConfig.fontSize
        let lineH = ceil(fontSize * 1.42)
        let usableH = max(lineH, bounds.height * DanmakuConfig.areaFraction)
        let maxTracks = max(1, Int(usableH / lineH))

        let label = dequeueLabel()
        label.text = item.text
        label.textColor = item.color
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)
        label.sizeToFit()
        let w = ceil(label.bounds.width + 6)
        let h = lineH

        switch item.mode {
        case .scroll:
            let duration = max(3.5, DanmakuConfig.baseDuration)
            let speed = (bounds.width + w) / CGFloat(duration)
            guard let track = findAvailableScrollTrack(maxTracks: maxTracks, newSpeed: speed) else {
                recycleLabel(label)
                return
            }
            let y = 8 + CGFloat(track) * lineH
            label.frame = CGRect(x: bounds.width + 8, y: y, width: w, height: h)
            addSubview(label)
            active.append(ActiveSprite(label: label, mode: .scroll, track: track, speed: speed, remaining: duration + 2))

        case .top, .bottom:
            guard let track = findAvailableFixedTrack(mode: item.mode, maxTracks: min(maxTracks, 4)) else {
                recycleLabel(label)
                return
            }
            let y = (item.mode == .top)
                ? (8 + CGFloat(track) * lineH)
                : max(8, bounds.height - 16 - CGFloat(track + 1) * lineH)
            label.frame = CGRect(x: floor((bounds.width - w) / 2), y: y, width: w, height: h)
            addSubview(label)
            active.append(ActiveSprite(label: label, mode: item.mode, track: track, speed: 0, remaining: 3.8))
        }
    }

    private func findAvailableScrollTrack(maxTracks: Int, newSpeed: CGFloat) -> Int? {
        for t in 0..<maxTracks {
            var ok = true
            for sp in active where sp.mode == .scroll && sp.track == t {
                let tailX = sp.label.frame.maxX
                // 前一条弹幕尾巴还没完全进入屏幕 + 留白，不能放
                if tailX > bounds.width - 20 { ok = false; break }
                // 追尾检测：如果新弹幕更快，检查在旧弹幕离开左边界前是否会追上
                if newSpeed > sp.speed, sp.speed > 1 {
                    let oldRemainingSec = tailX / sp.speed
                    let newTravel = newSpeed * oldRemainingSec
                    if newTravel > bounds.width - 16 { ok = false; break }
                }
            }
            if ok { return t }
        }
        return nil
    }

    private func findAvailableFixedTrack(mode: DanmakuItem.Mode, maxTracks: Int) -> Int? {
        for t in 0..<maxTracks {
            if !active.contains(where: { $0.mode == mode && $0.track == t }) {
                return t
            }
        }
        return nil
    }

    private func dequeueLabel() -> UILabel {
        if let recycled = pool.popLast() { return recycled }
        let lbl = UILabel()
        lbl.numberOfLines = 1
        lbl.layer.shadowColor = UIColor.black.cgColor
        lbl.layer.shadowOpacity = 0.88
        lbl.layer.shadowRadius = 1.6
        lbl.layer.shadowOffset = CGSize(width: 0.8, height: 0.8)
        return lbl
    }

    private func recycleLabel(_ lbl: UILabel) {
        lbl.removeFromSuperview()
        if pool.count < 80 { pool.append(lbl) }
    }

    private func clearActiveSprites() {
        for sp in active { recycleLabel(sp.label) }
        active.removeAll()
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastFrameTimestamp = 0
        let dl = CADisplayLink(target: self, selector: #selector(tick(_:)))
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTimestamp = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = link.timestamp
            return
        }
        let rawDt = min(0.1, max(0, link.timestamp - lastFrameTimestamp))
        lastFrameTimestamp = link.timestamp
        guard !isPaused, isDanmakuEnabled, !active.isEmpty else { return }

        let dt = rawDt * Double(max(0.25, playbackRate))
        var i = active.count - 1
        while i >= 0 {
            let sp = active[i]
            if sp.mode == .scroll {
                sp.label.frame.origin.x -= sp.speed * CGFloat(dt)
                if sp.label.frame.maxX < -10 {
                    recycleLabel(sp.label)
                    active.remove(at: i)
                }
            } else {
                sp.remaining -= dt
                if sp.remaining <= 0 {
                    recycleLabel(sp.label)
                    active.remove(at: i)
                }
            }
            i -= 1
        }
    }
}

private extension Double {
    var finiteValue: Double { isFinite && !isNaN ? self : 0 }
}
