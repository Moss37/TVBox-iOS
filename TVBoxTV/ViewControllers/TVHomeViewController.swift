import UIKit
import Combine

/// tvOS 安卓风首页,四行布局对齐 iPad / TVBoxOS:
/// ① 顶栏:左侧源名(可聚焦按钮,下拉切源)+ 右侧实时时钟(yyyy/MM/dd HH:mm)
/// ② 分类条:横向滚动可聚焦纯文字标签(选中=白色粗体+橙色下划线),「主页」置首
/// ③ 导航行:历史 / 直播 / 搜索 / 配置 / 线路 / 推送 / 收藏 / 设置
/// ④ 节目列表:5 列可聚焦海报网格;无推荐位/未配置时兜底豆瓣热播(sourceEpoch 竞态守卫)
final class TVHomeViewController: UIViewController {
    private var sorts: [MovieSort.SortData] = [MovieSort.SortData(id: "home", name: "主页")]
    private var appliedConfigURL = UserDefaults.standard.string(forKey: "api_url") ?? ""
    private var appliedLiveURL = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
    private var selectedSort: MovieSort.SortData? { sorts.first { $0.id == currentSortId } }
    private var currentSortId = "home"
    private var homeVideos: [Movie.Video] = []
    private var categoryVideos: [Movie.Video] = []
    private var currentPage = 1; private var hasMore = true; private var isLoading = false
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
        b.addTarget(nil, action: #selector(switchSource), for: .primaryActionTriggered)
        return b
    }()

    private let clockLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white
        l.font = .monospacedDigitSystemFont(ofSize: 24, weight: .regular)
        l.textAlignment = .right
        return l
    }()

    private let categoryBar: UICollectionView = {
        let l = UICollectionViewFlowLayout(); l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 0; l.minimumLineSpacing = 0
        l.sectionInset = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.showsHorizontalScrollIndicator = false
        cv.register(TVCategoryPillCell.self, forCellWithReuseIdentifier: "c")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let navScroll: UIScrollView = {
        let s = UIScrollView()
        s.showsHorizontalScrollIndicator = false
        s.backgroundColor = .clear
        return s
    }()
    private let navStack: UIStackView = {
        let s = UIStackView()
        s.axis = .horizontal
        s.spacing = 32
        s.alignment = .center
        return s
    }()
    private let navSpecs: [(icon: String, title: String)] = [
        ("clock.arrow.circlepath", "历史"),
        ("dot.radiowaves.left.and.right", "直播"),
        ("magnifyingglass", "搜索"),
        ("slider.horizontal.3", "配置"),
        ("network", "线路"),
        ("paperplane.fill", "推送"),
        ("star", "收藏"),
        ("gearshape", "设置"),
    ]

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 24
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 120, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.register(TVPosterCardCell.self, forCellWithReuseIdentifier: "v")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let indicator = UIActivityIndicatorView(style: .large)
    private let emptyLabel: UILabel = {
        let l = UILabel(); l.text = "暂无数据\n请在设置中配置接口地址"; l.textColor = .gray
        l.textAlignment = .center; l.numberOfLines = 2; l.font = .systemFont(ofSize: 20)
        return l
    }()

    private var switchOverlay: UIView?
    private var failOverlay: UIView?
    private var startupLoading = false

    private let src = SourceService.shared
    private var configObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()

    private var clockTimer: Timer?
    private let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f
    }()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0F1115")
        installWallpaperBackground()

        headerBar.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        headerBar.addSubview(sourceBtn)
        headerBar.addSubview(clockLabel)
        categoryBar.delegate = self; categoryBar.dataSource = self
        collectionView.delegate = self; collectionView.dataSource = self

        for (i, spec) in navSpecs.enumerated() {
            let chip = NavChipButton(icon: spec.icon, title: spec.title)
            chip.tag = i
            chip.addTarget(self, action: #selector(navTapped(_:)), for: .primaryActionTriggered)
            navStack.addArrangedSubview(chip)
        }
        navScroll.addSubview(navStack)

        [headerBar, categoryBar, navScroll, collectionView, indicator, emptyLabel].forEach { view.addSubview($0) }
        indicator.tintColor = .orange
        emptyLabel.isHidden = true
        categoryBar.reloadData()

        startClock()

        configObserver = NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSourceName()
                await self?.loadSorts()
            }
        }
        ApiConfig.shared.$isSwitchingRepo
            .receive(on: RunLoop.main)
            .sink { [weak self] switching in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if switching {
                        sorts = [MovieSort.SortData(id: "home", name: "主页")]
                        currentSortId = "home"; currentPage = 1; hasMore = true
                        categoryVideos = []
                        // 首页推荐 = 豆瓣热播(HOME_REC=0):豆瓣列表与配置/线路解耦,切换不清空,切换完旧列表立即可见。
                        if UserDefaults.standard.integer(forKey: HawkConfig.HOME_REC) == 1 { homeVideos = [] }
                        categoryBar.reloadData(); collectionView.reloadData()
                        hideFailOverlay()
                        setSwitchOverlay(visible: true)
                    } else if !startupLoading {
                        setSwitchOverlay(visible: false)
                    }
                }
            }
            .store(in: &cancellables)

        if hasPersistedApiUrl {
            startupLoading = true
            setSwitchOverlay(visible: true, message: "正在加载…")
        }
        Task { await loadSorts() }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [collectionView] }

    private var hasPersistedApiUrl: Bool {
        if let v = UserDefaults.standard.string(forKey: "api_url"),
           !v.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return false
    }

    private func hideStartupLoading() {
        guard startupLoading else { return }
        startupLoading = false
        setSwitchOverlay(visible: false)
    }

    private func setSwitchOverlay(visible: Bool, message: String? = nil) {
        if visible {
            if switchOverlay == nil {
                let overlay = UIView()
                overlay.backgroundColor = UIColor(hex: "0d0d1a").withAlphaComponent(0.88)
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let cur = UserDefaults.standard.string(forKey: "api_url") ?? ""
        let curLive = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
        let configNotLoaded = !cur.isEmpty && ApiConfig.shared.homeSourceBean == nil && !startupLoading
        guard cur != appliedConfigURL || curLive != appliedLiveURL || configNotLoaded else { return }
        appliedConfigURL = cur
        appliedLiveURL = curLive
        Task { await reloadForConfigChange() }
    }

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
                ApiConfig.shared.configDidLoad = true
                hideStartupLoading()
                showFailOverlay(message: error.localizedDescription, title: "配置加载失败", kind: .config)
                return
            }
            ApiConfig.shared.configDidLoad = true
        }
        await loadSorts()
        hideStartupLoading()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        let headerH: CGFloat = 76; let categoryH: CGFloat = 104; let navH: CGFloat = 116

        headerBar.frame = CGRect(x: 0, y: 0, width: W, height: headerH)
        sourceBtn.frame = CGRect(x: 24, y: 16, width: min(420, W - 48 - 300), height: 44)
        clockLabel.frame = CGRect(x: W - 24 - 260, y: 12, width: 260, height: 52)

        categoryBar.frame = CGRect(x: 0, y: headerH, width: W, height: categoryH)

        let navY = headerH + categoryH
        navScroll.frame = CGRect(x: 0, y: navY, width: W, height: navH)
        let chipsW = navStack.arrangedSubviews.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width }
        let spacingW = CGFloat(max(0, navStack.arrangedSubviews.count - 1)) * navStack.spacing
        let stackW = chipsW + spacingW
        let chipH: CGFloat = 84
        navStack.frame = CGRect(x: 24, y: (navH - chipH) / 2, width: stackW, height: chipH)
        navScroll.contentSize = CGSize(width: 24 + stackW + 24, height: navH)

        let contentTop = navY + navH
        collectionView.frame = CGRect(x: 0, y: contentTop, width: W, height: view.bounds.height - contentTop)

        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        lay.itemSize = gridItemSize()

        indicator.center = view.center
        emptyLabel.frame = CGRect(x: 60, y: view.bounds.midY - 30, width: W - 120, height: 60)
        switchOverlay?.frame = view.bounds
        failOverlay?.frame = view.bounds
    }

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
        case 0: navigationController?.pushViewController(TVHistoryViewController(), animated: true)
        case 1: navigationController?.pushViewController(TVLiveViewController(), animated: true)
        case 2: navigationController?.pushViewController(TVSearchViewController(), animated: true)
        case 3: showConfigManage()
        case 4: showRoutePicker()
        case 5:
            let alert = UIAlertController(title: "网页推送",
                                          message: "电视盒子的「推送」是在网关网页里把链接推送到设备上播放的玩法;tvOS 版暂未接入。",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            present(alert, animated: true)
        case 6: navigationController?.pushViewController(TVFavoritesViewController(), animated: true)
        case 7: navigationController?.pushViewController(TVSettingsViewController(), animated: true)
        default: break
        }
    }

    // MARK: - 配置 / 线路(tvOS 用 UIAlertController 动作列表替代 action sheet)

    /// 配置:api_history 列表 + 「添加新地址」(带文本框的 alert)。选择历史地址 → 应用。
    private func showConfigManage() {
        let defaults = UserDefaults.standard
        let history = defaults.stringArray(forKey: "api_history") ?? []
        let alert = UIAlertController(title: "配置管理", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "添加新地址", style: .default) { [weak self] _ in
            self?.showAddConfigAlert()
        })
        for url in history {
            alert.addAction(UIAlertAction(title: "🕐 \(url)", style: .default) { [weak self] _ in
                self?.applyConfigURL(url)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func showAddConfigAlert() {
        let alert = UIAlertController(title: "添加接口地址", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.placeholder = "http://…"
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in
            let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }
            self?.applyConfigURL(text)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 应用某个配置地址:写入 api_url 并触发首页重载(与 iOS「配置历史点击即应用」一致)。
    private func applyConfigURL(_ url: String) {
        let defaults = UserDefaults.standard
        defaults.set(url, forKey: "api_url")
        defaults.set(url, forKey: "live_api_url")
        var h = defaults.stringArray(forKey: "api_history") ?? []
        h.removeAll { $0 == url }; h.insert(url, at: 0)
        // 上限与设置页 / 引导页统一为 20(原来这里是 10,同一份 api_history 被两套上限截,
        // 从首页添加会把设置页里第 11 条以后的历史悄悄丢掉)。
        if h.count > 20 { h = Array(h.prefix(20)) }
        defaults.set(h, forKey: "api_history")
        appliedConfigURL = url
        appliedLiveURL = url
        Task { await reloadForConfigChange() }
    }

    /// 线路:当前多仓展开的 名称+链接 列表,点行即切到哪条。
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
        let alert = UIAlertController(title: "线路", message: nil, preferredStyle: .alert)
        for repo in ApiConfig.shared.multiRepoList {
            let title = repo.name.isEmpty ? repo.url : repo.name
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.setSwitchOverlay(visible: true, message: "正在切换线路…")
                    ApiConfig.shared.applyRepo(url: repo.url)
                    // 线路切换会触发 configDidReload → loadSorts 重载;此处兜底隐藏遮罩
                    self.hideStartupLoading()
                }
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - Data

    private func videos() -> [Movie.Video] { currentSortId == "home" ? homeVideos : categoryVideos }

    private func gridItemSize() -> CGSize {
        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let width = collectionView.bounds.width - lay.sectionInset.left - lay.sectionInset.right
                    - 4 * lay.minimumInteritemSpacing
        let w = width / 5
        return CGSize(width: w, height: w * 1.75)
    }

    func refreshSourceName() {
        Task {
            let bean = ApiConfig.shared.homeSourceBean
            await MainActor.run { sourceBtn.setTitle(bean?.name ?? "TVBox", for: .normal) }
        }
    }

    @objc private func switchSource() {
        LogManager.action(String(describing: Self.self), "切换数据源")
        Task {
            let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
            guard !sources.isEmpty else {
                let alert = UIAlertController(title: nil, message: "暂无可用数据源\n请先配置接口地址", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "去设置", style: .default) { [weak self] _ in
                    self?.navigationController?.pushViewController(TVSettingsViewController(), animated: true)
                })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
                return
            }
            let alert = UIAlertController(title: "选择数据源", message: nil, preferredStyle: .alert)
            let currentKey = ApiConfig.shared.homeSourceBean?.key
            for s in sources {
                let marked = s.key == currentKey ? " ✓" : ""
                alert.addAction(UIAlertAction(title: "\(s.name) [\(s.typeDesc)]\(marked)", style: .default) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.startupLoading = true
                        self.setSwitchOverlay(visible: true, message: "正在切换数据源…")
                        ApiConfig.shared.setHomeSource(s)
                        self.refreshSourceName()
                        self.sourceEpoch += 1
                        self.hideFailOverlay()
                        self.sorts = [MovieSort.SortData(id: "home", name: "主页")]
                        self.categoryVideos = []
                        self.currentSortId = "home"; self.currentPage = 1
                        self.hasMore = true; self.isLoading = false
                        self.collectionView.reloadData(); self.categoryBar.reloadData()
                        tvboxLog("切换数据源", s.name)
                        await self.loadSorts(reloadHomeRec: false)
                        self.hideStartupLoading()
                    }
                })
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        }
    }

    func loadSorts(reloadHomeRec: Bool = true) async {
        let epoch = sourceEpoch
        appliedConfigURL = UserDefaults.standard.string(forKey: "api_url") ?? ""
        appliedLiveURL = UserDefaults.standard.string(forKey: "live_api_url") ?? ""
        await MainActor.run { hideFailOverlay() }
        let configWasLoaded = await MainActor.run { ApiConfig.shared.configDidLoad }
        guard let srcBean = ApiConfig.shared.homeSourceBean else {
            await MainActor.run {
                sorts = [MovieSort.SortData(id: "home", name: "主页")]
                currentSortId = "home"
                categoryVideos = []
                categoryBar.reloadData(); collectionView.reloadData()
                refreshSourceName()
            }
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: [], epoch: epoch) }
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
            if reloadHomeRec { await loadHomeRecommendation(sourceHome: r.homeVideos, epoch: epoch) }
            await MainActor.run { hideStartupLoading(); indicator.stopAnimating() }
        } catch {
            guard epoch == sourceEpoch else { return }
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

    // MARK: 失败页(全屏遮罩)

    private enum FailKind { case douban, config }
    private var currentFailKind: FailKind = .douban

    private func showFailOverlay(message: String, title: String = "豆瓣热播加载失败", kind: FailKind = .douban) {
        currentFailKind = kind
        if failOverlay == nil {
            let overlay = UIView()
            overlay.backgroundColor = UIColor(hex: "0d0d1a").withAlphaComponent(0.92)

            let spin = UIActivityIndicatorView(style: .large)
            spin.color = .orange
            spin.tag = 1
            let loadingLabel = UILabel()
            loadingLabel.text = "正在加载…"
            loadingLabel.textColor = .white
            loadingLabel.font = .systemFont(ofSize: 16)
            loadingLabel.tag = 100
            let titleLabel = UILabel()
            titleLabel.textColor = .white
            titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
            titleLabel.textAlignment = .center
            titleLabel.tag = 98
            let detailLabel = UILabel()
            detailLabel.textColor = UIColor(white: 0.72, alpha: 1)
            detailLabel.font = .systemFont(ofSize: 13)
            detailLabel.textAlignment = .center
            detailLabel.numberOfLines = 0
            detailLabel.tag = 99

            let reloadBtn = TVFocusButton(title: "重新加载")
            reloadBtn.tag = 20
            let cancelBtn = TVFocusButton(title: "取消")
            cancelBtn.tag = 21
            let row = UIStackView(arrangedSubviews: [reloadBtn, cancelBtn])
            row.axis = .horizontal
            row.spacing = 24
            row.alignment = .center
            row.tag = 200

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
                detailLabel.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
                detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 90),
                detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -90),
                row.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                row.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 28),
                reloadBtn.widthAnchor.constraint(equalToConstant: 220),
                reloadBtn.heightAnchor.constraint(equalToConstant: 56),
                cancelBtn.widthAnchor.constraint(equalToConstant: 220),
                cancelBtn.heightAnchor.constraint(equalToConstant: 56),
            ])
            overlay.frame = view.bounds
            view.addSubview(overlay)
            failOverlay = overlay

            reloadBtn.addTarget(self, action: #selector(failReloadTapped), for: .primaryActionTriggered)
            cancelBtn.addTarget(self, action: #selector(failCancelTapped), for: .primaryActionTriggered)
        }
        guard let overlay = failOverlay else { return }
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

    @objc private func failReloadTapped() {
        guard let overlay = failOverlay else { return }
        setFailMode(overlay: overlay, loading: true)
        let epoch = sourceEpoch
        Task { @MainActor [weak self] in
            switch self?.currentFailKind {
            case .config: await self?.reloadForConfigChange()
            default: await self?.loadDoubanFallback(epoch: epoch)
            }
        }
    }

    @objc private func failCancelTapped() {
        hideFailOverlay()
    }

    private func setFailMode(overlay: UIView, loading: Bool) {
        for v in overlay.subviews {
            switch v.tag {
            case 1, 100: v.isHidden = !loading
            case 98, 99, 200: v.isHidden = loading
            default: break
            }
        }
        if let spin = overlay.viewWithTag(1) as? UIActivityIndicatorView {
            loading ? spin.startAnimating() : spin.stopAnimating()
        }
    }

    private func loadHomeRecommendation(sourceHome: [Movie.Video], epoch: Int) async {
        switch UserDefaults.standard.integer(forKey: HawkConfig.HOME_REC) {
        case 1:
            await MainActor.run {
                homeVideos = sourceHome
                collectionView.reloadData()
            }
            await refreshEmptyState()
        case 2:
            await loadHistoryHome(epoch: epoch)
        default:
            await loadDoubanFallback(epoch: epoch)
        }
    }

    private func loadHistoryHome(epoch: Int) async {
        // DataStore 是 actor:首页可能是 App 冷启后的第一个页面,读之前必须先预热
        await DataStore.shared.ensureLoaded()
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

    private func refreshEmptyState() async {
        let items = videos()
        let srcBean = ApiConfig.shared.homeSourceBean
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
        guard let srcBean = ApiConfig.shared.homeSourceBean, let sort = selectedSort, sort.id != "home", !isLoading else { return }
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
                if page == 1, videos.contains(where: { $0.isDirectoryItem }) {
                    tvboxLog("目录源自动下钻: sourceKey=\(srcBean.key), tid=\(sort.id)")
                    navigationController?.pushViewController(
                        TVCategoryViewController(source: srcBean, tid: sort.id, title: sort.name), animated: true)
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

extension TVHomeViewController: UICollectionViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        cv == collectionView ? videos().count : sorts.count
    }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        if cv == collectionView {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "v", for: i) as! TVPosterCardCell
            cell.configure(videos()[i.item])
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! TVCategoryPillCell
        cell.configure(sorts[i.item].name, selected: sorts[i.item].id == currentSortId)
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        if cv == categoryBar {
            LogManager.action(String(describing: Self.self), "切换分类: \(sorts[i.item].name)")
            let sort = sorts[i.item]; currentSortId = sort.id
            cv.reloadData(); categoryVideos = []; collectionView.reloadData()
            emptyLabel.isHidden = true
            centerSelectedCategory()
            if sort.id != "home" { Task { await loadCategory(page: 1) } }
            else { Task { await refreshEmptyState() } }
        } else {
            let video = videos()[i.item]
            LogManager.action(String(describing: Self.self), "选中: \(video.name)")
            let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if video.tag == "folder" || video.tag == "cover" {
                tvboxLog("目录下钻: sourceKey=\(video.sourceKey), tid=\(normalizedID)")
                Task { @MainActor in
                    guard let srcBean = ApiConfig.shared.homeSourceBean else { return }
                    navigationController?.pushViewController(
                        TVCategoryViewController(source: srcBean, tid: normalizedID, title: video.name),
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
                    TVSearchViewController(initialKeyword: video.name), animated: true)
            } else {
                navigationController?.pushViewController(TVDetailViewController(video: video), animated: true)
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
        let name = sorts[indexPath.item].name as NSString
        let font = UIFont.systemFont(ofSize: 30, weight: .bold)
        let textWidth = name.size(withAttributes: [.font: font]).width
        return CGSize(width: max(100, ceil(textWidth) + 56), height: 104)
    }
}

// MARK: - 导航行圆角框按钮(可聚焦;焦点 = 缩放 + 橙边)

private final class NavChipButton: TVFocusableView {
    init(icon: String, title: String) {
        super.init(frame: .zero)
        let cfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        setTitle(" " + title, for: .normal)
        setTitleColor(UIColor(hex: "CCFFFFFF"), for: .normal)
        tintColor = UIColor(hex: "CCFFFFFF")
        titleLabel?.font = .systemFont(ofSize: 28, weight: .semibold)
        backgroundColor = UIColor(hex: "6C3D3D3D")
        layer.cornerRadius = 30
        clipsToBounds = true
        contentEdgeInsets = UIEdgeInsets(top: 18, left: 36, bottom: 18, right: 38)
        focusScale = 1.1
        focusShadowRadius = 14
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        var s = super.intrinsicContentSize
        s.height = 84
        return s
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.layer.borderColor = focused ? UIColor.orange.cgColor : UIColor.clear.cgColor
            self.layer.borderWidth = focused ? 2 : 0
        }
    }
}

/// 失败页/遮罩用可聚焦圆角按钮。
private final class TVFocusButton: TVFocusableView {
    init(title: String) {
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        setTitleColor(.white, for: .normal)
        backgroundColor = .orange
        titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        layer.cornerRadius = 12
        focusScale = 1.06
        focusShadowRadius = 10
    }
    required init?(coder: NSCoder) { fatalError() }
}
