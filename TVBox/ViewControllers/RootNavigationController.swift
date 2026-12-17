import UIKit

/// iPad 版根导航容器(替代旧的底部标签栏):单一导航栈,根为安卓风首页。
/// 首页内嵌「历史/直播/搜索/推送/收藏/设置」功能行,故不再需要 UITabBar。
/// 保留强制横屏逻辑(plist 已限横屏,这里双保险,纠正首次启动偶发的竖屏进入)。
final class RootNavigationController: UINavigationController, UIGestureRecognizerDelegate {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var shouldAutorotate: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationBar.barStyle = .black
        navigationBar.tintColor = .orange
        navigationBar.titleTextAttributes = [.foregroundColor: UIColor.white]
        // 直播页会隐藏导航栏且自身无返回按钮(旧设计里它是标签根,不需返回)。
        // 现改为从首页 push 进入,隐藏导航栏会默认停用系统侧滑返回,导致「进直播后无法返回」。
        // 接管返回手势:只要栈深 > 1 就允许左缘侧滑返回,兜底所有隐藏导航栏的被推入页。
        interactivePopGestureRecognizer?.delegate = self
    }

    // 栈内还有上一页时才允许侧滑返回(根页首页禁用,避免与横向内容滚动冲突)。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if UIDevice.current.orientation.isPortrait {
            UIDevice.current.setValue(UIInterfaceOrientation.landscapeRight.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}
