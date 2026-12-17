import UIKit

/// tvOS 通用操作按钮(底部动作条 / 设置行右侧):橙底白字,焦点缩放 + 阴影。
final class TVActionButton: UIButton {
    init(title: String, icon: String? = nil) {
        super.init(frame: .zero)
        var config = UIButton.Configuration.filled()
        config.title = title
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20)
        config.background.backgroundColor = UIColor(hex: "FF8C00")
        config.background.cornerRadius = 10
        config.baseForegroundColor = .white
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 17, weight: .semibold)
            return out
        }
        if let icon {
            config.image = UIImage(systemName: icon)
            config.imagePadding = 8
        }
        configuration = config
    }
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
            self.layer.shadowOpacity = focused ? 0.5 : 0
            self.layer.shadowRadius = 10
            self.layer.shadowOffset = CGSize(width: 0, height: 6)
            if var cfg = self.configuration {
                var bg = cfg.background
                bg.backgroundColor = focused ? UIColor(hex: "FFA62B") : UIColor(hex: "FF8C00")
                cfg.background = bg
                self.configuration = cfg
            }
        }
    }
}
