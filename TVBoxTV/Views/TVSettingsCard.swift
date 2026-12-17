import UIKit

/// tvOS 可聚焦设置卡片(对齐 iPad SettingsCardView + 安卓瀑布流):左项名、右值 + "›",
/// 焦点缩放 + 阴影 + 橙色描边;点按 = .primaryActionTriggered。
final class TVSettingsCard: UIControl {
    var onTap: (() -> Void)?

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let chevronLabel = UILabel()
    private var valueProvider: (() -> String)?
    private var destructive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(hex: "1C1F26")
        layer.cornerRadius = 8
        layer.masksToBounds = false

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        valueLabel.textColor = UIColor(hex: "B9C2D6")
        valueLabel.font = .systemFont(ofSize: 14)
        valueLabel.textAlignment = .right
        valueLabel.lineBreakMode = .byTruncatingMiddle

        chevronLabel.text = "›"
        chevronLabel.textColor = UIColor(hex: "6E7893")
        chevronLabel.font = .systemFont(ofSize: 17)
        chevronLabel.textAlignment = .center

        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(chevronLabel)

        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap?() }

    func set(title: String, value: @escaping () -> String, destructive: Bool) {
        titleLabel.text = title
        titleLabel.textColor = destructive ? UIColor(hex: "E24A4A") : .white
        valueProvider = value
        self.destructive = destructive
        valueLabel.text = value()
    }

    func refresh() {
        valueLabel.text = valueProvider?() ?? ""
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let midY = (b.height - 20) / 2
        let titleX: CGFloat = 16
        let valueRight = b.width - 38
        let valueMin: CGFloat = 28
        let titleMax = max(0, valueRight - titleX - 10 - valueMin)
        let titleW = min(titleLabel.intrinsicContentSize.width + 6, titleMax)
        titleLabel.frame = CGRect(x: titleX, y: midY, width: max(titleW, 0), height: 20)
        chevronLabel.frame = CGRect(x: b.width - 30, y: midY, width: 14, height: 20)
        let valueW = max(0, valueRight - titleLabel.frame.maxX - 10)
        valueLabel.frame = CGRect(x: valueRight - valueW, y: midY, width: valueW, height: 20)
    }

    override var canBecomeFocused: Bool { true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
            self.layer.shadowOpacity = focused ? 0.55 : 0
            self.layer.shadowRadius = 12
            self.layer.shadowOffset = CGSize(width: 0, height: 6)
            self.layer.borderColor = UIColor(hex: "1890FF").cgColor
            self.layer.borderWidth = focused ? 2.5 : 0
            if focused { self.backgroundColor = UIColor(hex: "262B36") }
            else { self.backgroundColor = self.destructive ? UIColor(hex: "3A2024") : UIColor(hex: "1C1F26") }
        }
    }
}
