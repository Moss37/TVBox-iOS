import UIKit

/// tvOS 次级操作按钮(暂停/取消/刷新等):灰底白字,焦点缩放 + 阴影。
/// 主操作统一用 TVActionButton(橙底),次级操作用本类。
final class TVGhostButton: UIButton {
    init(title: String, icon: String? = nil) {
        super.init(frame: .zero)
        if let icon {
            setImage(UIImage(systemName: icon), for: .normal)
            imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)
        }
        setTitle(title, for: .normal)
        setTitleColor(.white, for: .normal)
        tintColor = .white
        titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        backgroundColor = UIColor.white.withAlphaComponent(0.1)
        layer.cornerRadius = 10
        contentEdgeInsets = UIEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.06, y: 1.06) : .identity
            self.layer.shadowOpacity = focused ? 0.5 : 0
            self.layer.shadowRadius = 10
            self.layer.shadowOffset = CGSize(width: 0, height: 6)
        }
    }
}
