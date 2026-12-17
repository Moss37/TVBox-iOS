import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        // 关闭窗口状态恢复 / 「恢复上次窗口」提示:app 上次异常退出后
        // NSPersistentUIManager 会在启动事件处理里弹模态,阻塞 applicationDidFinishLaunching。
        // 电视盒类 app 不需要窗口恢复,在 NSApplication 初始化前设此默认值可彻底禁用。
        UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        LogManager.setup()
        LogManager.lifecycle(String(describing: Self.self), #function)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        let mwc = MainWindowController()
        mainWindowController = mwc
        mwc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        // 启动不弹配置弹窗(安卓同):有配置就后台加载,没有则由用户在 设置 里手动配置。
        let defaults = UserDefaults.standard
        if let vod = defaults.string(forKey: "api_url"), !vod.trimmingCharacters(in: .whitespaces).isEmpty {
            loadConfigs(vodApiUrl: vod)
        }
    }

    /// 主加载入口:调共享核心 loadConfigs(与 iOS AppDelegate 相同),失败只记日志不弹窗
    /// (设置页可改,改完回填后首页监听 `.configDidReload` 自动刷新)。
    /// 成败都标 configDidLoad 并广播 `.configDidReload`:首页据此收起启动全屏 loading
    /// (成功→展示内容;失败→收 loading 显示未配置空态)。
    func loadConfigs(vodApiUrl: String) {
        let live = UserDefaults.standard.string(forKey: "live_api_url") ?? vodApiUrl
        Task { @MainActor in
            ApiConfig.shared.configDidLoad = false
            do {
                try await ApiConfig.shared.loadConfigs(vodApiUrl: vodApiUrl, liveApiUrl: live)
                ApiConfig.shared.configDidLoad = true
                NotificationCenter.default.post(name: .configDidReload, object: nil)
            } catch {
                tvboxLog("配置加载失败: \(error.localizedDescription)")
                ApiConfig.shared.configDidLoad = true
                NotificationCenter.default.post(name: .configDidReload, object: nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
