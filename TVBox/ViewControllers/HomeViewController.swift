import UIKit
import Combine

/// iOS 手机端横屏安卓风首页 —— 对齐 iPad 首页实现(去 tab,单一首页):
/// ① 顶栏:左侧源名(可下拉切源)+ 右侧实时时钟(yyyy/MM/dd HH:mm,每秒刷新)
/// ② 分类条:横向滚动纯文字标签(选中=白色粗体,未选中=半透明白 0.6,无胶囊),「主页」置首、选中滚到居中
/// ③ 导航行:历史 / 直播 / 搜索 / 配置 / 线路 / 推送 / 收藏 / 设置,
///    图标在左 + 文字在右,置于 #6C3D3D3D 圆角半透明框内,内容自适应宽度、整体靠左,点击 push 二级页
/// ④ 节目列表:5 列海报网格,无推荐位/未配置时兜底豆瓣热播榜(sourceEpoch 竞态守卫、目录源下钻、DouDou 元数据走搜索)。
/// ⑤ 加载上限:任何一轮首页加载最多 30 秒(见「首页加载超时」一节),超时即停 —— 取消请求、
///    作废在途结果、收起转圈,改挂「首页加载超时」页(重新加载/取消),不留无限转圈的死界面。
///    失败页的「取消」= 本次加载彻底结束、直接回到首页(见 `failCancelTapped`:连底下那层
///    「正在加载…」遮罩、看门狗、后台配置加载发来的那条重载通知一并停掉,绝不自动重来)。
/// 与 iPad 的唯一差异:设置入口用共享的 `SettingsViewController`(iPad 用 PadSettingsViewController)。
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
        b.titleLabel?.font = .systemFont(ofSize: 19, weight: .bold)
        b.titleLabel?.lineBreakMode = .byTruncatingTail
        return b
    }()

    /// 右上角实时时钟（对齐影视仓 `yyyy年MM月dd日 HH:mm:ss`，每秒刷新）
    private let clockLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white
        l.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        l.textAlignment = .right
        return l
    }()

    private let categoryBar: UICollectionView = {
        let l = UICollectionViewFlowLayout(); l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 4; l.minimumLineSpacing = 4
        l.sectionInset = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.showsHorizontalScrollIndicator = false
        cv.contentInsetAdjustmentBehavior = .never
        cv.register(CategoryPillCell.self, forCellWithReuseIdentifier: "c")
        return cv
    }()

    // ③ 导航行(历史/直播/搜索/配置/线路/本地/收藏/推送/设置):对齐影视仓 9 按钮圆角深灰块
    private let navScroll: UIScrollView = {
        let s = UIScrollView()
        s.showsHorizontalScrollIndicator = false
        s.backgroundColor = .clear
        s.contentInsetAdjustmentBehavior = .never
        return s
    }()
    private let navStack: UIStackView = {
        let s = UIStackView()
        s.axis = .horizontal
        s.spacing = 8
        s.alignment = .center
        return s
    }()
    private let navSpecs: [(icon: String, title: String)] = [
        ("clock.arrow.circlepath", "历史"),
        ("play.tv", "直播"),
        ("magnifyingglass", "搜索"),
        ("house", "配置"),
        ("arrow.triangle.2.circlepath", "线路"),
        ("folder", "本地"),
        ("heart", "收藏"),
        ("bolt.fill", "推送"),
        ("gearshape", "设置"),
    ]

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 12; l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 10, left: 20, bottom: 20, right: 20)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.register(VodCardCell.self, forCellWithReuseIdentifier: "v")
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        return cv
    }()

    private let categoryLoadingIndicator: UIActivityIndicatorView = {
        let v = UIActivityIndicatorView(style: .large)
        v.color = .white
        v.hidesWhenStopped = true
        return v
    }()
    private var categoryRequestToken = 0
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

    /// 首页加载 30 秒上限的状态(详见「首页加载超时」一节):
    /// 当前在跑的那一轮加载(超时时取消它,底层请求随之中断)、这一轮的序号(防止旧轮收尾时
    /// 误清新一轮的状态)、看门狗任务、以及看门狗的代际令牌(防误报)。
    private var homeLoadTask: Task<Void, Never>?
    private var homeLoadSeq = 0
    private var homeTimeoutWatchdog: Task<Void, Never>?
    private var homeTimeoutToken = 0
    /// 超时失败页上「重新加载」走哪条重试路径(整条配置流程 / 只重试豆瓣热播)。
    private var timeoutRetryKind: FailKind = .config
    /// 用户在失败页点过「取消」= 本次加载作罢(见 `failCancelTapped`)。置起来之后:
    /// 停在首页期间不再被 `.configDidReload` 自动拉起新一轮;但**离开首页再回来**(或换源/重试)
    /// 算新的意图,`viewWillAppear` 会据此重新加载并复位本标志。
    private var loadCancelledByUser = false

    private let src = SourceService.shared
    private var configObserver: NSObjectProtocol?
    private var vmStateObserver: NSObjectProtocol?
    /// 当前是否处于等待内置虚拟机/首页分类加载阶段（用于实时刷新全屏 loading 文案）。
    private var isAwaitingSortsLoad = false
    private var cancellables = Set<AnyCancellable>()

    private var clockTimer: Timer?
    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年MM月dd日 HH:mm:ss"   // 对齐影视仓顶部时钟格式
        return f
    }()

    // MARK: - 顶栏布局（主页三行固定 / 其他分类仅保留分类行悬浮顶边）

    private let headerH: CGFloat = 38
    private let categoryH: CGFloat = 34
    private let navH: CGFloat = 54
    private var isHomeTab: Bool { currentSortId == "home" }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()

        headerBar.backgroundColor = .clear
        headerBar.addSubview(sourceBtn)
        sourceBtn.isUserInteractionEnabled = false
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
        [collectionView, headerBar, navScroll, categoryBar, categoryLoadingIndicator, emptyLabel].forEach { view.addSubview($0) }
        emptyLabel.isHidden = true
        // sorts 初始即含「主页」:先刷新一次分类条,加载过程中主页 pill 一直可见(不隐藏)。
        categoryBar.reloadData()

        startClock()

        configObserver = NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] note in
            let switchError = note.userInfo?["error"] as? String
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshSourceName()
                if let err = switchError, !err.isEmpty {
                    let singleLine = err.replacingOccurrences(of: "\n", with: " · ")
                    self.showHomeToast("线路加载失败：\(singleLine)")
                }
                // 用户刚在失败页点过「取消」:AppDelegate 那条后台配置加载不受首页控制,它结束时
                // 照样广播这条通知 —— 不拦的话「取消」之后又自动重来一轮(取消应当直接回到首页)。
                // 想再加载:换源、失败页重试,或离开首页再回来(`viewWillAppear` 会重来一轮)。
                if self.loadCancelledByUser {
                    tvboxLog("首页加载", "本次加载已被用户取消,忽略配置重载通知")
                    self.hideStartupLoading()
                    return
                }
                self.launchHomeLoad(.sorts(reloadHomeRec: true))
            }
        }
        vmStateObserver = NotificationCenter.default.addObserver(forName: .spiderVMStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.switchOverlay != nil, self.isAwaitingSortsLoad else { return }
                self.updateSwitchOverlayMessage(self.currentSortsLoadingMessage())
            }
        }
        // 切换配置/线路:开始 → 切空分类/内容并挂全屏 loading;结束 → 收 loading(内容由 configDidReload 重载)
        ApiConfig.shared.$isSwitchingRepo
            .receive(on: RunLoop.main)
            .sink { [weak self] switching in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if switching {
                        // 用户主动切换新配置/线路：视为全新的加载意图，复位先前的「取消」状态并作废旧任务
                        loadCancelledByUser = false
                        homeLoadTask?.cancel()
                        homeLoadTask = nil
                        disarmHomeTimeout()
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
                        // 标记进入统一加载期:直到分类加载完成后由 loadSorts 一次性收起带背景遮罩
                        startupLoading = true
                        isAwaitingSortsLoad = false
                        setSwitchOverlay(visible: true, message: "配置拉取中…")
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
            setSwitchOverlay(visible: true, message: "配置拉取中…")
        }
        launchHomeLoad(.sorts(reloadHomeRec: true))
    }

    /// 本地是否已持久化点播配置(启动是否要挂全屏 loading)。
    private var hasPersistedApiUrl: Bool {
        if let v = UserDefaults.standard.string(forKey: "api_url"),
           !v.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return false
    }

    /// 收起启动全屏 loading(加载已出结果:成功展示内容 / 失败显示空态或失败页)。
    private func hideStartupLoading() {
        isAwaitingSortsLoad = false
        guard startupLoading else { return }
        startupLoading = false
        setSwitchOverlay(visible: false)
    }

    /// 根据当前内置虚拟机状态返回首页分类加载阶段的分段文案。
    private func currentSortsLoadingMessage() -> String {
        guard LocalSpiderVMManager.currentMode == .embeddedVM else {
            return "首页分类加载中…"
        }
        let vm = LocalSpiderVMManager.shared
        switch vm.state {
        case .running:
            return "首页分类加载中…"
        case .downloading, .extracting, .booting:
            return vm.currentStageMessage
        case .stopped, .suspended:
            return "内置虚拟机启动中…"
        case .notInstalled:
            return "等待内置虚拟机镜像就绪…"
        case .failed:
            return "内置虚拟机异常，正在重试…"
        }
    }

    /// 仅更新已显示的全屏 loading 文案，不重置看门狗定时器。
    private func updateSwitchOverlayMessage(_ message: String) {
        if let label = switchOverlay?.viewWithTag(7) as? UILabel {
            label.text = message
        }
    }

    /// 首页统一白色全屏 loading 遮罩（加载动画与文案在全屏正中央居中对齐）。
    private func setSwitchOverlay(visible: Bool, message: String? = nil) {
        if visible {
            armHomeTimeout()
            if switchOverlay == nil {
                let overlay = UIView()
                overlay.backgroundColor = UIColor.black.withAlphaComponent(0.88)
                overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]

                let stack = UIStackView()
                stack.axis = .vertical
                stack.alignment = .center
                stack.spacing = 12
                stack.translatesAutoresizingMaskIntoConstraints = false
                overlay.addSubview(stack)

                let spin = UIActivityIndicatorView(style: .large)
                spin.color = .white
                spin.startAnimating()

                let label = UILabel()
                label.text = message ?? "正在切换配置…"
                label.textColor = .white
                label.font = .systemFont(ofSize: 15.5, weight: .medium)
                label.textAlignment = .center
                label.numberOfLines = 0
                label.tag = 7

                stack.addArrangedSubview(spin)
                stack.addArrangedSubview(label)

                NSLayoutConstraint.activate([
                    stack.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                    stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
                    stack.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 24),
                    stack.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -24),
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
            disarmHomeTimeout()
            switchOverlay?.removeFromSuperview()
            switchOverlay = nil
        }
    }

    // MARK: - 首页加载超时(30 秒上限)

    /// 首页加载的墙钟上限(秒):**一轮**加载(配置 → 分类 → 首页推荐内容)最多等这么久,
    /// 到点仍没出结果就停止本次加载 —— 见 `homeLoadDidTimeout`。
    ///
    /// 为什么在这一层还要再罩一道:`ApiConfig.loadConfigs` 与 `SourceService.getSort` 各自
    /// 已有 30 秒的**请求级**上限,但一轮首页加载会串起「配置 + 分类 + 豆瓣热播」好几个请求,
    /// 叠起来能等一两分钟;而且启动时若配置迟迟不出结果,首页是在等 `configDidReload` 通知,
    /// 压根没有任务在跑 —— 这种「转着圈但没人负责收场」的情况只有看门狗能兜住。
    private static let homeLoadBudget: TimeInterval = 60
    private static let vmBootHomeLoadBudget: TimeInterval = 300

    private var activeHomeLoadBudget: TimeInterval {
        if LocalSpiderVMManager.currentMode == .embeddedVM,
           !LocalSpiderVMManager.shared.state.isRunning {
            return Self.vmBootHomeLoadBudget
        }
        return Self.homeLoadBudget
    }

    /// 一轮首页加载要跑的流程。集中成枚举、而不是各处 `Task { await … }`:
    /// 这样每条加载路径都必然经过 `launchHomeLoad`,不会漏挂上限。
    private enum HomeLoadKind {
        case sorts(reloadHomeRec: Bool)   // 启动 / 配置重载通知 / 分类失败重试
        case configReload                 // 返回首页发现配置变了、配置加载失败后重试
        case switchSource(SourceBean)     // 顶栏切数据源
        case douban(epoch: Int)           // 失败页「重新加载」重试豆瓣热播
    }

    /// 开一轮带上限的首页加载。**所有会让首页转圈的加载都从这里进**,不要再直接
    /// `Task { await loadSorts() }` —— 那样就绕过了 30 秒上限。
    private func launchHomeLoad(_ kind: HomeLoadKind) {
        homeLoadTask?.cancel()   // 同一时刻只留一轮在跑(新一轮开始 = 旧一轮作废)
        loadCancelledByUser = false   // 又要加载了 → 上一次「取消」作罢的状态清掉
        switch kind {
        case .douban: timeoutRetryKind = .douban
        default: timeoutRetryKind = .config
        }
        armHomeTimeout()
        homeLoadSeq += 1
        let seq = homeLoadSeq
        homeLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch kind {
            case .sorts(let reloadHomeRec): await self.loadSorts(reloadHomeRec: reloadHomeRec)
            case .configReload: await self.reloadForConfigChange()
            case .switchSource(let s): await self.switchHomeSource(s)
            case .douban(let epoch): await self.loadDoubanFallback(epoch: epoch)
            }
            self.homeLoadFinished(seq)
        }
    }

    /// 一轮加载跑完(成功/失败/被取消都算)。两个细节:
    /// ① `seq` 守卫 —— 被取消的旧轮稍后才恢复执行时,不能把新一轮的任务句柄/看门狗清掉;
    /// ② **只有界面上已经不转圈了才撤看门狗** —— 启动时配置尚未出结果,`loadSorts` 会早退
    ///    但全屏 loading 仍挂着(等 `configDidReload` 再来一轮),那种情况必须让看门狗接着守,
    ///    否则又回到「转圈挂死」。
    private func homeLoadFinished(_ seq: Int) {
        guard seq == homeLoadSeq else { return }
        homeLoadTask = nil
        if switchOverlay == nil { disarmHomeTimeout() }
    }

    /// 起(重起)看门狗:从现在起算 `homeLoadBudget` 秒。每个加载阶段开始时调一次;
    /// 用户主动重试也重新计时(重试是新的一次加载,不该继承上一次已耗掉的时间)。
    private func armHomeTimeout() {
        homeTimeoutToken += 1
        let token = homeTimeoutToken
        let budget = activeHomeLoadBudget
        let ns = UInt64(budget * 1_000_000_000)
        homeTimeoutWatchdog?.cancel()
        homeTimeoutWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self, token == self.homeTimeoutToken else { return }
            self.homeLoadDidTimeout(budget: budget)
        }
    }

    /// 撤看门狗。**有加载在跑时不撤** —— 撤遮罩 ≠ 加载结束:
    /// 比如没配置地址时启动,`isSwitchingRepo` 的初值回放会立刻撤掉遮罩,
    /// 若那时就把看门狗撤了,这一轮豆瓣热播卡住就再也没人收场。真正的收尾在 `homeLoadFinished`。
    private func disarmHomeTimeout() {
        guard homeLoadTask == nil else { return }
        homeTimeoutWatchdog?.cancel()
        homeTimeoutWatchdog = nil
    }

    /// 超时收尾,即「限时 30 秒、超时停止」的停止动作:
    /// ① `sourceEpoch += 1` 作废在途结果(各分支都有 `epoch == sourceEpoch` 守卫,晚到的数据不会再改界面);
    /// ② 取消这一轮任务 —— `URLSession` 响应任务取消,底层请求随即断开,不在后台继续占连接;
    /// ③ 收起全屏 loading / 停小转圈 / 解开分页锁,界面回到可操作状态;
    /// ④ 改挂「首页加载超时」失败页,留「重新加载 / 取消」两个出口(取消后已有列表照旧可用)。
    private func homeLoadDidTimeout(budget: TimeInterval = homeLoadBudget) {
        let sec = Int(budget)
        tvboxLog("首页加载超时", "\(sec) 秒未完成,已停止本次加载")
        Task { await LocalSpiderVMManager.shared.dumpGuestWorkerLogs(reason: "首页超时") }
        sourceEpoch += 1
        homeLoadTask?.cancel()
        homeLoadTask = nil
        disarmHomeTimeout()
        isLoading = false
        // 配置这一轮也算「已出结果」(等不下去了),否则下一轮 loadSorts 会以为配置还在加载而不收 loading。
        ApiConfig.shared.configDidLoad = true
        // 不用 hideStartupLoading():切线路的遮罩由 isSwitchingRepo 驱动、不带 startupLoading 标记,
        // 那条路超时时也得把遮罩撤掉,否则失败页底下压着一层转圈。
        startupLoading = false
        setSwitchOverlay(visible: false)
        showFailOverlay(message: "已超过 \(sec) 秒仍未加载完成,已停止本次加载。\n请检查网络或配置地址后重试。",
                        title: "首页加载超时", kind: timeoutRetryKind)
    }

    /// 首页始终隐藏系统导航栏(顶栏由自绘 headerBar 承担);推送二级页时按需恢复。
    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        // 返回首页时若需要重载配置:①地址已变化;②地址没变但配置还没加载出来(homeSource 空 = 前次失败/未加载);
        // ③上一轮被用户在失败页取消掉了 —— 离开首页再回来算新的意图,给它一次新的加载机会
        //   (取消后停在首页期间不自动重来,那条路在 `.configDidReload` 观察者里被拦下)。
        // 设置页只保存地址,加载由首页在此显式驱动(不依赖 configDidReload 通知时序)。
        let cur = UserDefaults.standard.string(forKey: "api_url") ?? ""
        let curLive = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
        let configNotLoaded = !cur.isEmpty && ApiConfig.shared.homeSourceBean == nil && !startupLoading
        guard cur != appliedConfigURL || curLive != appliedLiveURL || configNotLoaded || loadCancelledByUser else { return }
        appliedConfigURL = cur
        appliedLiveURL = curLive
        launchHomeLoad(.configReload)   // 内部会把 loadCancelledByUser 复位
    }

    /// 返回首页时配置需要(重新)加载:先加载配置(重复加载同地址幂等),成功再重载首页分类;
    /// 失败 → 全屏「配置加载失败」页(重新加载/取消),不清空已有内容。
    /// 不依赖 configDidReload 通知时序 —— 首页显式驱动,修复「返回首页分类不自动加载」。
    @MainActor
    private func reloadForConfigChange() async {
        let cur = UserDefaults.standard.string(forKey: "api_url") ?? ""
        sourceEpoch += 1
        startupLoading = true
        isAwaitingSortsLoad = false
        setSwitchOverlay(visible: true, message: "配置拉取中…")
        if !cur.isEmpty {
            let live = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
            let resolvedLive = live.isEmpty ? cur : live
            do {
                try await ApiConfig.shared.loadConfigs(vodApiUrl: cur, liveApiUrl: resolvedLive)
            } catch {
                // 被 30 秒看门狗取消:超时页已经挂上了,别再用「配置加载失败(cancelled)」把它盖掉。
                guard !Task.isCancelled else { return }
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
        let W = view.bounds.width

        layoutHeaderStack()

        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        lay.itemSize = gridItemSize()

        categoryLoadingIndicator.center = collectionView.center
        emptyLabel.frame = CGRect(x: 40, y: collectionView.frame.midY - 30, width: W - 80, height: 60)
        switchOverlay?.frame = view.bounds
        failOverlay?.frame = view.bounds
    }

    /// 对齐影视仓顶栏布局：
    /// - 主页：标题行、分类行、导航行三行固定不动，仅下方列表独立滚动；
    /// - 其他分类：隐藏标题行与导航行，仅保留分类行悬浮最顶边，下方列表紧接其下独立滚动。
    private func layoutHeaderStack() {
        let top = view.safeAreaInsets.top
        let side = max(20, max(view.safeAreaInsets.left, view.safeAreaInsets.right))
        let W = view.bounds.width
        let H = view.bounds.height

        headerBar.frame = CGRect(x: 0, y: top, width: W, height: headerH)
        let clockW: CGFloat = 220
        sourceBtn.frame = CGRect(x: side, y: 4, width: max(120, W - side * 2 - clockW - 12), height: headerH - 8)
        clockLabel.frame = CGRect(x: W - side - clockW, y: 4, width: clockW, height: headerH - 8)

        let showFullHeader = isHomeTab
        headerBar.isHidden = !showFullHeader
        headerBar.alpha = showFullHeader ? 1 : 0
        navScroll.isHidden = !showFullHeader
        navScroll.alpha = showFullHeader ? 1 : 0

        if showFullHeader {
            categoryBar.frame = CGRect(x: 0, y: top + headerH, width: W, height: categoryH)
            navScroll.frame = CGRect(x: 0, y: top + headerH + categoryH, width: W, height: navH)
        } else {
            categoryBar.frame = CGRect(x: 0, y: top + 6, width: W, height: categoryH)
            navScroll.frame = CGRect(x: 0, y: top + 6 + categoryH, width: W, height: navH)
        }

        if let catLay = categoryBar.collectionViewLayout as? UICollectionViewFlowLayout,
           catLay.sectionInset.left != side {
            catLay.sectionInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
            catLay.invalidateLayout()
        }

        let chipsW = navStack.arrangedSubviews.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width }
        let spacingW = CGFloat(max(0, navStack.arrangedSubviews.count - 1)) * navStack.spacing
        let stackW = chipsW + spacingW
        let chipH: CGFloat = 42
        navStack.frame = CGRect(x: side, y: (navH - chipH) / 2, width: stackW, height: chipH)
        navScroll.contentSize = CGSize(width: side + stackW + side, height: navH)

        let listTop = showFullHeader ? navScroll.frame.maxY : (categoryBar.frame.maxY + 4)
        let newListFrame = CGRect(x: 0, y: listTop, width: W, height: max(0, H - listTop))
        if collectionView.frame != newListFrame {
            collectionView.frame = newListFrame
        }
        collectionView.clipsToBounds = true

        if let gridLay = collectionView.collectionViewLayout as? UICollectionViewFlowLayout,
           gridLay.sectionInset.left != side {
            gridLay.sectionInset = UIEdgeInsets(top: 10, left: side, bottom: 20, right: side)
        }

        categoryLoadingIndicator.center = collectionView.center
    }

    /// 切换分类或换源后刷新顶栏显隐状态并将列表滚回顶部。
    private func expandHeader() {
        layoutHeaderStack()
        collectionView.setContentOffset(.zero, animated: false)
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        clockTimer?.invalidate()
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        if let o = vmStateObserver { NotificationCenter.default.removeObserver(o) }
        homeLoadTask?.cancel()          // 页面销毁:在跑的加载与看门狗一并停掉
        homeTimeoutWatchdog?.cancel()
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
        case 0: navigationController?.pushViewController(HistoryViewController(), animated: true)     // 历史
        case 1: navigationController?.pushViewController(LiveViewController(), animated: true)        // 直播
        case 2: navigationController?.pushViewController(SearchViewController(), animated: true)      // 搜索
        case 3: showConfigManage()                                                                    // 配置
        case 4: showRoutePicker()                                                                     // 线路
        case 5: navigationController?.pushViewController(DriveViewController(), animated: true)       // 本地（存储空间）
        case 6: navigationController?.pushViewController(FavoritesViewController(), animated: true)   // 收藏
        case 7: navigationController?.pushViewController(PushViewController(), animated: true)        // 推送
        case 8: navigationController?.pushViewController(SettingsViewController(), animated: true)    // 设置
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

    /// 配置：影视仓居中白色圆角浮层弹窗（左侧二维码 + 右侧仓库列表与删除按钮 + 底部名字/链接输入）。
    private func showConfigManage() {
        present(ConfigManageViewController(), animated: true)
    }

    /// 线路：影视仓居中白色圆角浮层弹窗（当前仓库展开的线路列表，选中项亮蓝+橙色对勾）。
    private func showRoutePicker() {
        let hasAny = !ApiConfig.shared.multiRepoList.isEmpty
            || (UserDefaults.standard.string(forKey: HawkConfig.API_URL)?.isEmpty == false)
        guard hasAny else {
            let a = UIAlertController(title: "线路",
                                      message: "暂无线路\n请先点击「配置」添加点播仓库地址",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "知道了", style: .default))
            present(a, animated: true)
            return
        }
        present(RouteManageViewController(), animated: true)
    }

    // MARK: - Data

    private func videos() -> [Movie.Video] { currentSortId == "home" ? homeVideos : categoryVideos }

    /// 5 列海报网格尺寸（对齐影视仓 423:554 ≈ 1:1.31 比例）
    private func gridItemSize() -> CGSize {
        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let width = collectionView.bounds.width - lay.sectionInset.left - lay.sectionInset.right
                    - 4 * lay.minimumInteritemSpacing
        let w = floor(max(60, width / 5))
        return CGSize(width: w, height: floor(w * 1.31))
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
                    self?.pushWithBar(SettingsViewController())
                })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
                return
            }
            let currentKey = await ApiConfig.shared.homeSourceBean?.key
            await MainActor.run {
                let picker = HomeSourcePickerDialog(sources: sources, currentKey: currentKey) { [weak self] selected in
                    self?.launchHomeLoad(.switchSource(selected))
                }
                present(picker, animated: false)
            }
        }
    }

    /// 切数据源(整轮受 30 秒上限约束,入口是 `launchHomeLoad(.switchSource:)`):
    /// 全局 loading(与切换配置同款全屏遮罩);主页豆瓣列表保持不变
    /// (不清空 homeVideos、loadSorts 不重拉推荐内容,只有分类条换成新源的)。
    @MainActor
    private func switchHomeSource(_ s: SourceBean) async {
        startupLoading = true
        setSwitchOverlay(visible: true, message: "正在切换数据源…")
        await ApiConfig.shared.setHomeSource(s)
        refreshSourceName()
        sourceEpoch += 1
        hideFailOverlay()
        sorts = [MovieSort.SortData(id: "home", name: "主页")]
        categoryVideos = []
        currentSortId = "home"; currentPage = 1
        hasMore = true; isLoading = false
        categoryRequestToken += 1
        categoryLoadingIndicator.stopAnimating()
        collectionView.reloadData(); categoryBar.reloadData()
        expandHeader()   // 换源:列表换新内容,顶栏复位
        tvboxLog("切换数据源", s.name)
        await loadSorts(reloadHomeRec: false)
        hideStartupLoading()   // 兜底:loadSorts 因 epoch 竞态早退时也保证收起遮罩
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
            }
            return
        }
        await MainActor.run {
            emptyLabel.isHidden = true
            isAwaitingSortsLoad = true
            let stageMsg = currentSortsLoadingMessage()
            // 统一使用带深色背景的白色 loading 遮罩，直到分类加载完成再收起
            if switchOverlay == nil {
                startupLoading = true
                setSwitchOverlay(visible: true, message: stageMsg)
            } else {
                updateSwitchOverlayMessage(stageMsg)
            }
        }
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
            await MainActor.run { hideStartupLoading() }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
                return
            }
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
            await MainActor.run { hideStartupLoading() }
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
            if Task.isCancelled || error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
                return
            }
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
    /// 取消 → 本次加载彻底结束、回到首页(细节见 `failCancelTapped`,已有列表不清空);
    /// 重新加载 → 切到 loading 态重试(重新计 30 秒)。
    private func showFailOverlay(message: String, title: String = "豆瓣热播加载失败", kind: FailKind = .douban) {
        currentFailKind = kind
        if failOverlay == nil {
            let overlay = UIView()
            overlay.backgroundColor = UIColor(hex: "0d0d1a").withAlphaComponent(0.92)

            let spin = UIActivityIndicatorView(style: .large)
            spin.color = .white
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

    private func showHomeToast(_ text: String) {
        let tag = 98765
        view.viewWithTag(tag)?.removeFromSuperview()

        let container = UIView()
        container.tag = tag
        container.backgroundColor = UIColor(white: 0.12, alpha: 0.94)
        container.layer.cornerRadius = 10
        container.layer.borderWidth = 1
        container.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        container.translatesAutoresizingMaskIntoConstraints = false
        container.alpha = 0

        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.numberOfLines = 3
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        view.addSubview(container)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            container.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            container.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            container.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.8),
        ])

        UIView.animate(withDuration: 0.2) { container.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            UIView.animate(withDuration: 0.25, animations: { container.alpha = 0 }) { _ in
                container.removeFromSuperview()
            }
        }
    }

    /// 重新加载:失败页切到 loading 态再重试;成功 → 收起,失败 → 回到失败态(新错误)。
    /// 重试同样受 30 秒上限约束(`launchHomeLoad` 会重新起看门狗)。
    @objc private func failReloadTapped() {
        guard let overlay = failOverlay else { return }
        setFailMode(overlay: overlay, loading: true)
        switch currentFailKind {
        case .config: launchHomeLoad(.configReload)          // 配置加载失败/超时 → 整条配置加载流程重跑
        case .douban: launchHomeLoad(.douban(epoch: sourceEpoch))
        }
    }

    /// 「取消」= **本次首页加载彻底结束,直接回到首页**,不再自动重来。
    /// 光 `hideFailOverlay()` 是不够的,那样看起来就是「点了取消又重新加载」——三件事都得做:
    /// ① 撤掉压在失败页**底下**的「正在加载…」全屏遮罩 —— 启动时配置还没出结果,`loadSorts` 是
    ///    故意不收这层遮罩的(留给 `configDidReload` 那轮收),失败页只是盖在它上面;
    ///    只撤失败页,取消后立刻又是满屏转圈。
    /// ② 停掉这一轮任务与看门狗 —— 否则 30 秒到点还会再弹一次「首页加载超时」。
    /// ③ 拦住后面的 `.configDidReload` —— 后台那条配置加载(AppDelegate)不受首页控制,它结束时
    ///    (成功、失败都会)广播这条通知,不拦就会在用户取消后自动再跑一轮。
    /// 取消后不清空已有列表;列表本来就空则显示「暂无数据」提示,而不是一片黑。
    /// 想再加载有三条路:换源、失败页「重新加载」、离开首页再回来(见 `viewWillAppear`)。
    @objc private func failCancelTapped() {
        tvboxLog("首页加载", "用户取消本次加载")
        loadCancelledByUser = true            // 停在首页期间不再被通知拉起新一轮
        sourceEpoch += 1                      // 作废在途结果(晚到的数据不再改界面)
        homeLoadTask?.cancel()
        homeLoadTask = nil
        disarmHomeTimeout()                   // 必须在 homeLoadTask 置 nil 之后(它有 task==nil 守卫)
        isLoading = false
        // 「不等了」:否则下一轮 loadSorts 会以为配置仍在加载而不收遮罩。
        ApiConfig.shared.configDidLoad = true
        startupLoading = false
        setSwitchOverlay(visible: false)
        hideFailOverlay()
        Task { @MainActor [weak self] in await self?.refreshEmptyState() }
    }

    /// 切换失败页的 loading/failure 两态:loading = spin + 加载文案;failure = 标题/详情 + 按钮行。
    /// loading 态也算「首页在加载」,一并纳入 30 秒上限(点「重新加载」后卡住同样会超时收场)。
    private func setFailMode(overlay: UIView, loading: Bool) {
        loading ? armHomeTimeout() : disarmHomeTimeout()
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
            // 地址空 = 真的没配;地址有、srcBean 仍空 = 配置没加载成功(失败/超时/被取消),
            // 这时不能让用户去「配置接口地址」——他已经配了,要的是重试。
            if srcBean != nil {
                emptyLabel.text = "暂无数据"
            } else if (UserDefaults.standard.string(forKey: "api_url") ?? "").isEmpty {
                emptyLabel.text = "暂无数据\n请在设置中配置接口地址"
            } else {
                emptyLabel.text = "暂无数据\n配置未加载成功,可换源或进设置重试"
            }
            emptyLabel.isHidden = false
        }
    }

    /// 分类内容加载(含无限滚动翻页)。同样限时 `homeLoadBudget` 秒:
    /// 超时抛 `NetworkError.timeout` → 走 catch 解开分页锁并弹「加载失败」,不留一个永远转不动的列表。
    /// (这里不挂全屏遮罩,所以走请求级超时而不是看门狗,免得滚动翻页时突然盖一层超时页。)
    private func loadCategory(page: Int) async {
        let epoch = sourceEpoch
        let reqToken = await MainActor.run { categoryRequestToken }
        guard let srcBean = await ApiConfig.shared.homeSourceBean, let sort = selectedSort, sort.id != "home", !isLoading else { return }
        await MainActor.run {
            isLoading = true
            if page == 1 { categoryLoadingIndicator.startAnimating() }
        }
        do {
            let (videos, pagecount) = try await withTimeout(Self.homeLoadBudget) { [src] in
                try await src.getCategoryList(srcBean, sort: sort, page: page)
            }
            // 代际或分类已变(换源/切配置/切分类/超时作废):结果丢弃
            let stillValid = await MainActor.run { epoch == sourceEpoch && reqToken == categoryRequestToken }
            guard stillValid else {
                await MainActor.run {
                    if epoch != sourceEpoch {
                        isLoading = false
                        categoryLoadingIndicator.stopAnimating()
                    }
                }
                return
            }
            await MainActor.run {
                isLoading = false
                if page == 1 { categoryLoadingIndicator.stopAnimating() }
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
            let stillValid = await MainActor.run { epoch == sourceEpoch && reqToken == categoryRequestToken }
            guard stillValid else {
                await MainActor.run {
                    if epoch != sourceEpoch {
                        isLoading = false
                        categoryLoadingIndicator.stopAnimating()
                    }
                }
                return
            }
            await MainActor.run {
                isLoading = false
                if page == 1 { categoryLoadingIndicator.stopAnimating() }
                showError(error)
            }
        }
    }

    private func showError(_ e: Error) {
        let alert = UIAlertController(title: "加载失败", message: e.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
            self?.launchHomeLoad(.sorts(reloadHomeRec: true))
        })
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
            let sort = sorts[i.item]
            // 对齐影视仓：处于「主页」时再次点击「主页」弹出首页数据源选择弹窗
            if sort.id == "home" && currentSortId == "home" {
                switchSource()
                return
            }
            LogManager.action(String(describing: Self.self), "切换分类: \(sort.name)")
            currentSortId = sort.id
            categoryRequestToken += 1
            isLoading = false
            cv.reloadData(); categoryVideos = []; collectionView.reloadData()
            emptyLabel.isHidden = true
            expandHeader()          // 换分类:列表重头开始,顶栏一并降回来
            centerSelectedCategory()
            if sort.id != "home" {
                categoryLoadingIndicator.startAnimating()
                Task { await loadCategory(page: 1) }
            } else {
                categoryLoadingIndicator.stopAnimating()
                Task { await refreshEmptyState() }
            }
        } else {
            let video = videos()[i.item]
            LogManager.action(String(describing: Self.self), "选中: \(video.name)")
            // Spider 动作卡片（如「我的云盘┃配置」中的清除夸父Cookie / 登入自己网盘等）
            if !video.action.isEmpty {
                handleSpiderCardAction(video)
                return
            }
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

    func scrollViewDidScroll(_ sv: UIScrollView) {
        // 对齐影视仓：主页三行固定、其他分类仅保留分类行悬浮顶边，列表滚动不再触发顶栏折叠。
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if cv == collectionView { return gridItemSize() }
        guard cv == categoryBar, indexPath.item < sorts.count else { return .zero }
        let name = sorts[indexPath.item].name as NSString
        let font = UIFont.systemFont(ofSize: 15, weight: .bold)
        let textWidth = name.size(withAttributes: [.font: font]).width
        return CGSize(width: max(54, ceil(textWidth) + 26), height: categoryH)
    }
}

// MARK: - Category Text Cell(选中=影视仓青蓝 #0980A8 圆角胶囊 + 白字粗体,未选中=无底灰白字)

private final class CategoryPillCell: UICollectionViewCell {
    private static let selectedBG = UIColor(hex: "0980A8")
    private static let normalColor = UIColor.white.withAlphaComponent(0.75)

    private let pill = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.clipsToBounds = true
        contentView.addSubview(pill)
        contentView.addSubview(label)
        label.textAlignment = .center
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ name: String, selected: Bool) {
        label.text = name
        label.textColor = selected ? .white : Self.normalColor
        label.font = .systemFont(ofSize: 15, weight: selected ? .bold : .regular)
        pill.backgroundColor = selected ? Self.selectedBG : .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = contentView.bounds.insetBy(dx: 2, dy: 4)
        pill.layer.cornerRadius = pill.bounds.height / 2
        label.frame = contentView.bounds
    }
}

// MARK: - 导航行圆角深灰块按钮（对齐影视仓 `home_tab_container` 单项：8pt 圆角、#1E1E1E 底、白字白图标）

private final class NavChipButton: UIButton {
    init(icon: String, title: String) {
        super.init(frame: .zero)
        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        setTitle(" " + title, for: .normal)
        setTitleColor(.white, for: .normal)
        tintColor = .white
        titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        backgroundColor = UIColor(hex: "1E1E1E")
        layer.cornerRadius = 8
        clipsToBounds = true
        contentEdgeInsets = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        var s = super.intrinsicContentSize
        s.width = max(s.width, 68)
        s.height = 40
        return s
    }
}

// MARK: - Spider 动作卡片（我的云盘┃配置，对齐影视仓全部 7 项功能与弹窗）

extension HomeViewController {
    private static let panDriveSortOptions: [String] = [
        "优汐 | 夸父 | 嘟嘟 | 阿狸",
        "优汐 | 嘟嘟 | 夸父 | 阿狸",
        "夸父 | 嘟嘟 | 优汐 | 阿狸",
        "夸父 | 优汐 | 嘟嘟 | 阿狸",
        "嘟嘟 | 夸父 | 优汐 | 阿狸",
        "嘟嘟 | 优汐 | 夸父 | 阿狸",
    ]

    private static let panLineSortOptions: [String] = [
        "原画or无限 ┃ 智能",
        "智能 ┃ 原画or无限",
        "单 原画or无限",
        "单 智能",
        "叠加不限速优汐智在前",
    ]

    private func handleSpiderCardAction(_ video: Movie.Video) {
        let act = video.action.trimmingCharacters(in: .whitespacesAndNewlines)
        LogManager.action(String(describing: Self.self), "执行云盘配置动作: \(video.name) (\(act))")
        switch act {
        case "LoginShow":
            presentPanLoginDialog()
        case "ucClean":
            cleanSinglePanCookie(drive: "uc", domains: ["uc.cn"], label: "优汐 Cookie")
        case "quarkClean":
            cleanSinglePanCookie(drive: "quark", domains: ["quark.cn"], label: "夸父 Cookie")
        case "BdClean":
            cleanSinglePanCookie(drive: "baidu", domains: ["baidu.com"], label: "嘟嘟 Cookie")
        case "aliClean":
            UserDefaults.standard.removeObject(forKey: HawkConfig.ALI_TOKEN)
            cleanSinglePanCookie(drive: "ali", domains: ["aliyundrive.com", "alipan.com"], label: "阿狸 Token")
        case "panSortShow":
            let curIdx = UserDefaults.standard.integer(forKey: "tvbox_pan_drive_sort")
            let dlg = PanSingleChoiceDialog(
                title: "网盘排序",
                options: Self.panDriveSortOptions,
                selectedIndex: curIdx
            ) { [weak self] idx in
                UserDefaults.standard.set(idx, forKey: "tvbox_pan_drive_sort")
                self?.showHomeToast("已设置网盘排序：\(Self.panDriveSortOptions[idx])")
            }
            present(dlg, animated: false)
        case "panSourceSortShow":
            let curIdx = UserDefaults.standard.integer(forKey: "tvbox_pan_line_sort")
            let dlg = PanSingleChoiceDialog(
                title: "网盘线路前后排序",
                options: Self.panLineSortOptions,
                selectedIndex: curIdx
            ) { [weak self] idx in
                UserDefaults.standard.set(idx, forKey: "tvbox_pan_line_sort")
                self?.showHomeToast("已设置线路排序：\(Self.panLineSortOptions[idx])")
            }
            present(dlg, animated: false)
        default:
            if act.lowercased().contains("clean") {
                cleanSinglePanCookie(drive: "all", domains: ["quark.cn", "uc.cn", "aliyundrive.com", "alipan.com", "baidu.com"], label: video.name)
            } else {
                showHomeToast("已触发「\(video.name)」")
            }
        }
    }

    private func cleanSinglePanCookie(drive: String, domains: [String], label: String) {
        SpiderAuthAlert.clearAllAuthorized()
        if let cookies = HTTPCookieStorage.shared.cookies {
            for c in cookies where domains.contains(where: { c.domain.lowercased().contains($0) }) {
                HTTPCookieStorage.shared.deleteCookie(c)
            }
        }
        let endpoint = "\(LocalSpiderVMManager.effectiveSpiderProxyURL)/api/spider/clearCookies"
        let body: [String: Any] = drive == "all" ? [:] : ["drive": drive]
        Task {
            _ = try? await NetworkManager.shared.postJSON(endpoint, body: body, timeout: 8)
            await MainActor.run { [weak self] in
                self?.showHomeToast("清除成功")
                tvboxLog("云盘配置", "已清理 \(label) (drive=\(drive))")
            }
        }
    }

    private func presentPanLoginDialog() {
        let dlg = PanLoginConfigDialog(
            onLoginDrive: { [weak self] drive, refresh in
                self?.triggerPanDriveLogin(drive: drive, completion: refresh)
            },
            onToggleToast: { [weak self] msg in
                self?.showHomeToast(msg)
            }
        )
        present(dlg, animated: false)
    }

    private func triggerPanDriveLogin(drive: String, completion: @escaping () -> Void) {
        // 夸父(quark) / 优汐(uc) / 嘟嘟(baidu) / 阿狸(ali) 全部走通用官方 OAuth 扫码登录弹窗
        let playHint: String
        let okToast: String
        switch drive {
        case "uc":
            playHint = "drive.uc.cn"
            okToast = "优汐（UC 网盘）登录成功"
        case "baidu":
            playHint = "pan.baidu.com"
            okToast = "嘟嘟（百度网盘）登录成功"
        case "ali":
            playHint = "www.alipan.com"
            okToast = "阿狸（阿里云盘）登录成功"
        default:
            playHint = "pan.quark.cn"
            okToast = "夸父（夸克网盘）登录成功"
        }
        let presenter = presentedViewController ?? self
        Task { [weak self] in
            guard let self, let bean = await ApiConfig.shared.homeSourceBean else { return }
            let jarUrl = await SourceService.shared.spiderJarURL(for: bean)
            let jarKey = SourceService.md5Hex(jarUrl)
            let proxyUrl = LocalSpiderVMManager.effectiveSpiderProxyURL
            await MainActor.run {
                SpiderAuthAlert.present(
                    from: presenter,
                    proxyUrl: proxyUrl,
                    jarUrl: jarUrl,
                    jarKey: jarKey,
                    sourceKey: bean.key,
                    api: bean.api,
                    ext: bean.ext ?? "",
                    playUrl: playHint,
                    onDone: { [weak self] in
                        self?.showHomeToast(okToast)
                        completion()
                    },
                    onCancel: {
                        completion()
                    }
                )
            }
        }
    }
}

// MARK: - 影视仓样式「登入自己网盘」弹窗（对齐实机截图：标题 + 4 行网盘登录态/启停开关 + 取消）

private final class PanLoginConfigDialog: UIViewController {
    private struct DriveSpec {
        let key: String
        let title: String
    }

    private let drives: [DriveSpec] = [
        DriveSpec(key: "quark", title: "我的夸父"),
        DriveSpec(key: "uc", title: "我的优汐"),
        DriveSpec(key: "baidu", title: "我的嘟嘟"),
        DriveSpec(key: "ali", title: "我的阿狸"),
    ]

    private let onLoginDrive: (String, @escaping () -> Void) -> Void
    private let onToggleToast: (String) -> Void

    private var loginStatus: [String: Bool] = [:]
    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private var leftButtons: [UIButton] = []
    private var rightButtons: [UIButton] = []
    private let cancelButton = UIButton(type: .system)

    init(onLoginDrive: @escaping (String, @escaping () -> Void) -> Void,
         onToggleToast: @escaping (String) -> Void) {
        self.onLoginDrive = onLoginDrive
        self.onToggleToast = onToggleToast
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 6
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = "已登录+启用中(可进入和搜索自己盘)"
        titleLabel.textColor = UIColor(hex: "444444")
        titleLabel.font = .systemFont(ofSize: 17, weight: .medium)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        for (idx, _) in drives.enumerated() {
            let lBtn = UIButton(type: .system)
            lBtn.tag = idx
            lBtn.setTitleColor(.white, for: .normal)
            lBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            lBtn.layer.cornerRadius = 4
            lBtn.clipsToBounds = true
            lBtn.addTarget(self, action: #selector(leftTapped(_:)), for: .touchUpInside)
            cardView.addSubview(lBtn)
            leftButtons.append(lBtn)

            let rBtn = UIButton(type: .system)
            rBtn.tag = idx
            rBtn.setTitleColor(.white, for: .normal)
            rBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            rBtn.layer.cornerRadius = 4
            rBtn.clipsToBounds = true
            rBtn.addTarget(self, action: #selector(rightTapped(_:)), for: .touchUpInside)
            cardView.addSubview(rBtn)
            rightButtons.append(rBtn)
        }

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(UIColor(hex: "009688"), for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        cardView.addSubview(cancelButton)

        refreshButtons()
        fetchPanStatus()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let safe = view.safeAreaInsets
        let maxW = view.bounds.width - max(safe.left, safe.right) * 2 - 48
        let cardW = min(max(300, maxW), 560)
        let rowH: CGFloat = 44
        let gapY: CGFloat = 10
        let padX: CGFloat = 14
        let cardH = 54 + CGFloat(drives.count) * (rowH + gapY) + 46
        cardView.frame = CGRect(
            x: floor((view.bounds.width - cardW) / 2),
            y: floor((view.bounds.height - cardH) / 2),
            width: cardW,
            height: cardH
        )
        titleLabel.frame = CGRect(x: padX, y: 12, width: cardW - padX * 2, height: 30)

        let innerW = cardW - padX * 2
        let rightW: CGFloat = 92
        let leftW = innerW - rightW - 8
        for idx in drives.indices {
            let y = 52 + CGFloat(idx) * (rowH + gapY)
            leftButtons[idx].frame = CGRect(x: padX, y: y, width: leftW, height: rowH)
            rightButtons[idx].frame = CGRect(x: padX + leftW + 8, y: y, width: rightW, height: rowH)
        }
        cancelButton.frame = CGRect(x: cardW - padX - 68, y: cardH - 42, width: 68, height: 34)
    }

    private func isEnabled(drive: String) -> Bool {
        UserDefaults.standard.bool(forKey: "tvbox_pan_enabled_\(drive)")
    }

    private func fetchPanStatus() {
        let endpoint = "\(LocalSpiderVMManager.effectiveSpiderProxyURL)/api/spider/panStatus"
        Task {
            var map: [String: Bool] = [:]
            if let str = try? await NetworkManager.shared.postJSON(endpoint, body: [:], timeout: 6),
               let data = str.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                for d in drives {
                    map[d.key] = (obj[d.key] as? Bool) == true
                }
            }
            if !(UserDefaults.standard.string(forKey: HawkConfig.ALI_TOKEN) ?? "").isEmpty {
                map["ali"] = true
            }
            if !(UserDefaults.standard.string(forKey: "tvbox_baidu_cookie") ?? "").isEmpty {
                map["baidu"] = true
            }
            await MainActor.run { [weak self] in
                self?.loginStatus = map
                self?.refreshButtons()
            }
        }
    }

    private func refreshButtons() {
        for (idx, d) in drives.enumerated() {
            let loggedIn = loginStatus[d.key] == true
            let enabled = isEnabled(drive: d.key)
            leftButtons[idx].setTitle("\(d.title)- \(loggedIn ? "已登录" : "未登录")", for: .normal)
            leftButtons[idx].backgroundColor = loggedIn ? UIColor(hex: "4CAF50") : UIColor(hex: "E27C74")
            rightButtons[idx].setTitle(enabled ? "启用中" : "停用中", for: .normal)
            rightButtons[idx].backgroundColor = enabled ? UIColor(hex: "4CAF50") : UIColor(hex: "E27C74")
        }
    }

    @objc private func leftTapped(_ sender: UIButton) {
        let d = drives[sender.tag]
        sender.backgroundColor = UIColor(hex: "2484C6")
        onLoginDrive(d.key) { [weak self] in
            self?.fetchPanStatus()
        }
    }

    @objc private func rightTapped(_ sender: UIButton) {
        let d = drives[sender.tag]
        let next = !isEnabled(drive: d.key)
        UserDefaults.standard.set(next, forKey: "tvbox_pan_enabled_\(d.key)")
        refreshButtons()
        onToggleToast("\(d.title)：\(next ? "已启用" : "已停用")")
    }

    @objc private func dismissSelf() {
        dismiss(animated: false)
    }
}

// MARK: - 影视仓样式白色单选列表弹窗（网盘排序 / 网盘线路前后排序）

private final class PanSingleChoiceDialog: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let dialogTitle: String
    private let options: [String]
    private var selectedIndex: Int
    private let onPick: (Int) -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)

    init(title: String, options: [String], selectedIndex: Int, onPick: @escaping (Int) -> Void) {
        self.dialogTitle = title
        self.options = options
        self.selectedIndex = max(0, min(selectedIndex, max(0, options.count - 1)))
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 4
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 18, weight: .medium)
        cardView.addSubview(titleLabel)

        tableView.backgroundColor = .white
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 48
        cardView.addSubview(tableView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let safe = view.safeAreaInsets
        let availW = view.bounds.width - max(safe.left, safe.right) * 2 - 48
        let availH = view.bounds.height - safe.top - safe.bottom - 40
        let cardW = min(max(300, availW), 560)
        let cardH = min(56 + CGFloat(options.count) * 48 + 12, min(availH, 360))
        cardView.frame = CGRect(
            x: floor((view.bounds.width - cardW) / 2),
            y: floor((view.bounds.height - cardH) / 2),
            width: cardW,
            height: cardH
        )
        titleLabel.frame = CGRect(x: 22, y: 14, width: cardW - 44, height: 32)
        tableView.frame = CGRect(x: 0, y: 54, width: cardW, height: cardH - 58)
    }

    @objc private func dismissSelf() {
        dismiss(animated: false)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        options.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "opt") ?? UITableViewCell(style: .default, reuseIdentifier: "opt")
        cell.textLabel?.text = options[indexPath.row]
        cell.textLabel?.textColor = UIColor(hex: "222222")
        cell.textLabel?.font = .systemFont(ofSize: 15.5)
        cell.selectionStyle = .gray
        cell.backgroundColor = (indexPath.row == selectedIndex) ? UIColor(hex: "ECECEC") : .white
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let idx = indexPath.row
        dismiss(animated: false) { [onPick] in
            onPick(idx)
        }
    }
}

// MARK: - 影视仓样式「请选择首页数据源」白色圆角 2 列弹窗

private final class HomeSourcePickerDialog: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout {
    private let sources: [SourceBean]
    private let currentKey: String?
    private let onSelect: (SourceBean) -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let gridView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 10
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.showsVerticalScrollIndicator = true
        cv.register(HomeSourceOptionCell.self, forCellWithReuseIdentifier: "cell")
        return cv
    }()

    init(sources: [SourceBean], currentKey: String?, onSelect: @escaping (SourceBean) -> Void) {
        self.sources = sources
        self.currentKey = currentKey
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 18
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = "请选择首页数据源"
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 17, weight: .medium)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        gridView.dataSource = self
        gridView.delegate = self
        cardView.addSubview(gridView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let safe = view.safeAreaInsets
        let availW = view.bounds.width - max(safe.left, safe.right) * 2 - 48
        let availH = view.bounds.height - safe.top - safe.bottom - 36
        let cardW = min(max(300, availW), 560)
        let rows = max(1, (sources.count + 1) / 2)
        let neededGridH = CGFloat(rows) * 44 + CGFloat(max(0, rows - 1)) * 10
        let cardH = min(max(140, neededGridH + 74), min(availH, 370))
        cardView.frame = CGRect(
            x: floor((view.bounds.width - cardW) / 2),
            y: floor((view.bounds.height - cardH) / 2),
            width: cardW,
            height: cardH
        )
        titleLabel.frame = CGRect(x: 16, y: 14, width: cardW - 32, height: 28)
        gridView.frame = CGRect(x: 14, y: 52, width: cardW - 28, height: cardH - 66)
        gridView.collectionViewLayout.invalidateLayout()
    }

    @objc private func dismissSelf() {
        dismiss(animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sources.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! HomeSourceOptionCell
        let src = sources[indexPath.item]
        cell.configure(name: src.name, selected: src.key == currentKey)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let src = sources[indexPath.item]
        dismiss(animated: false) { [onSelect] in
            onSelect(src)
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let w = floor((collectionView.bounds.width - 10) / 2)
        return CGSize(width: max(100, w), height: 44)
    }
}

private final class HomeSourceOptionCell: UICollectionViewCell {
    private let stack = UIStackView()
    private let checkIcon = UIImageView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(hex: "666B75")
        contentView.layer.cornerRadius = 6
        contentView.clipsToBounds = true

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        checkIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: cfg)
        checkIcon.tintColor = UIColor(hex: "FF6A00")
        checkIcon.setContentHuggingPriority(.required, for: .horizontal)
        checkIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 14.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .center

        stack.addArrangedSubview(checkIcon)
        stack.addArrangedSubview(titleLabel)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            contentView.backgroundColor = isHighlighted ? UIColor(hex: "1696FF") : UIColor(hex: "666B75")
        }
    }

    func configure(name: String, selected: Bool) {
        titleLabel.text = name
        checkIcon.isHidden = !selected
        contentView.backgroundColor = UIColor(hex: "666B75")
    }
}
