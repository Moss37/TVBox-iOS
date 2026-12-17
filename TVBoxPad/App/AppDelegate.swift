import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var rootNav: RootNavigationController?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        LogManager.setup()
        LogManager.lifecycle(String(describing: Self.self), #function)
        UIApplication.shared.isIdleTimerDisabled = true
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let cfg = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        cfg.delegateClass = SceneDelegate.self
        return cfg
    }

    func attachAndLaunch(in windowScene: UIWindowScene) -> UIWindow {
        let win = UIWindow(windowScene: windowScene)
        win.overrideUserInterfaceStyle = .dark
        self.window = win
        showMain()
        win.makeKeyAndVisible()
        return win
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
        LocalSpiderVMManager.shared.autoStartIfReady()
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

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        enforceKeepScreenAwake()
        if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
            self.window = appDelegate.attachAndLaunch(in: windowScene)
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        enforceKeepScreenAwake()
        LocalSpiderVMManager.shared.resumeIfSuspended()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        enforceKeepScreenAwake()
        LocalSpiderVMManager.shared.resumeIfSuspended()
    }

    func sceneWillResignActive(_ scene: UIScene) {
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        LocalSpiderVMManager.shared.suspendIfRunning()
    }

    private func enforceKeepScreenAwake() {
        UIApplication.shared.isIdleTimerDisabled = false
        UIApplication.shared.isIdleTimerDisabled = true
    }
}
