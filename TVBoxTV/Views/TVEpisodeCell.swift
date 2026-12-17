import UIKit

/// 选集格子:圆角方块,底色恒定(安卓 color_6C3D3D3D),**选中只把文字染成青色 #02F8E1**
/// —— 对齐安卓 `SeriesAdapter`,不换底色,免得跟焦点态抢视觉。焦点 = 缩放 + 提亮底 + 阴影。
final class TVEpisodeCell: UICollectionViewCell {
    private let label = UILabel()

    private static var normalBackground: UIColor {
        UIColor(hex: DetailSpec.chipHex).withAlphaComponent(DetailSpec.chipAlpha)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true
        contentView.backgroundColor = TVEpisodeCell.normalBackground
        label.font = .systemFont(ofSize: 20)
        label.textColor = .white
        label.textAlignment = .center
        // 剧集名常常是「[5.04GB] 01.mp4」,中间截断能同时留住开头和扩展名
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, isSelected: Bool) {
        label.text = text
        label.font = .systemFont(ofSize: 20, weight: isSelected ? .bold : .regular)
        label.textColor = isSelected ? UIColor(hex: DetailSpec.episodeSelectedHex) : .white
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            if focused {
                self.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
                self.contentView.backgroundColor = UIColor.white.withAlphaComponent(0.28)
                self.layer.shadowColor = UIColor.black.cgColor
                self.layer.shadowOpacity = 0.6
                self.layer.shadowRadius = 12
                self.layer.shadowOffset = CGSize(width: 0, height: 8)
            } else {
                self.transform = .identity
                self.contentView.backgroundColor = TVEpisodeCell.normalBackground
                self.layer.shadowOpacity = 0
            }
        }
    }

    override var canBecomeFocused: Bool { true }
}
