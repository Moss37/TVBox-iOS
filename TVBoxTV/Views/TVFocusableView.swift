import UIKit

/// tvOS 可聚焦基类:获得焦点时缩放 + 阴影,失焦还原。
/// 子类通过 focusScale / focusShadowRadius 调参。
/// 继承 UIButton(而非 UIControl)以提供 setTitle / setTitleColor / titleLabel /
/// contentEdgeInsets 等按钮 API,供导航 chip / 播放按钮 / 设置行等复用。
class TVFocusableView: UIButton {
    var focusScale: CGFloat = 1.1
    var focusShadowRadius: CGFloat = 18

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            if focused {
                self.transform = CGAffineTransform(scaleX: self.focusScale, y: self.focusScale)
                self.layer.shadowColor = UIColor.black.cgColor
                self.layer.shadowOpacity = 0.65
                self.layer.shadowRadius = self.focusShadowRadius
                self.layer.shadowOffset = CGSize(width: 0, height: 10)
                self.layer.borderColor = UIColor(hex: "1890FF").cgColor
                self.layer.borderWidth = 2.5
            } else {
                self.transform = .identity
                self.layer.shadowOpacity = 0
                self.layer.borderWidth = 0
            }
        }
    }
}
