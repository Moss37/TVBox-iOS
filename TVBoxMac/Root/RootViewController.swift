import AppKit

/// 单主窗口导航:根视图固定承载 tab 页(首页/直播/搜索/我的),
/// push/pop 轻量栈承载二级页(详情/直播播放/目录/收藏/历史/设置)。
/// push 时顶部出现返回条(返回按钮 + 标题),隐藏时内容占满全屏。
final class RootViewController: NSViewController {
    let homeVC = HomeViewController()
    let liveVC = LiveViewController()
    let searchVC = SearchViewController()

    private let topBar = NSView()
    private let backButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let contentView = NSView()

    private var stack: [NSViewController] = []
    private var titles: [String] = []
    private var tabIndex = 0

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        topBar.wantsLayer = true
        topBar.layer?.backgroundColor = NSColor(hex: "1a1a2e").cgColor

        backButton.title = "← 返回"
        backButton.bezelStyle = .inline
        backButton.font = .systemFont(ofSize: 13)
        backButton.target = self
        backButton.action = #selector(backTapped(_:))

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        topBar.addSubview(backButton)
        topBar.addSubview(titleLabel)
        view.addSubview(topBar)
        view.addSubview(contentView)

        showTab(index: 0)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        let h = view.bounds.height
        let pushed = !stack.isEmpty
        let barH: CGFloat = pushed ? 44 : 0
        topBar.frame = NSRect(x: 0, y: h - barH, width: w, height: barH)
        backButton.frame = NSRect(x: 12, y: (barH - 26) / 2, width: 78, height: 26)
        titleLabel.frame = NSRect(x: 100, y: (barH - 20) / 2, width: max(0, w - 180), height: 20)
        topBar.isHidden = !pushed
        contentView.frame = NSRect(x: 0, y: 0, width: w, height: h - barH)
    }

    // MARK: Navigation

    func showTab(index: Int) {
        LogManager.action(String(describing: Self.self), "切换 Tab: \(index)")
        tabIndex = index
        stack.removeAll(); titles.removeAll()
        let vc: NSViewController
        switch index {
        case 0: vc = homeVC
        case 1: vc = liveVC
        case 2: vc = searchVC
        default: vc = homeVC
        }
        setContent(vc)
        view.needsLayout = true
        // 切回搜索 tab 时(从搜索结果切走再切回)保持原结果
        if index == 2 { searchVC.didBecomeVisible() }
    }

    /// 安卓式返回导航:直播/搜索从首页导航行进入,作为二级页 push(带返回条),
    /// 不再占用窗口栏(对应安卓 LivePlayActivity / SearchActivity 盖在首页上)。
    func showLive() { push(liveVC, title: "直播") }
    func showSearchView() { push(searchVC, title: "搜索") }

    func push(_ vc: NSViewController, title: String) {
        stack.append(vc); titles.append(title)
        setContent(vc)
        titleLabel.stringValue = title
        view.needsLayout = true
    }

    func pop() {
        // 基础 tab(首页)不在 stack 里(showTab 会清空 stack),故只要 stack 非空就应弹出栈顶;
        // 弹空后回到当前 tab。旧写法 `stack.count > 1` 会导致「只 push 了一个二级页」时点返回无响应
        // (设置/历史/收藏/直播/搜索都是单层 push)。
        if !stack.isEmpty { stack.removeLast(); titles.removeLast() }
        if stack.isEmpty {
            showTab(index: tabIndex)
            return
        }
        let top = stack.last!
        setContent(top)
        titleLabel.stringValue = titles.last ?? ""
        view.needsLayout = true
    }

    func showSearch(keyword: String) {
        // 已停在搜索页就 push 一层嵌套搜索页(见 `pushNestedSearch`);否则复用共享的 searchVC
        if stack.last is SearchViewController {
            pushNestedSearch(keyword: keyword)
        } else {
            push(searchVC, title: "搜索")
            searchVC.search(keyword: keyword)
        }
    }

    /// 嵌套搜索页:搜索结果里的 msearch 元数据卡(无真实 vod_id)点开后要再搜一次真实片源,
    /// 手机端是 `push(SearchViewController(initialKeyword:))`。这里必须 new 一个实例——
    /// `searchVC` 是共享单例,原地重搜会把上一层的结果冲掉,返回条也就回不到原结果了。
    func pushNestedSearch(keyword: String) {
        let vc = SearchViewController()
        push(vc, title: "搜索: \(keyword)")
        vc.search(keyword: keyword)
    }

    private func setContent(_ vc: NSViewController) {
        for c in children {
            // 切走直播页(切 tab / pop)时停掉直播引擎,避免后台继续拉流
            if let live = c as? LiveViewController {
                live.stopPlaybackIfNeeded()
            }
            c.view.removeFromSuperview()
            c.removeFromParent()
        }
        addChild(vc)
        vc.view.frame = contentView.bounds
        vc.view.autoresizingMask = [.width, .height]
        contentView.addSubview(vc.view)
    }

    @objc private func backTapped(_ sender: Any?) {
        LogManager.action(String(describing: Self.self), "返回")
        // 二级页的播放器引擎在 pop 前停止,避免全屏残留
        if let detail = stack.last as? DetailViewController {
            detail.stopPlaybackIfNeeded()
        }
        if let live = stack.last as? MacLivePlayerViewController {
            live.stopPlaybackIfNeeded()
        }
        pop()
    }
}
