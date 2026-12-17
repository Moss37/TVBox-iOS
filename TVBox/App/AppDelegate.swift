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

    func showInitialConfig() {
        window?.rootViewController = InitialConfigViewController()
    }

    /// 手机版仅横屏(plist 已限制,这里兜底)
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
        #if DEBUG
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "--screenshot-page"),
           idx + 1 < ProcessInfo.processInfo.arguments.count {
            let page = ProcessInfo.processInfo.arguments[idx + 1]
            let rootVC: UIViewController
            switch page {
            case "search":
                _ = SearchSpec.addHistory("醒来")
                _ = SearchSpec.addHistory("三国演义")
                rootVC = SearchViewController()
            case "fastsearch":
                let vc = FastSearchViewController(keyword: "三国演义")
                let mockSources = [
                    ("s1", "😈心魔自用😈"), ("s2", "🐝电影蜜蜂"), ("s3", "❤️红牛资源"),
                    ("s4", "❤️光速资源"), ("s5", "❤️暴风资源"), ("s6", "❤️非凡资源"),
                    ("s7", "❤️新浪资源"), ("s8", "❤️量子资源2"), ("s9", "❤️淘片资源"), ("s10", "😻app影院"),
                ]
                func makeMock(_ id: String, _ name: String, _ note: String, _ key: String) -> Movie.Video {
                    var v = Movie.Video(id: id, name: name, sourceKey: key)
                    v.note = note
                    return v
                }
                let mockResults: [Movie.Video] = [
                    makeMock("1", "三国演义", "全84集", "s8"),
                    makeMock("2", "三国演义3D", "更新第60集", "s8"),
                    makeMock("3", "三国演义动画", "更新第86集", "s9"),
                    makeMock("4", "三国演义 第一季", "已完结 共40集", "s9"),
                    makeMock("5", "三国演义 第二季", "已完结 共20集", "s9"),
                    makeMock("6", "三国演义动画版", "已完结", "s8"),
                    makeMock("7", "三国演义 1994", "已完结", "s8"),
                    makeMock("8", "三国演义 动画版", "已完结 共60集", "s9"),
                    makeMock("9", "三国演义 第一季", "已完结 共40集", "s10"),
                    makeMock("10", "三国演义 第二季", "已完结 共20集", "s10"),
                ]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    vc.applyPreviewData(sources: mockSources, results: mockResults, totalSources: 151)
                }
                rootVC = vc
            case "detail":
                var v = Movie.Video(id: "1", name: "醒来", sourceKey: "drpy_js_360影视")
                v.note = "更新至24集"
                let vc = DetailViewController(video: v)
                let hlsA = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
                let hlsB = "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8"
                let eps1 = (1...24).map { "\($0)$\(hlsA)" }.joined(separator: "#")
                let eps2 = (1...24).map { "\($0)$\(hlsB)" }.joined(separator: "#")
                let eps3 = (1...18).map { "\($0)$\(hlsA)" }.joined(separator: "#")
                var info = VodInfo.from(video: v, playFrom: "qiyi$$$qq$$$youku", playUrl: "\(eps1)$$$\(eps2)$$$\(eps3)")
                info.year = "2026"; info.area = "大陆"; info.typeName = "警匪,剧情,谍战,复仇,侦探,推理"
                info.actor = "欧豪,娜扎,冯绍峰,江疏影"
                info.director = "赵宝刚,刘心刚"
                info.des = "1941年冬，照相师陈开来在师父牺牲后，代其赴上海与地下党接头，路遇表面是舞厅头牌、实为军统特工的金宝，在其帮助下以照相馆为掩护开展潜伏。"
                let action = ProcessInfo.processInfo.environment["TVBOX_DETAIL_ACTION"] ?? "loading"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    vc.applyPreviewVodInfo(info, sourceDisplayName: "😈心魔自用😈", autoPlay: true)
                    if action == "switchFlag" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            vc.previewSelectEpisode(2)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            vc.previewSelectFlag(1)
                        }
                    } else if action == "fullscreen" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                            vc.previewTapPlayerArea()
                        }
                    } else if action == "fullscreenMenu" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                            vc.previewShowFullscreenMenu()
                        }
                    }
                }
                rootVC = vc
            case "config":
                let home = HomeViewController()
                let repoUrl = "http://10.0.2.15:9978/repo.json"
                ApiConfig.setHistoryName("自用仓库0", for: repoUrl)
                UserDefaults.standard.set([repoUrl], forKey: "api_history")
                ApiConfig.shared.activeConfigUrl = repoUrl
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    home.present(ConfigManageViewController(), animated: false)
                }
                rootVC = home
            case "route":
                let home = HomeViewController()
                ApiConfig.shared.multiRepoList = [
                    MultiRepoEntry(name: "🚀1-心魔在线", url: "https://example.com/1.json"),
                    MultiRepoEntry(name: "🚀2-饭太硬推荐", url: "https://example.com/2.json"),
                    MultiRepoEntry(name: "🚀3-小饭太硬备用", url: "https://example.com/3.json"),
                    MultiRepoEntry(name: "🚀4-星光影库", url: "https://example.com/4.json"),
                    MultiRepoEntry(name: "🚀5-Clun在线", url: "https://example.com/5.json"),
                    MultiRepoEntry(name: "🚀6-FongMI线路", url: "https://example.com/6.json"),
                ]
                ApiConfig.shared.activeRepoUrl = "https://example.com/1.json"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    home.present(RouteManageViewController(), animated: false)
                }
                rootVC = home
            case "history":
                let vc = HistoryViewController()
                let recs: [VodRecord] = [
                    VodRecord(vodId: "1", vodName: "沙丘2", vodPic: "", sourceKey: "👽玩偶哥哥|4K弹幕", playNote: "正片"),
                    VodRecord(vodId: "2", vodName: "沙丘2", vodPic: "", sourceKey: "🌞光影|不卡", playNote: "HD"),
                    VodRecord(vodId: "3", vodName: "新三国演义", vodPic: "", sourceKey: "😈心魔自用😈", playNote: "第1集"),
                    VodRecord(vodId: "4", vodName: "三国演义", vodPic: "", sourceKey: "❤️量子资源2", playNote: "第01集"),
                ]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { vc.applyPreviewRecords(recs) }
                rootVC = vc
            case "collect":
                let vc = FavoritesViewController()
                let cols: [VodCollect] = [
                    VodCollect(vodId: "1", vodName: "沙丘2", vodPic: "", sourceKey: "👽玩偶哥哥|4K弹幕"),
                ]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { vc.applyPreviewCollects(cols) }
                rootVC = vc
            case "local":
                rootVC = DriveViewController()
            case "local_add":
                let vc = DriveViewController()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { vc.showAddDriveDialog() }
                rootVC = vc
            case "push":
                rootVC = PushViewController()
            case "live_real":
                let vc = LiveViewController()
                let action = ProcessInfo.processInfo.environment["TVBOX_LIVE_ACTION"] ?? "play"
                Task { @MainActor in
                    let liveOpts = [
                        LiveSourceOption(name: "综合", url: "http://193.123.86.190:14888/TV/iptv.php"),
                        LiveSourceOption(name: "Kimentanm", url: "https://gh-proxy.com/raw.githubusercontent.com/Kimentanm/aptv/master/m3u/iptv.m3u"),
                        LiveSourceOption(name: "虎牙一起看", url: "https://sub.ottiptv.cc/huyayqk.m3u"),
                        LiveSourceOption(name: "斗鱼一起看", url: "https://sub.ottiptv.cc/douyuyqk.m3u"),
                        LiveSourceOption(name: "YY轮播", url: "https://sub.ottiptv.cc/yylunbo.m3u"),
                    ]
                    ApiConfig.shared.liveSourceOptions = liveOpts
                    await ApiConfig.shared.loadSingleLiveSource(url: liveOpts[0].url)
                    vc.triggerRealLiveTest(action: action)
                }
                rootVC = vc
            case "live":
                let vc = LiveViewController()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { vc.applyPreviewLiveState(mode: "banner") }
                rootVC = vc
            case "live_drawer":
                let vc = LiveViewController()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { vc.applyPreviewLiveState(mode: "drawer") }
                rootVC = vc
            case "live_menu":
                let vc = LiveViewController()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { vc.applyPreviewLiveState(mode: "menu") }
                rootVC = vc
            case "live_epg", "live_scale", "live_decode", "live_timeout", "live_pref", "live_address":
                let vc = LiveViewController()
                let sub = String(page.dropFirst("live_".count))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { vc.applyPreviewLiveState(mode: sub) }
                rootVC = vc
            case "settings":
                rootVC = SettingsViewController()
            case "settings_vm":
                rootVC = SpiderVMSettingsViewController()
            case "settings_vod_player", "settings_decode", "settings_scale", "settings_ali_token", "settings_clear_history":
                let vc = SettingsViewController()
                let tileId = String(page.dropFirst("settings_".count))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { vc.triggerPreviewTile(id: tileId) }
                rootVC = vc
            default:
                rootVC = HomeViewController()
            }
            let nav = RootNavigationController(rootViewController: rootVC)
            rootNav = nav
            window?.rootViewController = nav
            return
        }
        #endif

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
        // 不在此处关闭 isIdleTimerDisabled：短暂的系统中断（通知、控制中心、弹窗）不应导致回到前台后常亮失效；
        // App 真正退后台或手动锁屏时，iOS 系统会自动接管休眠。
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        LocalSpiderVMManager.shared.suspendIfRunning()
    }

    /// 强制刷新 iOS 空闲熄屏计时器（先置 false 再置 true，防止部分 iOS 版本状态不同步导致前台自动熄屏）。
    private func enforceKeepScreenAwake() {
        UIApplication.shared.isIdleTimerDisabled = false
        UIApplication.shared.isIdleTimerDisabled = true
    }
}
