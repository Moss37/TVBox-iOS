import AppKit

/// 选集格子:圆角方块,底色恒定(`DetailSpec.chipHex` @ `chipAlpha`),
/// **选中只把文字换成青色**(`DetailSpec.episodeSelectedHex`)—— 对齐安卓 `SeriesAdapter`
/// 的做法(它只 setTextColor(color_02F8E1),不动 item 背景)。
final class EpisodeCollectionViewItem: NSCollectionViewItem {
    private let label = NSTextField(labelWithString: "")

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 6
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor(hex: DetailSpec.chipHex)
            .withAlphaComponent(DetailSpec.chipAlpha).cgColor
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        label.font = .systemFont(ofSize: 12)
        label.textColor = NSColor.white.withAlphaComponent(0.8)
        label.alignment = .center
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    func configure(text: String, isSelected: Bool) {
        label.stringValue = text
        label.font = isSelected
            ? NSFont.systemFont(ofSize: 12, weight: .semibold)
            : NSFont.systemFont(ofSize: 12)
        label.textColor = isSelected
            ? NSColor(hex: DetailSpec.episodeSelectedHex)
            : NSColor.white.withAlphaComponent(0.8)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.stringValue = ""
        label.textColor = NSColor.white.withAlphaComponent(0.8)
    }
}
