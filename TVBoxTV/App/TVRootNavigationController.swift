import UIKit

/// tvOS 根导航容器(对齐 iPad `RootNavigationController`):单一导航栈,根为首页。
/// 首页内嵌「历史/直播/搜索/推送/配置/线路/收藏/设置」导航行,故不再需要顶层 tab 栏。
/// 系统导航栏全程隐藏(tvOS 二级页各自带顶部返回栏),返回靠遥控器 Menu 键(系统 pop)。
final class TVRootNavigationController: UINavigationController {
    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        navigationBar.tintColor = .orange
        navigationBar.titleTextAttributes = [.foregroundColor: UIColor.white]
        setNavigationBarHidden(true, animated: false)
    }
}
