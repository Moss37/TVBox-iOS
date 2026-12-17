import UIKit

/// 安卓 TVBoxOS 风海报卡片(对齐 `item_user_hot_vod.xml`):图片撑满整格;
/// 左上「豆瓣热播 / 来源名」角标(`#99000000`);底部标题条上方左侧评分角标(`#3D3D3D`);
/// 底部 `#99000000` 半透明黑条内居中单行标题。
final class VodCardCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let topBadge = PaddingLabel()    // 左上:豆瓣热播 / 来源名
    private let rateBadge = PaddingLabel()   // 底部标题上方:评分 / 备注
    private let bottomBand = UIView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 6
        imageView.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        contentView.addSubview(imageView)

        // 左上角标:豆瓣热播 / 来源名(#99000000 半透明黑)
        styleBadge(topBadge, font: .systemFont(ofSize: 18, weight: .semibold), bg: UIColor(hex: "99000000"))
        imageView.addSubview(topBadge)

        // 底部半透明黑条 + 居中单行标题
        bottomBand.backgroundColor = UIColor(hex: "99000000")
        imageView.addSubview(bottomBand)

        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        bottomBand.addSubview(titleLabel)

        // 评分角标(#3D3D3D),位于标题条上方左侧
        styleBadge(rateBadge, font: .systemFont(ofSize: 11, weight: .semibold), bg: UIColor(hex: "3D3D3D"))
        imageView.addSubview(rateBadge)
    }

    private func styleBadge(_ label: PaddingLabel, font: UIFont, bg: UIColor) {
        label.font = font
        label.textColor = .white
        label.backgroundColor = bg
        label.textAlignment = .center
        label.layer.cornerRadius = 4
        label.clipsToBounds = true
        label.textInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds

        // 排版随卡片宽度等比缩放:首页/搜索的列数现在是按宽度自适应的(见 PadMetrics),
        // 卡片宽度会在 ~168–224pt 之间浮动。上限即 5 列(≈224pt)时的原始取值,
        // 这样列数变多时标题不会被挤掉,列数少时观感不变。
        let w = bounds.width
        let bandH = min(40, max(28, (w * 0.19).rounded()))
        let titleSize = min(20, max(13, (w * 0.095).rounded()))
        let topSize = min(18, max(12, (w * 0.085).rounded()))
        let topH = min(28, max(20, (topSize * 1.55).rounded()))
        let rateSize = min(11, max(9, (w * 0.055).rounded()))
        let rateH = min(20, max(15, (rateSize * 1.7).rounded()))

        // 只在真的变了时才写 font:font 的 setter 会 invalidateIntrinsicContentSize()
        // 并把父视图标脏,无条件赋值等于每次布局都自找一轮额外布局。
        setFontIfNeeded(titleLabel, size: titleSize)
        setFontIfNeeded(topBadge, size: topSize)
        setFontIfNeeded(rateBadge, size: rateSize)

        bottomBand.frame = CGRect(x: 0, y: bounds.height - bandH, width: w, height: bandH)
        titleLabel.frame = CGRect(x: 8, y: 0, width: max(0, w - 16), height: bandH)

        if !topBadge.isHidden {
            let tw = min(topBadge.intrinsicContentSize.width, w - 12)
            topBadge.frame = CGRect(x: 6, y: 8, width: max(0, tw), height: topH)
        }
        if !rateBadge.isHidden {
            let rw = min(rateBadge.intrinsicContentSize.width, w - 12)
            rateBadge.frame = CGRect(x: 6, y: bounds.height - bandH - 4 - rateH, width: max(0, rw), height: rateH)
        }
    }

    private func setFontIfNeeded(_ label: UILabel, size: CGFloat) {
        guard abs(label.font.pointSize - size) > 0.5 else { return }
        label.font = .systemFont(ofSize: size, weight: .semibold)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ video: Movie.Video) {
        titleLabel.text = video.name

        // 左上角标:豆瓣兜底榜 → 「豆瓣热播」;否则显示来源名(对齐安卓 tvRate 的 HOME_REC 逻辑)
        let topText = video.tag == "douban_hot" ? "豆瓣热播" : sourceName(for: video.sourceKey)
        topBadge.text = topText
        topBadge.isHidden = topText.isEmpty

        // 评分/备注角标
        rateBadge.text = video.note
        rateBadge.isHidden = video.note.isEmpty

        imageView.image = UIImage(named: "placeholder")
        if !video.pic.isEmpty { imageView.loadImage(url: video.pic) }

        setNeedsLayout()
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

/// 带内边距的 UILabel(角标用),避免文字贴边。
final class PaddingLabel: UILabel {
    var textInsets: UIEdgeInsets = .zero {
        didSet { invalidateIntrinsicContentSize() }
    }
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: textInsets))
    }
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + textInsets.left + textInsets.right,
                      height: s.height + textInsets.top + textInsets.bottom)
    }
}
