import AppKit

/// 直播频道卡片:logo + 频道名 + 源数角标。
final class ChannelCollectionViewItem: NSCollectionViewItem {
    private let logoImageView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let sourceBadge = NSTextField(labelWithString: "")

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        root.layer?.masksToBounds = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        logoImageView.imageScaling = .scaleProportionallyUpOrDown
        logoImageView.wantsLayer = true
        logoImageView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor
        view.addSubview(logoImageView)

        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.textColor = .white
        nameLabel.alignment = .center
        nameLabel.maximumNumberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        view.addSubview(nameLabel)

        sourceBadge.font = .systemFont(ofSize: 10, weight: .semibold)
        sourceBadge.textColor = .white
        sourceBadge.drawsBackground = true
        sourceBadge.backgroundColor = NSColor(hex: "BD0CADE2")
        sourceBadge.alignment = .center
        sourceBadge.wantsLayer = true
        sourceBadge.layer?.cornerRadius = 4
        sourceBadge.layer?.masksToBounds = true
        view.addSubview(sourceBadge)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let b = view.bounds
        let logoH = b.height - 30
        logoImageView.frame = NSRect(x: 0, y: 30, width: b.width, height: logoH)
        nameLabel.frame = NSRect(x: 4, y: 4, width: b.width - 8, height: 18)
        if !sourceBadge.isHidden {
            sourceBadge.sizeToFit()
            let sw = min(sourceBadge.fittingSize.width + 8, b.width - 8)
            sourceBadge.frame = NSRect(x: b.width - sw - 4, y: b.height - 18, width: sw, height: 16)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        logoImageView.image = nil
    }

    func configure(channel: LiveChannelItem) {
        nameLabel.stringValue = channel.channelName
        sourceBadge.stringValue = "\(channel.sourceNum)源"
        sourceBadge.isHidden = channel.sourceNum <= 1
        if channel.logo.isEmpty {
            logoImageView.image = nil
        } else {
            logoImageView.loadImage(url: channel.logo)
        }
        view.needsLayout = true
    }
}
