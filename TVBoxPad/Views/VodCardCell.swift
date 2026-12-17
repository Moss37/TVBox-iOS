import UIKit

/// 影视仓风格圆角海报卡片：
/// - 整卡为完整海报（圆角 8pt），底部叠加半透明黑条显示单行白字片名；
/// - 片名条正上方左对齐半透明黑底圆角备注/评分胶囊（如 `8.1`、`已完结 共60集`）；
/// - 左上角支持两种源角标：首页暗黑半透明（如 `豆瓣热播`）或搜索结果页天蓝实底 `#0CADE2`（如 `❤量子资源2`）；
/// - 焦点/高亮态带 2pt 纯白描边。
final class VodCardCell: UICollectionViewCell {
    enum SourceBadgeStyle {
        case dark
        case blue
    }

    private let cardContainer = UIView()
    private let imageView = UIImageView()
    private let titleBar = UIView()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()
    private let sourceBadge = UILabel()

    override var isHighlighted: Bool {
        didSet { updateBorder(focused: isHighlighted || isSelected) }
    }

    override var isSelected: Bool {
        didSet { updateBorder(focused: isHighlighted || isSelected) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        cardContainer.clipsToBounds = true
        cardContainer.layer.cornerRadius = 8
        cardContainer.layer.borderWidth = 1
        cardContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
        cardContainer.backgroundColor = UIColor(hex: "161618")
        contentView.addSubview(cardContainer)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = UIColor(hex: "161618")
        cardContainer.addSubview(imageView)

        titleBar.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        cardContainer.addSubview(titleBar)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleBar.addSubview(titleLabel)

        noteLabel.font = .systemFont(ofSize: 10, weight: .medium)
        noteLabel.textColor = .white
        noteLabel.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        noteLabel.textAlignment = .center
        noteLabel.layer.cornerRadius = 4
        noteLabel.clipsToBounds = true
        cardContainer.addSubview(noteLabel)

        sourceBadge.font = .systemFont(ofSize: 10, weight: .medium)
        sourceBadge.textColor = .white
        sourceBadge.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        sourceBadge.textAlignment = .center
        sourceBadge.layer.cornerRadius = 4
        sourceBadge.clipsToBounds = true
        cardContainer.addSubview(sourceBadge)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBorder(focused: Bool) {
        cardContainer.layer.borderWidth = focused ? 2 : 1
        cardContainer.layer.borderColor = focused
            ? UIColor.white.cgColor
            : UIColor.white.withAlphaComponent(0.10).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cardContainer.frame = contentView.bounds
        imageView.frame = cardContainer.bounds

        let barH: CGFloat = 26
        titleBar.frame = CGRect(x: 0, y: cardContainer.bounds.height - barH, width: cardContainer.bounds.width, height: barH)
        titleLabel.frame = CGRect(x: 6, y: 0, width: titleBar.bounds.width - 12, height: barH)

        if !sourceBadge.isHidden {
            let maxW = cardContainer.bounds.width - 10
            let fit = sourceBadge.sizeThatFits(CGSize(width: maxW, height: 18))
            let w = min(maxW, fit.width + 10)
            sourceBadge.frame = CGRect(x: 5, y: 5, width: w, height: 18)
        }
        if !noteLabel.isHidden {
            let maxW = cardContainer.bounds.width - 10
            let fit = noteLabel.sizeThatFits(CGSize(width: maxW, height: 18))
            let w = min(maxW, fit.width + 10)
            noteLabel.frame = CGRect(x: 5, y: titleBar.frame.minY - 22, width: w, height: 18)
        }
    }

    func configure(_ video: Movie.Video, badgeStyle: SourceBadgeStyle = .dark, badgeOverride: String? = nil) {
        titleLabel.text = video.name

        let srcName: String
        if let override = badgeOverride {
            srcName = override
        } else {
            srcName = sourceName(for: video.sourceKey)
        }
        sourceBadge.text = srcName
        sourceBadge.isHidden = srcName.isEmpty
        switch badgeStyle {
        case .dark:
            sourceBadge.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        case .blue:
            sourceBadge.backgroundColor = UIColor(hex: "0CADE2")
        }

        let trimmedNote = video.note.trimmingCharacters(in: .whitespacesAndNewlines)
        noteLabel.text = trimmedNote
        noteLabel.isHidden = trimmedNote.isEmpty

        imageView.image = UIImage(named: "placeholder")
        if !video.pic.isEmpty { imageView.loadImage(url: video.pic) }

        setNeedsLayout()
    }

    private func sourceName(for key: String) -> String {
        guard !key.isEmpty else { return "" }
        if key.caseInsensitiveCompare("csp_douban") == .orderedSame {
            return "豆瓣热播"
        }
        if let n = SourceNameCache.shared.get(key) { return n }
        if key.hasPrefix("csp_") {
            let s = String(key.dropFirst(4))
            if let i = s.firstIndex(of: ".") { return String(s[..<i]) }
            return s
        }
        return key.count > 12 ? String(key.prefix(10)) + "…" : key
    }
}
