import AVFoundation
import TVVLCKit
import UIKit

/// 直播 CDN(虎牙等)会识别并封杀播放器默认 UA(ffmpeg/Lavf 直接 403、VLC 某些边缘会几秒后踢流)。
/// 与 iOS/Mac 一致,统一携带浏览器 UA。
private let playbackBrowserUserAgent = "Mozilla/5.0 (Linux; Android 10; SM-G960F) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.120 Mobile Safari/537.36"

/// tvOS 播放引擎抽象:系统 AVPlayer 或 TVVLCKit(libVLC)。对上层(详情/直播/控制层)统一接口。
/// tvOS 无 IJKMediaFramework,故协议里也没有 IJK 与 PiP 层。
protocol TVPlaybackEngine: AnyObject {
    var view: UIView { get }
    var isPlaying: Bool { get }
    var isMuted: Bool { get set }
    var currentTime: Double { get }
    var duration: Double { get }
    /// 直播画面比例(安卓 LivePlayerManager sc 取值:默认/16:9/4:3/填充/原始/裁剪)。
    /// 系统引擎映射 AVPlayerLayer.videoGravity,VLC 映射 videoAspectRatio;nil = 引擎默认。
    var aspectRatio: String? { get set }
    /// 当前视频画面尺寸(点);未知为 .zero。用于直播分辨率显示。
    var videoSize: CGSize { get }
    /// 当前下载速度(字节/秒);未知为 0。用于直播网速显示。
    var downloadSpeed: Double { get }
    var onReady: (() -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    /// headers: 需要自定义 HTTP 头(网盘 CDN 的 Video-Auth cookie / Referer)的流。
    /// AVPlayer 可用 AVURLAssetHTTPHeaderFieldsKey 携带;不确定时上层用 ensureEngineForHeaders 强制切 VLC。
    func load(url: URL, headers: [String: String])
    func play()
    func pause()
    func seek(to seconds: Double)
    func stop()
}

extension TVPlaybackEngine {
    /// 无自定义 header 的流:单参便利方法,转发到 load(url:headers:)。
    func load(url: URL) { load(url: url, headers: [:]) }
}

// MARK: - SystemPlaybackEngine (AVPlayer)

final class TVSystemPlaybackEngine: TVPlaybackEngine {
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
    var duration: Double {
        guard let item = player?.currentItem else { return 0 }
        let d = item.duration.seconds
        return d.isFinite && !d.isNaN ? d : 0
    }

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

    func load(url: URL, headers: [String: String]) {
        teardown()
        let item: AVPlayerItem
        if headers.isEmpty {
            item = AVPlayerItem(url: url)
        } else {
            let asset = AVURLAsset(url: url, options: Self.assetOptions(headers))
            item = AVPlayerItem(asset: asset)
        }
        let player = AVPlayer(playerItem: item)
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
    func stop() { teardown() }

    /// 把自定义 HTTP 头转成 AVURLAsset 的 options。
    /// 与 Mac 一致:SDK 头文件不再声明 AVURLAssetHTTPHeaderFieldsKey(符号仍导出、运行时仍生效),
    /// 用字符串字面量传整个 dict;User-Agent 走专用键 AVURLAssetHTTPUserAgentKey。
    private static func assetOptions(_ headers: [String: String]) -> [String: Any] {
        var rest = headers
        var options: [String: Any] = [:]
        if let ua = rest["User-Agent"] {
            options[AVURLAssetHTTPUserAgentKey] = ua
            rest.removeValue(forKey: "User-Agent")
        }
        if !rest.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = rest
        }
        return options
    }

    private func teardown() {
        statusObservation = nil
        player?.pause()
        player = nil
        surfaceView.playerLayer.player = nil
    }
}

// MARK: - VLCPlaybackEngine (TVVLCKit)

final class TVVLCPlaybackEngine: NSObject, TVPlaybackEngine, VLCMediaPlayerDelegate {
    let view: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    private let mediaPlayer = VLCMediaPlayer()
    private var didBecomeReady = false
    /// 用户播放意图:play() 置真 / pause() stop() 置假。直播流常驻 .buffering 却持续渲染,
    /// 直接拿 isPlaying 判断,缓冲瞬间图标会闪;用意图 + 时间推进综合判断。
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
            // VLC 只支持显式宽高比;等比/填充/原始走引擎默认。
            // videoAspectRatio 是 char*,libVLC 内部会拷贝,strdup 缓冲保留到下次替换时释放。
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

    func load(url: URL, headers: [String: String]) {
        didBecomeReady = false
        wantsPlayback = false
        mediaPlayer.stop()
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1000")
        media.addOption(":http-user-agent=\(playbackBrowserUserAgent)")
        // 网盘 CDN(UC/Quark 等)要求认证 cookie + Referer 才返回 206;VLC option 值遇空格截断,把 "; " 压成 ";"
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

// MARK: - Surface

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
