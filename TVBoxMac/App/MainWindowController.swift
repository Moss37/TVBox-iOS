import AppKit

/// 主窗口:无工具栏(对齐安卓 TVBoxOS——窗口栏不承载任何功能)。
/// 全部导航都在首页 4 行布局里:顶栏源名/时钟、分类文字 tabs(首页打头)、
/// 六项导航行、海报网格;二级页(直播/搜索/详情/播放…)由返回条承担。
final class MainWindowController: NSWindowController {
    private let rootVC = RootViewController()

    init() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "TVBox"
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 900, height: 600)
        // 关闭窗口状态恢复:app 上次异常退出后,NSPersistentUIManager 会在启动时
        // 弹「恢复上次窗口?」模态,阻塞 applicationDidFinishLaunching(主窗口不出现)。
        // 电视盒类 app 不需要窗口恢复,直接禁用以满足「启动不弹任何弹窗」。
        window.isRestorable = false
        super.init(window: window)
        window.contentViewController = rootVC
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
