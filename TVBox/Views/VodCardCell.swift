import UIKit

final class VodCardCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()
    private let sourceBadge = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 5
        imageView.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        contentView.addSubview(imageView)

        sourceBadge.font = .systemFont(ofSize: 9, weight: .semibold)
        sourceBadge.textColor = .white
        sourceBadge.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        sourceBadge.textAlignment = .center
        sourceBadge.layer.cornerRadius = 3
        sourceBadge.clipsToBounds = true
        imageView.addSubview(sourceBadge)

        noteLabel.font = .systemFont(ofSize: 10, weight: .bold)
        noteLabel.textColor = .white
        noteLabel.backgroundColor = UIColor.orange.withAlphaComponent(0.9)
        noteLabel.textAlignment = .center
        noteLabel.layer.cornerRadius = 4
        noteLabel.clipsToBounds = true
        imageView.addSubview(noteLabel)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.numberOfLines = 2
        contentView.addSubview(titleLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 38)
        sourceBadge.frame = CGRect(x: 3, y: 3, width: sourceBadge.bounds.width > 0 ? sourceBadge.bounds.width : 40, height: 14)
        noteLabel.frame = CGRect(x: 4, y: imageView.frame.maxY - 20, width: noteLabel.bounds.width > 0 ? noteLabel.bounds.width : 60, height: 16)
        titleLabel.frame = CGRect(x: 2, y: imageView.frame.maxY + 4, width: bounds.width - 4, height: 28)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ video: Movie.Video) {
        titleLabel.text = video.name

        // Source badge
        let srcName = sourceName(for: video.sourceKey)
        sourceBadge.text = " \(srcName) "
        sourceBadge.isHidden = srcName.isEmpty
        sourceBadge.sizeToFit()
        var f = sourceBadge.frame
        f.size.height = 15
        sourceBadge.frame = f

        noteLabel.text = video.note.isEmpty ? "" : " \(video.note) "
        noteLabel.isHidden = video.note.isEmpty
        noteLabel.sizeToFit()
        noteLabel.frame = CGRect(x: 4, y: noteLabel.frame.minY, width: min(noteLabel.bounds.width + 8, bounds.width - 8), height: 16)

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
