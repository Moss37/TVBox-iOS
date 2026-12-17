import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    /// 引导页阶段监听 `.configDidReload` 用于切主界面;切走后立刻注销(主界面阶段不需要)。
    private var initialConfigObserver: NSObjectProtocol?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        LogManager.setup()
        LogManager.lifecycle(String(describing: Self.self), #function)
        UIApplication.shared.isIdleTimerDisabled = true
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.overrideUserInterfaceStyle = .dark

        // 首启路由(对齐手机端 TVBox/App/AppDelegate):有配置直接进主界面,没有则先走配置引导页。
        // 电视端没有键盘也没有剪贴板,空首页只给一句「去设置」提示对遥控器用户太不友好,
        // 所以这里与 iPad 的取舍不同 —— tvOS 接引导页,iPad 保持安卓风格空首页。
        if let vod = UserDefaults.standard.string(forKey: "api_url"), !vod.isEmpty {
            showMain()
        } else {
            showInitialConfig()
        }

        window?.makeKeyAndVisible()
        return true
    }

    /// 配置引导页:`TVConfigViewController` 加载成功(或多仓选完线路)后只广播 `.configDidReload`,
    /// 不 cast delegate;这里监听到即切主界面。切之前先注销,避免 `showMain()` 自己那次广播回环。
    func showInitialConfig() {
        window?.rootViewController = TVConfigViewController()
        initialConfigObserver = NotificationCenter.default.addObserver(
            forName: .configDidReload, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if let ob = self.initialConfigObserver {
                NotificationCenter.default.removeObserver(ob)
                self.initialConfigObserver = nil
            }
            self.showMain()
        }
    }

    func showMain() {
        // 对齐 iPad 入口:单一导航栈 + 根为首页(无顶层 tab 栏,导航走首页内嵌功能行)。
        window?.rootViewController = TVRootNavigationController(rootViewController: TVHomeViewController())
        // 后台加载配置(成败都标 configDidLoad 并广播,首页据此收启动 loading)
        Task { @MainActor in
            let defaults = UserDefaults.standard
            if let vod = defaults.string(forKey: "api_url"), !vod.isEmpty {
                let live = defaults.string(forKey: "live_api_url") ?? vod
                ApiConfig.shared.configDidLoad = false
                do {
                    try await ApiConfig.shared.loadConfigs(vodApiUrl: vod, liveApiUrl: live)
                } catch {
                    tvboxLog("配置加载失败: \(error.localizedDescription)")
                }
                ApiConfig.shared.configDidLoad = true
                NotificationCenter.default.post(name: .configDidReload, object: nil)
            }
        }
    }
}
