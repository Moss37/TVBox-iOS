import UIKit

/// 分类 pill 单元格(安卓风纯文字):选中 = 白色粗体 + 橙色下划线,未选中 = 半透明白。
/// 焦点 = 轻微放大 + 白字增强。
final class TVCategoryPillCell: UICollectionViewCell {
    private let label = UILabel()
    private let underline = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(label)
        label.textAlignment = .center

        underline.backgroundColor = .orange
        underline.isHidden = true
        contentView.addSubview(underline)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ name: String, selected: Bool) {
        label.text = name
        label.textColor = selected ? .white : UIColor.white.withAlphaComponent(0.6)
        label.font = .systemFont(ofSize: 30, weight: selected ? .bold : .regular)
        underline.isHidden = !selected
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
        let uw: CGFloat = 64, uh: CGFloat = 6
        underline.frame = CGRect(x: (bounds.width - uw) / 2, y: bounds.height - uh - 14, width: uw, height: uh)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.18, y: 1.18) : .identity
            self.label.textColor = focused ? .white : (self.underline.isHidden ? UIColor.white.withAlphaComponent(0.6) : .white)
        }
    }

    override var canBecomeFocused: Bool { true }
}
