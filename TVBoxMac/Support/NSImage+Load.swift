import AppKit
import ObjectiveC

// MARK: - NSImageView Async Load

/// 移植 iOS `UIImageView.loadImage` + 缓存。macOS 无 asset catalog 占位图,
/// 用程序生成的 1×1 半透明灰块占位,其余逻辑(缓存、@Referer=/@User-Agent= 后缀解析、
/// represented URL 竞态守卫)与 iOS 版完全一致。
extension NSImageView {
    private static var representedURLKey: UInt8 = 0
    private static var imageCache = NSCache<NSURL, NSImage>()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15; c.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: c)
    }()

    private static let placeholderImage: NSImage = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { rect in
        NSColor(white: 1, alpha: 0.08).setFill()
        rect.fill()
        return true
    }

    /// 清空海报内存缓存(设置页「清除图片缓存」用)。
    /// `imageCache` 是本文件的 private static,外部只清 `URLCache.shared` 是清不掉的
    /// —— 命中这层缓存的图会一直显示旧图,看着像「没清干净」。
    static func clearImageCache() {
        imageCache.removeAllObjects()
    }

    func loadImage(url: String, placeholder: NSImage? = nil) {
        let holder = placeholder ?? Self.placeholderImage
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
                guard let img = NSImage(data: data) else { return }
                Self.imageCache.setObject(img, forKey: u as NSURL)
                await MainActor.run {
                    let representedURL = objc_getAssociatedObject(self, &Self.representedURLKey) as? String
                    if representedURL == u.absoluteString { self.image = img }
                }
            } catch { /* keep placeholder */ }
        }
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
