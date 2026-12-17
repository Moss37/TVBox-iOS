import UIKit

/// tvOS 海报卡(对齐安卓 `item_user_hot_vod.xml` + iPad VodCardCell):
/// 图片撑满整格;左上「豆瓣热播 / 来源名」角标;底部标题条上方左侧评分角标;
/// 底部半透明黑条内居中单行标题。焦点 = 缩放 1.08 + 阴影 + 橙色描边。
final class TVPosterCardCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let topBadge = PaddingLabel()    // 左上:豆瓣热播 / 来源名
    private let rateBadge = PaddingLabel()   // 底部标题上方:评分 / 备注
    private let bottomBand = UIView()
    private let titleLabel = UILabel()

    /// 获得焦点时回调(收藏/历史页底部动作条随聚焦集刷新)。
    var onFocus: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        imageView.backgroundColor = UIColor(hex: "1C1F26")
        contentView.addSubview(imageView)

        styleBadge(topBadge, font: .systemFont(ofSize: 16, weight: .semibold), bg: UIColor(hex: "99000000"))
        imageView.addSubview(topBadge)

        bottomBand.backgroundColor = UIColor(hex: "99000000")
        imageView.addSubview(bottomBand)

        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        bottomBand.addSubview(titleLabel)

        styleBadge(rateBadge, font: .systemFont(ofSize: 14, weight: .semibold), bg: UIColor(hex: "3D3D3D"))
        imageView.addSubview(rateBadge)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func styleBadge(_ label: PaddingLabel, font: UIFont, bg: UIColor) {
        label.font = font
        label.textColor = .white
        label.backgroundColor = bg
        label.textAlignment = .center
        label.layer.cornerRadius = 4
        label.clipsToBounds = true
        label.textInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds

        let bandH: CGFloat = 40
        bottomBand.frame = CGRect(x: 0, y: bounds.height - bandH, width: bounds.width, height: bandH)
        titleLabel.frame = CGRect(x: 8, y: 0, width: bounds.width - 16, height: bandH)

        if !topBadge.isHidden {
            let tw = min(topBadge.intrinsicContentSize.width, bounds.width - 12)
            topBadge.frame = CGRect(x: 6, y: 8, width: tw, height: 28)
        }
        if !rateBadge.isHidden {
            let rw = min(rateBadge.intrinsicContentSize.width, bounds.width - 12)
            rateBadge.frame = CGRect(x: 6, y: bounds.height - bandH - 6 - 26, width: rw, height: 26)
        }
    }

    func configure(_ video: Movie.Video) {
        titleLabel.text = video.name

        let topText = video.tag == "douban_hot" ? "豆瓣热播" : sourceName(for: video.sourceKey)
        topBadge.text = topText
        topBadge.isHidden = topText.isEmpty

        rateBadge.text = video.note
        rateBadge.isHidden = video.note.isEmpty

        imageView.image = nil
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

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        if focused { onFocus?() }
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            if focused {
                self.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                self.layer.shadowColor = UIColor.black.cgColor
                self.layer.shadowOpacity = 0.72
                self.layer.shadowRadius = 18
                self.layer.shadowOffset = CGSize(width: 0, height: 10)
                self.layer.cornerRadius = 8
                self.layer.borderColor = UIColor(hex: "1890FF").cgColor
                self.layer.borderWidth = 3
            } else {
                self.transform = .identity
                self.layer.shadowOpacity = 0
                self.layer.borderWidth = 0
            }
        }
    }
}

/// 带内边距的 UILabel(角标用),避免文字贴边。iPad VodCardCell 同款。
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
