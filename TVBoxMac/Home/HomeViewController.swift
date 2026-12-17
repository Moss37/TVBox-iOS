import AppKit
import Combine

/// 完全对齐安卓 TVBoxOS 横屏首页的四行布局:
/// ① 顶栏:左侧源名字 + 右侧实时时钟(yyyy/MM/dd HH:mm,每秒刷新,与 Android HomeActivity 同格式)
/// ② 分类条:横向滚动纯文字标签,「主页」由 App 前置(对应 Android DefaultConfig.adjustSort 的 my0),选中滚到居中
/// ③ 导航行:历史 / 直播 / 搜索 / 推送 / 收藏 / 设置(对应 UserFragment 的 tvUserHome 六项),
///    图标在左 + 文字在右,置于 #6C3D3D3D 圆角半透明框内,内容自适应宽度、整体靠左
/// ④ 节目列表:5 列海报网格,无推荐位/未配置时兜底豆瓣热播榜,无限滚动,`sourceEpoch` 守卫竞态。
final class HomeViewController: NSViewController {
    private var sorts: [MovieSort.SortData] = []
    private var currentSortId = "home"
    private var homeVideos: [Movie.Video] = []
    private var categoryVideos: [Movie.Video] = []
    private var currentPage = 1
    private var pagecount = 0
    private var isLoading = false
    private var sourceEpoch = 0
    private var currentSourceKey: String?

    // ① 顶栏
    private let sourcePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let clockLabel = NSTextField(labelWithString: "")
    // ② 分类条
    private let categoryScroll = NSScrollView()
    private let pillStack = NSStackView()
    // ③ 导航行
    private let navStack = NSStackView()
    // 图标 = 安卓 TVBoxOS drawable/icon_{history,live,search,push,collect,setting}.xml
    // (白色矢量,已转 Asset catalog nav_*.imageset)
    private let navSpecs: [(icon: String, title: String)] = [
        ("nav_history", "历史"),
        ("nav_live", "直播"),
        ("nav_search", "搜索"),
        ("slider.horizontal.3", "配置"),    // SF Symbol:配置地址列表管理弹窗
        ("network", "线路"),                // SF Symbol:多仓线路切换弹窗
        ("nav_push", "推送"),
        ("nav_collect", "收藏"),
        ("nav_setting", "设置"),
    ]
    // ④ 节目列表
    private let scrollView = NSScrollView()
    private let collectionView = NSCollectionView()
    private let spinner = NSProgressIndicator()
    private let emptyLabel = NSTextField(labelWithString: "")

    private let src = SourceService.shared
    /// 配置/线路切换时的全屏 loading 遮罩(覆盖整个首页,遮住底下内容)。
    private let switchOverlay = SwitchOverlayView()
    /// 豆瓣热播加载失败的全屏失败页(与 loading 同款遮罩,含 重新加载/取消)。
    private let failOverlay = HomeRecommendFailOverlayView()
    private var startupLoading = false   // 启动时本地有配置 → 全屏 loading;加载出结果(成功/失败)后收起
    private var cancellables = Set<AnyCancellable>()

    private var clockTimer: Timer?
    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy/MM/dd HH:mm"   // 对齐安卓首页时钟 SimpleDateFormat("yyyy/MM/dd HH:mm")(无星期)
        return f
    }()

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        clockTimer?.invalidate()
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        // ① 顶栏:源名 + 时钟
        sourcePopup.font = .systemFont(ofSize: 15, weight: .semibold)
        sourcePopup.target = self
        sourcePopup.action = #selector(sourceChanged(_:))

        clockLabel.textColor = .white
        clockLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        clockLabel.alignment = .right
        startClock()

        // ② 分类条
        categoryScroll.drawsBackground = false
        // 分类多时允许横向滑动但不显示滚动条(TV-box 风格):触控板两指横滑/鼠标可滚。
        categoryScroll.hasHorizontalScroller = false
        categoryScroll.hasVerticalScroller = false
        categoryScroll.horizontalScrollElasticity = .automatic
        categoryScroll.borderType = .noBorder
        pillStack.orientation = .horizontal
        pillStack.spacing = 14
        pillStack.edgeInsets = NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 16)
        pillStack.distribution = .fill   // 不压缩子视图:超宽宁可滚动,不挤窄文字
        pillStack.setContentHuggingPriority(.required, for: .horizontal)
        pillStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        pillStack.setAccessibilityElement(true)
        pillStack.setAccessibilityRole(.group)
        pillStack.setAccessibilityLabel("分类")
        // 分类条 documentView 用 frame 管理(不用 Auto Layout 约束钉 clip view)。
        // frame 方案的关键:首次约束求解发生在 viewDidLayout 之前,此刻 stack 若仍是
        // 初始 .zero frame,autoresizing 约束 width/height==0 会和 NSStackView 内部
        // Empty.Width.Min(>=32)/Empty.Height.Min(>=12) 冲突 → 打断内容约束 →
        // 布局反复失效 → 「Layout Window pass 超限」崩溃。所以必须在 viewDidLoad
        // 就给非 0、与内容一致的 frame;后续尺寸由 layoutCategoryBar 维护(两维设下限)。
        categoryScroll.documentView = pillStack
        pillStack.frame = NSRect(x: 0, y: 0, width: 32, height: 32)   // 空栈最小有效尺寸

        // ③ 导航行(安卓 tvUserHome:图标在左+文字在右,置于圆角半透明框内,内容宽度自适应、整体靠左)
        navStack.orientation = .horizontal
        navStack.distribution = .fill
        navStack.spacing = 12
        navStack.alignment = .centerY
        for (i, spec) in navSpecs.enumerated() {
            navStack.addArrangedSubview(makeNavButton(icon: spec.icon, title: spec.title, tag: i))
        }
        // 首次约束求解前给内容一致的宽度(同 pillStack 的原因):.zero frame 会触发
        // autoresizing width==0 vs 内容约束(Edge.Min.Trailing)冲突 → 打断 → 布局循环。
        navStack.frame = NSRect(x: 28, y: 0, width: navStack.fittingSize.width, height: 56)

        // ④ 节目列表
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 20
        layout.sectionInset = NSEdgeInsets(top: 14, left: 14, bottom: 140, right: 14)
        // ⚠️ itemSize 固定,绝不运行时改:改 NSCollectionViewFlowLayout 的 itemSize 会让
        // 它在窗口布局回合里反复失效 → 「Layout Window pass 超限」崩溃(实测 3191 次
        // 布局 pass)。列数自适应交给「文档宽度 = clip 宽度」的 autoresizing(见下),
        // 窗口变宽自动多排一列,无需动 itemSize / invalidateLayout。
        layout.itemSize = NSSize(width: 164, height: 287)
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.delegate = self
        collectionView.dataSource = self
        collectionView.register(VodCardCollectionViewItem.self,
                                forItemWithIdentifier: NSUserInterfaceItemIdentifier("VodCard"))
        scrollView.documentView = collectionView
        // 宽度跟随 clip:窗口变宽时文档自动加宽,flow layout 因 bounds 变化内部重排
        // → 自动多排一列(不需要 invalidateLayout)。
        collectionView.autoresizingMask = [.width]
        // 同 pillStack:首次约束求解前给非 0 帧起步,高度由 resizeDocument 按 contentSize
        // 维护(异步,避免在窗口布局回合里改 collection 帧)。
        collectionView.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true

        spinner.style = .spinning
        spinner.controlSize = .large
        spinner.isDisplayedWhenStopped = false

        emptyLabel.textColor = .gray
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        view.addSubview(sourcePopup)
        view.addSubview(clockLabel)
        view.addSubview(categoryScroll)
        view.addSubview(navStack)
        view.addSubview(scrollView)
        view.addSubview(spinner)
        view.addSubview(emptyLabel)

        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadAll()
            }
        }
        // 切换配置/线路:开始 → 切空分类/内容并挂全屏 loading;结束 → 收 loading(内容由 configDidReload 重载)
        ApiConfig.shared.$isSwitchingRepo
            .receive(on: RunLoop.main)
            .sink { [weak self] switching in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if switching {
                        switchOverlay.message = "正在切换配置…"
                        sorts = []; homeVideos = []; categoryVideos = []
                        currentSortId = "home"; currentPage = 1; pagecount = 0
                        rebuildPills()
                        collectionView.reloadData()
                        hideFailOverlay()
                        setSwitchOverlay(visible: true)
                    } else if !startupLoading {
                        // @Published 订阅在 run loop 上会立刻回放当前值(isSwitchingRepo 初始 false),
                        // 若不加此判,启动刚挂上的全屏 loading 会被这记 false 瞬间撤掉 → 永远看不到 loading。
                        // 启动 loading 由 hideStartupLoading 自己管理,不在此收。
                        setSwitchOverlay(visible: false)
                    }
                }
            }
            .store(in: &cancellables)

        // 启动:本地有配置 → 直接全屏 loading 加载,加载出结果(成功/失败)由 loadSorts 收起。
        if hasPersistedApiUrl {
            startupLoading = true
            setSwitchOverlay(visible: true, message: "正在加载…")
        }
        reloadAll()
    }

    /// 本地是否已持久化点播配置(启动是否要挂全屏 loading)。
    private var hasPersistedApiUrl: Bool {
        if let v = UserDefaults.standard.string(forKey: "api_url"),
           !v.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return false
    }

    /// 收起启动全屏 loading(加载已出结果:成功展示内容 / 失败显示空态或失败页)。
    private func hideStartupLoading() {
        guard startupLoading else { return }
        startupLoading = false
        setSwitchOverlay(visible: false)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        let h = view.bounds.height
        // 行高:①44 ②44 ③58,节目列表占剩余
        let topH: CGFloat = 44
        let catH: CGFloat = 44
        let navH: CGFloat = 58
        let topY = h - topH
        let catY = h - topH - catH
        let navY = h - topH - catH - navH

        sourcePopup.frame = NSRect(x: 14, y: topY + 7, width: min(320, w / 2 - 20), height: 30)
        clockLabel.frame = NSRect(x: w - 230, y: topY + 11, width: 216, height: 22)
        categoryScroll.frame = NSRect(x: 0, y: catY, width: w, height: catH)
        layoutCategoryBar()
        // 导航框内容自适应宽度,整体靠左(对齐安卓 tvUserHome:wrap_content + 靠左,右侧留白)
        let navContentW = min(navStack.fittingSize.width, max(0, w - 56))
        navStack.frame = NSRect(x: 28, y: navY + 1, width: navContentW, height: navH - 2)
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: navY)
        spinner.frame = NSRect(x: w / 2 - 16, y: navY / 2 - 16, width: 32, height: 32)
        emptyLabel.frame = NSRect(x: 40, y: navY / 2 - 20, width: w - 80, height: 40)
        if switchOverlay.superview != nil { switchOverlay.frame = view.bounds }
        if failOverlay.superview != nil { failOverlay.frame = view.bounds }
        layoutGrid()
    }

    private func videos() -> [Movie.Video] { currentSortId == "home" ? homeVideos : categoryVideos }

    // MARK: 时钟

    private func startClock() {
        clockLabel.stringValue = clockFormatter.string(from: Date())
        clockTimer?.invalidate()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.clockLabel.stringValue = self.clockFormatter.string(from: Date())
            }
        }
        RunLoop.main.add(clockTimer!, forMode: .common)
    }

    // MARK: 导航行

    private func makeNavButton(icon: String, title: String, tag: Int) -> NSButton {
        let b = NavChipButton()
        var img = NSImage(named: icon)                  // 优先 PNG asset(安卓 drawable 转制)
        if img == nil { img = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }  // 兜底 SF Symbol
        if let img {
            img.isTemplate = true                       // 模板图 → 由 contentTintColor 统一着色
            img.size = NSSize(width: 22, height: 22)    // 对齐安卓 vs_50 观感;256px 源缩放仍清晰
            b.image = img
        }
        b.imagePosition = .imageLeft
        b.imageHugsTitle = true
        // 文字统一 #CCFFFFFF(≈白 0.8);前置空格给图标留出间距(安卓 marginLeft 10)
        b.attributedTitle = NSAttributedString(string: "  " + title, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor(hex: "CCFFFFFF"),
        ])
        b.contentTintColor = NSColor(hex: "CCFFFFFF")   // 图标着色(≈安卓 alpha 0.75)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(hex: "6C3D3D3D").cgColor   // 圆角半透明框(对齐 shape_user_focus)
        b.layer?.cornerRadius = 14
        b.layer?.masksToBounds = true
        b.tag = tag
        b.target = self
        b.action = #selector(navTapped(_:))
        return b
    }

    @objc private func navTapped(_ sender: NSButton) {
        LogManager.action(String(describing: Self.self), "导航点击: \(sender.tag)")
        guard let root = parent as? RootViewController else { return }
        switch sender.tag {
        case 0: root.push(HistoryViewController(), title: "播放历史")
        case 1: root.showLive()                              // 直播(安卓 LivePlayActivity 式二级页)
        case 2: root.showSearchView()                        // 搜索(安卓 SearchActivity 式二级页)
        case 3: RepoPopups.showConfig()                      // 配置:api_history 地址列表(添加/应用/删除)
        case 4: RepoPopups.showRoute()                       // 线路:当前多仓 name 列表,选中即切换
        case 5:                                              // 推送(安卓 PushActivity 是网页推送,Mac 版未接入)
            let alert = NSAlert()
            alert.messageText = "网页推送"
            alert.informativeText = "电视盒子的「推送」是在网关网页里把链接推送到设备上播放的玩法;Mac 版暂未接入。"
            alert.runModal()
        case 6: root.push(FavoritesViewController(), title: "我的收藏")
        case 7: root.push(SettingsViewController(), title: "")   // 设置页无标题(对齐安卓瀑布流)
        default: break
        }
    }

    // MARK: Layout

    private func layoutGrid() {
        let w = scrollView.contentSize.width
        guard w > 0 else { return }
        // ⚠️ 先保证滚动文档帧有有效宽度:collection 若仍是 0 宽帧(初始 32×32,clip view
        // 不会把它 resize 到视口),flow layout 在窗口布局回合里重排会反复失效 →
        // 「Layout Window pass 超限」崩溃。宽度固定后一次重排即收敛。
        // itemSize 固定不在此改(改 itemSize 才是崩溃根因),列数随宽度自适应。
        let docW = max(w, 32)
        if abs(docW - collectionView.frame.width) > 0.5 || collectionView.frame.height < 1 {
            collectionView.frame = NSRect(origin: .zero,
                                          size: NSSize(width: docW, height: max(collectionView.frame.height, 32)))
        }
        // 文档帧高度依赖 contentSize,延到下一 runloop 回合再写。
        scheduleResizeDocument()
    }

    /// 延到当前布局回合结束后再写滚动文档帧,避免在 _layoutViewTree 中间改 frame。
    private func scheduleResizeDocument() {
        DispatchQueue.main.async { [weak self] in self?.resizeDocument() }
    }

    private func resizeDocument() {
        let content = collectionView.collectionViewLayout?.collectionViewContentSize ?? .zero
        let w = max(content.width, scrollView.contentSize.width).rounded()
        let h = content.height.rounded()
        // ⚠️ 用容差比较 + 整点取整:collectionViewContentSize 是浮点、带亚像素抖动,
        // 精确相等判断永远为假 → 每回合都 setFrame → 反复标记窗口 → 崩溃。
        if abs(w - collectionView.frame.width) > 0.5 || abs(h - collectionView.frame.height) > 0.5 {
            collectionView.frame = NSRect(origin: .zero, size: NSSize(width: w, height: h))
        }
    }

    // MARK: Data

    private func reloadAll() {
        Task { @MainActor in
            rebuildSourceMenu()
            await loadSorts()
        }
    }

    /// 全屏切换/启动 loading 遮罩:显示时盖住整个首页(遮罩自身 autoresizing 跟随 bounds),隐藏时移除。
    private func setSwitchOverlay(visible: Bool, message: String? = nil) {
        if visible {
            if let message { switchOverlay.message = message }
            if switchOverlay.superview == nil { view.addSubview(switchOverlay) }
            switchOverlay.frame = view.bounds
        } else {
            switchOverlay.removeFromSuperview()
        }
    }

    private func rebuildSourceMenu() {
        let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
        let current = ApiConfig.shared.homeSourceBean
        let menu = NSMenu()
        if sources.isEmpty {
            let item = NSMenuItem(title: "未配置接口", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            sourcePopup.menu = menu
            return
        }
        for s in sources {
            let item = NSMenuItem(title: "\(s.name) [\(s.typeDesc)]", action: #selector(chooseSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.key
            if s.key == current?.key { item.state = .on }
            menu.addItem(item)
        }
        sourcePopup.menu = menu
        if let idx = sources.firstIndex(where: { $0.key == current?.key }) {
            sourcePopup.selectItem(at: idx)
        }
    }

    @objc private func chooseSource(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, key != currentSourceKey else { return }
        Task { @MainActor in
            guard let s = ApiConfig.shared.getSource(key: key) else { return }
            // 切源:全局 loading(与切换配置同款全屏遮罩);主页豆瓣列表保持不变
            // (不清空 homeVideos、loadSorts 不重拉推荐内容,只有分类条换成新源的)。
            startupLoading = true
            setSwitchOverlay(visible: true, message: "正在切换数据源…")
            ApiConfig.shared.setHomeSource(s)
            currentSourceKey = s.key
            sourceEpoch += 1
            hideFailOverlay()
            sorts = [MovieSort.SortData(id: "home", name: "主页")]
            categoryVideos = []
            currentSortId = "home"; currentPage = 1; pagecount = 0
            isLoading = false
            rebuildPills()
            collectionView.reloadData()
            emptyLabel.isHidden = true
            spinner.isHidden = false
            spinner.startAnimation(nil)
            await loadSorts(reloadHomeRec: false)
            hideStartupLoading()   // 兜底:loadSorts 因 epoch 竞态早退时也保证收起遮罩
        }
    }

    @objc private func sourceChanged(_ sender: NSPopUpButton) {
        guard let key = sender.selectedItem?.representedObject as? String, key != currentSourceKey else { return }
        Task { @MainActor in
            guard let s = ApiConfig.shared.getSource(key: key) else { return }
            // 切源:全局 loading(与切换配置同款全屏遮罩);主页豆瓣列表保持不变。
            startupLoading = true
            setSwitchOverlay(visible: true, message: "正在切换数据源…")
            ApiConfig.shared.setHomeSource(s)
            currentSourceKey = s.key
            sourceEpoch += 1
            hideFailOverlay()
            sorts = [MovieSort.SortData(id: "home", name: "主页")]
            categoryVideos = []
            currentSortId = "home"; currentPage = 1; pagecount = 0
            isLoading = false
            rebuildPills()
            collectionView.reloadData()
            emptyLabel.isHidden = true
            spinner.isHidden = false
            spinner.startAnimation(nil)
            await loadSorts(reloadHomeRec: false)
            hideStartupLoading()   // 兜底:loadSorts 因 epoch 竞态早退时也保证收起遮罩
        }
    }

    /// reloadHomeRec=false:切源专用 —— 只更新分类条,不重拉/不清空首页推荐内容(主页豆瓣列表保持不变)。
    private func loadSorts(reloadHomeRec: Bool = true) async {
        let epoch = sourceEpoch
        hideFailOverlay()   // 新一轮首页加载开始:先撤掉旧的失败页,结果出来再决定
        // 记录本次 loadSorts 开始时配置是否已加载完:若否,configDidReload 会再触发一轮重载,
        // 启动 loading 由那轮重载的终止分支收起;此处收起会过早(分类还没出来就撤)。
        let configWasLoaded = ApiConfig.shared.configDidLoad
        guard let bean = ApiConfig.shared.homeSourceBean else {
            // 未配置接口(含切换/加载失败后):只保留「主页」分类,内容空 + 提示填写地址。
            // 首页豆瓣热播与配置**完全解耦**(HOME_REC=0):没配置也照常加载豆瓣列表,
            // 失败走失败页,绝不因「未配置」就跳过豆瓣。
            sorts = [MovieSort.SortData(id: "home", name: "主页")]
            currentSortId = "home"
            categoryVideos = []
            rebuildPills()
            collectionView.reloadData()
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: [], epoch: epoch) }
            // 启动 loading:配置加载已出结果(成功则此处不会走到)才收起,避免配置仍在加载时提前闪空态
            if configWasLoaded { hideStartupLoading() }
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            return
        }
        do {
            let (s, home) = try await src.getSort(bean)
            guard epoch == sourceEpoch else { return }
            sorts = Self.prependHomeSort(s)
            currentSortId = "home"
            rebuildPills()
            // 首页推荐内容源(对齐安卓 HOME_REC:0 豆瓣热播 / 1 站点推荐 / 2 观看历史)
            // 切源(reloadHomeRec=false)时不重拉:主页豆瓣列表保持不变。
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: home, epoch: epoch) }
        } catch {
            guard epoch == sourceEpoch else { return }
            // 拉取失败按 HOME_REC 处理(豆瓣→热播榜,站点推荐→空,历史→观看历史),避免白屏;确保「主页」分类存在
            if sorts.isEmpty {
                sorts = [MovieSort.SortData(id: "home", name: "主页")]
                currentSortId = "home"
                rebuildPills()
            }
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: [], epoch: epoch) }
        }
        hideStartupLoading()   // 启动 loading:首页数据已出结果(成功/失败)统一收起
        spinner.stopAnimation(nil)
        spinner.isHidden = true
    }

    /// 豆瓣热播兜底:填充「主页」列表(仅在 currentSortId=="home" 时生效)。
    /// 加载失败时**不清空已有列表**,改为全屏失败页(重新加载/取消),避免主页变空页。
    private func loadDoubanFallback(epoch: Int) async {
        do {
            let hot = try await src.getDoubanHot()
            guard epoch == sourceEpoch else { return }
            homeVideos = hot
            hideFailOverlay()
        } catch {
            guard epoch == sourceEpoch else { return }
            showFailOverlay(message: error.localizedDescription)
        }
        collectionView.reloadData()
        resizeDocument()
        await refreshEmptyState()
    }

    // MARK: 豆瓣热播失败页(全屏遮罩,loading/failure 两态)

    private func showFailOverlay(message: String) {
        failOverlay.title = "豆瓣热播加载失败"
        failOverlay.detail = message
        failOverlay.setMode(.failure)
        failOverlay.onReload = { [weak self] in self?.retryDouban() }
        failOverlay.onCancel = { [weak self] in self?.hideFailOverlay() }
        if failOverlay.superview == nil { view.addSubview(failOverlay) }
        failOverlay.frame = view.bounds
    }

    private func hideFailOverlay() {
        failOverlay.removeFromSuperview()
    }

    /// 「重新加载」:失败页切到 loading 态再重试;成功 → 收起失败页,失败 → 回到失败态(新错误)。
    private func retryDouban() {
        failOverlay.setMode(.loading)
        let epoch = sourceEpoch
        Task { @MainActor [weak self] in
            await self?.loadDoubanFallback(epoch: epoch)
        }
    }

    /// 首页推荐内容源(对齐安卓 HOME_REC:0 豆瓣热播 / 1 站点推荐(仅站点自身推荐位,无则空) / 2 观看历史)。
    private func loadHomeRecommendation(sourceHome: [Movie.Video], epoch: Int) async {
        switch UserDefaults.standard.integer(forKey: HawkConfig.HOME_REC) {
        case 1: // 站点推荐
            // 对齐安卓:仅显示站点自身推荐位;站点无推荐位(含未配置源)不兜底豆瓣——豆瓣列表只属于 HOME_REC=0。
            homeVideos = sourceHome
            collectionView.reloadData()
            resizeDocument()
            await refreshEmptyState()
        case 2: // 观看历史
            await loadHistoryHome(epoch: epoch)
        default: // 0 豆瓣热播
            await loadDoubanFallback(epoch: epoch)
        }
    }

    /// 观看历史作为首页推荐:读取本地播放记录并映射为卡片。
    private func loadHistoryHome(epoch: Int) async {
        let records = await DataStore.shared.allRecords()
        guard epoch == sourceEpoch else { return }
        homeVideos = records.map {
            Movie.Video(id: $0.vodId, name: $0.vodName, pic: $0.vodPic, sourceKey: $0.sourceKey)
        }
        collectionView.reloadData()
        resizeDocument()
        await refreshEmptyState()
    }

    private func loadCategory(page: Int) async {
        guard let bean = ApiConfig.shared.homeSourceBean,
              let sort = sorts.first(where: { $0.id == currentSortId }), sort.id != "home" else { return }
        let epoch = sourceEpoch
        isLoading = true
        spinner.startAnimation(nil)
        spinner.isHidden = false
        defer {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            isLoading = false
        }
        do {
            let (videos, pc) = try await src.getCategoryList(bean, sort: sort, page: page)
            guard epoch == sourceEpoch else { return }
            if page == 1 {
                categoryVideos = videos
            } else {
                categoryVideos += videos
            }
            currentPage = page
            pagecount = pc
            collectionView.reloadData()
            resizeDocument()
            await refreshEmptyState()

            // 目录型源(网盘/Alist/本地存储):分类接口返回的是目录条目,九宫格里全是文件夹卡片,
            // 直接自动下钻到目录浏览页(对齐手机端 `HomeViewController.loadCategory`)。
            // 只在首页触发:翻页时再弹会打断用户浏览。`loadCategory(page:1)` 仅由 `pillTapped` 调用,
            // 从目录页返回不会重跑,所以不会反复自动下钻。
            if page == 1, videos.contains(where: { $0.isDirectoryItem }) {
                tvboxLog("目录源自动下钻: sourceKey=\(bean.key), tid=\(sort.id)")
                let entry = Movie.Video(id: sort.id, name: sort.name, sourceKey: bean.key)
                (parent as? RootViewController)?.push(FolderListViewController(video: entry), title: sort.name)
            }
        } catch {
            guard epoch == sourceEpoch else { return }
            if page == 1 {
                emptyLabel.stringValue = "加载失败: \(error.localizedDescription)"
                emptyLabel.isHidden = false
            }
        }
    }

    private func refreshEmptyState() async {
        let list = videos()
        emptyLabel.isHidden = !list.isEmpty
        if !list.isEmpty { return }
        let hasConfig = !ApiConfig.shared.sourceBeanList.isEmpty
        emptyLabel.stringValue = hasConfig ? "暂无内容" : "请在 设置 里填写点播接口地址"
    }

    /// 安卓 TVBoxOS 的「主页」分类(my0)由 App 前置到分类条首位;网关返回的 class 不含时补上。
    /// 注意:`getSort` 已把 `.home()`(名「推荐」)置首,这里统一改名为「主页」以对齐截图。
    private static func prependHomeSort(_ raw: [MovieSort.SortData]) -> [MovieSort.SortData] {
        var list = raw
        if let idx = list.firstIndex(where: { $0.id == "home" }) {
            list[idx].name = "主页"
            if idx != 0 { let h = list.remove(at: idx); list.insert(h, at: 0) }
        } else {
            list.insert(MovieSort.SortData(id: "home", name: "主页"), at: 0)
        }
        return list
    }

    // MARK: Pills

    /// 分类条 documentView 的 frame 由这里显式管理(NSScrollView 0 尺寸时 assign 的
    /// documentView 不会自动撑开,必须每次布局给 frame)。两个维度都要给下限:
    /// 分类条文档宽度:直接累加每个 pill 的真实宽度(spacing + 左右 inset)。
    /// 不用 `pillStack.fittingSize.width`:stack 作为 documentView 时,其 fittingSize
    /// 会被滚动视图的宽度约束污染 → 分类多时低估内容宽度 → stack 被挤窄 → 文字逐字换行竖排。
    private func categoryContentWidth() -> CGFloat {
        let content = pillStack.arrangedSubviews.reduce(CGFloat(0)) { $0 + $1.fittingSize.width }
        let spacingW = CGFloat(max(0, pillStack.arrangedSubviews.count - 1)) * pillStack.spacing
        return content + spacingW + pillStack.edgeInsets.left + pillStack.edgeInsets.right
    }

    /// 空栈时 fittingSize 与 contentSize 都可能为 0,而 NSStackView 内部自带
    /// Empty.Width.Min(>=32) / Empty.Height.Min(>=12);设 0 会和它们冲突 →
    /// 「layout constraints are not satisfiable」异常,AppKit 恢复后布局反复失效,
    /// 最终抛「Layout Window pass 超限」崩溃(macOS 启动即崩)。
    private func layoutCategoryBar() {
        let clipW = max(0, categoryScroll.contentSize.width)
        let clipH = max(0, categoryScroll.contentSize.height)
        let docW = max(categoryContentWidth(), clipW, 32)
        let docH = max(pillStack.fittingSize.height, clipH, 32)
        pillStack.frame = NSRect(x: 0, y: 0, width: docW, height: docH)
        // 让 stack 按新 frame 立即重排 pill(否则内部约束仍是旧宽度下的压缩布局)
        pillStack.layoutSubtreeIfNeeded()
    }

    private func rebuildPills() {
        pillStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let display = sorts.isEmpty ? [MovieSort.SortData(id: "home", name: "主页")] : sorts
        for (i, sort) in display.enumerated() {
            let pill = CategoryPillButton(title: sort.name, target: self, action: #selector(pillTapped(_:)))
            pill.tag = i
            pill.isSelected = sort.id == currentSortId
            pillStack.addArrangedSubview(pill)
        }
        layoutCategoryBar()
        // 选中分类滚到居中(在 viewDidLayout 后布局已就绪)
        DispatchQueue.main.async { [weak self] in self?.centerSelectedCategory() }
    }

    private func centerSelectedCategory() {
        guard let idx = sorts.firstIndex(where: { $0.id == currentSortId }), idx < pillStack.arrangedSubviews.count else { return }
        let target = pillStack.arrangedSubviews[idx]
        let docWidth = categoryContentWidth()
        let clipWidth = categoryScroll.contentSize.width
        pillStack.frame = NSRect(x: 0, y: 0,
                                 width: max(docWidth, clipWidth, 32),
                                 height: max(categoryScroll.contentSize.height, 32))
        guard docWidth > clipWidth else { return }
        let mid = target.frame.midX
        var x = mid - clipWidth / 2
        x = max(0, min(x, docWidth - clipWidth))
        categoryScroll.contentView.scroll(to: NSPoint(x: x, y: 0))
        categoryScroll.reflectScrolledClipView(categoryScroll.contentView)
    }

    @objc private func pillTapped(_ sender: CategoryPillButton) {
        guard sender.tag < sorts.count else { return }
        let sort = sorts[sender.tag]
        guard sort.id != currentSortId else { return }
        LogManager.action(String(describing: Self.self), "切换分类: \(sort.name)")
        currentSortId = sort.id
        categoryVideos = []; currentPage = 1; pagecount = 0
        isLoading = false
        rebuildPills()
        collectionView.reloadData()
        resizeDocument()
        emptyLabel.isHidden = true
        if sort.id != "home" {
            Task { await loadCategory(page: 1) }
        } else {
            collectionView.reloadData()
            resizeDocument()
            Task { await refreshEmptyState() }
        }
    }

    @objc private func boundsChanged(_ note: Notification) {
        guard currentSortId != "home", !isLoading else { return }
        let bounds = scrollView.contentView.bounds
        let docH = collectionView.frame.height
        guard docH > 0 else { return }
        let hasMore = pagecount <= 0 || currentPage < pagecount
        guard hasMore, bounds.maxY >= docH - 300 else { return }
        Task { await loadCategory(page: currentPage + 1) }
    }

    // MARK: Open

    private func open(_ video: Movie.Video) {
        let root = parent as? RootViewController
        if video.isDirectoryItem {
            root?.push(FolderListViewController(video: video), title: video.name)
            return
        }
        // msearch 元数据卡(无 id 的聚合搜索来源)→ 进搜索找真实详情源
        // 判定与手机端对齐:trim + 前缀匹配(`contains` 会误伤 id 里恰好含该串的正常条目)
        let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedID.isEmpty || normalizedID.lowercased().hasPrefix("msearch:") {
            root?.showSearch(keyword: video.name)
            return
        }
        root?.push(DetailViewController(video: video), title: video.name)
    }
}

// MARK: - NSCollectionViewDataSource / Delegate

extension HomeViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        videos().count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("VodCard"),
                                           for: indexPath) as! VodCardCollectionViewItem
        item.configure(videos()[indexPath.item])
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let ip = indexPaths.first, ip.item < videos().count else { return }
        LogManager.action(String(describing: Self.self), "选中: \(videos()[ip.item].name)")
        open(videos()[ip.item])
    }
}

// MARK: - 导航行圆角框按钮

/// 安卓 tvUserHome 单项:图标在左 + 文字在右,四周留内边距,固定高度,宽度随内容自适应。
private final class NavChipButton: NSButton {
    override var intrinsicContentSize: NSSize {
        var s = super.intrinsicContentSize
        s.width += 30    // 左右内边距(对齐安卓 paddingLeft/Right 15)
        s.height = 44
        return s
    }
}

// MARK: - 切换配置/线路全屏 loading 遮罩

/// 覆盖整个首页的半透明遮罩:居中转圈 + 文案(切换配置/线路时「正在切换配置…」,启动加载时「正在加载…」)。
private final class SwitchOverlayView: NSView {
    var message: String = "正在切换配置…" {
        didSet { label.stringValue = message }
    }
    private let label = NSTextField(labelWithString: "正在切换配置…")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // 遮罩在 viewDidLoad 里被加进 0×0 的父视图;AppKit 对纯 frame 布局不一定走 viewDidLayout,
        // 必须靠 autoresizing 在窗口布局回合跟随父视图撑大,否则帧永远 0×0 → 从不显示。
        autoresizingMask = [.width, .height]
        layer?.backgroundColor = NSColor(hex: "0d0d1a").withAlphaComponent(0.88).cgColor

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .large
        spinner.startAnimation(nil)

        label.textColor = .white
        label.font = .systemFont(ofSize: 15)

        [spinner, label].forEach { addSubview($0) }
        spinner.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -14),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 12),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 豆瓣热播加载失败的全屏失败页(与 SwitchOverlayView 同款半透明遮罩)。
/// 两态:`.loading` = 转圈 +「正在加载…」(重新加载后的重试态);`.failure` = 失败提示 + 重新加载/取消。
private final class HomeRecommendFailOverlayView: NSView {
    enum Mode { case loading, failure }
    var title: String = "" { didSet { titleLabel.stringValue = title } }
    var detail: String = "" { didSet { detailLabel.stringValue = detail } }
    var onReload: (() -> Void)?
    var onCancel: (() -> Void)?

    private let spinner = NSProgressIndicator()
    private let loadingLabel = NSTextField(labelWithString: "正在加载…")
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let reloadButton = NSButton(title: "重新加载", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private let buttonRow = NSStackView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(hex: "0d0d1a").withAlphaComponent(0.92).cgColor

        spinner.style = .spinning
        spinner.controlSize = .large
        loadingLabel.textColor = .white
        loadingLabel.font = .systemFont(ofSize: 15)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.alignment = .center
        detailLabel.textColor = NSColor(white: 0.72, alpha: 1)
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.alignment = .center
        detailLabel.maximumNumberOfLines = 3

        reloadButton.bezelStyle = .rounded
        reloadButton.controlSize = .large
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .large
        reloadButton.target = self
        reloadButton.action = #selector(reloadTapped)
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)

        buttonRow.orientation = .horizontal
        buttonRow.spacing = 12
        buttonRow.addArrangedSubview(reloadButton)
        buttonRow.addArrangedSubview(cancelButton)

        [spinner, loadingLabel, titleLabel, detailLabel, buttonRow].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24),
            loadingLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            loadingLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 12),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.topAnchor.constraint(equalTo: centerYAnchor, constant: -56),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 48),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -48),
            detailLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 72),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -72),
            buttonRow.centerXAnchor.constraint(equalTo: centerXAnchor),
            buttonRow.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 22),
        ])
        setMode(.loading)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setMode(_ mode: Mode) {
        let loading = mode == .loading
        spinner.isHidden = !loading
        loadingLabel.isHidden = !loading
        titleLabel.isHidden = loading
        detailLabel.isHidden = loading
        buttonRow.isHidden = loading
        if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func reloadTapped() { onReload?() }
    @objc private func cancelTapped() { onCancel?() }
}
