import UIKit

final class DetailViewController: UIViewController {
    let video: Movie.Video
    private var vodInfo: VodInfo?
    private var selectedFlag = ""; private var selectedEpisodeIdx = 0; private var resumeSec: Double = 0
    /// 直播类源（虎牙直播js 等）的频道在首页推荐里也是点播卡片，点进来走的还是点播播放器，
    /// 但流是直播 FLV，播放内核应跟随「直播播放器」设置，否则切内核不生效。
    private lazy var vodPlayerViewController: VodPlayerViewController = {
        VodPlayerViewController(isLive: Self.isLiveSource(for: video))
    }()

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let playerContainer = UIView()

    /// 横版头部:左边 16:9 内嵌播放器、右边信息栏(对齐安卓 activity_detail.xml)。
    /// 容器窄到手机竖屏时把 axis 翻成竖排 —— 同一份布局自适应,不维护两套代码。
    private let headerStack = UIStackView()
    private let infoPanel = DetailInfoPanelView()
    /// 一行四个彩色按钮:全屏 / 快速搜索 / 倒序 / 加入收藏。
    private let actionBar = DetailActionBarView()
    private let flagView = FlagSelectorView()
    private let qualityBar = QualityBarView()
    private let episodeBox = EpisodeBoxView()
    private var qualityOptions: [(name: String, url: String)] = []
    private var selectedQualityIdx = 0
    private var currentPlayHeaders: [String: String] = [:]
    private var currentDanmakuURL: URL?
    /// 横版下播放器宽度的三条约束(占比 + 上下限),竖版整组停用改成撑满。
    private var playerWideConstraints: [NSLayoutConstraint] = []
    /// 当前是横版还是竖版;nil = 还没决定过。只在真的翻了才动约束,避免布局循环。
    private var isWideLayout: Bool?
    /// 收藏态 / 倒序态:按钮标题跟着翻(对齐安卓 tvCollect、tvSort)。
    private var isCollected = false
    private var isReversed = false
    /// 是否已经起播过一次。「全屏」按钮在没起播时先点播再进全屏(对齐安卓 tvPlay)。
    private var hasStartedPlayback = false
    /// 播放器区域未播放时的封面占位:对齐 Android PlayFragment 未播放时显示 vod_pic
    /// 的行为——设置Token 等源的海报就是阿里云盘二维码,进详情直接大图展示,点播放才隐藏。
    private let coverImageView = UIImageView()
    // Loading / Error overlays
    private let loadingOverlay = UIView()
    private let loadingSpinner = UIActivityIndicatorView(style: .large)
    private let loadingLabel = UILabel()
    private let backButton = UIButton(type: .system)
    /// 正在进行的应用下载浮层(下载型伪视频)。weak:由 view 层级持有,退页时取消。
    private weak var activeDownloadOverlay: DownloadOverlayView?

    init(video: Movie.Video) {
        self.video = video; super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 判断视频是否来自直播类源（决定播放内核跟随「直播播放器」设置）。
    /// 直播源的源名通常含「直播 / live / huya」（如 虎牙直播js）。
    private static func isLiveSource(for video: Movie.Video) -> Bool {
        let bean = ApiConfig.shared.getSource(key: video.sourceKey)
            ?? ApiConfig.shared.homeSourceBean
        let name = (bean?.name ?? "").lowercased()
        return name.contains("直播") || name.contains("live") || name.contains("huya")
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
        navigationController?.setNavigationBarHidden(true, animated: false)
        setupContent()
        setupNavBar()
        refreshCollectState()
        Task {
            await loadDetail()
            let restored = await restoreHistory()
            autoPresentAuthIfNeeded()
            if !restored {
                await MainActor.run { self.autoStartPlaybackIfEligible() }
            }
        }
    }
    /// 转屏 / iPad 分屏 / Mac 缩放窗口时重算横竖版。
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyLayoutMode(wide: DetailSpec.isWide(view.bounds.width))
    }
    override func viewWillDisappear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillDisappear(animated)
        guard isMovingFromParent || navigationController?.isBeingDismissed == true else { return }
        if let overlay = activeDownloadOverlay {
            overlay.onFinished = nil
            overlay.dismiss()
            activeDownloadOverlay = nil
        }
        SpiderAuthAlert.dismissActive()   // 授权弹窗随详情页一起收尾,避免残留
        saveHistory()
        vodPlayerViewController.stop()
    }

    // MARK: - Nav

    private func setupNavBar() {
        // 影视仓详情页无独立 48pt 顶栏，左上角放极简半透明返回键以支持触摸返回
        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        backButton.setImage(UIImage(systemName: "chevron.left", withConfiguration: cfg), for: .normal)
        backButton.tintColor = UIColor.white.withAlphaComponent(0.85)
        backButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        backButton.layer.cornerRadius = 14
        backButton.clipsToBounds = true
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(backButton)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            backButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            backButton.widthAnchor.constraint(equalToConstant: 28),
            backButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    // MARK: - Content

    private func setupContent() {
        // 对齐影视仓 DetailActivity 结构：
        // 上半区（播放器 + 影片信息 + 4 胶囊按钮）与线路行固定在顶部，
        // 仅底部的选集列表（EpisodeBoxView 内 UICollectionView）独立上下滚动。
        contentStack.axis = .vertical; contentStack.spacing = 8; contentStack.alignment = .fill
        view.addSubview(contentStack); contentStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            contentStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // ── 横版头部:左播放器 + 右信息栏 ──
        headerStack.axis = .horizontal
        headerStack.spacing = 16
        headerStack.alignment = .top
        headerStack.distribution = .fill
        headerStack.isLayoutMarginsRelativeArrangement = true
        headerStack.directionalLayoutMargins = .init(top: 0, leading: 16, bottom: 0, trailing: 16)
        contentStack.addArrangedSubview(headerStack)

        // Player
        // 16:9 用比例约束,不再一次性算 view.bounds.width*9/16 的死高度
        // (转屏 / iPad 分屏后那个死值就不对了)。
        playerContainer.backgroundColor = .black
        playerContainer.translatesAutoresizingMaskIntoConstraints = false
        headerStack.addArrangedSubview(playerContainer)
        playerContainer.heightAnchor.constraint(equalTo: playerContainer.widthAnchor,
                                                multiplier: 9.0 / 16.0).isActive = true
        let ratioC = playerContainer.widthAnchor.constraint(equalTo: headerStack.widthAnchor,
                                                           multiplier: DetailSpec.playerWidthRatio)
        ratioC.priority = .defaultHigh                       // 让上下限压过占比
        let maxC = playerContainer.widthAnchor.constraint(lessThanOrEqualToConstant: DetailSpec.playerMaxWidth)
        let minC = playerContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: DetailSpec.playerMinWidth)
        minC.priority = UILayoutPriority(999)                // 极窄容器时让位,避免约束冲突
        playerWideConstraints = [ratioC, maxC, minC]

        addChild(vodPlayerViewController)
        vodPlayerViewController.view.frame = playerContainer.bounds
        vodPlayerViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playerContainer.addSubview(vodPlayerViewController.view)
        vodPlayerViewController.didMove(toParent: self)

        // 对齐影视仓：详情页播放区保持纯黑底，不覆盖显示封面海报图
        coverImageView.isHidden = true
        coverImageView.backgroundColor = .black
        coverImageView.isUserInteractionEnabled = false
        coverImageView.frame = playerContainer.bounds
        coverImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playerContainer.addSubview(coverImageView)
        vodPlayerViewController.onToggleFullscreen = { [weak self] in self?.tapPrimary() }
        vodPlayerViewController.onPlayRequested = { [weak self] in self?.startPlay() }
        vodPlayerViewController.onProgress = { [weak self] seconds in self?.resumeSec = seconds }
        vodPlayerViewController.onPrevEpisode = { [weak self] in
            guard let self, self.selectedEpisodeIdx > 0 else { return }
            self.selectEpisode(index: self.selectedEpisodeIdx - 1)
        }
        vodPlayerViewController.onNextEpisode = { [weak self] in
            guard let self, let info = self.vodInfo else { return }
            let next = self.selectedEpisodeIdx + 1
            guard next < info.currentEpisodes.count else { return }
            self.selectEpisode(index: next)
        }
        vodPlayerViewController.onRefresh = { [weak self] in
            guard let self else { return }
            self.selectEpisode(index: max(0, self.selectedEpisodeIdx), resumeAt: self.resumeSec)
        }
        vodPlayerViewController.onReplay = { [weak self] in
            guard let self else { return }
            self.selectEpisode(index: max(0, self.selectedEpisodeIdx), resumeAt: 0)
        }
        vodPlayerViewController.onSelectEpisode = { [weak self] idx in
            self?.selectEpisode(index: idx)
        }
        vodPlayerViewController.onSelectParse = { [weak self] parseIdx in
            guard let self else { return }
            self.selectedParseIdx = parseIdx
            self.selectEpisode(index: max(0, self.selectedEpisodeIdx), resumeAt: self.resumeSec)
        }

        // 右侧信息栏 + 底部 4 彩色胶囊按钮（对齐影视仓 DetailActivity 布局）
        let rightColumn = UIStackView(arrangedSubviews: [infoPanel, actionBar])
        rightColumn.axis = .vertical
        rightColumn.spacing = 8
        rightColumn.alignment = .fill
        headerStack.addArrangedSubview(rightColumn)
        infoPanel.onPlayUrlTap = { [weak self] in self?.copyPlayUrl() }
        infoPanel.onDescriptionToggle = { [weak self] in
            self?.showFullDescription()
        }
        applyLayoutMode(wide: DetailSpec.isWide(view.bounds.width), force: true)

        actionBar.onTap = { [weak self] action in
            guard let self else { return }
            switch action {
            case .quickSearch: self.presentQuickSearch()
            case .sort:        self.toggleSort()
            case .collect:     self.toggleCollect()
            case .synopsis:    self.showFullDescription()
            }
        }
        updateActionBar()

        // Flag selector（固定不滚）
        flagView.setContentHuggingPriority(.required, for: .vertical)
        flagView.setContentCompressionResistancePriority(.required, for: .vertical)
        contentStack.addArrangedSubview(flagView)
        flagView.onSelect = { [weak self] in self?.selectFlag($0) }

        // 画质行（对齐影视仓：多画质源时在来源行与剧集行之间显示「画质 [清晰 480P] [流畅 360P]」）
        qualityBar.isHidden = true
        qualityBar.setContentHuggingPriority(.required, for: .vertical)
        qualityBar.setContentCompressionResistancePriority(.required, for: .vertical)
        contentStack.addArrangedSubview(qualityBar)
        qualityBar.onSelect = { [weak self] idx in self?.selectQuality(idx) }

        // Episode grid（独立占满底部剩余高度，仅剧集网格独立上下滚动）
        episodeBox.setContentHuggingPriority(.defaultLow, for: .vertical)
        episodeBox.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        contentStack.addArrangedSubview(episodeBox)
        episodeBox.onSelect = { [weak self] idx in
            guard let self else { return }
            // 对齐影视仓：再次点击当前正在播放的同一集直接进入全屏
            if self.hasStartedPlayback && idx == self.selectedEpisodeIdx {
                self.enterFullscreen()
            } else {
                self.selectEpisode(index: idx)
            }
        }

        // ── Loading overlay (full screen, above everything) ──
        loadingOverlay.backgroundColor = .black
        loadingOverlay.alpha = 0; view.addSubview(loadingOverlay)
        loadingOverlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            loadingOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            loadingOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loadingOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            loadingOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        loadingSpinner.color = .white; loadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.addSubview(loadingSpinner)
        loadingLabel.text = "正在获取详情信息…"; loadingLabel.textColor = UIColor.white.withAlphaComponent(0.85); loadingLabel.font = .systemFont(ofSize: 14)
        loadingLabel.textAlignment = .center; loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.addSubview(loadingLabel)
        NSLayoutConstraint.activate([
            loadingSpinner.centerXAnchor.constraint(equalTo: loadingOverlay.centerXAnchor),
            loadingSpinner.centerYAnchor.constraint(equalTo: loadingOverlay.centerYAnchor, constant: -20),
            loadingLabel.topAnchor.constraint(equalTo: loadingSpinner.bottomAnchor, constant: 12),
            loadingLabel.centerXAnchor.constraint(equalTo: loadingOverlay.centerXAnchor),
        ])
    }

    // MARK: - Data

    private func showLoading(_ text: String = "加载详情...") {
        loadingLabel.text = text; loadingSpinner.startAnimating()
        view.bringSubviewToFront(loadingOverlay)
        view.bringSubviewToFront(backButton)
        UIView.animate(withDuration: 0.2) { self.loadingOverlay.alpha = 1 }
    }
    private func hideLoading() {
        UIView.animate(withDuration: 0.2) {
            self.loadingOverlay.alpha = 0
        } completion: { _ in self.loadingSpinner.stopAnimating() }
    }

    #if DEBUG
    /// 模拟器 Mock 演示模式：支持真实多来源/选集/播放区 loading + 网速 + 点击进全屏验证。
    private var isMockMode = false

    func applyPreviewVodInfo(_ info: VodInfo, sourceDisplayName: String, autoPlay: Bool = false) {
        self.isMockMode = true
        self.vodInfo = info
        self.selectedFlag = info.playFlag
        self.selectedEpisodeIdx = 0
        self.hideLoading()
        self.infoPanel.configure(video: video, vodInfo: info, sourceName: sourceDisplayName, playUrl: info.currentEpisodes.first?.url ?? "")
        self.flagView.setFlags(info.playFlags, selected: info.playFlag)
        self.flagView.isHidden = info.playFlags.count <= 1
        self.episodeBox.setEpisodes(info.currentEpisodes, selectedIndex: 0, reversed: false)
        self.updateActionBar()
        // 对齐影视仓：详情页播放区不展示海报图片
        if autoPlay {
            self.selectEpisode(index: 0)
        }
    }

    func previewSelectEpisode(_ index: Int) { selectEpisode(index: index) }
    func previewSelectFlag(_ index: Int) { selectFlag(index) }
    func previewTapPlayerArea() { tapPrimary() }
    func previewShowFullscreenMenu() {
        tapPrimary()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.vodPlayerViewController.configureContext(
                episodes: (self.vodInfo?.playUrlMap[self.selectedFlag] ?? []).map(\.name),
                selectedEpisodeIndex: self.selectedEpisodeIdx,
                parses: ["超级解析", "测试", "JY", "菜妮丝", "虾米", "冰豆", "bl解析", "777", "CK", "杰森"],
                selectedParseIndex: 0
            )
            self.vodPlayerViewController.previewShowFullscreenMenuAndPause()
        }
    }
    #endif

    private func loadDetail() async {
        #if DEBUG
        if isMockMode { return }
        #endif
        showLoading("正在获取详情信息…")
        let src = SourceService.shared
        let mb: SourceBean? = ApiConfig.shared.getSource(key: video.sourceKey)
        let hb: SourceBean? = ApiConfig.shared.homeSourceBean
        guard let bean = mb ?? hb else {
            await MainActor.run {
                hideLoading()
                handleInvalidSourceAndReturn()
            }
            return
        }
        do {
            if let info = try await src.getDetail(bean, vodId: video.id) {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    let sortedInfo = Self.applyPanLineSortPreferences(info)
                    vodInfo = sortedInfo; selectedFlag = sortedInfo.playFlag; selectedEpisodeIdx = sortedInfo.playIndex
                    refreshUI(); hideLoading()
                    // 对齐影视仓：详情页播放区保持纯黑底，不展示封面图片
                    // 响应级 msg(jar 用它在安卓端 Toast+空详情)→ 功能卡,处理完直接返回
                    guard !handleResponseMsgIfPresent() else { return }
                    // 详情无任何可播放线路/剧集，说明当前源已失效，直接提示并返回上一页（如搜索结果页）
                    let hasEpisodes = !info.playFlags.isEmpty && info.playUrlMap.values.contains(where: { !$0.isEmpty })
                    if !hasEpisodes {
                        handleInvalidSourceAndReturn()
                        return
                    }
                    // 设置Token 等 jar 伪视频($play404)进入详情即按功能卡处理,对齐 Android
                    handlePseudoVideo()
                    // 下载型伪视频(如蜂蜜商店 detail 返回 FongMi$FongMi)进详情弹下载确认;
                    // 功能卡(如 WoGG 云盘配置 Token/Quark/…)按安卓行为给反馈并退出详情
                    checkDownloadType()
                }
            } else {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    hideLoading()
                    handleInvalidSourceAndReturn()
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            await MainActor.run {
                hideLoading()
                handleInvalidSourceAndReturn()
            }
        }
    }

    // MARK: - 横竖版切换

    /// 按容器宽度切「左播放器 + 右信息栏」/「上下堆叠」。只在真的翻了才动约束。
    private func applyLayoutMode(wide: Bool, force: Bool = false) {
        guard force || isWideLayout != wide else { return }
        isWideLayout = wide
        headerStack.axis = wide ? .horizontal : .vertical
        headerStack.alignment = wide ? .top : .fill
        if wide { NSLayoutConstraint.activate(playerWideConstraints) }
        else { NSLayoutConstraint.deactivate(playerWideConstraints) }
        infoPanel.setWide(wide)
    }

    private var selectedParseIdx = 0

    private func syncPlayerContext() {
        let eps = (vodInfo?.playUrlMap[selectedFlag] ?? []).map(\.name)
        let parses = ApiConfig.shared.parseBeanList.map(\.name)
        vodPlayerViewController.configureContext(
            episodes: eps,
            selectedEpisodeIndex: selectedEpisodeIdx,
            parses: parses,
            selectedParseIndex: min(selectedParseIdx, max(0, parses.count - 1))
        )
    }

    private func refreshUI() {
        let sourceName = SourceNameCache.shared.get(video.sourceKey) ?? ""
        infoPanel.configure(video: video, vodInfo: vodInfo, sourceName: sourceName,
                            playUrl: currentEpisodeURL())
        flagView.setFlags(vodInfo?.playFlags ?? [], selected: selectedFlag)
        flagView.isHidden = (vodInfo?.playFlags.count ?? 0) <= 1
        episodeBox.setEpisodes(vodInfo?.playUrlMap[selectedFlag] ?? [],
                               selectedIndex: selectedEpisodeIdx, reversed: isReversed)
        syncPlayerContext()
        updateActionBar()
    }

    /// 当前选中集的播放地址(安卓 tvPlayUrl 显示的就是这一条,点一下复制)。
    private func currentEpisodeURL() -> String {
        let eps = vodInfo?.playUrlMap[selectedFlag] ?? []
        guard selectedEpisodeIdx >= 0, selectedEpisodeIdx < eps.count else { return "" }
        return eps[selectedEpisodeIdx].url
    }

    private func updateActionBar() {
        actionBar.configure(sortTitle: DetailSpec.sortTitle(reversed: isReversed),
                            collectTitle: DetailSpec.collectTitle(collected: isCollected))
    }

    private func showFullDescription() {
        let raw = vodInfo?.des ?? video.des.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression)
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let alert = UIAlertController(
            title: vodInfo?.name ?? video.name,
            message: text.isEmpty ? "暂无内容简介" : text,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    private func refreshCollectState() {
        Task { [weak self] in
            guard let self else { return }
            let c = await DataStore.shared.isCollected(vodId: video.id, sourceKey: video.sourceKey)
            await MainActor.run { self.isCollected = c; self.updateActionBar() }
        }
    }

    private func copyPlayUrl() {
        let u = currentEpisodeURL()
        guard !u.isEmpty else { return }
        UIPasteboard.general.string = u
        showTransientToast("已复制播放地址")
    }

    // MARK: - 四个按钮

    @objc private func handlePlayerAreaTap() {
        tapPrimary()
    }

    /// 进详情页后自动起播当前选集（对齐影视仓 DetailActivity 预览窗自动起播逻辑）。
    /// 伪视频 / 下载型 / 未授权网盘跳过自动起播，保留封面与专用弹窗。
    private func autoStartPlaybackIfEligible() {
        guard !hasStartedPlayback, let info = vodInfo else { return }
        let eps = info.playUrlMap[selectedFlag] ?? []
        guard selectedEpisodeIdx >= 0, selectedEpisodeIdx < eps.count else { return }
        let url = eps[selectedEpisodeIdx].url
        if url.contains("play404") || (isDownloadPseudoSource && isDownloadTypeURL(url)) || isCloudDriveURL(url) {
            return
        }
        selectEpisode(index: selectedEpisodeIdx)
    }

    /// 「全屏」:已加载/正在播放真实流时直接进全屏；没起播过先起播再进全屏(对齐安卓 tvPlay 的 toggleFullPreview + jumpToPlay);
    /// 未起播的伪视频 / 下载型 / 待授权网盘地址不进全屏,交给既有分支弹提示。
    private func tapPrimary() {
        if vodPlayerViewController.hasLoadedMedia {
            enterFullscreen()
            return
        }
        let url = currentEpisodeURL()
        let needsInterception = url.contains("play404")
            || (isDownloadPseudoSource && isDownloadTypeURL(url))
            || isCloudDriveURL(url)
        if needsInterception {
            selectEpisode(index: max(0, selectedEpisodeIdx))
            return
        }
        if !hasStartedPlayback { selectEpisode(index: max(0, selectedEpisodeIdx)) }
        enterFullscreen()
    }

    /// 「倒序」:安卓 tvSort —— reverse() 反排所有 flag、playIndex 翻过来、重建分组条,
    /// 不重启播放(当前正在播的还是同一集,只是序号变了)。
    private func toggleSort() {
        guard var info = vodInfo, !info.playUrlMap.isEmpty else { return }
        let count = (info.playUrlMap[selectedFlag] ?? []).count
        info.reverseSort.toggle()
        info.reverse()
        if count > 0 { info.playIndex = (count - 1) - selectedEpisodeIdx }
        vodInfo = info
        isReversed = info.reverseSort
        selectedEpisodeIdx = max(0, info.playIndex)
        LogManager.action(String(describing: Self.self), isReversed ? "剧集倒序" : "剧集正序")
        episodeBox.setEpisodes(info.playUrlMap[selectedFlag] ?? [],
                               selectedIndex: selectedEpisodeIdx, reversed: isReversed)
        infoPanel.setPlayUrl(currentEpisodeURL())
        updateActionBar()
    }

    /// 「快速搜索」:拿片名跨源搜一遍(安卓 startQuickSearch),结果里去掉当前这部片子本身。
    /// 白名单沿用搜索页的「指定搜索源」勾选,一个都没勾时按搜索页同样的话术拦下来。
    private func presentQuickSearch() {
        let keyword = video.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { showTransientToast("片名为空,无法快速搜索"); return }
        // 全不选之后点快速搜索:searchAllStream 把空白名单当「不过滤」,不拦就变成静默搜全部源。
        // 这里只读偏好、不做归一化(归一化是搜索页的事,别在详情页写回)。
        let selection = SearchSpec.storedSelection()
        if let selection, selection.isEmpty {
            let alert = UIAlertController(title: SearchSpec.sourcePickerTitle,
                                          message: SearchSpec.noSourceSelectedMessage,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            present(alert, animated: true)
            return
        }
        LogManager.action(String(describing: Self.self), "快速搜索: \(keyword)")
        let vc = QuickSearchViewController(keyword: keyword,
                                           excludeId: video.id,
                                           excludeSourceKey: video.sourceKey,
                                           sourceKeys: SearchSpec.whitelist(selection))
        vc.onPick = { [weak self] picked in
            guard let self else { return }
            self.dismiss(animated: true) {
                self.navigationController?.pushViewController(DetailViewController(video: picked),
                                                              animated: true)
            }
        }
        vc.modalPresentationStyle = .formSheet
        present(vc, animated: true)
    }

    // MARK: - 伪视频($play404)处理 —— 通用机制,不特判某个源
    //
    // jar 用 `$play404` 标记"伪视频":设置Token 源(csp_KungFu404/Token.jar)首页的
    // 9 张功能卡全是伪视频,detailContent 时 jar 已在 worker 端执行对应副作用,
    // 返回的剧名(ep.name)就是结果消息。iOS 端 VodInfo.from 已把 "消息$play404"
    // 拆成 Episode(name:消息, url:play404)。
    //
    // 分派键是「被点的卡片 id」= video.id,不是返回的 vod_id——jar 会把响应的
    // vod_id 统一改成 404_set_video_url。已知的 404_set_* 卡各按其功能处理;
    // 其他任何源撞到 play404 一律走兜底(弹返回的消息),保持通用。

    private func pseudoVideoEpisode() -> VodInfo.Episode? {
        vodInfo?.playUrlMap.flatMap { $0.value }
            .first { $0.url.contains("play404") }
    }

    /// 伪视频统一入口:详情加载完成、或点播放 play404 时都走这里。
    private func handlePseudoVideo() {
        guard let ep = pseudoVideoEpisode() else { return }
        handleFunctionCard(vodId: video.id, ep: ep)
    }

    /// 按功能卡 id 分派(与 Token.jar Ali.detailContent 的 switch 对应)。
    private func handleFunctionCard(vodId: String, ep: VodInfo.Episode) {
        tvboxLog("伪视频功能卡分派", "vodId=\(vodId) ep=\(ep.name)")
        switch vodId {
        case "404_set_token_id_1":              // 设置Token → 扫码登录
            presentQRLoginOverlay()
        case "404_set_token_id_3":              // Token显示 → 展示当前 token(不是扫码!)
            showAliTokenDisplay()
        case "404_set_reset_id_1":              // 清理缓存:jar 已清 worker 数据,iOS 顺带清本地
            SourceService.clearSpiderCache()
            showTransientToast("清理成功")
            popDetail(after: 3)                 // 对齐 jar「3秒后关闭」
        case "404_set_token_id_2":              // Token刷新
            showTransientToast("刷新成功")
        case "404_set_sign_id_1":               // 领取全部奖励(jar 恒返回 领取成功,按成功提示)
            showTransientToast("领取成功🌱更新签到列表请重启")
        case "404_set_sign_id_2", "404_set_sign_id_3":   // 签到列表小图/大图 → 重启生效
            showTransientToast("设置成功🌱重启生效")
        case "404_set_id_1", "404_set_id_2":    // 转码/原画在前
            showTransientToast("设置成功")
        default:                                // 其他源撞到 play404:弹返回的消息
            showTransientToast(ep.name.isEmpty ? "请根据页面提示操作" : ep.name)
        }
    }

    // MARK: - 下载型伪视频
    //
    // 有些 jar 源(如蜂蜜商店 csp_Market)detailContent 返回的集数 URL 不是可播放地址,
    // 而是"下载安装"占位(play_url="FongMi$FongMi" 这种无 scheme 的串,响应里也没有
    // vod_id/vod_name——真详情都在被点的卡片 video 上)。下载+安装副作用跑在 worker,
    // iOS 装不了 APK,所以在 App 内下载到沙盒 Documents/Downloads,完成后吊起系统分享
    // (保存到文件/用其他应用打开)。若本地已存在同一文件,先询问是否重新下载。

    /// 下载型伪视频源判定:detail 响应没有真实内容标识(vod_id/vod_name 都空)才可能是
    /// "下载安装"占位(如蜂蜜商店 FongMi$FongMi)。有真实 vod_id/vod_name 的源
    /// (如央视大全)集数 URL 是无 scheme 的视频 GUID,由 playerContent 解析成真实流
    /// (m3u8/flv),不是下载——不能只凭"URL 有没有 scheme"判断。
    private var isDownloadPseudoSource: Bool {
        let i = vodInfo
        return (i?.id.isEmpty ?? true) && (i?.name.isEmpty ?? true)
    }

    /// 下载型 URL:非空、不是 play404、且不含 scheme(协议)。可播放地址都应带 scheme
    /// (http/proxy/rtmp…),纯占位串如 "FongMi" 没有。
    private func isDownloadTypeURL(_ u: String) -> Bool {
        !u.isEmpty && !u.contains("play404") && !u.contains("://")
    }

    /// 需要授权推送的信号:空地址,或「未解析的网盘分享页」——quark+/ali+/driveUc+ 前缀,
    /// 或分享页 host(pan.quark.cn / drive.uc.cn 无子域,路径 /s/<id>)、alipan.com/aliyundrive.com。
    /// 这类 URL 在 worker 里要凭已推送的 Cookie/Token 才能解析成真实播放地址。
    /// 注意:解析后的 CDN 流是带子域的(video-play-c-zb.drive.uc.cn/…),不是分享页,不算。
    /// 之前用 contains("drive.uc.cn") 会把已解析的 UC 流也误判成网盘直链,点播放被拦进授权弹窗。
    private func isCloudDriveURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        let lower = t.lowercased()
        if lower.hasPrefix("quark+") || lower.hasPrefix("ali+") || lower.hasPrefix("aliyundrive+")
            || lower.hasPrefix("driveuc+") || lower.hasPrefix("uc+") { return true }
        // 分享页 host 就是 pan.quark.cn / drive.uc.cn(无子域);CDN 流是 *.drive.uc.cn 带子域。
        if lower.hasPrefix("https://pan.quark.cn/") || lower.hasPrefix("http://pan.quark.cn/")
            || lower.hasPrefix("https://drive.uc.cn/") || lower.hasPrefix("http://drive.uc.cn/") { return true }
        // 饭太硬等新版网盘源（如 盘她|夸父）：剧集 URL 为含 share_fid_token / 夸父 / 夸克 / 优汐 的 JSON
        if t.hasPrefix("{") && (t.contains("share_fid_token") || t.contains("夸父") || t.contains("夸克") || t.contains("优汐")) {
            return true
        }
        return lower.contains("alipan.com") || lower.contains("aliyundrive.com")
    }

    private func downloadEpisode() -> VodInfo.Episode? {
        guard isDownloadPseudoSource else { return nil }
        return vodInfo?.playUrlMap.flatMap { $0.value }.first { isDownloadTypeURL($0.url) }
    }

    /// 功能卡判别:detail 响应是伪内容(vod_id/vod_name 空 + 无 scheme 集数 URL),
    /// 且被点卡片的 video.id 不是下载地址(无 ://)——即 jar 在服务端执行副作用的操作卡。
    /// 下载型伪视频(蜂蜜商店)的 video.id 是真实 APK 下载地址(带 scheme),靠它区分。
    private var isFunctionCard: Bool {
        guard downloadEpisode() != nil else { return false }
        return !video.id.contains("://")
    }

    /// 响应级 msg 功能卡:detailContent 响应带非空 msg(且≠"数据列表")时,jar 用它在安卓端
    /// 走 Toast + 空详情(TVBox DetailActivity 的 showEmpty)。iOS 对齐:弹 msg + 退出详情。
    /// 返回 true 表示已按功能卡处理,调用方不再走伪视频/下载逻辑。
    private func handleResponseMsgIfPresent() -> Bool {
        guard let m = vodInfo?.msg, !m.isEmpty, m != "数据列表" else { return false }
        tvboxLog("响应 msg 功能卡", m)
        showTransientToast(m)
        popDetail(after: 3)
        return true
    }

    private func checkDownloadType() {
        guard downloadEpisode() != nil else { return }
        // 下载型 vs 功能卡:下载型伪视频(蜂蜜商店)被点卡片的 video.id 是真实下载地址
        // (APK URL,带 scheme);功能卡(如 WoGG 云盘配置的 Token/Quark/UC/panSort/pushCk)
        // video.id 是卡片标识(无 scheme)。通用判别,其他源同样适用。
        if isFunctionCard {
            // jar 已在 worker 端执行副作用(detailContent 时);iOS 不按卡 id 分派,
            // 而是请求 worker cardUi 契约({type,drive,msg,title,items,caption,path})
            // 纯渲染。换源只加 worker 契约数据,iOS 零改动;unknown/失败内部走通用 toast。
            handleCloudDriveConfigCard()
        } else {
            presentDownloadConfirm()
        }
    }

    // MARK: - 功能卡渲染(cardUi 通用契约,iOS 纯渲染不特判源)
    //
    // 功能卡(如 WoGG「云盘配置」)detailContent 返回伪模板,jar 在 worker 端执行副作用,
    // iOS 收不到 jar 的设备 Toast。iOS 不再按卡 id 硬编码分派,而是请求 worker
    // do=cardUi&jarUrl&cardId → 统一 ui 描述 {type,drive,msg,title,items,caption,path}:
    // clear→清 drive+msg 提示、sort→选择列表、qr→二维码、unknown→通用 toast。
    // 换源只需 worker 加契约数据映射,iOS 零改动。

    private func handleCloudDriveConfigCard() {
        let proxyUrl = LocalSpiderVMManager.effectiveSpiderProxyURL
        let mb: SourceBean? = ApiConfig.shared.getSource(key: video.sourceKey)
        let hb: SourceBean? = ApiConfig.shared.homeSourceBean
        guard let bean = mb ?? hb else {
            functionCardGenericFallback()
            return
        }
        Task {
            let jarUrl = await SourceService.shared.spiderJarURL(for: bean)
            var comps = URLComponents(string: proxyUrl + "/proxy")
            comps?.queryItems = [
                URLQueryItem(name: "do", value: "cardUi"),
                URLQueryItem(name: "jarUrl", value: jarUrl),
                URLQueryItem(name: "cardId", value: video.id),
                // 卡显示名(vod_name,jax 分类响应)供 worker 启发式映射——换新 jar
                // 卡名符合约定即零配置可用,不依赖反编译。
                URLQueryItem(name: "name", value: video.name),
            ]
            guard let url = comps?.url else {
                await MainActor.run { self.functionCardGenericFallback() }
                return
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                await MainActor.run { self.renderFunctionCard(obj, proxyUrl: proxyUrl) }
            } catch {
                await MainActor.run { self.functionCardGenericFallback() }
            }
        }
    }

    /// 按 worker cardUi 契约纯渲染,不特判源、不硬编码任何 jar 数据:
    /// clear→清 drive + msg 提示;sort→选择列表;qr→二维码;unknown/契约缺字段/异常→通用「已执行」toast。
    private func renderFunctionCard(_ obj: [String: Any]?, proxyUrl: String) {
        guard let dict = obj, let type = dict["type"] as? String else {
            functionCardGenericFallback()
            return
        }
        switch type {
        case "clear":
            guard let drive = dict["drive"] as? String, !drive.isEmpty else {
                functionCardGenericFallback()
                return
            }
            clearDriveCard(drive: drive, successMsg: dict["msg"] as? String)
        case "sort":
            guard let items = dict["items"] as? [String], !items.isEmpty else {
                functionCardGenericFallback()
                return
            }
            showPanSortDialog(items, title: dict["title"] as? String)
        case "qr":
            guard let path = dict["path"] as? String, !path.isEmpty else {
                functionCardGenericFallback()
                return
            }
            renderQRCard(caption: dict["caption"] as? String ?? "", path: path, proxyUrl: proxyUrl)
        default:
            functionCardGenericFallback()
        }
    }

    /// 清除卡(契约 type=clear 共用):jar 已在 detailContent 清掉自身 prefs + 内存 cookie
    /// 字段,这里补清 worker 的持久化 savedCookies(auth_cookies.xml),否则下次建 spider
    /// 时 injectCookiesToJar 会把已清 drive 的 cookie 重新注入、worker 重启又读盘恢复。
    /// 提示契约里的 msg(缺失时用通用「已执行卡名」文案,不硬编码)+ 退出详情。
    private func clearDriveCard(drive: String, successMsg: String?) {
        let proxyUrl = LocalSpiderVMManager.effectiveSpiderProxyURL
        var comps = URLComponents(string: proxyUrl + "/proxy")
        comps?.queryItems = [
            URLQueryItem(name: "do", value: "clearCookie"),
            URLQueryItem(name: "drive", value: drive),
        ]
        guard let url = comps?.url else {
            showTransientToast("清除失败:代理地址无效")
            popDetail(after: 3)
            return
        }
        tvboxLog("功能卡·清除", "drive=\(drive) -> \(url.absoluteString)")
        Task {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            do {
                _ = try await URLSession.shared.data(for: request)
                await MainActor.run {
                    self.showTransientToast(successMsg ?? "已执行「\(self.cardActionName)」")
                    self.popDetail(after: 2)
                }
            } catch {
                await MainActor.run {
                    self.showTransientToast("清除失败: \(error.localizedDescription)")
                    self.popDetail(after: 3)
                }
            }
        }
    }

    private func showPanSortDialog(_ orders: [String], title: String?) {
        let alert = UIAlertController(title: (title?.isEmpty == false) ? title : nil,
                                      message: nil, preferredStyle: .actionSheet)
        // iPad 上 .actionSheet 必须有 popover 锚点,否则 present 时抛 NSInvalidArgumentException。
        // iPhone 会忽略该配置,行为不变。锚点写法与 CategoryListViewController 保持一致。
        alert.popoverPresentationController?.sourceView = view
        alert.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        let current = UserDefaults.standard.string(forKey: HawkConfig.PAN_SORT_ORDER) ?? ""
        for order in orders {
            let title = order == current ? "✓ \(order)" : order
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.selectPanOrder(order)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func selectPanOrder(_ order: String) {
        UserDefaults.standard.set(order, forKey: HawkConfig.PAN_SORT_ORDER)
        showTransientToast("已选择排序:\(order)")
    }

    /// 推送卡:worker cardUi 返回 {type:"qr", caption, path},iOS 拼 proxyUrl+path 生成二维码。
    /// 不轮询——没有登录 token,用户扫码后在输入页直接推送,worker 的 injectPushedCookie 落库;
    /// 关闭后退出详情。
    private func renderQRCard(caption: String, path: String, proxyUrl: String) {
        guard let url = URL(string: proxyUrl + path),
              let qr = SpiderAuthAlert.qrImage(from: url.absoluteString) else {
            showTransientToast("二维码生成失败")
            popDetail(after: 3)
            return
        }
        let vc = SpiderAuthQRViewController(qrImage: qr, caption: caption)
        vc.onClose = { [weak self] in self?.popDetail(after: 1) }
        present(vc, animated: true)
    }

    /// 被点功能卡的显示名(分类响应的卡名 vod_name;空时用占位)。通用兜底文案用它,
    /// 不硬编码任何 jar 卡名。
    private var cardActionName: String {
        video.name.isEmpty ? "该操作" : video.name
    }

    /// 通用功能卡兜底:worker 契约 unknown / 网络失败 / 无数据源时,通用「已执行」toast + 退详情。
    private func functionCardGenericFallback() {
        tvboxLog("功能卡", "id=\(video.id) → \(cardActionName),退出详情")
        showTransientToast("已执行「\(cardActionName)」")
        popDetail(after: 3)
    }

    /// 下载目标路径:Documents/Downloads/<文件名>。持久目录,再次点击可做重下判断。
    private func downloadDestURL() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        return dir.appendingPathComponent(downloadFileName())
    }

    /// 文件名:取 APK 地址最后一段(解码),兜底用应用名 .apk。
    private func downloadFileName() -> String {
        if let u = URL(string: video.id) {
            let last = u.lastPathComponent.removingPercentEncoding ?? ""
            if !last.isEmpty { return last }
        }
        let name = video.name.isEmpty ? "download" : video.name
        return "\(name).apk"
    }

    private func presentDownloadConfirm() {
        let name = video.name.isEmpty ? "该应用" : video.name
        let url = video.id
        var lines = ["应用:\(name)"]
        if !video.note.isEmpty { lines.append("版本:\(video.note)") }
        if !url.isEmpty { lines.append("下载地址:\n\(url)") }
        tvboxLog("下载型伪视频", "name=\(name) url=\(url)")
        let alert = UIAlertController(title: "是否下载「\(name)」?", message: lines.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确定下载", style: .default) { [weak self] _ in
            self?.startAppDownload()
        })
        present(alert, animated: true)
    }

    /// 确定下载:本地已有该文件 → 先提示"是否重新下载(会删除原应用)",否则直接下载。
    private func startAppDownload() {
        let name = video.name.isEmpty ? "该应用" : video.name
        let dest = downloadDestURL()
        if FileManager.default.fileExists(atPath: dest.path) {
            tvboxLog("下载确认", "本地已存在,询问重新下载或直接分享")
            let alert = UIAlertController(title: "「\(name)」已下载过", message: "是否重新下载?\n重新下载会删除原应用", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "分享文件", style: .default) { [weak self] _ in
                tvboxLog("分享文件", dest.lastPathComponent)
                self?.presentShareSheet(dest)
            })
            alert.addAction(UIAlertAction(title: "重新下载", style: .destructive) { [weak self] _ in
                self?.performAppDownload()
            })
            present(alert, animated: true)
            return
        }
        performAppDownload()
    }

    private func performAppDownload() {
        guard let url = URL(string: video.id) else {
            showTransientToast("下载地址无效")
            return
        }
        LogManager.action(String(describing: Self.self), "下载: \(video.name)")
        let dest = downloadDestURL()
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        tvboxLog("开始下载", url.absoluteString)
        let overlay = DownloadOverlayView(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.alpha = 0
        overlay.onFinished = { [weak self] fileURL, errorMsg in
            self?.activeDownloadOverlay = nil
            guard let self else { return }
            if let fileURL {
                tvboxLog("下载完成", fileURL.lastPathComponent)
                self.showTransientToast("下载完成")
                self.presentShareSheet(fileURL)
            } else if let errorMsg, !errorMsg.isEmpty {
                tvboxLog("下载失败", errorMsg)
                self.showTransientToast("下载失败:\(errorMsg)")
            }
            // 用户主动取消 → 不提示
        }
        activeDownloadOverlay = overlay
        view.addSubview(overlay)
        UIView.animate(withDuration: 0.25) { overlay.alpha = 1 }
        overlay.start(url: url, destURL: dest)
    }

    /// 吊起系统分享(UIActivityViewController),可直接存到文件/用其他应用打开。
    private func presentShareSheet(_ fileURL: URL) {
        tvboxLog("分享", "吊起系统分享 \(fileURL.lastPathComponent)")
        let ac = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        ac.popoverPresentationController?.sourceView = view
        ac.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY, width: 0, height: 0)
        present(ac, animated: true)
    }

    // MARK: - 阿里云盘扫码登录

    private func presentQRLoginOverlay() {
        let overlay = AliyunQRLoginOverlayView(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.alpha = 0
        overlay.onSuccess = { [weak self] token in self?.handleAliTokenCaptured(token) }
        view.addSubview(overlay)
        UIView.animate(withDuration: 0.25) { overlay.alpha = 1 }
        overlay.start()
    }

    /// 扫码成功:本地存 token → 同步网关 → 清 worker spider 缓存(下次请求用带 token 的 ext 重新 init)。
    private func handleAliTokenCaptured(_ token: String) {
        UserDefaults.standard.set(token, forKey: HawkConfig.ALI_TOKEN)
        SourceService.syncAliToken(token)
        SourceService.clearSpiderCache()
        showTransientToast("阿里云盘登录成功")
    }

    /// Token显示:把当前已登录的 token 弹窗展示、可复制(对齐 jar 的 AlertDialog)。
    /// token 取本地 UserDefaults(扫码/注入 ext 用的同一份)。「Token刷新」刷新的是
    /// worker 里 jar 的 token,本地这份是「iOS 侧当前登录」的取值,展示它最诚实。
    private func showAliTokenDisplay() {
        let token = UserDefaults.standard.string(forKey: HawkConfig.ALI_TOKEN) ?? ""
        tvboxLog("Token显示", token.isEmpty ? "(未登录)" : "(已登录,\(token.count)字符)")
        guard !token.isEmpty else {
            showTransientToast("尚未登录,请先「设置Token」扫码")
            return
        }
        let alert = UIAlertController(title: "阿里云盘 Token", message: token, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "复制", style: .default) { [weak self] _ in
            UIPasteboard.general.string = token
            self?.showTransientToast("已复制")
        })
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - jar 源授权推送(通用 do=input 契约)

    /// 播放地址是空/网盘直链时弹授权:推送 Cookie/Token 到 worker,完成后重试播放。
    /// 系统弹窗(UIAlertController):标题/Cookie 输入框/扫码授权·取消·确定,文案由 worker
    /// 反射 jar 动态获取(不写死)。SpiderAuthAlert 内部用 isActive 防重复弹。
    /// 不调 clearSpiderCache——worker 的 jar spider 按 sourceKey 缓存,
    /// 推送的 Cookie 就存在该实例里,清了反而丢掉授权。
    private func presentSpiderAuthOverlay(playUrl: String) {
        let mb: SourceBean? = ApiConfig.shared.getSource(key: video.sourceKey)
        let hb: SourceBean? = ApiConfig.shared.homeSourceBean
        guard let bean = mb ?? hb else {
            vodPlayerViewController.showErrorMessage("找不到数据源")
            return
        }
        let proxyUrl = LocalSpiderVMManager.effectiveSpiderProxyURL
        Task { [weak self] in
            guard let self else { return }
            let jarUrl = await SourceService.shared.spiderJarURL(for: bean)
            let jarKey = SourceService.md5Hex(jarUrl)
            await MainActor.run {
                SpiderAuthAlert.present(from: self,
                                        proxyUrl: proxyUrl,
                                        jarUrl: jarUrl,
                                        jarKey: jarKey,
                                        sourceKey: bean.key,
                                        api: bean.api,
                                        ext: bean.ext ?? "",
                                        playUrl: playUrl,
                                        onDone: { [weak self] in
                                            guard let self else { return }
                                            self.selectEpisode(index: self.selectedEpisodeIdx)
                                        },
                                        onCancel: { [weak self] in
                                            guard let self else { return }
                                            self.vodPlayerViewController.showErrorMessage("请先扫码登录网盘账号") { [weak self] in
                                                self?.presentSpiderAuthOverlay(playUrl: playUrl)
                                            }
                                        })
            }
        }
    }

    /// 详情加载完成后自动弹授权(网盘直链源):无需先点播放。放在 restoreHistory 之后调用,
    /// 复用已选集(有恢复记录则是恢复的那一集,否则是第一集);已有弹窗在展示则跳过。
    /// 对齐 Android:推送过 Cookie 的源(SpiderAuthAlert 已记录)不再每次自动弹,
    /// 过期由播放路径兜底(playerContent 空 url → play() 重弹)。
    private func autoPresentAuthIfNeeded() {
        guard let info = vodInfo, !SpiderAuthAlert.isActive else { return }
        if SpiderAuthAlert.isAuthorized(sourceKey: video.sourceKey) { return }
        let eps = info.playUrlMap[selectedFlag] ?? []
        guard selectedEpisodeIdx < eps.count, isCloudDriveURL(eps[selectedEpisodeIdx].url) else { return }
        presentSpiderAuthOverlay(playUrl: eps[selectedEpisodeIdx].url)
    }

    private func popDetail(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.navigationController?.topViewController == self else { return }
            self.navigationController?.popViewController(animated: true)
        }
    }

    /// 按「我的云盘┃配置」中保存的网盘排序与线路前后排序重排/筛选网盘播放线路。
    private static func applyPanLineSortPreferences(_ info: VodInfo) -> VodInfo {
        guard info.playFlags.count > 1 else { return info }
        func driveOf(_ flag: String) -> String? {
            if flag.contains("优汐") || flag.lowercased().contains("uc") { return "uc" }
            if flag.contains("夸父") || flag.contains("夸克") || flag.lowercased().contains("quark") { return "quark" }
            if flag.contains("嘟嘟") || flag.contains("百度") { return "baidu" }
            if flag.contains("阿狸") || flag.contains("阿里") { return "ali" }
            return nil
        }
        guard info.playFlags.contains(where: { driveOf($0) != nil }) else { return info }

        let driveOrders: [[String]] = [
            ["uc", "quark", "baidu", "ali"],
            ["uc", "baidu", "quark", "ali"],
            ["quark", "baidu", "uc", "ali"],
            ["quark", "uc", "baidu", "ali"],
            ["baidu", "quark", "uc", "ali"],
            ["baidu", "uc", "quark", "ali"],
        ]
        let driveSortIdx = UserDefaults.standard.integer(forKey: "tvbox_pan_drive_sort")
        let order = driveOrders.indices.contains(driveSortIdx) ? driveOrders[driveSortIdx] : driveOrders[0]
        let lineSortIdx = UserDefaults.standard.integer(forKey: "tvbox_pan_line_sort")

        var flags = info.playFlags
        if lineSortIdx == 2 {
            let filtered = flags.filter { driveOf($0) == nil || !$0.contains("智") }
            if !filtered.isEmpty { flags = filtered }
        } else if lineSortIdx == 3 {
            let filtered = flags.filter { driveOf($0) == nil || $0.contains("智") }
            if !filtered.isEmpty { flags = filtered }
        }

        let indexed = flags.enumerated().map { ($0.offset, $0.element) }
        let sorted = indexed.sorted { a, b in
            let fa = a.1, fb = b.1
            if lineSortIdx == 4 {
                let aTop = (driveOf(fa) == "uc" && fa.contains("智"))
                let bTop = (driveOf(fb) == "uc" && fb.contains("智"))
                if aTop != bTop { return aTop }
            }
            let da = driveOf(fa), db = driveOf(fb)
            let ra = da.flatMap { order.firstIndex(of: $0) } ?? 99
            let rb = db.flatMap { order.firstIndex(of: $0) } ?? 99
            if ra != rb { return ra < rb }
            if da != nil && db != nil {
                let aSmart = fa.contains("智")
                let bSmart = fb.contains("智")
                if aSmart != bSmart {
                    return lineSortIdx == 1 ? aSmart : !aSmart
                }
            }
            return a.0 < b.0
        }.map(\.1)

        var out = info
        out.playFlags = sorted
        if let first = sorted.first, !sorted.contains(out.playFlag) || out.playFlag == info.playFlags.first {
            out.playFlag = first
        }
        return out
    }

    /// 详情无内容 / 获取失败时：在 Window 层弹出「当前源失效」Toast 并立即返回上一页（搜索结果页）。
    private func handleInvalidSourceAndReturn() {
        guard isViewLoaded, view.window != nil else { return }
        if let nav = navigationController, nav.topViewController !== self { return }
        showWindowToast("当前源失效")
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else if presentingViewController != nil {
            dismiss(animated: true)
        }
    }

    private func showWindowToast(_ text: String) {
        guard let host = view.window ?? navigationController?.view ?? view else { return }
        let container = UIView()
        container.backgroundColor = UIColor.black.withAlphaComponent(0.84)
        container.layer.cornerRadius = 10
        container.clipsToBounds = true
        container.isUserInteractionEnabled = false
        container.translatesAutoresizingMaskIntoConstraints = false

        let lbl = UILabel()
        lbl.text = text
        lbl.textColor = .white
        lbl.font = .systemFont(ofSize: 14, weight: .medium)
        lbl.textAlignment = .center
        lbl.numberOfLines = 0
        lbl.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(lbl)
        host.addSubview(container)

        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            lbl.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            lbl.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            lbl.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            container.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            container.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -48),
            container.widthAnchor.constraint(lessThanOrEqualToConstant: min(host.bounds.width - 48, 320)),
        ])

        container.alpha = 0
        UIView.animate(withDuration: 0.2) { container.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            UIView.animate(withDuration: 0.25) {
                container.alpha = 0
            } completion: { _ in
                container.removeFromSuperview()
            }
        }
    }

    // MARK: - 通用 toast

    private var toastLabel: UILabel?
    /// 轻提示:淡入显示几秒后自动隐藏(对齐 jar 的 Toast.makeText)。时长 5s,支持多行。
    private func showTransientToast(_ text: String) {
        toastLabel?.removeFromSuperview()
        let lbl = UILabel()
        lbl.text = text
        lbl.textColor = .white
        lbl.font = .systemFont(ofSize: 14, weight: .medium)
        lbl.textAlignment = .center
        lbl.numberOfLines = 0
        lbl.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        lbl.layer.cornerRadius = 12
        lbl.clipsToBounds = true
        lbl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lbl)
        toastLabel = lbl
        let maxW = min(view.bounds.width - 48, 340)
        lbl.preferredMaxLayoutWidth = maxW - 32
        NSLayoutConstraint.activate([
            lbl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lbl.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -60),
            lbl.widthAnchor.constraint(lessThanOrEqualToConstant: maxW),
            lbl.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            lbl.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
        ])
        lbl.alpha = 0
        UIView.animate(withDuration: 0.25) { lbl.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            UIView.animate(withDuration: 0.3) { lbl.alpha = 0 } completion: { _ in lbl.removeFromSuperview() }
        }
    }

    // MARK: - Player Presentation

    @objc private func enterFullscreen() {
        let returnOrientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        let sourceFrame = playerContainer.convert(playerContainer.bounds, to: nil)
        let vc = VodPlayerFullscreenHostViewController(
            playerViewController: vodPlayerViewController,
            returnOrientation: returnOrientation,
            sourceFrame: sourceFrame,
            targetFrameProvider: { [weak self] in
                guard let self else { return sourceFrame }
                return self.playerContainer.convert(self.playerContainer.bounds, to: nil)
            }
        )
        vc.onReturn = { [weak self] player in
            guard let self else { return }
            self.addChild(player)
            player.view.frame = self.playerContainer.bounds
            player.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.playerContainer.addSubview(player.view)
            player.didMove(toParent: self)
            player.setPresentationMode(.embedded)
            player.onToggleFullscreen = { [weak self] in self?.tapPrimary() }
        }
        vodPlayerViewController.willMove(toParent: nil)
        vodPlayerViewController.view.removeFromSuperview()
        vodPlayerViewController.removeFromParent()
        present(vc, animated: false)
    }

    // MARK: - Playback

    private var playerLoadTask: Task<Void, Never>?

    /// 播放器内的播放按钮 / 起播入口:接着已选中的那一集播(有历史记录时就是续播的那集)。
    @objc private func startPlay() { selectEpisode(index: max(0, selectedEpisodeIdx)) }

    private func play(urlStr: String, header: [String: String] = [:]) {
        // 伪视频($play404)点播放只弹提示,不进播放器
        if urlStr.contains("play404") {
            handlePseudoVideo()
            return
        }
        // 下载型伪视频(无真实 vod_id/vod_name 的源里,FongMi 等无 scheme 占位)点播放 → 弹下载确认
        if isDownloadPseudoSource && isDownloadTypeURL(urlStr) {
            presentDownloadConfirm()
            return
        }
        // 网盘分享页(quark+/ali+/driveUc+ 前缀、drive.uc.cn/pan.quark.cn 分享链接等)或空地址
        // → 需要授权推送才能解析,弹授权浮层而非直接报错。
        // 注意:已解析的 CDN 流(如 video-play-c-zb.drive.uc.cn/…)不算,直接进播放器。
        if isCloudDriveURL(urlStr) {
            presentSpiderAuthOverlay(playUrl: urlStr)
            return
        }
        guard let u = URL(string: urlStr)
                ?? urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:)),
              let scheme = u.scheme, !scheme.isEmpty else {
            tvboxLog("播放失败", "无效的播放地址 raw=\(urlStr.truncated(160))")
            vodPlayerViewController.showErrorMessage("播放失败，请检查线路或切换播放器内核")
            return
        }
        tvboxLog("播放", "load url=\(u.absoluteString.truncated(140)) headers=\(Array(header.keys)) danmaku=\(currentDanmakuURL?.absoluteString.truncated(80) ?? "none")")
        vodPlayerViewController.load(url: u, title: video.name,
                                     subtitle: "\(selectedFlag) · 第\(selectedEpisodeIdx + 1)集",
                                     resumeAt: resumeSec,
                                     hasNextEpisode: selectedEpisodeIdx + 1 < (vodInfo?.currentEpisodes.count ?? 0),
                                     headers: header,
                                     danmakuURL: currentDanmakuURL)
    }

    /// `resumeAt` 是起播位置(秒)。默认 0 = 从头播;续播记录走这里传进来 ——
    /// 老实现在 `restoreHistory()` 里先设 `resumeSec` 再调本方法,被这里的 `resumeSec = 0`
    /// 抹掉了,续播位置一直丢,顺手修掉。
    private func selectEpisode(index: Int, resumeAt: Double = 0) {
        guard let info = vodInfo else { return }
        selectedEpisodeIdx = index; vodInfo?.playIndex = index; resumeSec = resumeAt
        LogManager.action(String(describing: Self.self), "选集: \(index + 1)")
        episodeBox.setEpisodes(vodInfo?.playUrlMap[selectedFlag] ?? [],
                               selectedIndex: index, reversed: isReversed)
        infoPanel.setPlayUrl(currentEpisodeURL())
        syncPlayerContext()
        guard index < info.currentEpisodes.count else { return }
        hasStartedPlayback = true

        playerLoadTask?.cancel()
        vodPlayerViewController.pause()
        vodPlayerViewController.beginLoading(tip: "正在获取播放信息")
        coverImageView.isHidden = true   // 开始播放,封面让位给视频画面

        let url = info.currentEpisodes[index].url
        // 伪视频($play404)与下载型(FongMi 等无 scheme 占位):都不经过 playerContent,
        // 直接按标记处理(弹二维码/提示/下载确认),对齐 Android 不进入播放器。
        if url.contains("play404") || (isDownloadPseudoSource && isDownloadTypeURL(url)) {
            play(urlStr: url)
            return
        }
        #if DEBUG
        if isMockMode {
            let mockUrl = url
            playerLoadTask = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.vodPlayerViewController.updateLoadingTip("正在解析播放地址")
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.play(urlStr: mockUrl)
                }
            }
            return
        }
        #endif
        let flag = selectedFlag
        playerLoadTask = Task { [weak self] in
            guard let self else { return }
            let mb: SourceBean? = ApiConfig.shared.getSource(key: self.video.sourceKey)
            let hb: SourceBean? = ApiConfig.shared.homeSourceBean
            guard let bean = mb ?? hb else {
                await MainActor.run {
                    self.vodPlayerViewController.showErrorMessage("找不到数据源") { [weak self] in
                        self?.selectEpisode(index: index)
                    }
                }
                return
            }
            do {
                let result = try await SourceService.shared.getPlay(bean, flag: flag, url: url)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.vodPlayerViewController.updateLoadingTip("正在解析播放地址")
                }
                // 解析 playerContent 返回的 url（兼容 String 单链与 [String] 多画质成对数组 ["清晰 480P", url1, ...]）
                let parsedQualities = Self.parsePlayURLOptions(from: result["url"])
                let header = Self.parsePlayHeaders(from: result["header"])
                let danmakuURL = Self.parseDanmakuURL(from: result["danmaku"] ?? result["danmuku"])
                let ustr: String
                if let first = parsedQualities.first {
                    await MainActor.run {
                        self.qualityOptions = parsedQualities
                        self.selectedQualityIdx = 0
                        self.currentPlayHeaders = header
                        self.currentDanmakuURL = danmakuURL
                        self.qualityBar.setQualities(parsedQualities.map(\.name), selectedIndex: 0)
                    }
                    ustr = first.url
                } else {
                    await MainActor.run {
                        self.qualityOptions = []
                        self.selectedQualityIdx = 0
                        self.currentDanmakuURL = nil
                        self.qualityBar.setQualities([], selectedIndex: 0)
                    }
                    let msg = ((result["msg"] as? String) ?? (result["errMsg"] as? String) ?? (result["error"] as? String) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if msg.contains("扫码") || msg.contains("登录") || msg.lowercased().contains("cookie") {
                        // playerContent 明确返回「未扫码登录」类提示，直接拉起扫码授权弹窗
                        await MainActor.run {
                            self.vodPlayerViewController.reset()
                            self.presentSpiderAuthOverlay(playUrl: url)
                        }
                        return
                    }
                    if !msg.isEmpty {
                        // 非登录类明确业务错误（如：非会员限速只能播放20G内原画 / 夸克盘容量不足），对齐影视仓在黑底播放区居中显示
                        await MainActor.run {
                            self.vodPlayerViewController.showErrorMessage(msg)
                        }
                        return
                    }
                    ustr = url
                }
                await MainActor.run { self.play(urlStr: ustr, header: header) }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.vodPlayerViewController.showErrorMessage(error.localizedDescription) { [weak self] in
                        self?.selectEpisode(index: index)
                    }
                }
            }
        }
    }

    private func selectFlag(_ idx: Int) {
        guard let info = vodInfo, idx < info.playFlags.count else { return }
        let newFlag = info.playFlags[idx]
        LogManager.action(String(describing: Self.self), "切换片源: \(newFlag)")

        // 对齐影视仓切源逻辑：无论切换到新来源还是再次点击当前来源，都自动匹配/保持当前集数并重新尝试解析播放
        let oldEpisodes = info.playUrlMap[selectedFlag] ?? []
        let oldEpisodeName = (selectedEpisodeIdx >= 0 && selectedEpisodeIdx < oldEpisodes.count)
            ? oldEpisodes[selectedEpisodeIdx].name : nil
        let newEpisodes = info.playUrlMap[newFlag] ?? []
        let targetIdx: Int
        if let name = oldEpisodeName, let matched = newEpisodes.firstIndex(where: { $0.name == name }) {
            targetIdx = matched
        } else if !newEpisodes.isEmpty {
            targetIdx = min(max(0, selectedEpisodeIdx), newEpisodes.count - 1)
        } else {
            targetIdx = 0
        }

        selectedFlag = newFlag
        vodInfo?.playFlag = selectedFlag
        selectedEpisodeIdx = targetIdx
        vodInfo?.playIndex = targetIdx
        flagView.setFlags(info.playFlags, selected: selectedFlag)
        episodeBox.setEpisodes(newEpisodes, selectedIndex: targetIdx, reversed: isReversed)
        infoPanel.setPlayUrl(currentEpisodeURL())
        syncPlayerContext()

        if !newEpisodes.isEmpty {
            // 保留当前播放进度 resumeSec，无缝切源重新尝试播放
            selectEpisode(index: targetIdx, resumeAt: resumeSec)
        } else {
            hasStartedPlayback = false
            qualityOptions = []
            qualityBar.setQualities([], selectedIndex: 0)
            vodPlayerViewController.reset()
        }
    }

    private func selectQuality(_ idx: Int) {
        guard idx >= 0, idx < qualityOptions.count, idx != selectedQualityIdx else { return }
        selectedQualityIdx = idx
        qualityBar.setQualities(qualityOptions.map(\.name), selectedIndex: idx)
        let opt = qualityOptions[idx]
        LogManager.action(String(describing: Self.self), "切换画质: \(opt.name)")
        play(urlStr: opt.url, header: currentPlayHeaders)
    }

    /// 兼容 playerContent.url 的两种格式：
    /// 1) String 单链接；2) [String] 多画质成对数组 ["清晰 480P", url1, "流畅 360P", url2, ...]。
    /// 同时把安卓 jar 常见的 `http://127.0.0.1:9978/proxy` 重写为当前 worker 代理地址（如 127.0.0.1:9090）。
    private static func parsePlayURLOptions(from raw: Any?) -> [(name: String, url: String)] {
        if let u = raw as? String {
            let fixed = rewriteLocalProxyURL(u)
            return fixed.isEmpty ? [] : [("", fixed)]
        }
        if let arr = raw as? [Any] {
            let strs = arr.compactMap { $0 as? String }
            var out: [(String, String)] = []
            var i = 0
            while i + 1 < strs.count {
                let name = strs[i].trimmingCharacters(in: .whitespacesAndNewlines)
                let url = rewriteLocalProxyURL(strs[i + 1])
                if !url.isEmpty {
                    out.append((name.isEmpty ? "画质\(out.count + 1)" : name, url))
                }
                i += 2
            }
            if out.isEmpty, let first = strs.first.map(rewriteLocalProxyURL), !first.isEmpty {
                out.append(("", first))
            }
            return out
        }
        return []
    }

    private static func rewriteLocalProxyURL(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        let proxyBase = LocalSpiderVMManager.effectiveSpiderProxyURL
        if s.hasPrefix("proxy://") {
            return proxyBase + "/proxy?" + s.dropFirst("proxy://".count)
        }
        // 统一改写任意本地/容器/IPv6(%eth0)/未初始化端口(:-1) 的 Spider 代理地址
        // （如 http://127.0.0.1:-1/proxy?do=bili...、http://127.0.0.1:9978/proxy?...、
        //   http://fe80::...%eth0:9978/proxy?...、http://android-worker:9090/proxy?...）
        if let range = s.range(of: #"(?i)^https?://[^/]+/proxy\?(?=.*do=)"#, options: .regularExpression) {
            return proxyBase + "/proxy?" + s[range.upperBound...]
        }
        for marker in [":9978/proxy?", ":9090/proxy?", ":-1/proxy?"] {
            if let range = s.range(of: marker) {
                return proxyBase + "/proxy?" + s[range.upperBound...]
            }
        }
        return s
    }

    /// 兼容 playerContent.header 的两种格式：[String: String] 字典 或 JSON 字符串（如 B 站源）。
    private static func parsePlayHeaders(from raw: Any?) -> [String: String] {
        if let dict = raw as? [String: String] {
            return dict
        }
        if let dict = raw as? [String: Any] {
            var out: [String: String] = [:]
            for (k, v) in dict { out[k] = "\(v)" }
            return out
        }
        if let str = raw as? String, !str.isEmpty,
           let data = str.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            var out: [String: String] = [:]
            for (k, v) in obj { out[k] = "\(v)" }
            return out
        }
        return [:]
    }

    /// 解析 playerContent.danmaku / danmuku（兼容 String URL 或 [{"name":...,"url":...}] 弹幕数组）。
    private static func parseDanmakuURL(from raw: Any?) -> URL? {
        if let str = raw as? String {
            let fixed = rewriteLocalProxyURL(str)
            guard !fixed.isEmpty else { return nil }
            return URL(string: fixed) ?? fixed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:))
        }
        if let arr = raw as? [[String: Any]] {
            for item in arr {
                if let u = item["url"] as? String, !u.isEmpty {
                    let fixed = rewriteLocalProxyURL(u)
                    if let parsed = URL(string: fixed) ?? fixed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:)) {
                        return parsed
                    }
                }
            }
        }
        return nil
    }

    // MARK: - History

    @discardableResult
    private func restoreHistory() async -> Bool {
        #if DEBUG
        if isMockMode { return false }
        #endif
        guard let st = await DataStore.shared.getPlaybackState(vodId: video.id, sourceKey: video.sourceKey) else { return false }
        return await MainActor.run {
            guard let info = vodInfo, info.playFlags.contains(st.flag) else { return false }
            // 伪视频/下载型不自动续播:详情已由 checkPseudoVideo/checkDownloadType 弹窗处理,
            // 恢复播放只会重复弹窗(如蜂蜜商店的 FongMi)。
            if let ep = info.currentEpisodes.first, (isDownloadPseudoSource && isDownloadTypeURL(ep.url)) || ep.url.contains("play404") { return false }
            selectedFlag = st.flag; vodInfo?.playFlag = st.flag
            selectedEpisodeIdx = st.episodeIndex; vodInfo?.playIndex = st.episodeIndex; resumeSec = st.progressSeconds
            flagView.setFlags(info.playFlags, selected: selectedFlag)
            episodeBox.setEpisodes(info.playUrlMap[selectedFlag] ?? [],
                                   selectedIndex: selectedEpisodeIdx, reversed: isReversed)
            selectEpisode(index: st.episodeIndex, resumeAt: st.progressSeconds)
            return true
        }
    }

    private func saveHistory() {
        guard vodInfo != nil else { return }
        let st = VodPlaybackState(flag: selectedFlag, episodeIndex: selectedEpisodeIdx, progressSeconds: resumeSec)
        Task { await DataStore.shared.addRecord(video, playNote: "第\(selectedEpisodeIdx + 1)集", state: st) }
    }

    @objc private func toggleCollect() {
        LogManager.action(String(describing: Self.self), "收藏/取消收藏: \(video.name)")
        Task { [weak self] in
            guard let self else { return }
            let c = await DataStore.shared.isCollected(vodId: video.id, sourceKey: video.sourceKey)
            if c { await DataStore.shared.removeCollect(vodId: video.id, sourceKey: video.sourceKey) }
            else { await DataStore.shared.addCollect(video) }
            await MainActor.run {
                self.isCollected = !c
                self.updateActionBar()
                // 文案对齐安卓 tvCollect 的两条 Toast
                self.showTransientToast(c ? "已移除收藏夹" : "已加入收藏夹")
            }
        }
    }

    @objc private func goBack() { navigationController?.popViewController(animated: true) }
}

// MARK: - 信息栏(标题 / 来源年份地区类型 / 演员 / 导演 / 播放地址 / 内容简介)

/// 横版时在播放器右边、窄屏时在播放器下面的文字信息区,字段顺序对齐安卓 activity_detail.xml。
final class DetailInfoPanelView: UIView {
    /// 点「播放地址」那行 —— 对齐安卓 tvPlayUrl:复制到剪贴板。
    var onPlayUrlTap: (() -> Void)?
    /// 简介展开 / 收起后通知控制器做一次动画布局。
    var onDescriptionToggle: (() -> Void)?

    private let stack = UIStackView()
    private let titleLabel = UILabel()
    private let headlineLabel = UILabel()
    private let actorLabel = UILabel()
    private let directorLabel = UILabel()
    private let playUrlLabel = UILabel()
    private let desLabel = UILabel()
    private var expanded = false
    /// 收起时简介显示几行。安卓给简介留的是固定高度,这里用行数近似。
    private let collapsedLines = 3

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        stack.axis = .vertical
        stack.spacing = 6
        stack.alignment = .fill
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        for l in [headlineLabel, actorLabel, directorLabel, playUrlLabel] {
            l.font = .systemFont(ofSize: 13)
            l.numberOfLines = 1
            l.lineBreakMode = .byTruncatingTail
        }
        // 播放地址很长,中间截断比尾部截断更看得出是哪个域名
        playUrlLabel.lineBreakMode = .byTruncatingMiddle
        playUrlLabel.isUserInteractionEnabled = true
        playUrlLabel.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handlePlayUrlTap)))
        desLabel.font = .systemFont(ofSize: 13)
        desLabel.numberOfLines = collapsedLines
        desLabel.isUserInteractionEnabled = true
        desLabel.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleDesTap)))
        [titleLabel, headlineLabel, actorLabel, directorLabel, playUrlLabel, desLabel]
            .forEach { stack.addArrangedSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 配置

    func configure(video: Movie.Video, vodInfo: VodInfo?, sourceName: String, playUrl: String) {
        let name = vodInfo?.name.isEmpty == false ? (vodInfo?.name ?? "") : video.name
        titleLabel.text = name
        let head = DetailSpec.headline(source: sourceName,
                                      year: vodInfo?.year ?? video.year,
                                      area: vodInfo?.area ?? video.area,
                                      type: vodInfo?.typeName ?? video.type)
        headlineLabel.isHidden = head.isEmpty
        if !head.isEmpty {
            let s = NSMutableAttributedString()
            for (i, f) in head.enumerated() {
                if i > 0 { s.append(NSAttributedString(string: "   ")) }
                s.append(Self.attr(f.label, f.value))
            }
            headlineLabel.attributedText = s
        }
        setRow(actorLabel, DetailSpec.actorLabel, vodInfo?.actor ?? video.actor)
        setRow(directorLabel, DetailSpec.directorLabel, vodInfo?.director ?? video.director)
        setPlayUrl(playUrl)

        // VodInfo.from 已经去过 HTML 标签;直接拿 video.des 的兜底路径这里再去一次。
        let raw = vodInfo?.des ?? video.des.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression)
        let des = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        desLabel.isHidden = des.isEmpty
        if !des.isEmpty {
            expanded = false
            desLabel.numberOfLines = collapsedLines
            desLabel.attributedText = Self.attr(DetailSpec.desLabel + "：", des)
        }
    }

    /// 只刷「播放地址」一行 —— 切集 / 倒序后地址会变,不必重建整个信息栏。
    func setPlayUrl(_ url: String) {
        setRow(playUrlLabel, DetailSpec.playUrlLabel, url)
    }
    /// 宽窄切换:横版右栏空间足,标题给大一号;竖版收窄,避免标题占掉两行。
    func setWide(_ wide: Bool) {
        titleLabel.font = .systemFont(ofSize: wide ? 20 : 17, weight: .bold)
        stack.spacing = wide ? 6 : 5
    }

    // MARK: 内部

    private func setRow(_ label: UILabel, _ key: String, _ value: String?) {
        guard let f = DetailSpec.field(key, value) else { label.isHidden = true; return }
        label.isHidden = false
        label.attributedText = Self.attr(f.label, f.value)
    }

    /// 「来源：」灰 + 值 亮白 的两段式富文本。label 需自带全角冒号(DetailSpec.field 已加)。
    private static func attr(_ label: String, _ value: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: label, attributes: [
            .foregroundColor: UIColor.white.withAlphaComponent(0.55)])
        s.append(NSAttributedString(string: value, attributes: [
            .foregroundColor: UIColor.white.withAlphaComponent(0.88)]))
        return s
    }

    @objc private func handlePlayUrlTap() { onPlayUrlTap?() }

    @objc private func handleDesTap() {
        onDescriptionToggle?()
    }
}

// MARK: - 一行四个影视仓彩色胶囊按钮(快速搜索 / 倒序 / 加入收藏 / 内容简介)

final class DetailActionBarView: UIView {
    enum Action { case quickSearch, sort, collect, synopsis }
    var onTap: ((Action) -> Void)?

    static let barHeight: CGFloat = 30
    private static let gap: CGFloat = 8
    private static let colors = ["1890FF", "90CA09", "1890FF", "90CA09"]

    private let buttons: [UIButton]
    private let actions: [Action] = [.quickSearch, .sort, .collect, .synopsis]

    override init(frame: CGRect) {
        buttons = (0..<4).map { i in
            let b = UIButton(type: .system)
            b.backgroundColor = UIColor(hex: DetailActionBarView.colors[i])
            b.setTitleColor(.white, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
            b.titleLabel?.adjustsFontSizeToFitWidth = true
            b.titleLabel?.minimumScaleFactor = 0.75
            b.layer.cornerRadius = DetailActionBarView.barHeight / 2
            b.clipsToBounds = true
            b.tag = i
            return b
        }
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.barHeight).isActive = true
        for b in buttons {
            addSubview(b)
            b.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let n = CGFloat(buttons.count)
        let avail = bounds.width - Self.gap * (n - 1)
        guard avail > 0 else { return }
        let w = min(92, floor(avail / n))
        var x: CGFloat = 0
        for b in buttons {
            b.frame = CGRect(x: x, y: 0, width: w, height: bounds.height)
            b.layer.cornerRadius = bounds.height / 2
            x += w + Self.gap
        }
    }

    func configure(sortTitle: String, collectTitle: String) {
        buttons[0].setTitle("快速搜索", for: .normal)
        buttons[1].setTitle(sortTitle, for: .normal)
        buttons[2].setTitle(collectTitle, for: .normal)
        buttons[3].setTitle("内容简介", for: .normal)
    }

    @objc private func handleTap(_ sender: UIButton) {
        guard actions.indices.contains(sender.tag) else { return }
        onTap?(actions[sender.tag])
    }
}

// MARK: - 线路(flag)标签条（深灰圆角框 + 选中底部 #1890FF 短蓝线）

final class FlagSelectorView: UIView {
    var onSelect: ((Int) -> Void)?
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 36).isActive = true
        scroll.showsHorizontalScrollIndicator = false
        addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .fill
        scroll.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 2),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -2),
            stack.heightAnchor.constraint(equalTo: scroll.heightAnchor, constant: -4),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setFlags(_ flags: [String], selected: String) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, f) in flags.enumerated() {
            let item = FlagItemView(title: f, selected: f == selected)
            item.onTap = { [weak self] in self?.onSelect?(i) }
            stack.addArrangedSubview(item)
        }
    }
}

/// 影视仓线路/分组胶囊：#1C1C1E 圆角深灰底 + 居中白字 + 选中态底部 #1890FF 蓝色短横线。
final class FlagItemView: UIControl {
    var onTap: (() -> Void)?
    private let label = UILabel()
    private let underline = UIView()

    init(title: String, selected: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor(hex: "1C1C1E")
        layer.cornerRadius = 6
        clipsToBounds = true

        let font = UIFont.systemFont(ofSize: 13, weight: selected ? .semibold : .regular)
        label.font = font
        label.text = title
        label.textColor = selected ? .white : UIColor.white.withAlphaComponent(0.75)
        label.textAlignment = .center
        addSubview(label)

        underline.backgroundColor = UIColor(hex: "1890FF")
        underline.isHidden = !selected
        underline.layer.cornerRadius = 1.5
        addSubview(underline)

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        let w = max(52, (title as NSString).size(withAttributes: [.font: font]).width + 20)
        widthAnchor.constraint(equalToConstant: w).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 4))
        let lineW = max(18, bounds.width * 0.55)
        underline.frame = CGRect(x: (bounds.width - lineW) / 2, y: bounds.height - 4, width: lineW, height: 2.5)
    }

    @objc private func handleTap() { onTap?() }
}

// MARK: - 剧集区(分组胶囊条 + 剧集网格)

/// 列数和分组容量都按**自己的实际宽度**算(老实现用 UIScreen.main.bounds.width,
/// iPad 分屏 / 横竖屏切换时全算错),规则集中在 DetailSpec 里,四端一致。
final class EpisodeBoxView: UIView {
    var onSelect: ((Int) -> Void)?
    var selectedIndex = 0

    static let itemHeight: CGFloat = 36
    static let gap: CGFloat = 6
    static let groupBarHeight: CGFloat = 32
    static let side: CGFloat = 16

    private let groupScroll = UIScrollView()
    private let groupStack = UIStackView()
    private let cv: UICollectionView
    private var groupHeight: NSLayoutConstraint!

    private var episodes: [VodInfo.Episode] = []
    private var reversed = false
    private var currentGroup = 0
    private var columns = 6
    private var groupSize = 40
    private var lastLaidOutWidth: CGFloat = 0

    override init(frame: CGRect) {
        let lay = EpisodeLeftAlignedFlowLayout()
        lay.scrollDirection = .vertical
        lay.minimumInteritemSpacing = EpisodeBoxView.gap
        lay.minimumLineSpacing = EpisodeBoxView.gap
        lay.sectionInset = UIEdgeInsets(top: 0, left: EpisodeBoxView.side,
                                        bottom: 16, right: EpisodeBoxView.side)
        lay.itemSize = CGSize(width: 80, height: EpisodeBoxView.itemHeight)
        cv = UICollectionView(frame: .zero, collectionViewLayout: lay)
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        groupScroll.showsHorizontalScrollIndicator = false
        addSubview(groupScroll)
        groupScroll.translatesAutoresizingMaskIntoConstraints = false
        groupStack.axis = .horizontal
        groupStack.spacing = 8
        groupStack.alignment = .center
        groupScroll.addSubview(groupStack)
        groupStack.translatesAutoresizingMaskIntoConstraints = false

        cv.backgroundColor = .clear
        cv.isScrollEnabled = true           // 剧集列表独立上下滚动，顶部播放器/详情/线路/分组条固定不动
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = false
        cv.contentInsetAdjustmentBehavior = .never
        cv.register(EpCell.self, forCellWithReuseIdentifier: "e")
        cv.delegate = self
        cv.dataSource = self
        addSubview(cv)
        cv.translatesAutoresizingMaskIntoConstraints = false

        groupHeight = groupScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            groupScroll.topAnchor.constraint(equalTo: topAnchor),
            groupScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            groupScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            groupHeight,
            groupStack.topAnchor.constraint(equalTo: groupScroll.topAnchor, constant: 2),
            groupStack.leadingAnchor.constraint(equalTo: groupScroll.leadingAnchor,
                                                constant: Self.side),
            groupStack.trailingAnchor.constraint(equalTo: groupScroll.trailingAnchor,
                                                 constant: -Self.side),
            groupStack.bottomAnchor.constraint(equalTo: groupScroll.bottomAnchor, constant: -2),
            cv.topAnchor.constraint(equalTo: groupScroll.bottomAnchor, constant: 6),
            cv.leadingAnchor.constraint(equalTo: leadingAnchor),
            cv.trailingAnchor.constraint(equalTo: trailingAnchor),
            cv.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 数据

    func setEpisodes(_ eps: [VodInfo.Episode], selectedIndex: Int,
                     keepGroup: Bool = false, reversed: Bool = false) {
        episodes = eps
        self.selectedIndex = selectedIndex
        self.reversed = reversed
        isHidden = eps.isEmpty
        let w = bounds.width > 0 ? bounds.width : lastLaidOutWidth
        recomputeMetrics(width: w)
        if !keepGroup, groupSize > 0, !eps.isEmpty {
            currentGroup = min(max(0, selectedIndex), eps.count - 1) / groupSize
        }
        currentGroup = min(currentGroup, max(0, groupCount() - 1))
        buildGroups()
        if w > 0 { updateItemSize(width: w) }
        cv.reloadData()
        updateGridHeight()
    }

    // MARK: 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        // 宽度没变就别重算:itemSize 赋值会 invalidateLayout,无条件重算会来回抖
        guard w > 0, abs(w - lastLaidOutWidth) > 0.5 else { return }
        lastLaidOutWidth = w
        let oldColumns = columns
        let oldGroupSize = groupSize
        recomputeMetrics(width: w)
        if columns != oldColumns || groupSize != oldGroupSize {
            if groupSize > 0, !episodes.isEmpty {
                currentGroup = min(max(0, selectedIndex), episodes.count - 1) / groupSize
            }
            currentGroup = min(currentGroup, max(0, groupCount() - 1))
            buildGroups()
        }
        updateItemSize(width: w)
        cv.reloadData()
        updateGridHeight()
    }

    private func recomputeMetrics(width: CGFloat) {
        let avail = max(0, width - Self.side * 2)
        // 对齐影视仓横屏 6 列选集 + 40 集分组
        columns = avail >= 520 ? 6 : DetailSpec.episodeColumns(availableWidth: avail)
        groupSize = episodes.count > 40 ? 40 : DetailSpec.groupSize(count: episodes.count, columns: columns)
    }

    private func updateItemSize(width: CGFloat) {
        guard let lay = cv.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let cols = CGFloat(max(1, columns))
        let inner = width - Self.side * 2 - (cols - 1) * Self.gap
        let itemW = max(40, floor(inner / cols))
        let size = CGSize(width: itemW, height: Self.itemHeight)
        guard abs(lay.itemSize.width - size.width) > 0.5
                || abs(lay.itemSize.height - size.height) > 0.5 else { return }
        lay.itemSize = size
    }

    private func updateGridHeight() {
        // 剧集网格已改为独立上下滚动并铺满底部剩余高度，无需动态撑高外层容器
    }

    // MARK: 分组

    private func groupCount() -> Int {
        guard groupSize > 0, !episodes.isEmpty else { return 0 }
        return (episodes.count + groupSize - 1) / groupSize
    }

    private func currentEpisodes() -> [VodInfo.Episode] {
        guard groupSize > 0 else { return episodes }
        let s = currentGroup * groupSize
        guard s >= 0, s < episodes.count else { return [] }
        return Array(episodes[s..<min(s + groupSize, episodes.count)])
    }

    private func buildGroups() {
        groupStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let titles = DetailSpec.groupTitles(count: episodes.count,
                                            groupSize: groupSize, reversed: reversed)
        let show = DetailSpec.shouldShowGroups(count: episodes.count, groupSize: groupSize)
            && titles.count > 1
        groupScroll.isHidden = !show
        let h: CGFloat = show ? Self.groupBarHeight : 0
        if abs(groupHeight.constant - h) > 0.5 { groupHeight.constant = h }
        guard show else { return }
        for (i, t) in titles.enumerated() {
            let sel = i == currentGroup
            let item = FlagItemView(title: t, selected: sel)
            item.heightAnchor.constraint(equalToConstant: 30).isActive = true
            item.onTap = { [weak self] in
                guard let self, i != self.currentGroup else { return }
                self.currentGroup = i
                self.buildGroups()
                self.cv.reloadData()
                self.cv.setContentOffset(.zero, animated: false)
            }
            groupStack.addArrangedSubview(item)
        }
    }

    @objc private func handleGroup(_ sender: UIButton) {
        guard sender.tag != currentGroup else { return }
        currentGroup = sender.tag
        buildGroups()
        cv.reloadData()
        updateGridHeight()
    }
}

extension EpisodeBoxView: UICollectionViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        currentEpisodes().count
    }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "e", for: i) as! EpCell
        let eps = currentEpisodes()
        guard i.item < eps.count else { return cell }
        cell.configure(eps[i.item].name, selected: absoluteIndex(i.item) == selectedIndex)
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        onSelect?(absoluteIndex(i.item))
    }
    func collectionView(_ cv: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let eps = currentEpisodes()
        let avail = max(120, cv.bounds.width - Self.side * 2)
        let cols = CGFloat(max(1, columns))
        let baseW = max(56, floor((avail - (cols - 1) * Self.gap) / cols))
        let halfW = max(baseW, floor((avail - Self.gap) / 2))
        guard indexPath.item < eps.count else {
            return CGSize(width: baseW, height: Self.itemHeight)
        }
        let name = eps[indexPath.item].name
        let textW = ceil((name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 12.5, weight: .semibold)]).width)
        let neededW = textW + 22
        // 短剧集名保持 6 列整齐基准宽；较长剧集名自然扩宽，超过半屏时上限为半屏宽（一行 2 格）并触发跑马灯
        let itemW = min(halfW, max(baseW, neededW))
        return CGSize(width: itemW, height: Self.itemHeight)
    }
    /// 分组内下标 → 整个剧集列表里的下标。
    private func absoluteIndex(_ item: Int) -> Int { currentGroup * groupSize + item }
}

/// 画质选择条（对齐影视仓详情页：左侧白字「画质」+ 横向滚动圆角深灰按钮，选中青色文字 #02F8E1）。
private final class QualityBarView: UIView {
    var onSelect: ((Int) -> Void)?

    private let titleLabel = UILabel()
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 36).isActive = true

        titleLabel.text = "画质"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setQualities(_ names: [String], selectedIndex: Int) {
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let valid = names.filter { !$0.isEmpty }
        isHidden = valid.count < 2
        guard !isHidden else { return }

        for (idx, name) in names.enumerated() {
            let btn = UIButton(type: .system)
            btn.tag = idx
            btn.setTitle(name, for: .normal)
            let isSel = idx == selectedIndex
            btn.setTitleColor(isSel ? UIColor(hex: DetailSpec.episodeSelectedHex) : UIColor.white.withAlphaComponent(0.9), for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: isSel ? .semibold : .regular)
            btn.backgroundColor = UIColor(hex: "1C1C1E")
            btn.layer.cornerRadius = 6
            btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
            btn.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }
    }

    @objc private func tapped(_ sender: UIButton) {
        onSelect?(sender.tag)
    }
}

/// 左对齐流式布局：当同一行存在不同宽度（或仅 1 个半屏宽长名称剧集）时，保证左侧对齐不漂浮居中。
private final class EpisodeLeftAlignedFlowLayout: UICollectionViewFlowLayout {
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let attrs = super.layoutAttributesForElements(in: rect) else { return nil }
        let copied = attrs.map { $0.copy() as! UICollectionViewLayoutAttributes }
        var leftMargin = sectionInset.left
        var maxY: CGFloat = -1
        for attr in copied where attr.representedElementCategory == .cell {
            if attr.frame.origin.y >= maxY {
                leftMargin = sectionInset.left
            }
            attr.frame.origin.x = leftMargin
            leftMargin += attr.frame.width + minimumInteritemSpacing
            maxY = max(attr.frame.maxY, maxY)
        }
        return copied
    }
}

/// 剧集格子。选中态变青色文字(#02F8E1)+白色描边；超长文本在选中态自动开启慢速向左无缝跑马灯（对齐影视仓）。
private final class EpCell: UICollectionViewCell {
    private let clipView = UIView()
    private let trackView = UIView()
    private let lbl1 = UILabel()
    private let lbl2 = UILabel()
    private var currentName = ""
    private var isCellSelected = false
    private let marqueeGap: CGFloat = 36

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipView.clipsToBounds = true
        contentView.addSubview(clipView)
        clipView.addSubview(trackView)
        for lbl in [lbl1, lbl2] {
            lbl.font = .systemFont(ofSize: 12.5)
            lbl.lineBreakMode = .byTruncatingTail
            lbl.numberOfLines = 1
            trackView.addSubview(lbl)
        }
        lbl2.isHidden = true
        contentView.backgroundColor = UIColor(hex: "1C1C1E")
        contentView.layer.cornerRadius = 6
        contentView.layer.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopMarquee()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let padX: CGFloat = 10
        clipView.frame = CGRect(x: padX, y: 0, width: max(0, contentView.bounds.width - padX * 2), height: contentView.bounds.height)
        updateMarqueeLayout()
    }

    func configure(_ name: String, selected: Bool) {
        currentName = name
        isCellSelected = selected
        let color = selected ? UIColor(hex: DetailSpec.episodeSelectedHex) : UIColor.white.withAlphaComponent(0.88)
        let font = UIFont.systemFont(ofSize: 12.5, weight: selected ? .semibold : .regular)
        for lbl in [lbl1, lbl2] {
            lbl.text = name
            lbl.textColor = color
            lbl.font = font
        }
        contentView.layer.borderWidth = selected ? 1.5 : 0
        contentView.layer.borderColor = selected ? UIColor.white.cgColor : UIColor.clear.cgColor
        setNeedsLayout()
        layoutIfNeeded()
    }

    private func stopMarquee() {
        trackView.layer.removeAnimation(forKey: "tvbox_marquee")
        trackView.transform = .identity
    }

    private func updateMarqueeLayout() {
        stopMarquee()
        let clipW = clipView.bounds.width
        let clipH = clipView.bounds.height
        guard clipW > 0, clipH > 0 else { return }

        let font = lbl1.font ?? .systemFont(ofSize: 12.5)
        let textW = ceil((currentName as NSString).size(withAttributes: [.font: font]).width)
        if isCellSelected && textW > clipW + 2 {
            // 选中且超出宽度：慢速向左无缝跑马灯（约 28pt/s，对齐影视仓）
            lbl1.textAlignment = .left
            lbl2.textAlignment = .left
            lbl2.isHidden = false
            let distance = textW + marqueeGap
            trackView.frame = CGRect(x: 0, y: 0, width: distance + textW, height: clipH)
            lbl1.frame = CGRect(x: 0, y: 0, width: textW, height: clipH)
            lbl2.frame = CGRect(x: distance, y: 0, width: textW, height: clipH)

            let anim = CABasicAnimation(keyPath: "transform.translation.x")
            anim.fromValue = 0
            anim.toValue = -distance
            anim.duration = max(4.0, Double(distance / 28.0))
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .linear)
            anim.isRemovedOnCompletion = false
            trackView.layer.add(anim, forKey: "tvbox_marquee")
        } else {
            lbl1.textAlignment = .center
            lbl2.isHidden = true
            trackView.frame = CGRect(x: 0, y: 0, width: clipW, height: clipH)
            lbl1.frame = trackView.bounds
        }
    }
}

// MARK: - 快速搜索面板

/// 详情页「快速搜索」:拿当前片名去其它源搜同名影片,选一条直接跳那一源的详情。
/// 对齐安卓 `DetailActivity.quickSearch`:结果里滤掉当前这条(同源 + 同 id)。
final class QuickSearchViewController: UIViewController {
    var onPick: ((Movie.Video) -> Void)?

    private let keyword: String
    private let excludeId: String
    private let excludeSourceKey: String
    private let sourceKeys: [String]?

    private let titleLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let table = UITableView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let emptyLabel = UILabel()
    private var results: [Movie.Video] = []
    private var searchTask: Task<Void, Never>?
    private var finished = false

    init(keyword: String, excludeId: String, excludeSourceKey: String, sourceKeys: [String]?) {
        self.keyword = keyword
        self.excludeId = excludeId
        self.excludeSourceKey = excludeSourceKey
        self.sourceKeys = sourceKeys
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { searchTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0f0f1a")
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.text = DetailSpec.quickSearchCountText(keyword: keyword, count: 0,
                                                          finished: false)
        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.tintColor = .lightGray
        closeBtn.addTarget(self, action: #selector(closePanel), for: .touchUpInside)
        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.textColor = .gray
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = 62
        table.dataSource = self
        table.delegate = self
        table.register(QuickSearchCell.self, forCellReuseIdentifier: "q")

        for v in [titleLabel, closeBtn, table, spinner, emptyLabel] {
            view.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: g.topAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -14),
            closeBtn.widthAnchor.constraint(equalToConstant: 32),
            closeBtn.heightAnchor.constraint(equalToConstant: 32),
            table.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.topAnchor.constraint(equalTo: table.topAnchor, constant: 40),
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: table.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
        startSearch()
    }

    private func startSearch() {
        spinner.startAnimating()
        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stream = await SourceService.shared.searchAllStream(keyword: self.keyword,
                                                                   sourceKeys: self.sourceKeys)
            for await videos in stream {
                guard !Task.isCancelled else { break }
                // 安卓 quickSearch 也会把「当前这条」从结果里去掉(同源 + 同 id)
                let fresh = videos.filter {
                    !($0.id == self.excludeId && $0.sourceKey == self.excludeSourceKey)
                }
                guard !fresh.isEmpty else { continue }
                self.results.append(contentsOf: fresh)
                self.refresh()
            }
            guard !Task.isCancelled else { return }
            self.finished = true
            self.spinner.stopAnimating()
            self.refresh()
        }
    }

    private func refresh() {
        titleLabel.text = DetailSpec.quickSearchCountText(keyword: keyword,
                                                          count: results.count,
                                                          finished: finished)
        table.reloadData()
        emptyLabel.text = DetailSpec.quickSearchEmpty
        emptyLabel.isHidden = !(results.isEmpty && finished)
    }

    @objc private func closePanel() {
        searchTask?.cancel()
        dismiss(animated: true)
    }
}

extension QuickSearchViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { results.count }
    func tableView(_ t: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let cell = t.dequeueReusableCell(withIdentifier: "q", for: i) as! QuickSearchCell
        cell.configure(results[i.row])
        return cell
    }
    func tableView(_ t: UITableView, didSelectRowAt i: IndexPath) {
        t.deselectRow(at: i, animated: true)
        guard i.row < results.count else { return }
        searchTask?.cancel()
        onPick?(results[i.row])
    }
}

private final class QuickSearchCell: UITableViewCell {
    private let nameLabel = UILabel()
    private let noteLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        nameLabel.font = .systemFont(ofSize: 15)
        nameLabel.textColor = .white
        nameLabel.numberOfLines = 1
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textColor = .gray
        noteLabel.numberOfLines = 1
        for v in [nameLabel, noteLabel] {
            contentView.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            noteLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 4),
            noteLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ v: Movie.Video) {
        nameLabel.text = v.name
        let src = SourceNameCache.shared.get(v.sourceKey) ?? v.sourceKey
        let extra = v.note.isEmpty ? v.year : v.note
        noteLabel.text = DetailSpec.quickSearchNote(source: src, note: extra)
    }
}
