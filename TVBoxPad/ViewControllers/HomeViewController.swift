import UIKit
import Combine

/// iPad 横屏安卓风首页,四行布局对齐 TVBoxOS 首页截图:
/// ① 顶栏:左侧源名(可下拉切源)+ 右侧实时时钟(yyyy/MM/dd HH:mm,每秒刷新)
/// ② 分类条:横向滚动纯文字标签(选中=白色粗体,未选中=半透明白 0.6,无胶囊),「主页」置首、选中滚到居中
/// ③ 导航行:历史 / 直播 / 搜索 / 推送 / 收藏 / 设置(对应 UserFragment 的 tvUserHome 六项),
///    图标在左 + 文字在右,置于 #6C3D3D3D 圆角半透明框内,内容自适应宽度、整体靠左,点击 push 二级页
/// ④ 节目列表:5 列海报网格,无推荐位/未配置时兜底豆瓣热播榜(sourceEpoch 竞态守卫、目录源下钻、DouDou 元数据走搜索)。
final class HomeViewController: UIViewController {
    private var sorts: [MovieSort.SortData] = [MovieSort.SortData(id: "home", name: "主页")]
    /// 上次应用配置的 api_url:返回首页时若已变化 → 由首页重新加载配置 + 分类
    /// (对齐「点击返回时加载配置」;设置页不再立即加载)。
    private var appliedConfigURL = UserDefaults.standard.string(forKey: "api_url") ?? ""
    /// 上次应用的直播源(live_api_url):返回首页时若在设置里切换过 → 一并重载配置(直播频道随之更新)。
    private var appliedLiveURL = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
    private var selectedSort: MovieSort.SortData? { sorts.first { $0.id == currentSortId } }
    private var currentSortId = "home"
    private var homeVideos: [Movie.Video] = []
    private var categoryVideos: [Movie.Video] = []
    private var currentPage = 1; private var hasMore = true; private var isLoading = false
    /// 切换数据源时自增;在途请求返回时若代际已变,则丢弃结果,避免旧源数据覆盖新源。
    private var sourceEpoch = 0

    // MARK: - UI

    private let headerBar = UIView()
    private let sourceBtn: UIButton = {
        let b = UIButton(type: .system)
        b.contentHorizontalAlignment = .left
        b.setTitle("TVBox", for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 18, weight: .bold)
        b.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        b.tintColor = UIColor.white.withAlphaComponent(0.5)
        b.semanticContentAttribute = .forceRightToLeft
        // ⚠️ 别在这里 addTarget:存储属性的初始化闭包里没有实例 self,`self` 会被解析成
        // `HomeViewController.self`(元类型),点按时等于给类对象发 switchSource → 直接崩。
        // 事件绑定放到 viewDidLoad 里做。
        return b
    }()

    /// 右上角实时时钟(对齐安卓首页 SimpleDateFormat("yyyy/MM/dd HH:mm"),每秒刷新)
    private let clockLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white
        l.font = .monospacedDigitSystemFont(ofSize: 22, weight: .regular)
        l.textAlignment = .right
        return l
    }()

    private let categoryBar: UICollectionView = {
        let l = UICollectionViewFlowLayout(); l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 0; l.minimumLineSpacing = 0
        l.sectionInset = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        // 吸顶那一行,底必须不透明:折叠后列表内容与导航行都要从它底下穿过去,透明会露出海报。
        cv.backgroundColor = UIColor(hex: "0d0d1a"); cv.showsHorizontalScrollIndicator = false
        cv.register(CategoryPillCell.self, forCellWithReuseIdentifier: "c")
        return cv
    }()

    // ③ 导航行(历史/直播/搜索/推送/收藏/设置):横向滚动 + 靠左排列的圆角框
    private let navScroll: UIScrollView = {
        let s = UIScrollView()
        s.showsHorizontalScrollIndicator = false
        // 底同样不透明:这一行藏起来之前,列表要从它底下滑过去。
        s.backgroundColor = UIColor(hex: "0d0d1a")
        return s
    }()
    private let navStack: UIStackView = {
        let s = UIStackView()
        s.axis = .horizontal
        s.spacing = 16
        s.alignment = .center
        return s
    }()
    private let navSpecs: [(icon: String, title: String)] = [
        ("clock.arrow.circlepath", "历史"),
        ("dot.radiowaves.left.and.right", "直播"),
        ("magnifyingglass", "搜索"),
        ("slider.horizontal.3", "配置"),    // 配置地址列表管理弹窗
        ("network", "线路"),                // 多仓线路切换弹窗
        ("paperplane.fill", "推送"),
        ("star", "收藏"),
        ("gearshape", "设置"),
    ]

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 12; l.minimumLineSpacing = 20
        // 与手机端一致:bottom 只留呼吸位。原来的 120 是给已删除的底部 TabBar 让位的,
        // 现在首页底部无任何常驻控件,留着就是尾部一大片空白;home 指示器的 20pt 由
        // adjustedContentInset 自动补(竖向滚动会并入纵向安全区)。
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 24, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.register(VodCardCell.self, forCellWithReuseIdentifier: "v")
        // 与手机端同一处理:关掉指示条的安全区自动补偿,竖向滚动条贴 frame 右边缘。
        // iPad 横屏左右安全区本来就是 0,这里主要是与手机端保持一致 —— 一旦跑在带 Home 指示器
        // 之外还有侧边安全区的形态(如 Stage Manager 下的窄窗)也不会把滚动条推到卡片上。
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        return cv
    }()

    private let indicator = UIActivityIndicatorView(style: .large)
    private let emptyLabel: UILabel = {
        let l = UILabel(); l.text = "暂无数据\n请在设置中配置接口地址"; l.textColor = .gray
        l.textAlignment = .center; l.numberOfLines = 2; l.font = .systemFont(ofSize: 17)
        return l
    }()

    /// 配置/线路切换时的全屏 loading 遮罩(覆盖整个首页,遮住底下内容)。
    private var switchOverlay: UIView?

    /// 豆瓣热播加载失败的全屏失败页(与 loading 同款遮罩,含 重新加载/取消)。
    private var failOverlay: UIView?
    private var startupLoading = false   // 启动时本地有配置 → 全屏 loading;加载出结果(成功/失败)后收起

    private let src = SourceService.shared
    private var configObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()

    private var clockTimer: Timer?
    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy/MM/dd HH:mm"   // 对齐安卓首页时钟(无星期)
        return f
    }()

    // MARK: - 折叠顶栏(与手机端同一套手势:上滑收顶栏,分类条吸顶)

    private let headerH: CGFloat = 54
    private let categoryH: CGFloat = 60
    private let navH: CGFloat = 74
    /// 可折叠高度 = 顶栏(源名+时钟) + 导航行(历史/直播/搜索…)。
    /// 分类条(主页/电影/剧集…)不参与折叠:滑到安全区顶端后吸住,导航行缩到它背后。
    private var collapsibleH: CGFloat { headerH + navH }
    /// 列表让给顶栏三段的内容内边距。列表铺满全屏、靠 contentInset 起始于导航行下方,
    /// 这样折叠时只改三段的 frame,不动列表 frame(改 frame 会触发整网格重排 → 掉帧)。
    private var listInsetTop: CGFloat { headerH + categoryH + navH }
    /// 当前折叠量,0…collapsibleH,由列表 contentOffset 驱动。
    private var collapsed: CGFloat = 0

    // MARK: - Lifecycle

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        headerBar.backgroundColor = UIColor(hex: "1a1a2e")
        headerBar.addSubview(sourceBtn)
        sourceBtn.addTarget(self, action: #selector(switchSource), for: .touchUpInside)
        headerBar.addSubview(clockLabel)
        categoryBar.delegate = self; categoryBar.dataSource = self
        collectionView.delegate = self; collectionView.dataSource = self

        // 导航行圆角框(图标在左 + 文字在右,#6C3D3D3D,整体靠左)
        for (i, spec) in navSpecs.enumerated() {
            let chip = NavChipButton(icon: spec.icon, title: spec.title)
            chip.tag = i
            chip.addTarget(self, action: #selector(navTapped(_:)), for: .touchUpInside)
            navStack.addArrangedSubview(chip)
        }
        navScroll.addSubview(navStack)

        // 列表在最底层:顶栏三段要浮在它上面(折叠时内容从三段底下穿过去)。
        // 分类条放最后一个加:它是吸顶那一行,导航行折叠时要缩到它背后被盖住。
        [collectionView, headerBar, navScroll, categoryBar, indicator, emptyLabel].forEach { view.addSubview($0) }
        indicator.tintColor = .orange
        emptyLabel.isHidden = true
        // sorts 初始即含「主页」:先刷新一次分类条,加载过程中主页 pill 一直可见(不隐藏)。
        categoryBar.reloadData()

        startClock()

        configObserver = NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSourceName()
                await self?.loadSorts()
            }
        }
        // 切换配置/线路:开始 → 切空分类/内容并挂全屏 loading;结束 → 收 loading(内容由 configDidReload 重载)
        ApiConfig.shared.$isSwitchingRepo
            .receive(on: RunLoop.main)
            .sink { [weak self] switching in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if switching {
                        // 保留「主页」pill:加载过程中分类条不隐藏(仅清空内容列表)。
                        sorts = [MovieSort.SortData(id: "home", name: "主页")]
                        currentSortId = "home"; currentPage = 1; hasMore = true
                        categoryVideos = []
                        // 首页推荐 = 豆瓣热播(HOME_REC=0):豆瓣列表与配置/线路完全解耦,切换**不清空**,
                        // 切换完旧列表立即可见、后台按新配置刷新,杜绝「清空→loading 空窗」。
                        // 仅站点推荐(=1)依赖旧源,切换时才清空。观看历史(=2)同样与源无关,保留。
                        if UserDefaults.standard.integer(forKey: HawkConfig.HOME_REC) == 1 { homeVideos = [] }
                        categoryBar.reloadData(); collectionView.reloadData()
                        expandHeader()        // 切配置/线路:顶栏复位,免得停在折叠态
                        hideFailOverlay()
                        setSwitchOverlay(visible: true)
                    } else if !startupLoading {
                        // @Published 订阅在 run loop 上会立刻回放当前值(isSwitchingRepo 初始 false),
                        // 若不加此判,启动刚挂上的全屏 loading 会被这记 false 瞬间撤掉 → 永远看不到 loading。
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
        Task { await loadSorts() }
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

    /// 全屏切换/启动 loading 遮罩:显示时盖住整个首页,隐藏时移除。
    private func setSwitchOverlay(visible: Bool, message: String? = nil) {
        if visible {
            if switchOverlay == nil {
                let overlay = UIView()
                overlay.backgroundColor = UIColor(hex: "0d0d1a").withAlphaComponent(0.88)
                // 遮罩可能在 0×0 时加入;autoresizing 跟随父视图撑大(与 Mac 同款修法,不依赖 viewDidLayoutSubviews)。
                overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                let spin = UIActivityIndicatorView(style: .large)
                spin.color = .orange
                spin.startAnimating()
                let label = UILabel()
                label.text = message ?? "正在切换配置…"
                label.textColor = .white
                label.font = .systemFont(ofSize: 16)
                label.tag = 7
                overlay.addSubview(spin); overlay.addSubview(label)
                spin.translatesAutoresizingMaskIntoConstraints = false
                label.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    spin.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                    spin.centerYAnchor.constraint(equalTo: overlay.centerYAnchor, constant: -14),
                    label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                    label.topAnchor.constraint(equalTo: spin.bottomAnchor, constant: 12),
                ])
                overlay.frame = view.bounds
                view.addSubview(overlay)
                switchOverlay = overlay
            } else if let o = switchOverlay {
                if let label = o.viewWithTag(7) as? UILabel { label.text = message ?? "正在切换配置…" }
                o.frame = view.bounds
                view.bringSubviewToFront(o)
            }
        } else {
            switchOverlay?.removeFromSuperview()
            switchOverlay = nil
        }
    }

    /// 首页始终隐藏系统导航栏(顶栏由自绘 headerBar 承担);推送二级页时按需恢复。
    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        // 返回首页时若需要重载配置:①地址已变化;②地址没变但配置还没加载出来(homeSource 空 = 前次失败/未加载)。
        // 设置页只保存地址,加载由首页在此显式驱动(不依赖 configDidReload 通知时序)。
        let cur = UserDefaults.standard.string(forKey: "api_url") ?? ""
        let curLive = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
        let configNotLoaded = !cur.isEmpty && ApiConfig.shared.homeSourceBean == nil && !startupLoading
        guard cur != appliedConfigURL || curLive != appliedLiveURL || configNotLoaded else { return }
        appliedConfigURL = cur
        appliedLiveURL = curLive
        Task { await reloadForConfigChange() }
    }

    /// 返回首页时配置需要(重新)加载:先加载配置(重复加载同地址幂等),成功再重载首页分类;
    /// 失败 → 全屏「配置加载失败」页(重新加载/取消),不清空已有内容。
    /// 不依赖 configDidReload 通知时序 —— 首页显式驱动,修复「返回首页分类不自动加载」。
    @MainActor
    private func reloadForConfigChange() async {
        let cur = UserDefaults.standard.string(forKey: "api_url") ?? ""
        sourceEpoch += 1
        startupLoading = true
        setSwitchOverlay(visible: true, message: "正在加载…")
        if !cur.isEmpty {
            let live = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
            let resolvedLive = live.isEmpty ? cur : live
            do {
                try await ApiConfig.shared.loadConfigs(vodApiUrl: cur, liveApiUrl: resolvedLive)
            } catch {
                // 失败:标 configDidLoad 走失败页,不让 loading 挂死;不清空已有列表。
                ApiConfig.shared.configDidLoad = true
                hideStartupLoading()
                showFailOverlay(message: error.localizedDescription, title: "配置加载失败", kind: .config)
                return
            }
            ApiConfig.shared.configDidLoad = true
        }
        await loadSorts()
        hideStartupLoading()   // 兜底:loadSorts 因 epoch 竞态早退时也保证收起遮罩
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = view.safeAreaInsets.top
        let W = view.bounds.width

        layoutHeaderStack()

        // 列表铺满安全区顶端以下的全部空间,顶部三段的高度用 contentInset 让出来。
        // 展开态观感与旧版一致(首行仍在导航行下方 14pt),但折叠时不需要改列表 frame。
        collectionView.frame = CGRect(x: 0, y: top, width: W, height: view.bounds.height - top)
        if collectionView.contentInset.top != listInsetTop {
            // 首次/旋转后设内边距:同时把 offset 顶到内容起点,否则列表会停在被内边距顶出的空白处。
            collectionView.contentInset.top = listInsetTop
            collectionView.verticalScrollIndicatorInsets.top = listInsetTop
            collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
        }

        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        lay.itemSize = gridItemSize()

        indicator.center = view.center
        emptyLabel.frame = CGRect(x: 40, y: view.bounds.midY - 30, width: W - 80, height: 60)
        switchOverlay?.frame = view.bounds
        failOverlay?.frame = view.bounds
    }

    /// 顶栏三段的定位:整体按 `collapsed` 上移。分类条移到安全区顶端即停(吸顶),
    /// 顶栏先滑出屏幕,导航行随后缩进分类条背后并同步渐隐。
    /// 单独抽出来是因为滑动时每帧都要调,不能走 `setNeedsLayout` —— 那会连带重排整个网格。
    private func layoutHeaderStack() {
        let top = view.safeAreaInsets.top
        let W = view.bounds.width
        let dy = collapsed

        headerBar.frame = CGRect(x: 0, y: top - dy, width: W, height: headerH)
        sourceBtn.frame = CGRect(x: 16, y: 9, width: min(320, W - 32 - 240), height: 36)
        clockLabel.frame = CGRect(x: W - 16 - 240, y: 7, width: 240, height: 40)

        // 分类条:跟着顶栏上移,顶到安全区顶端就吸住不再动。
        categoryBar.frame = CGRect(x: 0, y: max(top, top + headerH - dy), width: W, height: categoryH)

        // 导航行:靠左排列,自适应宽度,超宽则横向滚动。始终按完整 dy 平移,于是 dy 走满
        // collapsibleH 时它的底边正好退到分类条底边(top + categoryH),整条缩在分类条背后。
        navScroll.frame = CGRect(x: 0, y: top + headerH + categoryH - dy, width: W, height: navH)
        let chipsW = navStack.arrangedSubviews.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width }
        let spacingW = CGFloat(max(0, navStack.arrangedSubviews.count - 1)) * navStack.spacing
        let stackW = chipsW + spacingW
        let chipH: CGFloat = 52
        navStack.frame = CGRect(x: 16, y: (navH - chipH) / 2, width: stackW, height: chipH)
        navScroll.contentSize = CGSize(width: 16 + stackW + 16, height: navH)

        // 渐隐分两段:顶栏在前 headerH 里隐掉,导航行在分类条吸顶之后的 navH 里隐掉。
        // alpha 归零后 UIKit 也不再把点击派发给它们,藏起来的导航按钮不会被误触。
        headerBar.alpha = 1 - min(1, max(0, dy / headerH))
        navScroll.alpha = 1 - min(1, max(0, (dy - headerH) / navH))
    }

    /// 顶栏复位展开 + 列表回到内容起点。换分类/换源后列表内容重建,
    /// 若还停在折叠态而新内容又不够长,顶栏就再也滑不回来了。
    private func expandHeader() {
        collapsed = 0
        layoutHeaderStack()
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
    }

    /// 列表上滑 → 顶栏跟手上移直至移出屏幕;分类条(主页那一行)到顶端后吸住,
    /// 导航行(历史/直播那一行)继续上移、缩进分类条背后并渐隐,列表内容从吸顶行底下滑过。
    /// 下拉回到顶部时原样降回来。折叠量完全跟随 contentOffset,不做惯性/吸附动画(跟手最直观)。
    func scrollViewDidScroll(_ sv: UIScrollView) {
        // 分类条与导航行也是 UIScrollView,它们的横向滚动不能触发折叠。
        guard sv === collectionView else { return }
        // 用 adjustedContentInset 而不是 listInsetTop:automatic 模式下系统还会叠加安全区,
        // 写死数值会让折叠起点偏移。
        let y = sv.contentOffset.y + sv.adjustedContentInset.top
        let c = min(max(0, y), collapsibleH)
        guard abs(c - collapsed) > 0.5 else { return }   // 亚像素抖动不重排
        collapsed = c
        layoutHeaderStack()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        clockTimer?.invalidate()
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: - 时钟

    private func startClock() {
        clockLabel.text = clockFormatter.string(from: Date())
        clockTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.clockLabel.text = self.clockFormatter.string(from: Date())
            }
        }
        RunLoop.main.add(t, forMode: .common)
        clockTimer = t
    }

    // MARK: - 导航行

    @objc private func navTapped(_ sender: UIButton) {
        switch sender.tag {
        case 0: pushWithBar(HistoryViewController())          // 历史(需系统导航栏标题)
        case 1: navigationController?.pushViewController(LiveViewController(), animated: true)   // 直播(自管导航栏)
        case 2: navigationController?.pushViewController(SearchViewController(), animated: true) // 搜索(自管导航栏)
        case 3: showConfigManage()                            // 配置:api_history 地址列表管理弹窗
        case 4: showRoutePicker()                             // 线路:多仓 name 列表,选中切换
        case 5:                                                // 推送(安卓 PushActivity 网页推送,iPad 版未接入)
            let alert = UIAlertController(title: "网页推送",
                                         message: "电视盒子的「推送」是在网关网页里把链接推送到设备上播放的玩法;iPad 版暂未接入。",
                                         preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            present(alert, animated: true)
        case 6: pushWithBar(FavoritesViewController())        // 收藏(需系统导航栏标题)
        case 7: pushWithBar(PadSettingsViewController())      // 设置(iPad 专用页,安卓风分组;需系统导航栏标题)
        default: break
        }
    }

    /// 推送「历史/收藏/设置」这类依赖系统导航栏标题+返回键的二级页:先恢复导航栏再 push。
    /// (返回首页时 `viewWillAppear` 会重新隐藏导航栏。)
    private func pushWithBar(_ vc: UIViewController) {
        navigationController?.setNavigationBarHidden(false, animated: true)
        navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: - 配置 / 线路 弹窗

    /// 配置:api_history 地址列表管理(formSheet 弹窗,列表 + 底部输入添加 + 滑动删除)。
    private func showConfigManage() {
        let nav = UINavigationController(rootViewController: ConfigManageViewController())
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    /// 线路:当前多仓展开的 名称+链接 列表,点行即切到哪条(保留线路列表,可来回切)。
    private func showRoutePicker() {
        let hasAny = !ApiConfig.shared.multiRepoList.isEmpty
            || (UserDefaults.standard.string(forKey: HawkConfig.API_URL)?.isEmpty == false)
        guard hasAny else {
            let a = UIAlertController(title: "线路",
                                      message: "暂无线路\n请先在 设置 里配置点播接口(支持多仓地址)",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "知道了", style: .default))
            present(a, animated: true)
            return
        }
        let nav = UINavigationController(rootViewController: RouteManageViewController())
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    // MARK: - Data

    private func videos() -> [Movie.Video] { currentSortId == "home" ? homeVideos : categoryVideos }

    /// 海报网格尺寸:按目标卡宽(`PadMetrics.posterTargetWidth`)自适应列数。
    ///
    /// 原来写死 `/5`(对齐安卓 TVBoxOS `isBaseOnWidth() ? 5 : 6`),但安卓那个 5 列是按
    /// ~1280dp 的电视屏调的;iPad 11" 全屏横屏 1194pt 下 5 列会得到 223×391pt 的巨型卡片,
    /// 一屏只剩两行。改为按宽度算列数(11" → 6 列,12.9" → 7 列),列数夹在 5–8 之间。
    private func gridItemSize() -> CGSize {
        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let avail = collectionView.bounds.width - lay.sectionInset.left - lay.sectionInset.right
        let grid = PadMetrics.grid(availableWidth: avail,
                                   spacing: lay.minimumInteritemSpacing,
                                   targetWidth: PadMetrics.posterTargetWidth,
                                   minColumns: 5, maxColumns: 8)
        return CGSize(width: grid.itemWidth, height: grid.itemWidth * 1.75)
    }

    func refreshSourceName() {
        Task {
            let bean = await ApiConfig.shared.homeSourceBean
            await MainActor.run { sourceBtn.setTitle(bean?.name ?? "TVBox", for: .normal) }
        }
    }

    @objc private func switchSource() {
        LogManager.action(String(describing: Self.self), "切换数据源")
        Task {
            let sources = await ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
            guard !sources.isEmpty else {
                let alert = UIAlertController(title: nil, message: "暂无可用数据源\n请先配置接口地址", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "去设置", style: .default) { [weak self] _ in
                    self?.pushWithBar(PadSettingsViewController())
                })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
                return
            }
            let alert = UIAlertController(title: "选择数据源", message: nil, preferredStyle: .actionSheet)
            alert.popoverPresentationController?.sourceView = sourceBtn
            alert.popoverPresentationController?.sourceRect = sourceBtn.bounds
            let currentKey = await ApiConfig.shared.homeSourceBean?.key
            for s in sources {
                let marked = s.key == currentKey ? " ✓" : ""
                alert.addAction(UIAlertAction(title: "\(s.name) [\(s.typeDesc)]\(marked)", style: .default) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        // 切源:全局 loading(与切换配置同款全屏遮罩);主页豆瓣列表保持不变
                        // (不清空 homeVideos、loadSorts 不重拉推荐内容,只有分类条换成新源的)。
                        self.startupLoading = true
                        self.setSwitchOverlay(visible: true, message: "正在切换数据源…")
                        await ApiConfig.shared.setHomeSource(s)
                        self.refreshSourceName()
                        self.sourceEpoch += 1
                        self.hideFailOverlay()
                        self.sorts = [MovieSort.SortData(id: "home", name: "主页")]
                        self.categoryVideos = []
                        self.currentSortId = "home"; self.currentPage = 1
                        self.hasMore = true; self.isLoading = false
                        self.collectionView.reloadData(); self.categoryBar.reloadData()
                        self.expandHeader()   // 换源:列表换新内容,顶栏复位
                        tvboxLog("切换数据源", s.name)
                        await self.loadSorts(reloadHomeRec: false)
                        self.hideStartupLoading()   // 兜底:loadSorts 因 epoch 竞态早退时也保证收起遮罩
                    }
                })
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        }
    }

    /// reloadHomeRec=false:切源专用 —— 只更新分类条,不重拉/不清空首页推荐内容(主页豆瓣列表保持不变)。
    func loadSorts(reloadHomeRec: Bool = true) async {
        let epoch = sourceEpoch
        // 无论因何触发(configDidReload/applyRepo/换源/返回首页),加载过就算应用过当前地址:
        // 后续 viewWillAppear 据此判断 api_url 是否真的变了,避免重复重载。
        appliedConfigURL = UserDefaults.standard.string(forKey: "api_url") ?? ""
        appliedLiveURL = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
        await MainActor.run { hideFailOverlay() }   // 新一轮首页加载开始:先撤掉旧的失败页,结果出来再决定
        // 记录本次 loadSorts 开始时配置是否已加载完:若否,configDidReload 会再触发一轮重载,
        // 启动 loading 由那轮重载的终止分支收起;此处收起会过早(分类还没出来就撤)。
        let configWasLoaded = await MainActor.run { ApiConfig.shared.configDidLoad }
        guard let srcBean = await ApiConfig.shared.homeSourceBean else {
            // 未配置接口(含切换/加载失败后):只保留「主页」分类,内容空 + 提示填写地址。
            // 首页豆瓣热播与配置**完全解耦**(HOME_REC=0):没配置也照常加载豆瓣列表,
            // 失败走失败页,绝不因「未配置」就跳过豆瓣。
            await MainActor.run {
                sorts = [MovieSort.SortData(id: "home", name: "主页")]
                currentSortId = "home"
                categoryVideos = []
                categoryBar.reloadData(); collectionView.reloadData()
                refreshSourceName()
            }
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: [], epoch: epoch) }
            // 启动 loading:配置加载已出结果(成功则此处不会走到)才收起,避免配置仍在加载时提前闪空态
            await MainActor.run {
                if configWasLoaded { hideStartupLoading() }
                indicator.stopAnimating()
            }
            return
        }
        await MainActor.run { indicator.startAnimating(); emptyLabel.isHidden = true }
        do {
            let r = try await src.getSort(srcBean)
            guard epoch == sourceEpoch else { return }
            let normalized = Self.normalizeHomeSort(r.sorts)
            await MainActor.run {
                sorts = normalized
                currentSortId = "home"
                categoryBar.reloadData()
                refreshSourceName()
                centerSelectedCategory()
            }
            // 首页推荐内容源(对齐安卓 HOME_REC:0 豆瓣热播 / 1 站点推荐 / 2 观看历史)
            // 切源(reloadHomeRec=false)时不重拉:主页豆瓣列表保持不变。
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: r.homeVideos, epoch: epoch) }
            await MainActor.run { hideStartupLoading(); indicator.stopAnimating() }
        } catch {
            guard epoch == sourceEpoch else { return }
            // 拉取失败按 HOME_REC 处理(豆瓣→热播榜,站点推荐→空,历史→观看历史),避免白屏;确保「主页」分类存在
            await MainActor.run {
                if sorts.isEmpty {
                    sorts = [MovieSort.SortData(id: "home", name: "主页")]
                    currentSortId = "home"
                    categoryBar.reloadData()
                }
            }
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: [], epoch: epoch) }
            await MainActor.run { hideStartupLoading(); indicator.stopAnimating() }
        }
    }

    /// 豆瓣热播兜底:填充「主页」列表。
    /// 加载失败时**不清空已有列表**,改为全屏失败页(重新加载/取消),避免主页变空页。
    private func loadDoubanFallback(epoch: Int) async {
        do {
            let hot = try await src.getDoubanHot()
            guard epoch == sourceEpoch else { return }
            await MainActor.run {
                homeVideos = hot
                collectionView.reloadData()
                hideFailOverlay()
            }
        } catch {
            guard epoch == sourceEpoch else { return }
            await MainActor.run {
                showFailOverlay(message: error.localizedDescription)
            }
        }
        await refreshEmptyState()
    }

    // MARK: 失败页(全屏遮罩,loading/failure 两态;豆瓣热播 / 配置加载 共用)

    /// 失败页种类:决定「重新加载」按钮走哪条重试路径。
    private enum FailKind { case douban, config }
    private var currentFailKind: FailKind = .douban

    /// 显示失败页(全屏遮罩,与切换 loading 同款):失败提示 + 重新加载/取消。
    /// 取消 → 撤掉遮罩回到主页(已有列表不清空);重新加载 → 切到 loading 态重试。
    private func showFailOverlay(message: String, title: String = "豆瓣热播加载失败", kind: FailKind = .douban) {
        currentFailKind = kind
        if failOverlay == nil {
            let overlay = UIView()
            overlay.backgroundColor = UIColor(hex: "0d0d1a").withAlphaComponent(0.92)

            let spin = UIActivityIndicatorView(style: .large)
            spin.color = .orange
            spin.tag = 1   // loading 态:spin

            let loadingLabel = UILabel()
            loadingLabel.text = "正在加载…"
            loadingLabel.textColor = .white
            loadingLabel.font = .systemFont(ofSize: 16)
            loadingLabel.tag = 100   // loading 态:文案

            let titleLabel = UILabel()
            titleLabel.text = title
            titleLabel.textColor = .white
            titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
            titleLabel.textAlignment = .center
            titleLabel.tag = 98   // failure 态:标题

            let detailLabel = UILabel()
            detailLabel.textColor = UIColor(white: 0.72, alpha: 1)
            detailLabel.font = .systemFont(ofSize: 13)
            detailLabel.textAlignment = .center
            detailLabel.numberOfLines = 0
            detailLabel.tag = 99   // failure 态:错误详情

            let reloadBtn = UIButton(type: .system)
            reloadBtn.setTitle("重新加载", for: .normal)
            reloadBtn.setTitleColor(.white, for: .normal)
            reloadBtn.backgroundColor = .orange
            reloadBtn.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
            reloadBtn.layer.cornerRadius = 10
            reloadBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 28, bottom: 10, right: 28)

            let cancelBtn = UIButton(type: .system)
            cancelBtn.setTitle("取消", for: .normal)
            cancelBtn.setTitleColor(.white, for: .normal)
            cancelBtn.backgroundColor = UIColor(white: 0.28, alpha: 1)
            cancelBtn.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
            cancelBtn.layer.cornerRadius = 10
            cancelBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 28, bottom: 10, right: 28)

            let row = UIStackView(arrangedSubviews: [reloadBtn, cancelBtn])
            row.axis = .horizontal
            row.spacing = 16
            row.alignment = .center
            row.tag = 200   // failure 态:按钮行(重新加载/取消)

            [spin, loadingLabel, titleLabel, detailLabel, row].forEach {
                $0.translatesAutoresizingMaskIntoConstraints = false
                overlay.addSubview($0)
            }
            NSLayoutConstraint.activate([
                spin.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                spin.centerYAnchor.constraint(equalTo: overlay.centerYAnchor, constant: -24),
                loadingLabel.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                loadingLabel.topAnchor.constraint(equalTo: spin.bottomAnchor, constant: 12),
                titleLabel.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                titleLabel.topAnchor.constraint(equalTo: overlay.centerYAnchor, constant: -56),
                titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 48),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -48),
                detailLabel.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
                detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 72),
                detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -72),
                row.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                row.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 24),
            ])
            overlay.frame = view.bounds
            view.addSubview(overlay)
            failOverlay = overlay

            reloadBtn.addTarget(self, action: #selector(failReloadTapped), for: .touchUpInside)
            cancelBtn.addTarget(self, action: #selector(failCancelTapped), for: .touchUpInside)
        }
        guard let overlay = failOverlay else { return }
        // 切到 failure 态
        setFailMode(overlay: overlay, loading: false)
        for v in overlay.subviews {
            if v.tag == 99 { (v as? UILabel)?.text = message }
            if v.tag == 98 { (v as? UILabel)?.text = title }
        }
    }

    private func hideFailOverlay() {
        failOverlay?.removeFromSuperview()
        failOverlay = nil
    }

    /// 重新加载:失败页切到 loading 态再重试;成功 → 收起,失败 → 回到失败态(新错误)。
    @objc private func failReloadTapped() {
        guard let overlay = failOverlay else { return }
        setFailMode(overlay: overlay, loading: true)
        let epoch = sourceEpoch
        Task { @MainActor [weak self] in
            switch self?.currentFailKind {
            case .config: await self?.reloadForConfigChange()     // 配置加载失败 → 整条配置加载流程重跑
            default: await self?.loadDoubanFallback(epoch: epoch)
            }
        }
    }

    @objc private func failCancelTapped() {
        hideFailOverlay()
    }

    /// 切换失败页的 loading/failure 两态:loading = spin + 加载文案;failure = 标题/详情 + 按钮行。
    private func setFailMode(overlay: UIView, loading: Bool) {
        for v in overlay.subviews {
            switch v.tag {
            case 1, 100: v.isHidden = !loading            // spin(1)/loadingLabel(100) 仅 loading 显示
            case 98, 99, 200: v.isHidden = loading        // 标题(98)/详情(99)/按钮行(200) 仅 failure 显示
            default: break
            }
        }
        if let spin = overlay.viewWithTag(1) as? UIActivityIndicatorView {
            loading ? spin.startAnimating() : spin.stopAnimating()
        }
    }

    /// 首页推荐内容源(对齐安卓 HOME_REC:0 豆瓣热播 / 1 站点推荐(仅站点自身推荐位,无则空) / 2 观看历史)。
    private func loadHomeRecommendation(sourceHome: [Movie.Video], epoch: Int) async {
        switch UserDefaults.standard.integer(forKey: HawkConfig.HOME_REC) {
        case 1: // 站点推荐
            // 对齐安卓:仅显示站点自身推荐位;站点无推荐位(含未配置源)不兜底豆瓣——豆瓣列表只属于 HOME_REC=0。
            await MainActor.run {
                homeVideos = sourceHome
                collectionView.reloadData()
            }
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
        await MainActor.run {
            homeVideos = records.map {
                Movie.Video(id: $0.vodId, name: $0.vodName, pic: $0.vodPic, sourceKey: $0.sourceKey)
            }
            collectionView.reloadData()
        }
        await refreshEmptyState()
    }

    /// 安卓 TVBoxOS 的「主页」分类(my0)置于分类条首位并统一命名为「主页」。
    /// (`getSort` 已把 `.home()`(名「推荐」)置首,这里改名对齐截图;缺失时补上。)
    private static func normalizeHomeSort(_ raw: [MovieSort.SortData]) -> [MovieSort.SortData] {
        var list = raw
        if let idx = list.firstIndex(where: { $0.id == "home" }) {
            list[idx].name = "主页"
            if idx != 0 { let h = list.remove(at: idx); list.insert(h, at: 0) }
        } else {
            list.insert(MovieSort.SortData(id: "home", name: "主页"), at: 0)
        }
        return list
    }

    /// 当前 tab 数据为空时显示空数据提示;有数据则隐藏。
    private func refreshEmptyState() async {
        let items = videos()
        let srcBean = await ApiConfig.shared.homeSourceBean
        await MainActor.run {
            if !items.isEmpty {
                emptyLabel.isHidden = true
                return
            }
            emptyLabel.text = (srcBean == nil) ? "暂无数据\n请在设置中配置接口地址" : "暂无数据"
            emptyLabel.isHidden = false
        }
    }

    private func loadCategory(page: Int) async {
        let epoch = sourceEpoch
        guard let srcBean = await ApiConfig.shared.homeSourceBean, let sort = selectedSort, sort.id != "home", !isLoading else { return }
        await MainActor.run { isLoading = true }
        do {
            let (videos, pagecount) = try await src.getCategoryList(srcBean, sort: sort, page: page)
            guard epoch == sourceEpoch else { return }
            await MainActor.run {
                isLoading = false
                if page == 1 { categoryVideos = videos } else { categoryVideos.append(contentsOf: videos) }
                currentPage = page
                hasMore = (pagecount > 0 && page < pagecount) || (pagecount == 0 && !videos.isEmpty)
                collectionView.reloadData()

                // 目录型源(网盘/Alist):首页 tab 返回目录列表条目,自动下钻目录浏览页
                if page == 1, videos.contains(where: { $0.isDirectoryItem }) {
                    tvboxLog("目录源自动下钻: sourceKey=\(srcBean.key), tid=\(sort.id)")
                    navigationController?.pushViewController(
                        CategoryListViewController(source: srcBean, tid: sort.id, title: sort.name), animated: true)
                }
            }
            await refreshEmptyState()
        } catch {
            guard epoch == sourceEpoch else { return }
            await MainActor.run { isLoading = false; showError(error) }
        }
    }

    private func showError(_ e: Error) {
        let alert = UIAlertController(title: "加载失败", message: e.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in Task { await self?.loadSorts() } })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 选中标签滚动居中(对应安卓分类条选中项居中)
    private func centerSelectedCategory() {
        guard let idx = sorts.firstIndex(where: { $0.id == currentSortId }) else { return }
        let ip = IndexPath(item: idx, section: 0)
        DispatchQueue.main.async { [weak self] in
            guard let self, idx < self.categoryBar.numberOfItems(inSection: 0) else { return }
            self.categoryBar.scrollToItem(at: ip, at: .centeredHorizontally, animated: false)
        }
    }
}

// MARK: - CollectionView

extension HomeViewController: UICollectionViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        cv == collectionView ? videos().count : sorts.count
    }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        if cv == collectionView {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "v", for: i) as! VodCardCell
            cell.configure(videos()[i.item])
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! CategoryPillCell
        cell.configure(sorts[i.item].name, selected: sorts[i.item].id == currentSortId)
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        if cv == categoryBar {
            LogManager.action(String(describing: Self.self), "切换分类: \(sorts[i.item].name)")
            let sort = sorts[i.item]; currentSortId = sort.id
            cv.reloadData(); categoryVideos = []; collectionView.reloadData()
            emptyLabel.isHidden = true
            expandHeader()          // 换分类:列表重头开始,顶栏一并降回来
            centerSelectedCategory()
            if sort.id != "home" { Task { await loadCategory(page: 1) } }
            else { Task { await refreshEmptyState() } }
        } else {
            let video = videos()[i.item]
            LogManager.action(String(describing: Self.self), "选中: \(video.name)")
            let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
            // 目录型源(folder/cover):点击进入子目录列表
            if video.tag == "folder" || video.tag == "cover" {
                tvboxLog("目录下钻: sourceKey=\(video.sourceKey), tid=\(normalizedID)")
                Task { @MainActor in
                    guard let srcBean = await ApiConfig.shared.homeSourceBean else { return }
                    navigationController?.pushViewController(
                        CategoryListViewController(source: srcBean, tid: normalizedID, title: video.name),
                        animated: true)
                }
                return
            }
            let isDouDouMetadata = normalizedID.isEmpty
                || normalizedID.lowercased().hasPrefix("msearch:")
                || video.sourceKey.caseInsensitiveCompare("csp_douban") == .orderedSame
            tvboxLog("首页卡片点击: sourceKey=\(video.sourceKey), vodId=\(normalizedID), action=\(isDouDouMetadata ? "search" : "detail")")
            if isDouDouMetadata {
                navigationController?.pushViewController(
                    SearchViewController(initialKeyword: video.name), animated: true)
            } else {
                navigationController?.pushViewController(DetailViewController(video: video), animated: true)
            }
        }
    }
    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt i: IndexPath) {
        guard cv == collectionView, currentSortId != "home", hasMore, !isLoading,
              i.item >= videos().count - 6 else { return }
        Task { await loadCategory(page: currentPage + 1) }
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if cv == collectionView { return gridItemSize() }
        guard cv == categoryBar, indexPath.item < sorts.count else { return .zero }
        // 纯文字标签:以「选中(粗体)」度量取宽,避免选中态切换时布局跳动
        let name = sorts[indexPath.item].name as NSString
        let font = UIFont.systemFont(ofSize: 20, weight: .bold)
        let textWidth = name.size(withAttributes: [.font: font]).width
        return CGSize(width: max(72, ceil(textWidth) + 36), height: 60)
    }
}

// MARK: - Category Pill Cell(与手机端同一套:选中=青色圆角底+白粗体,未选中=半透明白 0.6)

private final class CategoryPillCell: UICollectionViewCell {
    /// 选中态:青色(#00E5FF)圆角底 + 白字粗体;未选中:无底 + 60% 白常规字重。
    /// 注:白字压在这么亮的青底上对比度只有约 1.6:1,真机上会显得发飘;
    /// 想让白字达到 WCAG AA(4.5:1),把 selectedBG 换成更深的青,如 #007A85。
    private static let selectedBG = UIColor(hex: "00E5FF")
    private static let normalColor = UIColor.white.withAlphaComponent(0.6)

    /// 圆角底色块。单独一层而不是直接染 contentView:分类条 minimumInteritemSpacing = 0,
    /// 铺满 cell 的底色会与相邻项贴死,这里靠 inset 留出呼吸位。
    private let pill = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.clipsToBounds = true
        contentView.addSubview(pill)      // 先加底色块,文字压在它上面
        contentView.addSubview(label)
        label.textAlignment = .center
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ name: String, selected: Bool) {
        label.text = name
        label.textColor = selected ? .white : Self.normalColor
        label.font = .systemFont(ofSize: 20, weight: selected ? .bold : .regular)
        pill.backgroundColor = selected ? Self.selectedBG : .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 平板端 cell 高 60(手机 40),纵向多收 10 让胶囊高 40,与导航行的 52 高按钮成比例。
        pill.frame = contentView.bounds.insetBy(dx: 6, dy: 10)
        pill.layer.cornerRadius = pill.bounds.height / 2
        label.frame = contentView.bounds
    }
}

// MARK: - 导航行圆角框按钮(安卓 tvUserHome 单项:图标在左 + 文字在右,#6C3D3D3D 圆角框)

private final class NavChipButton: UIButton {
    init(icon: String, title: String) {
        super.init(frame: .zero)
        let cfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        setTitle(" " + title, for: .normal)   // 前置空格给图标/文字留间距(对齐安卓 marginLeft 10)
        setTitleColor(UIColor(hex: "CCFFFFFF"), for: .normal)
        tintColor = UIColor(hex: "CCFFFFFF")   // SF Symbol 图标着色
        titleLabel?.font = .systemFont(ofSize: 19, weight: .semibold)
        backgroundColor = UIColor(hex: "6C3D3D3D")   // 圆角半透明框(对齐 shape_user_focus)
        layer.cornerRadius = 18
        clipsToBounds = true
        contentEdgeInsets = UIEdgeInsets(top: 10, left: 18, bottom: 10, right: 20)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 固定高度 52,宽度随内容(图标+文字+contentEdgeInsets)自适应。
    override var intrinsicContentSize: CGSize {
        var s = super.intrinsicContentSize
        s.height = 52
        return s
    }
}
