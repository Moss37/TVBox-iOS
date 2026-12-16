import ImageIO
import ObjectiveC
import UIKit

// MARK: - UIImageView Async Load

extension UIImageView {
    private static var representedURLKey: UInt8 = 0
    private static var imageCache = NSCache<NSURL, UIImage>()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15; c.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: c)
    }()

    func loadImage(url: String, placeholder: UIImage? = nil) {
        let holder = placeholder ?? UIImage(named: "placeholder")
        self.image = holder
        let imageRequest = ImageURLRequest(rawValue: url)
        guard let u = URL(string: imageRequest.url) else { return }
        objc_setAssociatedObject(self, &Self.representedURLKey, u.absoluteString, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        if let cached = Self.imageCache.object(forKey: u as NSURL) {
            image = cached; return
        }
        var req = URLRequest(url: u)
        req.setValue(imageRequest.userAgent ?? "Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let referer = imageRequest.referer {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        } else if let host = u.host {
            req.setValue("https://\(host)/", forHTTPHeaderField: "Referer")
        }

        Task {
            do {
                let (data, _) = try await Self.session.data(for: req)
                guard let img = UIImage(data: data) else { return }
                Self.imageCache.setObject(img, forKey: u as NSURL)
                await MainActor.run {
                    let representedURL = objc_getAssociatedObject(self, &Self.representedURLKey) as? String
                    if representedURL == u.absoluteString { self.image = img }
                }
            } catch { /* keep placeholder */ }
        }
    }

    /// 清空内存图片缓存。
    ///
    /// 设置页的「清除图片缓存」只清 `URLCache.shared` 是不够的:海报走的是本扩展里的
    /// 私有 `NSCache`,不清它的话已加载过的海报仍然从内存直出,用户会认为清理没生效。
    /// `imageCache` 是 `private`,只能在本文件里暴露入口(Swift 允许同文件的扩展访问)。
    ///
    /// 纯新增 API:手机端(TVBox target)没有调用点,行为不变。
    static func clearImageCache() {
        imageCache.removeAllObjects()
    }
}

/// TVBox spider image URLs may carry request headers as a suffix:
/// `image.jpg@Referer=https://example.com/@User-Agent=Mozilla/5.0`.
/// The suffix is metadata, not part of the URL path, and must be converted
/// to HTTP headers before requesting the image.
private struct ImageURLRequest {
    let url: String
    let referer: String?
    let userAgent: String?

    init(rawValue: String) {
        let markers = ["@Referer=", "@User-Agent="]
        let cut = markers.compactMap { rawValue.range(of: $0)?.lowerBound }.min()
        let base = cut.map { String(rawValue[..<$0]) } ?? rawValue
        var values: [String: String] = [:]

        if let range = rawValue.range(of: "@Referer=") {
            let start = range.upperBound
            let end: Range<String.Index>
            if let marker = rawValue[start...].range(of: "@User-Agent=") {
                end = start..<marker.lowerBound
            } else {
                end = start..<rawValue.endIndex
            }
            values["referer"] = String(rawValue[end])
        }
        if let range = rawValue.range(of: "@User-Agent=") {
            values["userAgent"] = String(rawValue[range.upperBound...])
        }

        url = base
        referer = values["referer"]?.removingPercentEncoding ?? values["referer"]
        userAgent = values["userAgent"]?.removingPercentEncoding ?? values["userAgent"]
    }
}

// MARK: - 影视仓全局壁纸管理（WallpaperManager + WallpaperBackgroundView）

extension Notification.Name {
    static let tvboxWallpaperDidChange = Notification.Name("tvboxWallpaperDidChange")
}

/// 对齐影视仓 `BaseActivity.changeWallpaper` 与 `ModelSettingFragment` 壁纸逻辑：
/// - 持久化到本地 `Library/Application Support/TVBox/wallpaper.img`，冷启动即同步加载无闪烁；
/// - 支持配置中 `wallpaper` 字段（含中文域名 / 302 随机壁纸接口）下载、降采样与全局通知刷新；
/// - 「重置壁纸」删除本地缓存并记住重置态，恢复纯黑背景，直到用户再次点击「换张壁纸」。
final class WallpaperManager {
    static let shared = WallpaperManager()

    private static let resetKey = "tvbox_wallpaper_user_reset"
    private let lock = NSLock()
    private var cachedImage: UIImage?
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

    var currentImage: UIImage? {
        lock.lock()
        defer { lock.unlock() }
        return cachedImage
    }

    var hasCustomWallpaper: Bool {
        currentImage != nil
    }

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("TVBox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("wallpaper.img")
    }

    /// 配置加载完成时调用：若本地尚无壁纸且用户未主动重置，自动按配置 `wallpaper` 地址拉取一张默认壁纸。
    func autoLoadIfNeeded(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: Self.resetKey) { return }
        if currentImage != nil { return }
        Task {
            _ = try? await refreshWallpaper(from: trimmed)
        }
    }

    /// 立即请求一张新壁纸落盘并广播全局刷新（点击「换张壁纸」触发）。
    @discardableResult
    func refreshWallpaper(from urlString: String) async throws -> UIImage {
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

        // 加随机查询参数破坏 CDN/中间代理缓存，确保每次「换张壁纸」拿到新图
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
        guard let decoded = Self.downsampledImage(data: data, maxDimension: 1920) ?? UIImage(data: data) else {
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

    /// 删除本地壁纸缓存，恢复默认纯黑背景（点击「重置壁纸」触发）。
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

    private func loadFromDisk() -> UIImage? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        return Self.downsampledImage(data: data, maxDimension: 1920) ?? UIImage(data: data)
    }

    /// 兼容中文域名（IDN）及未编码路径字符。
    private static func resolveURL(_ raw: String) -> URL? {
        if let u = URL(string: raw), u.scheme != nil { return u }
        if let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let u = URL(string: encoded), u.scheme != nil {
            return u
        }
        return nil
    }

    private static func downsampledImage(data: Data, maxDimension: CGFloat) -> UIImage? {
        let cfData = data as CFData
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(cfData, opts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 挂载在页面最底层的影视仓壁纸视图（`aspectFill` 壁纸 + 深色暗化遮罩，保证白色前景文案清晰可读）。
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

        // 影视仓同款暗化遮罩：保留壁纸氛围感，同时确保前景卡片/文字高对比度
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

    /// 在当前页面 `view` 最底层挂载影视仓全局壁纸背景视图（幂等，多次调用不重复添加）。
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
