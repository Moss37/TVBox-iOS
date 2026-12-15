import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var rootNav: RootNavigationController?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        LogManager.setup()
        LogManager.lifecycle(String(describing: Self.self), #function)
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.overrideUserInterfaceStyle = .dark

        // 启动不弹配置引导页(安卓同):有配置就后台加载,没有则由用户在 设置 里手动配置。
        //
        // PORT_PARITY_PLAN P6 定论 —— iPad **有意**不接入共享的 `InitialConfigViewController`
        // (它只被 TVBox/App/AppDelegate 引用,在 Pad 目标里是死代码):
        //   · 引导页唯一独有的能力是「最近使用 top3」,iPad 上已由首页「配置」chip →
        //     `ConfigManageViewController`(订阅历史/多仓线路)+ 设置 →「配置历史」覆盖,且上限 20 条 > 引导页的 10 条;
        //   · 空配置时首页本身就提示「暂无数据\n请在设置中配置接口地址」,不存在无路可走的死角;
        //   · 平板是常驻横屏、可随时开设置的大屏形态,开屏拦一层模态弹窗反而比安卓原版更重。
        // 若日后要改主意:在此处判断 `api_url` 为空 → `window?.rootViewController = InitialConfigViewController()`,
        // 该页成功后会自己调用 `showMain()`,无需其他改动。
        showMain()

        window?.makeKeyAndVisible()
        return true
    }

    /// iPad 版仅横屏(plist 已限制,这里兜底)
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .landscape
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        LocalSpiderVMManager.shared.handleMemoryWarning()
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        LocalSpiderVMManager.shared.suspendIfRunning()
    }

    func showMain() {
        let nav = RootNavigationController(rootViewController: HomeViewController())
        rootNav = nav
        window?.rootViewController = nav

        // 后台加载配置:成败都标 configDidLoad 并广播 `.configDidReload`,
        // 首页据此收起启动全屏 loading(成功→展示内容;失败→收 loading 显示未配置空态)。
        // Task 必须标 @MainActor:configDidLoad 是 @MainActor 属性,nonisolated 直接改会编译错。
        Task { @MainActor in
            let defaults = UserDefaults.standard
            if let vod = defaults.string(forKey: "api_url"), !vod.isEmpty {
                let live = defaults.string(forKey: "live_api_url") ?? vod
                ApiConfig.shared.configDidLoad = false
                do {
                    try await ApiConfig.shared.loadConfigs(vodApiUrl: vod, liveApiUrl: live)
                    ApiConfig.shared.configDidLoad = true
                } catch {
                    ApiConfig.shared.configDidLoad = true
                }
                NotificationCenter.default.post(name: .configDidReload, object: nil)
            }
        }
    }
}
