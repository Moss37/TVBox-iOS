import AppKit

/// 视频详情页(横版,对齐安卓 TVBox `activity_detail.xml` + `DetailActivity`):
/// 上半部分左边 16:9 内嵌播放器、右边信息栏(标题 / 来源·年份·地区·类型 / 演员 / 导演 /
/// 播放地址 / 内容简介);紧接一行彩色按钮(全屏 / 快速搜索 / 倒序 / 加入收藏,外加「下载」);
/// 下半部分是线路(flag)标签条、剧集分组胶囊条、剧集网格。
/// 容器窄于 `DetailSpec.wideMinWidth` 时自动回退成「播放器在上、信息栏在下」的竖版堆叠。
///
/// 布局全程手动摆帧(flipped documentView + `layoutContent()`),不与 AutoLayout 混用:
/// 老实现给 `episodeScroll` 加了宽高约束又在 `viewDidLayout` 里改它的 frame,还要回读
/// `collectionViewContentSize` 反推高度,很容易在 Layout Window pass 里自激。
final class DetailViewController: NSViewController {

    // MARK: - 数据

    private let video: Movie.Video
    private var info: VodInfo?
    private var selectedFlag = ""
    private var selectedEpisode = 0
    /// 续播秒数:恢复历史时置为上次进度,播放中由 `onTimeUpdate` 持续刷新,离页时随历史写回。
    private var resumeSec: Double = 0
    private var isCollected = false
    /// 剧集是否已反排(「倒序」按钮,安卓 `tvSort`)。
    private var isReversed = false
    /// 起播过一次之后为 true:「全屏」据此决定是先起播还是直接开全屏窗口。
    private var hasStartedPlayback = false
    /// 还没起播就点了「全屏」:等引擎首帧就绪再开全屏窗口。
    private var wantsFullscreenOnReady = false
    /// 剧集分组:当前组下标 + 按容器宽度算出来的列数/每组容量(规则在 DetailSpec,四端一致)。
    private var currentGroup = 0
    private var columns = 4
    private var groupSize = 30
    /// 上次布局用的宽度:只有窗口缩放才需要重算列数/分组,否则每个 layout pass 都白重建一遍。
    private var lastLaidOutWidth: CGFloat = 0
    private var toastToken = 0

    private var engine: MacPlaybackEngine?
    private var controls: MacPlayerControlsView?
    private var playerLoadTask: Task<Void, Never>?

    // MARK: - 视图

    private let scrollView = NSScrollView()
    private let content = MacDetailFlippedView()
    private let playerContainer = NSView()
    private let coverImageView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let infoPanel = MacDetailInfoPanel()
    private let actionBar = MacDetailActionBar()
    private let flagBar = MacDetailChipBar(style: .underline)
    private let groupBar = MacDetailChipBar(style: .pill)
    private let episodeScroll = NSScrollView()
    private let episodeCollection = NSCollectionView()
    /// 轻量吐司:Mac 端没有 toast,`showMessage` 是模态 NSAlert,拿来提示「已复制」太重。
    private let toastLabel = NSTextField(labelWithString: "")

    /// 摆帧用到的固定尺寸,集中放一处便于对齐四端。
    private enum M {
        static let side: CGFloat = 16
        static let top: CGFloat = 16
        static let bottom: CGFloat = 40
        static let rowGap: CGFloat = 12
        static let colGap: CGFloat = 16
        static let actionH: CGFloat = 34
        static let epH: CGFloat = 34
        static let epGap: CGFloat = 8
    }

    // MARK: - 生命周期

    init(video: Movie.Video) {
        self.video = video
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        setupScroll()
        setupPlayer()
        setupInfo()
        setupActionBar()
        setupEpisodes()
        setupToast()
        loadDetail()
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
    }
    /// 切 Tab 走的是 `RootViewController.setContent`,它只停 LiveViewController 的引擎;
    /// 详情页自己在这里停,否则离页后音频还在后台响(老实现只有点「返回」才停)。
    override func viewWillDisappear() {
        super.viewWillDisappear()
        if engine != nil { stopPlaybackIfNeeded() } else { saveHistory() }
    }

    // MARK: - 搭视图

    private func setupScroll() {
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        scrollView.documentView = content
        view.addSubview(scrollView)
    }

    private func setupPlayer() {
        playerContainer.wantsLayer = true
        playerContainer.layer?.backgroundColor = NSColor.black.cgColor
        playerContainer.layer?.cornerRadius = 8
        playerContainer.layer?.masksToBounds = true
        content.addSubview(playerContainer)

        coverImageView.imageScaling = .scaleProportionallyUpOrDown
        coverImageView.wantsLayer = true
        coverImageView.autoresizingMask = [.width, .height]
        playerContainer.addSubview(coverImageView)
        coverImageView.loadImage(url: video.pic, placeholder: nil)

        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isIndeterminate = true
        spinner.isHidden = true
        playerContainer.addSubview(spinner)
    }

    private func setupInfo() {
        infoPanel.setTitle(video.name)
        infoPanel.onPlayUrlTap = { [weak self] in self?.copyPlayUrl() }
        infoPanel.onDescriptionToggle = { [weak self] in
            // 简介展开/收起只改信息栏高度,重排一遍即可(列数/分组跟宽度有关,不用动)
            self?.view.needsLayout = true
        }
        content.addSubview(infoPanel)
    }
    private func setupActionBar() {
        actionBar.onPrimary = { [weak self] in self?.tapPrimary() }
        actionBar.onQuickSearch = { [weak self] in self?.presentQuickSearch() }
        actionBar.onSort = { [weak self] in self?.toggleSort() }
        actionBar.onCollect = { [weak self] in self?.toggleCollect() }
        actionBar.onDownload = { [weak self] in self?.downloadAction() }
        content.addSubview(actionBar)
        updateActionBar()

        flagBar.onSelect = { [weak self] idx in self?.selectFlag(idx) }
        flagBar.isHidden = true
        content.addSubview(flagBar)

        groupBar.onSelect = { [weak self] idx in self?.selectGroup(idx) }
        groupBar.isHidden = true
        content.addSubview(groupBar)
    }

    private func setupEpisodes() {
        let lay = NSCollectionViewFlowLayout()
        lay.minimumInteritemSpacing = M.epGap
        lay.minimumLineSpacing = M.epGap
        lay.itemSize = NSSize(width: 80, height: M.epH)
        episodeCollection.collectionViewLayout = lay
        episodeCollection.dataSource = self
        episodeCollection.delegate = self
        episodeCollection.isSelectable = true
        episodeCollection.backgroundColors = [.clear]
        episodeCollection.register(EpisodeCollectionViewItem.self,
                                   forItemWithIdentifier: NSUserInterfaceItemIdentifier("Episode"))

        // 剧集网格整体跟着页面一起纵向滚,自己不再滚(高度按行数算满),
        // 免得出现「滚动区里套滚动区」这种鼠标滚轮抢事件的情况。
        episodeScroll.drawsBackground = false
        episodeScroll.borderType = .noBorder
        episodeScroll.hasVerticalScroller = false
        episodeScroll.hasHorizontalScroller = false
        episodeScroll.documentView = episodeCollection
        content.addSubview(episodeScroll)
    }

    private func setupToast() {
        toastLabel.alignment = .center
        toastLabel.font = .systemFont(ofSize: 12)
        toastLabel.textColor = .white
        toastLabel.wantsLayer = true
        toastLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        toastLabel.layer?.cornerRadius = 6
        toastLabel.layer?.masksToBounds = true
        toastLabel.isHidden = true
        view.addSubview(toastLabel)
    }
    // MARK: - 摆帧

    override func viewDidLayout() {
        super.viewDidLayout()
        setFrame(scrollView, view.bounds)
        let W = view.bounds.width
        // 列数 / 每组容量只跟宽度有关。这里绝不能置 needsLayout,
        // 否则每个 Layout Window pass 都被重新置脏 → 无限循环 → AppKit 崩溃。
        if abs(W - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = W
            rebuildGroupBar(keepGroup: true)
        }
        layoutContent()
        layoutPlayerControls()
        layoutToast()
    }

    /// 全手工摆帧:所有写入都先做变化判定,保证一次布局后收敛。
    private func layoutContent() {
        let W = view.bounds.width
        guard W > 1 else { return }
        let avail = max(120, W - M.side * 2)
        let wide = DetailSpec.isWide(W)
        infoPanel.setWide(wide)

        var y = M.top
        let playerW = wide ? DetailSpec.playerWidth(containerWidth: W) : avail
        let playerH = (playerW * 9 / 16).rounded()
        setFrame(playerContainer, NSRect(x: M.side, y: y, width: playerW, height: playerH))
        // 封面/引擎视图都靠 autoresizingMask 跟着容器走,但初始 frame 是 0,得先摆一次
        setFrame(coverImageView, NSRect(x: 0, y: 0, width: playerW, height: playerH))
        setFrame(spinner, NSRect(x: (playerW - 32) / 2, y: (playerH - 32) / 2, width: 32, height: 32))

        if wide {
            // 宽容器:播放器在左、信息栏在右,整块高度取两者较高的那个
            let infoW = max(160, avail - playerW - M.colGap)
            let infoH = infoPanel.layoutRows(width: infoW)
            setFrame(infoPanel, NSRect(x: M.side + playerW + M.colGap, y: y, width: infoW, height: infoH))
            y += max(playerH, infoH)
        } else {
            // 窄容器(比如把窗口拖到很窄):回退成竖版堆叠
            y += playerH + M.rowGap
            let infoH = infoPanel.layoutRows(width: avail)
            setFrame(infoPanel, NSRect(x: M.side, y: y, width: avail, height: infoH))
            y += infoH
        }

        y += M.rowGap
        setFrame(actionBar, NSRect(x: M.side, y: y, width: avail, height: M.actionH))
        y += M.actionH
        if !flagBar.isHidden {
            y += M.rowGap
            let h = flagBar.layoutChips(width: avail)
            setFrame(flagBar, NSRect(x: M.side, y: y, width: avail, height: h))
            y += h
        }
        if !groupBar.isHidden {
            y += M.rowGap
            let h = groupBar.layoutChips(width: avail)
            setFrame(groupBar, NSRect(x: M.side, y: y, width: avail, height: h))
            y += h
        }

        y += M.rowGap
        y += layoutEpisodeGrid(x: M.side, y: y, width: avail)

        setFrame(content, NSRect(x: 0, y: 0, width: W, height: max(y + M.bottom, view.bounds.height)))
    }

    /// 返回剧集网格占的高度。行数/格宽自己算,不回读 `collectionViewContentSize`
    /// —— 布局途中回读会顺带触发一次 collection 布局,和外层互相置脏。
    private func layoutEpisodeGrid(x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let count = currentEpisodes().count
        guard count > 0 else {
            setFrame(episodeScroll, NSRect(x: x, y: y, width: width, height: 0))
            return 0
        }
        let cols = max(1, columns)
        let itemW = floor((width - CGFloat(cols - 1) * M.epGap) / CGFloat(cols))
        let rows = Int(ceil(Double(count) / Double(cols)))
        let h = CGFloat(rows) * M.epH + CGFloat(max(0, rows - 1)) * M.epGap
        // itemSize 的 setter 自己会 invalidate,所以只在真变了的时候写
        if let lay = episodeCollection.collectionViewLayout as? NSCollectionViewFlowLayout,
           abs(lay.itemSize.width - itemW) > 0.5 || abs(lay.itemSize.height - M.epH) > 0.5 {
            lay.itemSize = NSSize(width: itemW, height: M.epH)
        }
        setFrame(episodeScroll, NSRect(x: x, y: y, width: width, height: h))
        setFrame(episodeCollection, NSRect(x: 0, y: 0, width: width, height: h))
        return h
    }

    private func layoutPlayerControls() {
        guard let controls else { return }
        setFrame(controls, NSRect(x: 0, y: 0, width: playerContainer.bounds.width,
                                  height: playerContainer.bounds.height))
        ensureControlsOnTop()
    }
    /// 退出全屏时 `PlaybackWindowController.restoreToOrigin()` 会把引擎视图重新
    /// addSubview 回来,那会落到最上层盖住控制条(点不到、也看不见),所以布局时校正一次层级。
    private func ensureControlsOnTop() {
        guard let controls, controls.superview === playerContainer else { return }
        guard playerContainer.subviews.last !== controls else { return }
        controls.removeFromSuperview()
        playerContainer.addSubview(controls)
    }

    private func layoutToast() {
        guard !toastLabel.isHidden else { return }
        let w = min(460, max(180, view.bounds.width - 80))
        setFrame(toastLabel, NSRect(x: ((view.bounds.width - w) / 2).rounded(), y: 28, width: w, height: 24))
    }

    /// frame 只在真变了的时候写,避免把每个 Layout Window pass 都置脏。
    private func setFrame(_ v: NSView, _ f: NSRect) {
        let old = v.frame
        guard abs(old.origin.x - f.origin.x) > 0.5 || abs(old.origin.y - f.origin.y) > 0.5
            || abs(old.width - f.width) > 0.5 || abs(old.height - f.height) > 0.5 else { return }
        v.frame = f
    }

    // MARK: - 取详情

    private func loadDetail() {
        spinner.isHidden = false
        spinner.startAnimation(nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let bean = self.resolveBean() else {
                self.spinner.stopAnimation(nil)
                self.spinner.isHidden = true
                self.showMessage("找不到数据源")
                return
            }
            let detail = try? await SourceService.shared.getDetail(bean, vodId: self.video.id)
            self.spinner.stopAnimation(nil)
            self.spinner.isHidden = true
            guard let detail else {
                self.showMessage("获取详情失败")
                return
            }
            self.info = detail
            self.isReversed = detail.reverseSort
            self.selectedFlag = detail.playFlag.isEmpty ? (detail.playFlags.first ?? "") : detail.playFlag
            self.info?.playFlag = self.selectedFlag
            self.selectedEpisode = max(0, detail.playIndex)
            self.renderDetail()
            await self.restoreHistory()
            await self.refreshCollectState()
        }
    }

    /// 解析条目所属数据源:优先条目自带 sourceKey,兜底当前首页源(对齐 iOS/tvOS)。
    private func resolveBean() -> SourceBean? {
        ApiConfig.shared.getSource(key: video.sourceKey) ?? ApiConfig.shared.homeSourceBean
    }
    /// 详情到手后刷整页:信息栏 / 线路条 / 分组条 / 剧集网格 / 按钮标题。
    private func renderDetail() {
        guard let info else { return }
        infoPanel.configure(video: video, vodInfo: info,
                            sourceName: sourceName(for: video.sourceKey),
                            playUrl: currentEpisodeURL())
        // 只有一条线路就没必要占一行(安卓也是 flags.size() > 1 才显示)
        flagBar.isHidden = info.playFlags.count <= 1
        if !flagBar.isHidden {
            flagBar.setItems(info.playFlags,
                             selectedIndex: info.playFlags.firstIndex(of: selectedFlag) ?? 0)
        }
        refreshEpisodes(keepGroup: false)
        updateActionBar()
        if !info.msg.isEmpty { showToast(info.msg) }
    }

    private func sourceName(for key: String) -> String {
        guard !key.isEmpty else { return "" }
        if let n = SourceNameCache.shared.get(key), !n.isEmpty { return n }
        if key.hasPrefix("csp_") {
            let s = String(key.dropFirst(4))
            if let i = s.firstIndex(of: ".") { return String(s[..<i]) }
            return s
        }
        return key
    }

    /// 重算列数 / 每组容量 / 分组标签,并刷新网格数据源。
    /// `keepGroup` = 停在当前组(窗口缩放时用),false 则跳到选中集所在的那一组。
    private func rebuildGroupBar(keepGroup: Bool) {
        let count = info?.currentEpisodes.count ?? 0
        let avail = max(120, view.bounds.width - M.side * 2)
        columns = DetailSpec.episodeColumns(availableWidth: avail)
        groupSize = DetailSpec.groupSize(count: count, columns: columns)
        let show = DetailSpec.shouldShowGroups(count: count, groupSize: groupSize)
        groupBar.isHidden = !show
        if show {
            let titles = DetailSpec.groupTitles(count: count, groupSize: groupSize, reversed: isReversed)
            let want = keepGroup ? currentGroup : selectedEpisode / max(1, groupSize)
            currentGroup = min(max(0, want), max(0, titles.count - 1))
            groupBar.setItems(titles, selectedIndex: currentGroup)
        } else {
            currentGroup = 0
        }
        episodeCollection.reloadData()
    }

    /// 剧集内容变了(切线路 / 倒序 / 恢复历史)之后重排一遍。宽度没变,
    /// 所以不动 `lastLaidOutWidth`,免得下一个 pass 又白重建一次分组。
    private func refreshEpisodes(keepGroup: Bool) {
        rebuildGroupBar(keepGroup: keepGroup)
        view.needsLayout = true
    }
    /// 当前分组内的剧集(不分组时就是全部)。
    private func currentEpisodes() -> [VodInfo.Episode] {
        let all = info?.currentEpisodes ?? []
        guard !groupBar.isHidden, groupSize > 0 else { return all }
        let start = currentGroup * groupSize
        guard start < all.count else { return [] }
        return Array(all[start..<min(start + groupSize, all.count)])
    }

    /// 格子下标 → 全局集数下标。
    private func absoluteIndex(_ item: Int) -> Int {
        groupBar.isHidden ? item : currentGroup * groupSize + item
    }

    private func currentEpisodeURL() -> String {
        let eps = info?.currentEpisodes ?? []
        guard selectedEpisode >= 0, selectedEpisode < eps.count else { return "" }
        return eps[selectedEpisode].url
    }

    private func updateActionBar() {
        actionBar.configure(primaryTitle: DetailSpec.primaryTitle(hasInlinePlayer: true),
                            sortTitle: DetailSpec.sortTitle(reversed: isReversed),
                            collectTitle: DetailSpec.collectTitle(collected: isCollected))
    }

    private func selectFlag(_ idx: Int) {
        guard let info, idx >= 0, idx < info.playFlags.count else { return }
        let flag = info.playFlags[idx]
        guard flag != selectedFlag else { return }
        LogManager.action(String(describing: Self.self), "切换线路: \(flag)")
        selectedFlag = flag
        self.info?.playFlag = flag
        flagBar.setSelected(idx)
        // 换线路后集数对不上,回到第一集(安卓 DetailActivity 也是这么处理)
        selectedEpisode = 0
        self.info?.playIndex = 0
        resumeSec = 0
        refreshEpisodes(keepGroup: false)
        infoPanel.setPlayUrl(currentEpisodeURL())
        if hasStartedPlayback { selectEpisode(0) }
    }

    private func selectGroup(_ idx: Int) {
        guard idx != currentGroup else { return }
        currentGroup = idx
        groupBar.setSelected(idx)
        episodeCollection.reloadData()
        view.needsLayout = true
    }
    // MARK: - 四色按钮

    /// 「全屏」:还没起播先起播(首帧就绪再开全屏窗口),已经在播就直接开窗。
    private func tapPrimary() {
        guard let info, !info.currentEpisodes.isEmpty else {
            showMessage("无可播放地址")
            return
        }
        LogManager.action(String(describing: Self.self), "全屏")
        if hasStartedPlayback, engine != nil {
            enterFullscreen()
        } else {
            wantsFullscreenOnReady = true
            selectEpisode(selectedEpisode, resumeAt: resumeSec)
        }
    }

    private func enterFullscreen() {
        guard let engine else { return }
        PlaybackWindowController.present(engine: engine, title: video.name)
    }

    /// 倒序:整个 playUrlMap 就地反排,并把 playIndex 一起翻过来,
    /// 免得选中态错位(安卓 `tvSort`;`reverse()` 会同时处理其它线路)。
    private func toggleSort() {
        guard var info, !info.playUrlMap.isEmpty else { return }
        let count = info.currentEpisodes.count
        LogManager.action(String(describing: Self.self), "倒序: \(!info.reverseSort)")
        info.reverseSort.toggle()
        info.reverse()
        if count > 0 { info.playIndex = (count - 1) - selectedEpisode }
        self.info = info
        isReversed = info.reverseSort
        selectedEpisode = max(0, info.playIndex)
        updateActionBar()
        refreshEpisodes(keepGroup: false)
        infoPanel.setPlayUrl(currentEpisodeURL())
    }

    /// 快速搜索:拿片名去其它源搜同名影片,选一条直接跳那一源的详情。
    private func presentQuickSearch() {
        let keyword = video.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { showToast("片名为空,无法快速搜索"); return }
        // 「全不选」之后点快速搜索:searchAllStream 把空名单当「不过滤」,不拦就变成静默搜全部源。
        // 这里只读偏好、不做归一化(归一化是搜索页的事,别在详情页写回)。
        let selection = SearchSpec.storedSelection()
        if let selection, selection.isEmpty {
            showMessage(SearchSpec.noSourceSelectedMessage)
            return
        }
        LogManager.action(String(describing: Self.self), "快速搜索: \(keyword)")
        let vc = MacQuickSearchViewController(keyword: keyword, excludeId: video.id,
                                             excludeSourceKey: video.sourceKey,
                                             sourceKeys: SearchSpec.whitelist(selection))
        vc.onPick = { [weak self] picked in
            guard let self else { return }
            // 先把当前页的引擎停掉再换页:setContent 只负责停直播页的引擎
            let root = self.parent as? RootViewController
            self.stopPlaybackIfNeeded()
            root?.push(DetailViewController(video: picked), title: picked.name)
        }
        presentAsSheet(vc)
    }
    private func toggleCollect() {
        let v = video
        let collected = isCollected
        LogManager.action(String(describing: Self.self), collected ? "取消收藏" : "收藏")
        Task { @MainActor [weak self] in
            await DataStore.shared.ensureLoaded()   // 不预热会以空数组落盘、覆盖 collects.json
            if collected {
                await DataStore.shared.removeCollect(vodId: v.id, sourceKey: v.sourceKey)
            } else {
                await DataStore.shared.addCollect(v)
            }
            guard let self else { return }
            self.isCollected = !collected
            self.updateActionBar()
            self.showToast(collected ? "已取消收藏" : "已加入收藏")
        }
    }

    /// 下当前选中的那一集(老实现固定下第一集,和界面上的选中态对不上)。
    private func downloadAction() {
        guard let info else { return }
        let eps = info.currentEpisodes
        let idx = (selectedEpisode >= 0 && selectedEpisode < eps.count) ? selectedEpisode : 0
        guard idx < eps.count else { showMessage("无可下载地址"); return }
        let ep = eps[idx]
        let flag = selectedFlag
        let name = "\(video.name) 第\(idx + 1)集"
        LogManager.action(String(describing: Self.self), "下载: \(name)")
        guard let bean = resolveBean() else { showMessage("找不到数据源"); return }
        showToast("开始下载:\(name)")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await SourceService.shared.getPlay(bean, flag: flag, url: ep.url)
                let ustr = (result["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ep.url
                let headers = (result["header"] as? [String: String]) ?? [:]
                guard let u = URL(string: ustr) else { self.showMessage("无效的下载地址"); return }
                _ = DownloadManager.shared.download(name: name, from: u, headers: headers) { _ in
                } completion: { result in
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let fileURL): NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        case .failure(let err):
                            let a = NSAlert()
                            a.messageText = "下载失败: \(err.localizedDescription)"
                            a.runModal()
                        }
                    }
                }
            } catch {
                self.showMessage("获取下载地址失败: \(error.localizedDescription)")
            }
        }
    }

    private func copyPlayUrl() {
        let u = currentEpisodeURL()
        guard !u.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u, forType: .string)
        showToast("已复制播放地址")
    }
    // MARK: - 播放

    /// `resumeAt` 是起播位置(秒),默认 0 = 从头播。续播由调用方把上次进度传进来 ——
    /// 这里若无条件清成 0,「全屏」就永远从头开始(iOS/tvOS 同一个坑)。
    private func selectEpisode(_ index: Int, resumeAt: Double = 0) {
        guard let info else { return }
        let eps = info.currentEpisodes
        guard index >= 0, index < eps.count else { return }
        selectedEpisode = index
        self.info?.playIndex = index
        resumeSec = resumeAt
        // 跨组选集(恢复历史可能落在第 3 组):把分组条一起挪过去
        if !groupBar.isHidden, groupSize > 0, index / groupSize != currentGroup {
            currentGroup = index / groupSize
            groupBar.setSelected(currentGroup)
        }
        infoPanel.setPlayUrl(eps[index].url)
        // didSelectItemsAt 里同步 reloadData 会在选择过程中重入,挪到下一轮 runloop
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.episodeCollection.deselectAll(nil)
            self.episodeCollection.reloadData()
        }
        view.needsLayout = true

        let url = eps[index].url
        // 伪视频($play404):不进播放器,直接给提示(对齐 iOS/tvOS)
        if url.contains("play404") {
            wantsFullscreenOnReady = false
            showMessage("该集不可播或需升级源")
            return
        }
        guard let bean = resolveBean() else { showMessage("找不到数据源"); return }
        let flag = selectedFlag
        spinner.isHidden = false
        spinner.startAnimation(nil)
        playerLoadTask?.cancel()
        playerLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await SourceService.shared.getPlay(bean, flag: flag, url: url)
                guard !Task.isCancelled else { return }
                // playerContent 返回空 url 时回退剧集原始地址(网盘直链未授权时真实链接在 id/key 里)
                let ustr = (result["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
                let headers = (result["header"] as? [String: String]) ?? [:]
                guard let u = URL(string: ustr) else {
                    self.finishLoading()
                    self.showMessage("无效的播放地址")
                    return
                }
                self.attachEngine(url: u, headers: headers, resumeAt: resumeAt)
            } catch {
                self.finishLoading()
                self.showMessage("获取播放地址失败: \(error.localizedDescription)")
            }
        }
    }

    private func finishLoading() {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        wantsFullscreenOnReady = false
    }
    /// 起播。`forceVLC` 是系统引擎失败后的兜底(带鉴权 header 的流 AVPlayer 常直接 403)。
    private func attachEngine(url: URL, headers: [String: String], resumeAt: Double, forceVLC: Bool = false) {
        teardownEngine()
        let engine: MacPlaybackEngine = forceVLC
            ? MacVLCPlaybackEngine()
            : MacPlaybackEngineFactory.fallback(toVLCIfNeeded: MacPlaybackEngineFactory.make(for: false),
                                               headers: headers, isLive: false)
        engine.isLive = false
        let isSystemEngine = engine is MacSystemPlaybackEngine
        self.engine = engine

        // 一次性 seek:onReady 可能被引擎回调多次,seek 完就清零免得反复跳回去
        var pendingResume = max(0, resumeAt)
        engine.onReady = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.spinner.stopAnimation(nil)
                self.spinner.isHidden = true
                if pendingResume > 0 {
                    self.engine?.seek(to: pendingResume)
                    pendingResume = 0
                }
                self.controls?.setPlaying(true)
                // 还没起播就点了「全屏」:等首帧就绪再开窗 —— 全屏窗口要一个活着的引擎
                if self.wantsFullscreenOnReady {
                    self.wantsFullscreenOnReady = false
                    self.enterFullscreen()
                }
            }
        }
        engine.onFailure = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.spinner.stopAnimation(nil)
                self.spinner.isHidden = true
                // 只有「系统引擎 + 还没试过 VLC」才值得再来一次;闭包里不引用 engine 本身,
                // 否则 engine → 闭包 → engine 自成一个引用环
                guard !forceVLC, isSystemEngine else {
                    self.wantsFullscreenOnReady = false
                    self.showMessage("播放失败")
                    return
                }
                let resume = max(pendingResume, self.resumeSec)
                self.teardownEngine()
                self.attachEngine(url: url, headers: headers, resumeAt: resume, forceVLC: true)
            }
        }
        engine.onTimeUpdate = { [weak self] t in
            // t == 0 是引擎刚起播/切流时的噪声,别把已有进度冲掉
            guard t > 0, let self else { return }
            self.resumeSec = t
            self.controls?.refreshTime()
        }
        engine.onEnd = { [weak self] in
            DispatchQueue.main.async {
                guard let self, let info = self.info else { return }
                let next = self.selectedEpisode + 1
                guard next < info.currentEpisodes.count else { return }
                self.selectEpisode(next)
            }
        }

        wire(engine)
        engine.load(url: url, headers: headers)
        engine.play()
        hasStartedPlayback = true
    }
    /// 引擎视图插到封面**下面**,控制层再压在最上层;封面藏起来露出画面。
    private func wire(_ engine: MacPlaybackEngine) {
        engine.view.frame = playerContainer.bounds
        engine.view.autoresizingMask = [.width, .height]
        playerContainer.addSubview(engine.view, positioned: .below, relativeTo: coverImageView)
        coverImageView.isHidden = true

        let c = MacPlayerControlsView()
        c.engine = engine
        // 内嵌控制条不放全屏按钮 —— 全屏走上面那颗橙色按钮(MacPlayerControlsView 的约定)
        c.showsFullscreenButton = false
        c.onPlayPause = { [weak self] in
            guard let e = self?.engine else { return }
            if e.isPlaying { e.pause() } else { e.play() }
            self?.controls?.setPlaying(e.isPlaying)
        }
        c.onSeek = { [weak self] t in self?.engine?.seek(to: t) }
        c.onToggleFullscreen = { [weak self] in self?.enterFullscreen() }
        playerContainer.addSubview(c)
        controls = c
        layoutPlayerControls()
    }

    private func teardownEngine() {
        playerLoadTask?.cancel()
        playerLoadTask = nil
        engine?.onReady = nil
        engine?.onFailure = nil
        engine?.onTimeUpdate = nil
        engine?.onEnd = nil
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
        controls?.removeFromSuperview()
        controls = nil
        coverImageView.isHidden = false
        hasStartedPlayback = false
        spinner.stopAnimation(nil)
        spinner.isHidden = true
    }

    /// 返回 / 切 Tab 时调用:**先写历史再拆引擎**,顺序反了进度就丢了。
    /// `RootViewController.backTapped` 也会调,靠 engine 判空幂等。
    func stopPlaybackIfNeeded() {
        guard engine != nil else { return }
        saveHistory()
        teardownEngine()
    }
    // MARK: - 历史 / 收藏

    /// 恢复续播:落到上次的线路 + 集数 + 进度。DataStore 是 actor,读之前必须 ensureLoaded,
    /// 否则会拿到空数组、还可能反手把空数组写回覆盖 records.json。
    private func restoreHistory() async {
        await DataStore.shared.ensureLoaded()
        guard let st = await DataStore.shared.getPlaybackState(vodId: video.id,
                                                              sourceKey: video.sourceKey),
              let info else { return }
        // 记录里的线路在这次详情里不存在(源改版了)→ 不强行恢复
        guard info.playFlags.isEmpty || info.playFlags.contains(st.flag) else { return }
        if !st.flag.isEmpty {
            selectedFlag = st.flag
            self.info?.playFlag = st.flag
            if let idx = info.playFlags.firstIndex(of: st.flag) { flagBar.setSelected(idx) }
        }
        let eps = self.info?.currentEpisodes ?? []
        guard st.episodeIndex >= 0, st.episodeIndex < eps.count else {
            selectedEpisode = 0
            self.info?.playIndex = 0
            refreshEpisodes(keepGroup: false)
            infoPanel.setPlayUrl(currentEpisodeURL())
            return
        }
        selectedEpisode = st.episodeIndex
        self.info?.playIndex = st.episodeIndex
        resumeSec = max(0, st.progressSeconds)
        refreshEpisodes(keepGroup: false)
        infoPanel.setPlayUrl(currentEpisodeURL())
        if resumeSec > 0 {
            showToast("上次看到 第\(selectedEpisode + 1)集 \(Self.formatTime(resumeSec)),点「全屏」续播")
        }
    }

    private func saveHistory() {
        guard let info, !info.currentEpisodes.isEmpty else { return }
        let st = VodPlaybackState(flag: selectedFlag, episodeIndex: selectedEpisode,
                                  progressSeconds: max(0, resumeSec))
        let v = video
        let note = "第\(selectedEpisode + 1)集"
        Task {
            await DataStore.shared.ensureLoaded()
            await DataStore.shared.addRecord(v, playNote: note, state: st)
        }
    }

    private func refreshCollectState() async {
        await DataStore.shared.ensureLoaded()
        isCollected = await DataStore.shared.isCollected(vodId: video.id, sourceKey: video.sourceKey)
        updateActionBar()
    }

    private static func formatTime(_ s: Double) -> String {
        guard s.isFinite, !s.isNaN, s > 0 else { return "00:00" }
        let i = Int(s)
        if i >= 3600 { return String(format: "%d:%02d:%02d", i / 3600, (i % 3600) / 60, i % 60) }
        return String(format: "%02d:%02d", i / 60, i % 60)
    }
    // MARK: - 提示

    /// 模态提示只用在真需要拦一下的地方(失败/无地址);能挂 sheet 就挂 sheet,别抢整个 App。
    private func showMessage(_ msg: String) {
        let alert = NSAlert()
        alert.messageText = msg
        alert.addButton(withTitle: "好")
        if let w = view.window {
            alert.beginSheetModal(for: w)
        } else {
            alert.runModal()
        }
    }

    /// 轻量吐司。token 用来作废上一条的隐藏回调,连续弹两次不会被前一条提前收走。
    private func showToast(_ msg: String) {
        guard !msg.isEmpty else { return }
        toastLabel.stringValue = msg
        toastLabel.isHidden = false
        layoutToast()
        toastToken += 1
        let token = toastToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toastLabel.isHidden = true
        }
    }
}

// MARK: - 剧集网格

extension DetailViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        currentEpisodes().count
    }

    func collectionView(_ cv: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("Episode"),
                               for: indexPath)
        let eps = currentEpisodes()
        guard let cell = item as? EpisodeCollectionViewItem, indexPath.item < eps.count else { return item }
        cell.configure(text: eps[indexPath.item].name,
                       isSelected: absoluteIndex(indexPath.item) == selectedEpisode)
        return cell
    }

    func collectionView(_ cv: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let ip = indexPaths.first else { return }
        let idx = absoluteIndex(ip.item)
        LogManager.action(String(describing: Self.self), "选集: 第\(idx + 1)集")
        selectEpisode(idx)
    }
}
// MARK: - 翻转容器

/// 手动摆帧用的翻转坐标系容器(y 自上而下)。
/// 搜索页那个 `MacFlippedView` 是 final 的,不能继承,这里另立一个。
private final class MacDetailFlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 信息栏

/// 标题 / 来源·年份·地区·类型 / 演员 / 导演 / 播放地址 / 内容简介。
/// 字段顺序与「值为空整行不显示」的规则对齐安卓 `activity_detail.xml` + `setTextShow`。
/// 高度由 `layoutRows(width:)` 现算现摆并返回,外层据此往下排。
private final class MacDetailInfoPanel: NSView {
    var onPlayUrlTap: (() -> Void)?
    var onDescriptionToggle: (() -> Void)?

    override var isFlipped: Bool { true }

    private let titleLabel = NSTextField(labelWithString: "")
    private let headlineLabel = NSTextField(labelWithString: "")
    private let actorLabel = NSTextField(labelWithString: "")
    private let directorLabel = NSTextField(labelWithString: "")
    private let playUrlLabel = NSTextField(labelWithString: "")
    private let desLabel = NSTextField(labelWithString: "")

    private var titleText = ""
    private var desText = ""
    private var expanded = false
    private var wide = true
    private let collapsedLines = 3
    private let rowGap: CGFloat = 6
    private let bodyLineH: CGFloat = 18

    private var titleLineH: CGFloat { wide ? 25 : 22 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [titleLabel, headlineLabel, actorLabel, directorLabel, playUrlLabel, desLabel] {
            l.maximumNumberOfLines = 1
            l.lineBreakMode = .byTruncatingTail
            l.isHidden = true
            addSubview(l)
        }
        titleLabel.maximumNumberOfLines = 2
        titleLabel.isHidden = false
        // 播放地址常常很长,中间截断能同时留住域名和文件名
        playUrlLabel.lineBreakMode = .byTruncatingMiddle
        desLabel.maximumNumberOfLines = collapsedLines
        playUrlLabel.addGestureRecognizer(
            NSClickGestureRecognizer(target: self, action: #selector(handlePlayUrlClick)))
        desLabel.addGestureRecognizer(
            NSClickGestureRecognizer(target: self, action: #selector(handleDesClick)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    // MARK: 配置

    func setTitle(_ t: String) {
        titleText = t
        applyTitle()
    }

    func configure(video: Movie.Video, vodInfo: VodInfo?, sourceName: String, playUrl: String) {
        let name = (vodInfo?.name.isEmpty == false) ? (vodInfo?.name ?? "") : video.name
        setTitle(name)
        let head = DetailSpec.headline(source: sourceName,
                                       year: vodInfo?.year ?? video.year,
                                       area: vodInfo?.area ?? video.area,
                                       type: vodInfo?.typeName ?? video.type)
        headlineLabel.isHidden = head.isEmpty
        if !head.isEmpty {
            let s = NSMutableAttributedString()
            for (i, f) in head.enumerated() {
                if i > 0 { s.append(NSAttributedString(string: "   ", attributes: [.font: Self.bodyFont])) }
                s.append(Self.attr(f.label, f.value))
            }
            headlineLabel.attributedStringValue = s
        }
        setRow(actorLabel, DetailSpec.actorLabel, vodInfo?.actor ?? video.actor)
        setRow(directorLabel, DetailSpec.directorLabel, vodInfo?.director ?? video.director)
        setPlayUrl(playUrl)

        // VodInfo.from 已经去过 HTML 标签;走 video.des 兜底的路径这里再去一次
        let raw = vodInfo?.des ?? video.des.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression)
        desText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        desLabel.isHidden = desText.isEmpty
        expanded = false
        desLabel.maximumNumberOfLines = collapsedLines
        if !desText.isEmpty {
            desLabel.attributedStringValue = Self.attr(DetailSpec.desLabel + "：", desText)
        }
    }

    /// 只刷「播放地址」一行 —— 切集 / 倒序后地址会变,不必重建整个信息栏。
    func setPlayUrl(_ url: String) {
        setRow(playUrlLabel, DetailSpec.playUrlLabel, url, truncation: .byTruncatingMiddle)
    }

    /// 宽窄切换:横版右栏空间足,标题给大一号;窄版收小,免得标题吃掉两行。
    func setWide(_ wide: Bool) {
        guard self.wide != wide else { return }
        self.wide = wide
        applyTitle()
    }

    /// 逐行摆帧并返回内容总高。值为空的字段整行不占位。
    @discardableResult
    func layoutRows(width: CGFloat) -> CGFloat {
        guard width > 1 else { return 0 }
        var y: CGFloat = 0
        let titleH = Self.height(titleLabel.attributedStringValue, width: width,
                                 lineHeight: titleLineH, maxLines: 2)
        titleLabel.frame = NSRect(x: 0, y: y, width: width, height: titleH)
        y += titleH
        for l in [headlineLabel, actorLabel, directorLabel, playUrlLabel] where !l.isHidden {
            y += rowGap
            l.frame = NSRect(x: 0, y: y, width: width, height: bodyLineH)
            y += bodyLineH
        }
        if !desLabel.isHidden {
            y += rowGap
            let h = Self.height(desLabel.attributedStringValue, width: width,
                                lineHeight: bodyLineH, maxLines: expanded ? 0 : collapsedLines)
            desLabel.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h
        }
        return y
    }
    // MARK: 内部

    private static let bodyFont = NSFont.systemFont(ofSize: 13)

    private func applyTitle() {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        titleLabel.attributedStringValue = NSAttributedString(string: titleText, attributes: [
            .font: NSFont.systemFont(ofSize: wide ? 19 : 16, weight: .bold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: p,
        ])
    }

    private func setRow(_ label: NSTextField, _ key: String, _ value: String?,
                        truncation: NSLineBreakMode = .byTruncatingTail) {
        guard let f = DetailSpec.field(key, value) else { label.isHidden = true; return }
        label.isHidden = false
        label.attributedStringValue = Self.attr(f.label, f.value, truncation: truncation)
    }

    /// 「来源：」灰 + 值 亮白 的两段式富文本。label 需自带全角冒号(DetailSpec.field 已加)。
    private static func attr(_ label: String, _ value: String,
                             truncation: NSLineBreakMode = .byTruncatingTail) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = truncation
        let s = NSMutableAttributedString(string: label, attributes: [
            .font: bodyFont, .paragraphStyle: p,
            .foregroundColor: NSColor.white.withAlphaComponent(0.55),
        ])
        s.append(NSAttributedString(string: value, attributes: [
            .font: bodyFont, .paragraphStyle: p,
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
        ]))
        return s
    }

    /// 量高度。**测量时必须换成按词换行的段落样式** —— 截断模式下 boundingRect 只会算出一行。
    private static func height(_ attr: NSAttributedString, width: CGFloat,
                               lineHeight: CGFloat, maxLines: Int) -> CGFloat {
        guard attr.length > 0, width > 1 else { return 0 }
        let m = NSMutableAttributedString(attributedString: attr)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        m.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: m.length))
        let box = m.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                 options: [.usesLineFragmentOrigin, .usesFontLeading])
        var h = ceil(box.height)
        if maxLines > 0 { h = min(h, lineHeight * CGFloat(maxLines)) }
        return max(lineHeight, h)
    }

    @objc private func handlePlayUrlClick(_ sender: Any?) { onPlayUrlTap?() }

    @objc private func handleDesClick(_ sender: Any?) {
        guard !desText.isEmpty else { return }
        expanded.toggle()
        desLabel.maximumNumberOfLines = expanded ? 0 : collapsedLines
        onDescriptionToggle?()
    }
}
// MARK: - 四色按钮条

/// 一行按钮:全屏(橙 #FF5F00)/ 快速搜索(蓝 #1890FF)/ 倒序(黄绿 #90CA09)/
/// 加入收藏(玫红 #FF0057),右侧再挂一颗系统样式的「下载」。
/// 四个色值走 `DetailSpec`,四端统一 —— 照安卓截图取色,不跟各端主题色走。
private final class MacDetailActionBar: NSView {
    var onPrimary: (() -> Void)?
    var onQuickSearch: (() -> Void)?
    var onSort: (() -> Void)?
    var onCollect: (() -> Void)?
    var onDownload: (() -> Void)?

    private var buttons: [NSButton] = []
    private let downloadButton = NSButton()
    private let gap: CGFloat = 10
    private let maxButtonWidth: CGFloat = 132
    private let downloadWidth: CGFloat = 74

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let colors = [DetailSpec.playColorHex, DetailSpec.quickSearchColorHex,
                      DetailSpec.sortColorHex, DetailSpec.collectColorHex]
        let titles = [DetailSpec.primaryTitle(hasInlinePlayer: true), DetailSpec.quickSearchTitle,
                      DetailSpec.sortTitle(reversed: false), DetailSpec.collectAddTitle]
        for i in 0..<4 {
            let b = NSButton()
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 6
            b.layer?.masksToBounds = true
            b.layer?.backgroundColor = NSColor(hex: colors[i]).cgColor
            b.tag = i
            b.target = self
            b.action = #selector(tap(_:))
            Self.setTitle(titles[i], on: b)
            addSubview(b)
            buttons.append(b)
        }
        downloadButton.bezelStyle = .texturedRounded
        downloadButton.title = "下载"
        downloadButton.font = .systemFont(ofSize: 12)
        downloadButton.target = self
        downloadButton.action = #selector(tapDownload(_:))
        addSubview(downloadButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(primaryTitle: String, sortTitle: String, collectTitle: String) {
        let titles = [primaryTitle, DetailSpec.quickSearchTitle, sortTitle, collectTitle]
        for (i, b) in buttons.enumerated() where i < titles.count { Self.setTitle(titles[i], on: b) }
    }

    /// `isBordered = false` 的按钮只认 attributedTitle 里的颜色,普通 title 会被系统染成黑色。
    private static func setTitle(_ t: String, on b: NSButton) {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        b.attributedTitle = NSAttributedString(string: t, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: p,
        ])
    }

    override func layout() {
        super.layout()
        let n = CGFloat(buttons.count)
        let avail = max(0, bounds.width - downloadWidth - gap * (n + 1))
        let w = min(maxButtonWidth, avail / n)
        var x: CGFloat = 0
        for b in buttons {
            b.frame = NSRect(x: x, y: 0, width: w, height: bounds.height)
            x += w + gap
        }
        // 下载贴右;窗口很窄时紧跟在四色按钮后面,不重叠
        downloadButton.frame = NSRect(x: max(x, bounds.width - downloadWidth), y: 2,
                                      width: downloadWidth, height: max(0, bounds.height - 4))
    }

    @objc private func tap(_ sender: NSButton) {
        switch sender.tag {
        case 0: onPrimary?()
        case 1: onQuickSearch?()
        case 2: onSort?()
        default: onCollect?()
        }
    }

    @objc private func tapDownload(_ sender: Any?) { onDownload?() }
}
// MARK: - 标签条(flag 下划线样式 / 分组胶囊样式)

/// 两种样式共用一份流式换行布局:
/// - `.underline`:选中项白字 + 底部一条 `DetailSpec.flagUnderlineHex` 的横线(安卓 shape_source_flag_line)
/// - `.pill`:恒定底色胶囊,选中只把文字换成 `DetailSpec.episodeSelectedHex`
private final class MacDetailChipBar: NSView {
    enum Style { case underline, pill }

    var onSelect: ((Int) -> Void)?

    private let style: Style
    private var buttons: [NSButton] = []
    private var selectedIndex = 0
    private let underline = NSView()
    private let gap: CGFloat = 8
    private let rowGap: CGFloat = 6
    private var itemH: CGFloat { style == .underline ? 30 : 28 }

    override var isFlipped: Bool { true }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        underline.wantsLayer = true
        underline.layer?.backgroundColor = NSColor(hex: DetailSpec.flagUnderlineHex).cgColor
        underline.layer?.cornerRadius = 1.5
        underline.isHidden = true
        if style == .underline { addSubview(underline) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setItems(_ items: [String], selectedIndex: Int) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        self.selectedIndex = items.isEmpty ? 0 : min(max(0, selectedIndex), items.count - 1)
        for (i, t) in items.enumerated() {
            let b = NSButton()
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = style == .pill ? 6 : 0
            b.layer?.masksToBounds = true
            b.tag = i
            b.target = self
            b.action = #selector(tap(_:))
            b.title = t
            // underline 在 init 里最先入栈,后加的按钮天然压在它上面,不用指定层级
            addSubview(b)
            buttons.append(b)
        }
        underline.isHidden = items.isEmpty
        applyStyles()
        layoutChips(width: bounds.width)
    }

    func setSelected(_ index: Int) {
        guard !buttons.isEmpty else { return }
        selectedIndex = min(max(0, index), buttons.count - 1)
        applyStyles()
        layoutChips(width: bounds.width)
    }

    private func applyStyles() {
        for (i, b) in buttons.enumerated() {
            let on = i == selectedIndex
            let color: NSColor
            switch style {
            case .underline:
                color = on ? .white : NSColor.white.withAlphaComponent(0.6)
                b.layer?.backgroundColor = NSColor.clear.cgColor
            case .pill:
                color = on ? NSColor(hex: DetailSpec.episodeSelectedHex)
                           : NSColor.white.withAlphaComponent(0.8)
                b.layer?.backgroundColor = NSColor(hex: DetailSpec.chipHex)
                    .withAlphaComponent(DetailSpec.chipAlpha).cgColor
            }
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            p.lineBreakMode = .byTruncatingTail
            b.attributedTitle = NSAttributedString(string: b.title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: on ? .semibold : .regular),
                .foregroundColor: color,
                .paragraphStyle: p,
            ])
        }
    }

    /// 返回自己需要的总高度。父视图先调用它量高,再写 frame;
    /// 之后 AppKit 走到 `layout()` 时用同样的宽度再算一次,结果一致(幂等)。
    @discardableResult
    func layoutChips(width: CGFloat) -> CGFloat {
        guard width > 1 else { return itemH }
        guard !buttons.isEmpty else { underline.isHidden = true; return 0 }
        var x: CGFloat = 0, y: CGFloat = 0
        for b in buttons {
            let text = b.title as NSString
            let tw = ceil(text.size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
            ]).width)
            let w = min(width, tw + (style == .pill ? 26 : 22))
            if x > 0 && x + w > width { x = 0; y += itemH + rowGap }
            b.frame = NSRect(x: x, y: y, width: w, height: itemH)
            x += w + gap
        }
        if style == .underline, buttons.indices.contains(selectedIndex) {
            let f = buttons[selectedIndex].frame
            underline.isHidden = false
            underline.frame = NSRect(x: f.minX + 6, y: f.maxY - 3,
                                     width: max(0, f.width - 12), height: 3)
        } else {
            underline.isHidden = true
        }
        return y + itemH
    }

    override func layout() {
        super.layout()
        layoutChips(width: bounds.width)
    }

    @objc private func tap(_ sender: NSButton) {
        onSelect?(sender.tag)
    }
}
// MARK: - 快速搜索面板(sheet)

/// 详情页「快速搜索」:拿当前片名去其它源搜同名影片,选一条直接跳那一源的详情。
/// 对齐安卓 `DetailActivity.quickSearch` 与 iOS 的 `QuickSearchViewController`:
/// 结果里滤掉当前这条(同源 + 同 id),边搜边刷。
final class MacQuickSearchViewController: NSViewController {
    var onPick: ((Movie.Video) -> Void)?

    private let keyword: String
    private let excludeId: String
    private let excludeSourceKey: String
    private let sourceKeys: [String]?

    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let spinner = NSProgressIndicator()
    private let emptyLabel = NSTextField(labelWithString: "")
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

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { searchTask?.cancel() }

    override func loadView() {
        let v = MacFlippedView()
        v.frame = NSRect(x: 0, y: 0, width: 620, height: 460)
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(hex: "0f0f1a").cgColor
        view = v
        preferredContentSize = NSSize(width: 620, height: 460)
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = DetailSpec.quickSearchCountText(keyword: keyword, count: 0,
                                                                finished: false)

        closeButton.bezelStyle = .texturedRounded
        closeButton.title = "关闭"
        closeButton.font = .systemFont(ofSize: 12)
        closeButton.target = self
        closeButton.action = #selector(closePanel(_:))

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .gray
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        // 单列表格:列宽跟着表宽走,行视图才能拿到正确的 bounds.width
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.width = 600
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 56
        table.intercellSpacing = NSSize(width: 0, height: 6)
        table.selectionHighlightStyle = .none
        table.style = .plain
        table.dataSource = self
        table.delegate = self

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true

        [titleLabel, closeButton, scroll, spinner, emptyLabel].forEach { view.addSubview($0) }
        startSearch()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let W = view.bounds.width, H = view.bounds.height
        closeButton.frame = NSRect(x: W - 78, y: 14, width: 62, height: 26)
        titleLabel.frame = NSRect(x: 18, y: 18, width: max(0, W - 110), height: 20)
        let top: CGFloat = 52
        scroll.frame = NSRect(x: 0, y: top, width: W, height: max(0, H - top))
        spinner.frame = NSRect(x: W / 2 - 8, y: top + 24, width: 16, height: 16)
        emptyLabel.frame = NSRect(x: 24, y: top + (H - top) / 2 - 10, width: max(0, W - 48), height: 20)
    }

    private func startSearch() {
        spinner.startAnimation(nil)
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
            self.spinner.stopAnimation(nil)
            self.refresh()
        }
    }

    private func refresh() {
        titleLabel.stringValue = DetailSpec.quickSearchCountText(keyword: keyword,
                                                                 count: results.count,
                                                                 finished: finished)
        table.reloadData()
        emptyLabel.stringValue = DetailSpec.quickSearchEmpty
        emptyLabel.isHidden = !(results.isEmpty && finished)
    }

    @objc private func closePanel(_ sender: Any?) {
        searchTask?.cancel()
        dismiss(nil)
    }

    private func pick(_ v: Movie.Video) {
        LogManager.action(String(describing: Self.self), "选中跨源结果: \(v.name)")
        searchTask?.cancel()
        dismiss(nil)
        onPick?(v)
    }
}
extension MacQuickSearchViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tv: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < results.count else { return nil }
        let id = NSUserInterfaceItemIdentifier("qs")
        let cell: MacQuickSearchRow
        if let reused = tv.makeView(withIdentifier: id, owner: self) as? MacQuickSearchRow {
            cell = reused
        } else {
            cell = MacQuickSearchRow()
            cell.identifier = id
        }
        cell.configure(results[row])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < results.count else { return }
        let v = results[row]
        table.deselectAll(nil)
        pick(v)
    }
}

/// 快速搜索的一行:片名 + 「源名 · 备注」。
private final class MacQuickSearchRow: NSView {
    private let nameLabel = NSTextField(labelWithString: "")
    private let noteLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        nameLabel.font = .systemFont(ofSize: 14)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingTail
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textColor = .gray
        noteLabel.lineBreakMode = .byTruncatingTail
        addSubview(nameLabel)
        addSubview(noteLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ v: Movie.Video) {
        nameLabel.stringValue = v.name
        let src = SourceNameCache.shared.get(v.sourceKey) ?? v.sourceKey
        let extra = v.note.isEmpty ? v.year : v.note
        noteLabel.stringValue = DetailSpec.quickSearchNote(source: src, note: extra)
    }

    override func layout() {
        super.layout()
        let w = max(0, bounds.width - 32)
        nameLabel.frame = NSRect(x: 16, y: 9, width: w, height: 18)
        noteLabel.frame = NSRect(x: 16, y: 31, width: w, height: 16)
    }
}
