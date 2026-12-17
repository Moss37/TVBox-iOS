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

// WallpaperManager 与 WallpaperBackgroundView 已迁移至 TVBoxCore/Notification+Config.swift 供全端共享。
