import AppKit

/// 左上原点坐标系(与 iPad/安卓一致),便于海报卡片按「上→下」直觉布局。
private final class FlippedContainer: NSView {
    override var isFlipped: Bool { true }
}

/// aspect-fill(等比放大 + 居中裁剪)的海报视图:NSImageView 只有 fit 的 imageScaling,
/// 3:4 封面放进 1:1.75 竖卡会上下留黑。自绘对齐 iPad 的 `.scaleAspectFill`(与安卓 centerCrop 一致),
/// 每次 draw 按当前 image + bounds 重算,不依赖 image 到达后的重排时机。
private final class PosterFillView: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
        guard let image = image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        let rect = NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: false,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

/// 安卓 TVBoxOS 风海报卡片(NSCollectionViewItem),对齐 `item_user_hot_vod.xml`:
/// 图片撑满整格;左上「豆瓣热播 / 来源名」角标(`#99000000`);底部标题条上方左侧评分角标(`#3D3D3D`);
/// 底部 `#99000000` 半透明黑条内居中单行标题。
/// 所有覆盖层挂在 flipped 根视图上(NSImageView 子视图坐标系不随父翻转,故不挂在图片上)。
final class VodCardCollectionViewItem: NSCollectionViewItem {
    private let posterImageView = PosterFillView()
    private let topBadge = NSTextField(labelWithString: "")   // 左上:豆瓣热播 / 来源名
    private let rateBadge = NSTextField(labelWithString: "")  // 底部标题上方:评分 / 备注
    private let bottomBand = NSView()
    private let titleLabel = NSTextField(labelWithString: "")

    override func loadView() {
        let root = FlippedContainer()
        root.wantsLayer = true
        root.layer?.cornerRadius = 6
        root.layer?.masksToBounds = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // 无 imageScaling:PosterFillView 自绘 aspect-fill(裁剪铺满),fit 会上下留黑
        posterImageView.wantsLayer = true
        posterImageView.layer?.cornerRadius = 6
        posterImageView.layer?.masksToBounds = true
        posterImageView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor
        view.addSubview(posterImageView)

        // 底部标题条(#99000000)
        bottomBand.wantsLayer = true
        bottomBand.layer?.backgroundColor = NSColor(hex: "99000000").cgColor
        view.addSubview(bottomBand)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        bottomBand.addSubview(titleLabel)

        // 左上角标:豆瓣热播 / 来源名(#99000000 半透明黑)
        styleBadge(topBadge, font: .systemFont(ofSize: 12, weight: .semibold),
                   bg: NSColor(hex: "99000000"))
        view.addSubview(topBadge)

        // 评分角标(#3D3D3D),位于标题条上方左侧
        styleBadge(rateBadge, font: .systemFont(ofSize: 11, weight: .semibold),
                   bg: NSColor(hex: "3D3D3D"))
        view.addSubview(rateBadge)
    }

    private func styleBadge(_ tf: NSTextField, font: NSFont, bg: NSColor) {
        tf.font = font
        tf.textColor = .white
        tf.drawsBackground = true
        tf.backgroundColor = bg
        tf.alignment = .center
        tf.maximumNumberOfLines = 1
        tf.lineBreakMode = .byTruncatingTail
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 4
        tf.layer?.masksToBounds = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let b = view.bounds
        posterImageView.frame = b

        // 底部标题条(flipped 坐标:y 越大越靠下)
        let bandH: CGFloat = 30
        bottomBand.frame = NSRect(x: 0, y: b.height - bandH, width: b.width, height: bandH)
        titleLabel.frame = NSRect(x: 8, y: 0, width: b.width - 16, height: bandH)

        // 左上角标
        if !topBadge.isHidden {
            topBadge.sizeToFit()
            let tw = min(topBadge.fittingSize.width + 10, b.width - 12)
            topBadge.frame = NSRect(x: 6, y: 6, width: tw, height: 20)
        }
        // 评分角标:贴着标题条上方,左对齐
        if !rateBadge.isHidden {
            rateBadge.sizeToFit()
            let rw = min(rateBadge.fittingSize.width + 10, b.width - 12)
            rateBadge.frame = NSRect(x: 6, y: b.height - bandH - 4 - 20, width: rw, height: 20)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        posterImageView.image = nil
        posterImageView.loadImage(url: "")  // 回到占位
    }

    func configure(_ video: Movie.Video) {
        titleLabel.stringValue = video.name

        // 左上角标:豆瓣兜底榜 → 「豆瓣热播」;否则显示来源名(对齐安卓 tvRate 的 HOME_REC 逻辑)
        let topText: String
        if video.tag == "douban_hot" {
            topText = "豆瓣热播"
        } else {
            topText = sourceName(for: video.sourceKey)
        }
        topBadge.stringValue = topText.isEmpty ? "" : " \(topText) "
        topBadge.isHidden = topText.isEmpty

        // 评分/备注角标
        rateBadge.stringValue = video.note.isEmpty ? "" : " \(video.note) "
        rateBadge.isHidden = video.note.isEmpty

        if video.pic.isEmpty {
            posterImageView.image = nil
        } else {
            posterImageView.loadImage(url: video.pic)
        }
        view.needsLayout = true
    }

    private func sourceName(for key: String) -> String {
        guard !key.isEmpty else { return "" }
        if let n = SourceNameCache.shared.get(key) { return n }
        if key.hasPrefix("csp_") {
            let s = String(key.dropFirst(4))
            if let i = s.firstIndex(of: ".") { return String(s[..<i]) }
            return s
        }
        return key.count > 12 ? String(key.prefix(10)) + "…" : key
    }
}
