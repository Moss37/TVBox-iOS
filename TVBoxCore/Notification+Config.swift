import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
typealias TVBoxPlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
typealias TVBoxPlatformImage = NSImage
#endif

// 配置加载成功通知(首页、直播页监听此通知自动刷新)
extension Notification.Name {
    static let configDidReload = Notification.Name("tvbox.configDidReload")
    /// 直播频道解析完成:parseLives 在配置加载后异步执行,完成后 broadcast,
    /// 直播页(读 liveChannelGroupList)据此刷新——否则 configDidReload 发出时
    /// 直播列表还是空的,parseLives 完成后再更新就没有通知可刷新了。
    static let liveChannelsDidLoad = Notification.Name("tvbox.liveChannelsDidLoad")
    /// 内置 Android 虚拟机状态变更通知（设置页、状态栏据此刷新）。
    static let spiderVMStateDidChange = Notification.Name("tvbox.spiderVMStateDidChange")
    static let tvboxWallpaperDidChange = Notification.Name("tvboxWallpaperDidChange")
}

/// 跨平台影视仓全局壁纸管理器（iOS / iPadOS / tvOS / macOS 共享）。
final class WallpaperManager {
    static let shared = WallpaperManager()

    private static let resetKey = "tvbox_wallpaper_user_reset"
    private let lock = NSLock()
    private var cachedImage: TVBoxPlatformImage?
    private var isFetching = false

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        return URLSession(configuration: cfg)
    }()

    private init() {
        cachedImage = loadFromDisk()
    }

    var currentImage: TVBoxPlatformImage? {
        lock.lock()
        defer { lock.unlock() }
        return cachedImage
    }

    var hasCustomWallpaper: Bool {
        currentImage != nil
    }

    private var fileURL: URL {
        #if os(tvOS)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        let dir = base.appendingPathComponent("TVBox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("wallpaper.img")
    }

    func autoLoadIfNeeded(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: Self.resetKey) { return }
        if currentImage != nil { return }
        Task {
            _ = try? await refreshWallpaper(from: trimmed)
        }
    }

    @discardableResult
    func refreshWallpaper(from urlString: String) async throws -> TVBoxPlatformImage {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "WallpaperManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "当前线路未配置壁纸地址"])
        }
        guard let url = Self.resolveURL(trimmed) else {
            throw NSError(domain: "WallpaperManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "壁纸地址格式无效"])
        }

        lock.lock()
        if isFetching {
            lock.unlock()
            throw NSError(domain: "WallpaperManager", code: -3, userInfo: [NSLocalizedDescriptionKey: "正在切换壁纸，请稍候"])
        }
        isFetching = true
        lock.unlock()
        defer {
            lock.lock()
            isFetching = false
            lock.unlock()
        }

        var reqURL = url
        if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var q = comps.queryItems ?? []
            q.append(URLQueryItem(name: "_t", value: "\(Int(Date().timeIntervalSince1970 * 1000))"))
            comps.queryItems = q
            if let bust = comps.url { reqURL = bust }
        }
        var req = URLRequest(url: reqURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await Self.session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "WallpaperManager", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "壁纸请求失败 (HTTP \(http.statusCode))"])
        }
        guard let decoded = Self.decodeImage(data: data, maxDimension: 1920) else {
            throw NSError(domain: "WallpaperManager", code: -4, userInfo: [NSLocalizedDescriptionKey: "返回的不是有效图片"])
        }

        try? data.write(to: fileURL, options: .atomic)
        UserDefaults.standard.set(false, forKey: Self.resetKey)
        lock.lock()
        cachedImage = decoded
        lock.unlock()

        await MainActor.run {
            NotificationCenter.default.post(name: .tvboxWallpaperDidChange, object: decoded)
        }
        return decoded
    }

    func resetWallpaper() {
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.set(true, forKey: Self.resetKey)
        lock.lock()
        cachedImage = nil
        lock.unlock()

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .tvboxWallpaperDidChange, object: nil)
        }
    }

    private func loadFromDisk() -> TVBoxPlatformImage? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        return Self.decodeImage(data: data, maxDimension: 1920)
    }

    private static func resolveURL(_ raw: String) -> URL? {
        if let u = URL(string: raw), u.scheme != nil { return u }
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let u = URL(string: encoded), u.scheme != nil {
            return u
        }
        return nil
    }

    private static func decodeImage(data: Data, maxDimension: CGFloat) -> TVBoxPlatformImage? {
        let cfData = data as CFData
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithData(cfData, opts as CFDictionary) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                #if canImport(UIKit)
                return UIImage(cgImage: cg)
                #elseif canImport(AppKit)
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                #endif
            }
        }
        #if canImport(UIKit)
        return UIImage(data: data)
        #elseif canImport(AppKit)
        return NSImage(data: data)
        #endif
    }
}

#if canImport(UIKit)
final class WallpaperBackgroundView: UIView {
    private let imageView = UIImageView()
    private let dimOverlay = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = .clear

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)

        dimOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        dimOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(dimOverlay)

        apply(image: WallpaperManager.shared.currentImage, animated: false)
        NotificationCenter.default.addObserver(self, selector: #selector(handleWallpaperChange(_:)), name: .tvboxWallpaperDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        dimOverlay.frame = bounds
    }

    @objc private func handleWallpaperChange(_ note: Notification) {
        apply(image: WallpaperManager.shared.currentImage, animated: true)
    }

    private func apply(image: UIImage?, animated: Bool) {
        if animated {
            UIView.transition(with: self, duration: 0.3, options: .transitionCrossDissolve) {
                self.imageView.image = image
                self.isHidden = (image == nil)
            }
        } else {
            imageView.image = image
            isHidden = (image == nil)
        }
    }
}

extension UIViewController {
    private static var wallpaperTag: Int { 0x5750_4247 }

    func installWallpaperBackground() {
        if let existing = view.viewWithTag(Self.wallpaperTag) {
            view.sendSubviewToBack(existing)
            return
        }
        let bg = WallpaperBackgroundView(frame: view.bounds)
        bg.tag = Self.wallpaperTag
        view.insertSubview(bg, at: 0)
    }
}
#endif
