import UIKit

/// tvOS 详情页「横版」:左边 16:9 封面 + 右边信息栏(标题 / 来源年份地区类型 / 演员 / 导演 /
/// 播放地址 / 内容简介),下面一行四个彩色按钮(立即播放 / 快速搜索 / 倒序 / 加入收藏),
/// 再往下依次是 flag 线路条(选中带蓝色下划线)、剧集分组胶囊条、剧集网格。
///
/// 版式规则与配色全部来自 `DetailSpec`(TVBoxCore),四端同一套 —— tvOS 只是把字号和
/// 行高放大到 10 尺观看距离。两处 tvOS 特有的处理:
/// 1. 没有内嵌播放器,主按钮取 `DetailSpec.primaryTitle(hasInlinePlayer: false)` = 「立即播放」;
/// 2. 所有可聚焦区(返回 / 四个按钮 / flag / 分组 / 网格)左对齐到同一条竖线,
///    遥控上下键靠 x 轴重叠找目标,不对齐会出现「按下去跳不过去」。
///
/// 功能仍对齐 iOS DetailViewController:getDetail → msg 功能卡 → 续播恢复 → getPlay 解析真实地址/鉴权 header。
final class TVDetailViewController: UIViewController {
    let video: Movie.Video
    private let src = SourceService.shared

    private var vodInfo: VodInfo?
    private var selectedFlag = ""
    private var selectedEpisodeIdx = 0
    private var resumeSec: Double = 0
    private var playerLoadTask: Task<Void, Never>?
    /// 正在播放的播放器(同一实例内 load 换集,不重复 push)
    private weak var playerVC: TVPlayerViewController?

    /// 剧集是否已反排(「倒序」按钮,对齐安卓 VodInfo.reverseSort)
    private var isReversed = false
    private var isCollected = false
    /// 分组条状态:列数和每组容量都按实际宽度走 DetailSpec,不写死
    private var currentGroup = 0
    private var groupSize = 20
    private var columns = 8

    private enum M {
        static let side: CGFloat = 40
        static let topBarH: CGFloat = 50
        static let coverW: CGFloat = 620
        static let infoGap: CGFloat = 6
        static let rowH: CGFloat = 30
        static let btnH: CGFloat = 62
        static let btnGap: CGFloat = 18
        static let flagH: CGFloat = 56
        static let groupH: CGFloat = 52
        static let epH: CGFloat = 52
        static let epGap: CGFloat = 12
        static let epLine: CGFloat = 14
    }

    // MARK: - UI
    private let backButton: UIButton = {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        b.setTitle(" 返回", for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.tintColor = .white
        b.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        b.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        b.layer.cornerRadius = 10
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 16)
        b.addTarget(nil, action: #selector(goBack), for: .primaryActionTriggered)
        return b
    }()

    private let coverImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 12
        iv.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        return iv
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white
        l.font = .systemFont(ofSize: 34, weight: .bold)
        l.numberOfLines = 2
        return l
    }()

    /// 「来源：xx   年份：xx   地区：xx   类型：xx」拼一行(安卓塞进同一个横向 LinearLayout)
    private let headlineLabel = TVDetailViewController.infoLabel(lines: 1)
    private let actorLabel = TVDetailViewController.infoLabel(lines: 1)
    private let directorLabel = TVDetailViewController.infoLabel(lines: 1)
    private let playUrlLabel = TVDetailViewController.infoLabel(lines: 1,
                                                               truncation: .byTruncatingMiddle)
    private let desLabel = TVDetailViewController.infoLabel(lines: 3)

    private static func infoLabel(lines: Int,
                                  truncation: NSLineBreakMode = .byTruncatingTail) -> UILabel {
        let l = UILabel()
        l.numberOfLines = lines
        l.lineBreakMode = truncation
        return l
    }
    /// 一行四个彩色按钮。色值照安卓 button_detail_*.xml,四端统一,不跟 tvOS 主题色走。
    private let primaryButton = TVDetailActionButton(colorHex: DetailSpec.playColorHex)
    private let quickSearchButton = TVDetailActionButton(colorHex: DetailSpec.quickSearchColorHex)
    private let sortButton = TVDetailActionButton(colorHex: DetailSpec.sortColorHex)
    private let collectButton = TVDetailActionButton(colorHex: DetailSpec.collectColorHex)
    private var actionButtons: [TVDetailActionButton] {
        [primaryButton, quickSearchButton, sortButton, collectButton]
    }

    private let flagBar: UICollectionView = {
        let l = UICollectionViewFlowLayout(); l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 8; l.minimumLineSpacing = 8
        // 上下各留 4pt:格子聚焦要放大 1.12,贴着边会被 collectionView 裁掉
        l.sectionInset = UIEdgeInsets(top: 4, left: M.side, bottom: 4, right: M.side)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.showsHorizontalScrollIndicator = false
        cv.register(TVFlagCell.self, forCellWithReuseIdentifier: "f")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let groupBar: UICollectionView = {
        let l = UICollectionViewFlowLayout(); l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 12; l.minimumLineSpacing = 12
        l.sectionInset = UIEdgeInsets(top: 4, left: M.side, bottom: 4, right: M.side)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.showsHorizontalScrollIndicator = false
        cv.register(TVGroupChipCell.self, forCellWithReuseIdentifier: "g")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let episodeGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = M.epGap; l.minimumLineSpacing = M.epLine
        l.sectionInset = UIEdgeInsets(top: 8, left: M.side, bottom: 60, right: M.side)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVEpisodeCell.self, forCellWithReuseIdentifier: "e")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let indicator = UIActivityIndicatorView(style: .large)

    init(video: Movie.Video) {
        self.video = video
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        primaryButton.addTarget(self, action: #selector(playTapped), for: .primaryActionTriggered)
        quickSearchButton.addTarget(self, action: #selector(quickSearchTapped),
                                    for: .primaryActionTriggered)
        sortButton.addTarget(self, action: #selector(sortTapped), for: .primaryActionTriggered)
        collectButton.addTarget(self, action: #selector(toggleCollect), for: .primaryActionTriggered)

        for cv in [flagBar, groupBar, episodeGrid] { cv.delegate = self; cv.dataSource = self }

        var subviews: [UIView] = [backButton, coverImageView, titleLabel, headlineLabel,
                                  actorLabel, directorLabel, playUrlLabel, desLabel]
        subviews.append(contentsOf: actionButtons as [UIView])
        subviews.append(contentsOf: [flagBar, groupBar, episodeGrid, indicator] as [UIView])
        subviews.forEach { view.addSubview($0) }
        indicator.color = .orange

        if !video.pic.isEmpty { coverImageView.loadImage(url: video.pic) }
        refreshInfo()
        updateActionBar()
        refreshCollectState()

        Task { await loadDetail() }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        var env: [UIFocusEnvironment] = [backButton]
        if vodInfo != nil { env.insert(primaryButton, at: 0) }
        return env
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        let H = view.bounds.height

        backButton.frame = CGRect(x: M.side, y: 20, width: 118, height: M.topBarH)

        // 左:16:9 封面(tvOS 没有内嵌播放器,这一格放海报)
        let headerTop = 20 + M.topBarH + 14
        let coverW = min(M.coverW, W * 0.42)
        let coverH = (coverW * 9 / 16).rounded()
        coverImageView.frame = CGRect(x: M.side, y: headerTop, width: coverW, height: coverH)
        // 右:信息栏。空字段(DetailSpec.field 返回 nil)整行隐藏并且不占位
        let infoX = coverImageView.frame.maxX + 34
        let infoW = max(0, W - infoX - M.side)
        titleLabel.frame = CGRect(x: infoX, y: headerTop, width: infoW, height: 84)
        var y = titleLabel.frame.maxY + M.infoGap
        for l in [headlineLabel, actorLabel, directorLabel, playUrlLabel] {
            guard !l.isHidden else { l.frame = CGRect(x: infoX, y: y, width: infoW, height: 0); continue }
            l.frame = CGRect(x: infoX, y: y, width: infoW, height: M.rowH)
            y = l.frame.maxY + M.infoGap
        }
        if desLabel.isHidden {
            desLabel.frame = CGRect(x: infoX, y: y, width: infoW, height: 0)
        } else {
            // 简介吃掉信息栏剩下的高度,最多 3 行(78);封面比信息栏高时不越过封面底边
            let room = max(0, coverImageView.frame.maxY - y)
            desLabel.frame = CGRect(x: infoX, y: y, width: infoW, height: min(78, room))
        }

        // 一行四个彩色按钮:左对齐到 side,和 flag 条 / 分组条 / 网格同一条竖线
        let headerBottom = max(coverImageView.frame.maxY, desLabel.frame.maxY)
        let btnW = min(240, (W - M.side * 2 - M.btnGap * 3) / 4)
        var bx = M.side
        for b in actionButtons {
            b.frame = CGRect(x: bx, y: headerBottom + 22, width: btnW, height: M.btnH)
            bx += btnW + M.btnGap
        }

        var gy = primaryButton.frame.maxY + 16
        let flagVisible = (vodInfo?.playFlags.count ?? 0) > 1
        flagBar.frame = flagVisible ? CGRect(x: 0, y: gy, width: W, height: M.flagH) : .zero
        if flagVisible { gy += M.flagH + 6 }
        let groupVisible = groupsVisible
        groupBar.frame = groupVisible ? CGRect(x: 0, y: gy, width: W, height: M.groupH) : .zero
        if groupVisible { gy += M.groupH + 4 }
        episodeGrid.frame = CGRect(x: 0, y: gy, width: W, height: max(0, H - gy))

        indicator.center = view.center
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        playerLoadTask?.cancel()
        TVSpiderAuthAlert.dismissActive()   // 授权弹窗随详情页一起收尾,避免残留
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }
    private func sourceName(for key: String) -> String {
        if let n = SourceNameCache.shared.get(key) { return n }
        if let s = ApiConfig.shared.getSource(key: key) { return s.name }
        return key
    }

    /// 解析条目所属数据源:优先条目自带 sourceKey,兜底当前首页源。
    private func resolveBean() -> SourceBean {
        ApiConfig.shared.getSource(key: video.sourceKey)
            ?? ApiConfig.shared.homeSourceBean
            ?? SourceBean(key: "", name: "", api: "")
    }

    // MARK: - 信息栏

    private func refreshInfo() {
        let info = vodInfo
        titleLabel.text = (info?.name).flatMap { $0.isEmpty ? nil : $0 } ?? video.name
        let fields = DetailSpec.headline(source: sourceName(for: video.sourceKey),
                                        year: info?.year ?? video.year,
                                        area: info?.area ?? video.area,
                                        type: info?.typeName ?? video.type)
        if fields.isEmpty {
            headlineLabel.isHidden = true
        } else {
            headlineLabel.isHidden = false
            headlineLabel.attributedText = Self.joined(fields, size: 19)
        }
        setRow(actorLabel, DetailSpec.actorLabel, info?.actor ?? video.actor, 18)
        setRow(directorLabel, DetailSpec.directorLabel, info?.director ?? video.director, 18)
        setRow(playUrlLabel, DetailSpec.playUrlLabel, currentEpisodeURL(), 16)
        let raw = info?.des ?? video.des.replacingOccurrences(of: "<[^>]+>", with: "",
                                                             options: .regularExpression)
        setRow(desLabel, DetailSpec.desLabel, raw, 17)
        view.setNeedsLayout()
    }

    private func setRow(_ l: UILabel, _ name: String, _ value: String?, _ size: CGFloat) {
        guard let f = DetailSpec.field(name, value) else {
            l.attributedText = nil
            l.isHidden = true
            return
        }
        l.isHidden = false
        l.attributedText = Self.attr(f.label, f.value, size)
    }

    /// 「标签：值」——标签淡一档、值亮一档,和 iOS/iPad 信息栏一致。
    private static func attr(_ label: String, _ value: String, _ size: CGFloat) -> NSAttributedString {
        let s = NSMutableAttributedString(string: label, attributes: [
            .font: UIFont.systemFont(ofSize: size),
            .foregroundColor: UIColor.white.withAlphaComponent(0.55),
        ])
        s.append(NSAttributedString(string: value, attributes: [
            .font: UIFont.systemFont(ofSize: size),
            .foregroundColor: UIColor.white.withAlphaComponent(0.9),
        ]))
        return s
    }
    private static func joined(_ fields: [(label: String, value: String)],
                               size: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for f in fields {
            if out.length > 0 {
                out.append(NSAttributedString(string: "   ", attributes: [
                    .font: UIFont.systemFont(ofSize: size),
                ]))
            }
            out.append(attr(f.label, f.value, size))
        }
        return out
    }

    /// 当前选中集的播放地址(安卓 tvPlayUrl 显示的就是这一条)。
    private func currentEpisodeURL() -> String {
        let eps = allEpisodes()
        guard selectedEpisodeIdx >= 0, selectedEpisodeIdx < eps.count else { return "" }
        return eps[selectedEpisodeIdx].url
    }

    private func updateActionBar() {
        primaryButton.setTitle(DetailSpec.primaryTitle(hasInlinePlayer: false), for: .normal)
        quickSearchButton.setTitle(DetailSpec.quickSearchTitle, for: .normal)
        sortButton.setTitle(DetailSpec.sortTitle(reversed: isReversed), for: .normal)
        collectButton.setTitle(DetailSpec.collectTitle(collected: isCollected), for: .normal)
    }

    /// 收藏态要过 `actor DataStore`,只能异步读,所以单独刷。
    /// 先 `ensureLoaded()`:冷启动直接进详情时收藏数组还没读盘,不预热会读到空(显示"加入收藏")
    /// 而且后面的写入会以空数组落盘、把 collects.json 覆盖掉(见 DataStore.ensureLoaded 注释)。
    private func refreshCollectState() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await DataStore.shared.ensureLoaded()
            self.isCollected = await DataStore.shared.isCollected(vodId: self.video.id,
                                                                 sourceKey: self.video.sourceKey)
            self.collectButton.setTitle(DetailSpec.collectTitle(collected: self.isCollected),
                                        for: .normal)
        }
    }

    // MARK: - 剧集 / 分组

    private func allEpisodes() -> [VodInfo.Episode] {
        vodInfo?.playUrlMap[selectedFlag] ?? []
    }

    private func groupCount() -> Int {
        let n = allEpisodes().count
        guard groupSize > 0, n > 0 else { return 0 }
        return (n + groupSize - 1) / groupSize
    }

    /// 总数没超过一组容量就不显示分组条(安卓是 listSize > GroupCount 才 VISIBLE)。
    private var groupsVisible: Bool {
        DetailSpec.shouldShowGroups(count: allEpisodes().count, groupSize: groupSize)
            && groupCount() > 1
    }

    private func currentEpisodes() -> [VodInfo.Episode] {
        let eps = allEpisodes()
        guard groupsVisible, groupSize > 0 else { return eps }
        let s = currentGroup * groupSize
        guard s >= 0, s < eps.count else { return [] }
        return Array(eps[s..<min(s + groupSize, eps.count)])
    }

    /// 分组内下标 → 整个剧集列表里的下标。
    private func absoluteIndex(_ item: Int) -> Int {
        groupsVisible ? currentGroup * groupSize + item : item
    }
    /// 列数按**实际可用宽度**走 DetailSpec 的分档(1920 宽 → 8 列),每组容量跟着列数走。
    private func recomputeMetrics() {
        let w = view.bounds.width > 0 ? view.bounds.width : 1920
        columns = DetailSpec.episodeColumns(availableWidth: max(0, w - M.side * 2))
        groupSize = DetailSpec.groupSize(count: allEpisodes().count, columns: columns)
    }

    private func refreshEpisodes(keepGroup: Bool = false) {
        recomputeMetrics()
        let n = allEpisodes().count
        if !keepGroup, groupSize > 0, n > 0 {
            currentGroup = min(max(0, selectedEpisodeIdx), n - 1) / groupSize
        }
        currentGroup = min(currentGroup, max(0, groupCount() - 1))
        updateActionBar()
        refreshInfo()
        flagBar.reloadData()
        groupBar.reloadData()
        episodeGrid.reloadData()
        view.setNeedsLayout()
        // 详情加载完把焦点从「返回」挪到「立即播放」:遥控进页面就能直接按播放。
        // 只在焦点还停在「返回」时抢,用户已经自己走开了就别打断他。
        if backButton.isFocused, vodInfo != nil {
            view.layoutIfNeeded()   // 先出帧,不然焦点引擎找不到落点会静默失败
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    // MARK: - Data

    private func loadDetail() async {
        indicator.startAnimating()
        let bean = resolveBean()
        guard !bean.api.isEmpty else {
            indicator.stopAnimating()
            showError("找不到数据源")
            return
        }
        do {
            guard let info = try await src.getDetail(bean, vodId: video.id) else {
                indicator.stopAnimating()
                showError("暂无详情数据")
                return
            }
            // msg 非空且≠"数据列表"时按功能卡处理(如 jar 的"已清除xxx")→ 弹 msg + 退出详情
            if !info.msg.isEmpty, info.msg != "数据列表" {
                indicator.stopAnimating()
                let alert = UIAlertController(title: nil, message: info.msg, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
                    self?.navigationController?.popViewController(animated: true)
                })
                present(alert, animated: true)
                return
            }
            await MainActor.run {
                vodInfo = info
                selectedFlag = info.playFlag
                selectedEpisodeIdx = info.playIndex
                isReversed = info.reverseSort
                if info.pic.isEmpty, !video.pic.isEmpty { coverImageView.loadImage(url: video.pic) }
                else if !info.pic.isEmpty { coverImageView.loadImage(url: info.pic) }
                refreshEpisodes()
                indicator.stopAnimating()
            }
            // 续播记录在 actor DataStore 里,必须 await;拿到后再决定要不要弹网盘授权
            await restoreHistory()
            autoPresentAuthIfNeeded()
        } catch {
            indicator.stopAnimating()
            showError(error.localizedDescription)
        }
    }

    /// 恢复上次看到哪一集/哪一秒。只改选中态,不自动起播(tvOS 没有内嵌播放器,
    /// 自动起播会让用户一进详情就被拽进全屏播放器)。
    private func restoreHistory() async {
        await DataStore.shared.ensureLoaded()
        guard let st = await DataStore.shared.getPlaybackState(vodId: video.id,
                                                              sourceKey: video.sourceKey)
        else { return }
        guard let info = vodInfo, info.playFlags.contains(st.flag) else { return }
        // 伪视频/下载型不自动续播:详情已由播放/下载弹窗处理
        if let ep = info.currentEpisodes.first,
           (isDownloadPseudoSource && isDownloadTypeURL(ep.url)) || ep.url.contains("play404") { return }
        selectedFlag = st.flag; vodInfo?.playFlag = st.flag
        selectedEpisodeIdx = st.episodeIndex; vodInfo?.playIndex = st.episodeIndex
        resumeSec = st.progressSeconds
        refreshEpisodes()
    }

    private var isDownloadPseudoSource: Bool {
        let i = vodInfo
        return (i?.id.isEmpty ?? true) && (i?.name.isEmpty ?? true)
    }
    private func isDownloadTypeURL(_ u: String) -> Bool {
        !u.isEmpty && !u.contains("play404") && !u.contains("://")
    }

    // MARK: - 网盘授权(网盘直链源需推送 Cookie/Token 到 worker 才能解析)

    /// 分享页/空地址判定(对齐 iOS):quark+/ali+/driveUc+ 前缀、pan.quark.cn / drive.uc.cn
    /// 分享页、alipan.com / aliyundrive.com;已解析的 CDN 流带子域不算。
    private func isCloudDriveURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        let lower = t.lowercased()
        if lower.hasPrefix("quark+") || lower.hasPrefix("ali+") || lower.hasPrefix("aliyundrive+")
            || lower.hasPrefix("driveuc+") || lower.hasPrefix("uc+") { return true }
        if lower.hasPrefix("https://pan.quark.cn/") || lower.hasPrefix("http://pan.quark.cn/")
            || lower.hasPrefix("https://drive.uc.cn/") || lower.hasPrefix("http://drive.uc.cn/") { return true }
        return lower.contains("alipan.com") || lower.contains("aliyundrive.com")
    }

    /// 播放地址是空/网盘直链时弹授权:推送 Cookie/Token 到 worker,完成后重试播放。
    private func presentSpiderAuthOverlay(playUrl: String) {
        let mb = ApiConfig.shared.getSource(key: video.sourceKey)
        let hb = ApiConfig.shared.homeSourceBean
        guard let bean = mb ?? hb else {
            showError("找不到数据源")
            return
        }
        let proxyUrl = UserDefaults.standard.string(forKey: HawkConfig.SPIDER_PROXY_URL)
            ?? HawkConfig.SPIDER_PROXY_DEFAULT
        Task { [weak self] in
            guard let self else { return }
            let jarUrl = await SourceService.shared.spiderJarURL(for: bean)
            let jarKey = SourceService.md5Hex(jarUrl)
            await MainActor.run {
                TVSpiderAuthAlert.present(from: self,
                                        proxyUrl: proxyUrl,
                                        jarUrl: jarUrl,
                                        jarKey: jarKey,
                                        sourceKey: bean.key,
                                        api: bean.api,
                                        ext: bean.ext ?? "",
                                        playUrl: playUrl,
                                        onDone: { [weak self] in
                                            guard let self else { return }
                                            self.selectEpisode(index: self.selectedEpisodeIdx,
                                                               resumeAt: self.resumeSec)
                                        },
                                        onCancel: nil)
            }
        }
    }
    /// 详情加载完成后自动弹授权(网盘直链源):复用已选集(有恢复记录则是恢复的那一集);
    /// 已有弹窗在展示则跳过;推送过 Cookie 的源(已记录)不再每次自动弹,过期由播放路径兜底。
    private func autoPresentAuthIfNeeded() {
        guard vodInfo != nil, !TVSpiderAuthAlert.isActive else { return }
        if TVSpiderAuthAlert.isAuthorized(sourceKey: video.sourceKey) { return }
        let eps = allEpisodes()
        guard selectedEpisodeIdx < eps.count, isCloudDriveURL(eps[selectedEpisodeIdx].url) else { return }
        presentSpiderAuthOverlay(playUrl: eps[selectedEpisodeIdx].url)
    }

    // MARK: - 四个按钮

    /// 「立即播放」:tvOS 没有内嵌播放器,主按钮直接起播当前选中集(安卓 tvPlay 的 jumpToPlay 分支)。
    /// 带上 `resumeSec` —— 有续播记录时从上次的位置接着播。
    @objc private func playTapped() {
        selectEpisode(index: selectedEpisodeIdx, resumeAt: resumeSec)
    }

    /// 「快速搜索」:拿片名跨源搜一遍(安卓 startQuickSearch),结果里去掉当前这部片子本身。
    /// 白名单沿用搜索页的「指定搜索源」勾选,一个都没勾时按搜索页同样的话术拦下来。
    @objc private func quickSearchTapped() {
        let keyword = video.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { showNotice("片名为空,无法快速搜索"); return }
        // 全不选之后点快速搜索:searchAllStream 把空白名单当「不过滤」,不拦就变成静默搜全部源。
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
        let vc = TVQuickSearchViewController(keyword: keyword,
                                            excludeId: video.id,
                                            excludeSourceKey: video.sourceKey,
                                            sourceKeys: SearchSpec.whitelist(selection))
        vc.onPick = { [weak self] picked in
            guard let self, let nav = self.navigationController else { return }
            // 先把快搜页从栈里摘掉再推新详情,避免「详情→快搜→详情」的回退链越走越长
            var stack = nav.viewControllers
            if stack.last is TVQuickSearchViewController { stack.removeLast() }
            stack.append(TVDetailViewController(video: picked))
            nav.setViewControllers(stack, animated: true)
        }
        navigationController?.pushViewController(vc, animated: true)
    }

    /// 「倒序」:安卓 tvSort —— reverse() 反排所有 flag、playIndex 翻过来、重建分组条,
    /// 不重启播放(当前正在播的还是同一集,只是序号变了)。
    @objc private func sortTapped() {
        guard var info = vodInfo, !info.playUrlMap.isEmpty else { return }
        let count = (info.playUrlMap[selectedFlag] ?? []).count
        info.reverseSort.toggle()
        info.reverse()
        if count > 0 { info.playIndex = (count - 1) - selectedEpisodeIdx }
        vodInfo = info
        isReversed = info.reverseSort
        selectedEpisodeIdx = max(0, info.playIndex)
        LogManager.action(String(describing: Self.self), isReversed ? "剧集倒序" : "剧集正序")
        refreshEpisodes()
    }
    @objc private func toggleCollect() {
        LogManager.action(String(describing: Self.self), "收藏/取消收藏: \(video.name)")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let v = self.video
            await DataStore.shared.ensureLoaded()   // 冷启动直接进详情时不能以空数组落盘
            if await DataStore.shared.isCollected(vodId: v.id, sourceKey: v.sourceKey) {
                await DataStore.shared.removeCollect(vodId: v.id, sourceKey: v.sourceKey)
            } else {
                await DataStore.shared.addCollect(v)
            }
            self.isCollected = await DataStore.shared.isCollected(vodId: v.id, sourceKey: v.sourceKey)
            self.collectButton.setTitle(DetailSpec.collectTitle(collected: self.isCollected),
                                        for: .normal)
        }
    }

    // MARK: - 播放

    /// `resumeAt` 是起播位置(秒),默认 0 = 从头播。
    /// 续播记录走这里传进来 —— `restoreHistory()` 先设好 `resumeSec`,若本方法无条件把它清成 0,
    /// 「立即播放」就永远从头开始(iOS 端同一个坑,见 DetailViewController.selectEpisode 注释)。
    private func selectEpisode(index: Int, resumeAt: Double = 0) {
        guard vodInfo != nil else { return }
        let eps = allEpisodes()
        guard index >= 0, index < eps.count else { return }
        selectedEpisodeIdx = index; vodInfo?.playIndex = index; resumeSec = resumeAt
        episodeGrid.reloadData()
        refreshInfo()

        let url = eps[index].url
        // 伪视频($play404)与下载型(FongMi 等无 scheme 占位):都不进播放器,直接按标记处理
        if url.contains("play404") {
            showError("该集不可播或需升级源")
            return
        }
        if isDownloadPseudoSource && isDownloadTypeURL(url) {
            navigationController?.pushViewController(
                TVDownloadViewController(source: resolveBean(), video: video), animated: true)
            return
        }
        let flag = selectedFlag
        playerLoadTask?.cancel()
        playerLoadTask = Task { [weak self] in
            guard let self else { return }
            let bean = self.resolveBean()
            guard !bean.api.isEmpty else {
                await MainActor.run { self.showError("找不到数据源") }
                return
            }
            do {
                let result = try await SourceService.shared.getPlay(bean, flag: flag, url: url)
                // playerContent 返回空 url 时回退到剧集原始 url(网盘直链未授权时 url 为空,真实链接在 id/key 里)
                let ustr = (result["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
                let header = (result["header"] as? [String: String]) ?? [:]
                await MainActor.run { self.play(ustr: ustr, header: header) }
            } catch {
                await MainActor.run { self.showError(error.localizedDescription) }
            }
        }
    }
    private func play(ustr: String, header: [String: String]) {
        // 网盘分享页(quark+/ali+/driveUc+ 前缀、pan.quark.cn/drive.uc.cn 分享页)或空地址
        // → 需授权推送才能解析,弹授权浮层而非直接报错;已解析的 CDN 流带子域不算,直接进播放器。
        if isCloudDriveURL(ustr) {
            presentSpiderAuthOverlay(playUrl: ustr)
            return
        }
        guard let u = URL(string: ustr) else {
            showError("无效的播放地址")
            return
        }
        if playerVC == nil {
            let p = TVPlayerViewController()
            p.onPreviousEpisode = { [weak self] in self?.previousEpisode() }
            p.onNextEpisode = { [weak self] in self?.nextEpisode() }
            playerVC = p
            navigationController?.pushViewController(p, animated: true)
        }
        let total = allEpisodes().count
        let hasPrev = selectedEpisodeIdx > 0
        let hasNext = selectedEpisodeIdx + 1 < total
        playerVC?.load(url: u, title: video.name,
                       subtitle: "\(selectedFlag) · 第\(selectedEpisodeIdx + 1)集",
                       resumeAt: resumeSec, hasPrevEpisode: hasPrev, hasNextEpisode: hasNext,
                       headers: header)
    }

    private func previousEpisode() { selectEpisode(index: selectedEpisodeIdx - 1) }
    private func nextEpisode() { selectEpisode(index: selectedEpisodeIdx + 1) }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从播放器返回:取播放进度写历史(DataStore 是 actor,只能异步写)
        if let p = playerVC {
            let st = VodPlaybackState(flag: selectedFlag, episodeIndex: selectedEpisodeIdx,
                                      progressSeconds: p.currentTime)
            // 同步回本页的续播位置:再按一次「立即播放」应该接着刚才那儿播,而不是回到更早的记录
            resumeSec = p.currentTime
            let v = video
            let note = "第\(selectedEpisodeIdx + 1)集"
            Task {
                await DataStore.shared.ensureLoaded()   // 不预热会以空数组落盘、覆盖 records.json
                await DataStore.shared.addRecord(v, playNote: note, state: st)
            }
            playerVC = nil
        }
        updateActionBar()
        refreshCollectState()
    }

    private func showNotice(_ message: String) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default))
        present(a, animated: true)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
            self?.playTapped()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - CollectionView(flag 线路条 + 分组胶囊条 + 剧集网格)

extension TVDetailViewController: UICollectionViewDelegate, UICollectionViewDataSource,
                                 UICollectionViewDelegateFlowLayout {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if cv === flagBar { return vodInfo?.playFlags.count ?? 0 }
        if cv === groupBar { return groupsVisible ? groupCount() : 0 }
        return currentEpisodes().count
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        if cv === flagBar {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "f", for: i) as! TVFlagCell
            let flags = vodInfo?.playFlags ?? []
            guard i.item < flags.count else { return cell }
            cell.configure(flags[i.item], selected: flags[i.item] == selectedFlag)
            return cell
        }
        if cv === groupBar {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "g", for: i) as! TVGroupChipCell
            let titles = groupTitles()
            guard i.item < titles.count else { return cell }
            cell.configure(titles[i.item], selected: i.item == currentGroup)
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "e", for: i) as! TVEpisodeCell
        let eps = currentEpisodes()
        guard i.item < eps.count else { return cell }
        cell.configure(text: eps[i.item].name, isSelected: absoluteIndex(i.item) == selectedEpisodeIdx)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        if cv === flagBar {
            let flags = vodInfo?.playFlags ?? []
            guard i.item < flags.count, flags[i.item] != selectedFlag else { return }
            LogManager.action(String(describing: Self.self), "切换片源: \(flags[i.item])")
            selectedFlag = flags[i.item]; vodInfo?.playFlag = selectedFlag
            selectedEpisodeIdx = 0; vodInfo?.playIndex = 0
            currentGroup = 0
            refreshEpisodes(keepGroup: true)
        } else if cv === groupBar {
            guard i.item != currentGroup else { return }
            currentGroup = i.item
            groupBar.reloadData()
            episodeGrid.reloadData()
        } else {
            selectEpisode(index: absoluteIndex(i.item))
        }
    }

    /// 分组标签,如 `1 - 20`;倒序时标号从大到小。
    private func groupTitles() -> [String] {
        DetailSpec.groupTitles(count: allEpisodes().count, groupSize: groupSize, reversed: isReversed)
    }
    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if cv === flagBar {
            let flags = vodInfo?.playFlags ?? []
            guard indexPath.item < flags.count else { return .zero }
            // 量宽必须用 cell 真正显示的那个 font,否则 30 号字用 16 号量 → 文字被截断
            let tw = (flags[indexPath.item] as NSString)
                .size(withAttributes: [.font: TVFlagCell.font]).width
            return CGSize(width: max(140, ceil(tw) + 44), height: M.flagH - 8)
        }
        if cv === groupBar {
            let titles = groupTitles()
            guard indexPath.item < titles.count else { return .zero }
            let tw = (titles[indexPath.item] as NSString)
                .size(withAttributes: [.font: TVGroupChipCell.font]).width
            return CGSize(width: max(150, ceil(tw) + 40), height: M.groupH - 8)
        }
        let inner = max(0, cv.bounds.width - M.side * 2 - CGFloat(max(1, columns) - 1) * M.epGap)
        let w = floor(inner / CGFloat(max(1, columns)))
        return CGSize(width: max(60, w), height: M.epH)
    }
}

// MARK: - 四个彩色按钮

/// 详情页动作按钮:底色由 `DetailSpec` 指定(四端统一的四色,不跟 tvOS 主题走),
/// 焦点态 = 放大 + 白描边 —— 纯放大在这几个饱和底色上不够明显。
private final class TVDetailActionButton: TVFocusableView {
    init(colorHex: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor(hex: colorHex)
        setTitleColor(.white, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.7
        titleLabel?.lineBreakMode = .byClipping
        layer.cornerRadius = 12
        layer.borderColor = UIColor.white.cgColor
        focusScale = 1.08
        focusShadowRadius = 14
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            self?.layer.borderWidth = focused ? 3 : 0
        }
    }
}

// MARK: - flag 线路条

/// flag(播放线路)cell:纯文字 + 选中时底部蓝色横线(安卓 shape_source_flag_line #1890FF)。
/// 不复用 `TVCategoryPillCell` —— 那个是首页分类条在用的橙线 30 号字,改它会连带动首页。
private final class TVFlagCell: UICollectionViewCell {
    static let font = UIFont.systemFont(ofSize: 24, weight: .semibold)
    private let label = UILabel()
    private let underline = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        label.font = TVFlagCell.font
        contentView.addSubview(label)
        underline.backgroundColor = UIColor(hex: DetailSpec.flagUnderlineHex)
        underline.layer.cornerRadius = 2
        underline.isHidden = true
        contentView.addSubview(underline)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ name: String, selected: Bool) {
        label.text = name
        label.textColor = selected ? .white : UIColor.white.withAlphaComponent(0.6)
        underline.isHidden = !selected
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
        let uw = min(bounds.width - 20, max(48, (label.intrinsicContentSize.width + 12)))
        underline.frame = CGRect(x: (bounds.width - uw) / 2,
                                 y: bounds.height - 10,
                                 width: uw,
                                 height: 4)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.12, y: 1.12) : .identity
            if focused {
                self.label.textColor = .white
            } else if self.underline.isHidden {
                self.label.textColor = UIColor.white.withAlphaComponent(0.6)
            }
        }
    }

    override var canBecomeFocused: Bool { true }
}
// MARK: - 分组 chip(1 - 30 / 31 - 48)

/// 剧集分组 chip:固定的半透明深灰底(安卓 #3D3D3D @42%),选中只把文字染成青色,
/// 和剧集格子保持同一套视觉规则。
private final class TVGroupChipCell: UICollectionViewCell {
    static let font = UIFont.systemFont(ofSize: 20, weight: .medium)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true
        contentView.backgroundColor = UIColor(hex: DetailSpec.chipHex)
            .withAlphaComponent(DetailSpec.chipAlpha)
        label.font = TVGroupChipCell.font
        label.textAlignment = .center
        label.textColor = .white
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ text: String, selected: Bool) {
        label.text = text
        label.textColor = selected ? UIColor(hex: DetailSpec.episodeSelectedHex) : .white
        label.font = .systemFont(ofSize: 20, weight: selected ? .bold : .medium)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
            self.contentView.backgroundColor = focused
                ? UIColor.white.withAlphaComponent(0.28)
                : UIColor(hex: DetailSpec.chipHex).withAlphaComponent(DetailSpec.chipAlpha)
        }
    }

    override var canBecomeFocused: Bool { true }
}
// MARK: - 快速搜索(全屏页)

/// 详情页「快速搜索」:拿当前片名去其它源搜同名影片,选一条直接跳那一源的详情。
/// 对齐安卓 `DetailActivity.quickSearch`(结果里滤掉当前这条:同源 + 同 id)。
/// tvOS 上不用弹窗而是推一个整页 —— 遥控器在半屏浮层里容易把焦点困住,
/// 和「指定搜索源」页(`TVSearchSourcePickerViewController`)保持同一种呈现方式。
final class TVQuickSearchViewController: UIViewController,
                                        UICollectionViewDelegate, UICollectionViewDataSource,
                                        UICollectionViewDelegateFlowLayout {
    var onPick: ((Movie.Video) -> Void)?

    private let keyword: String
    private let excludeId: String
    private let excludeSourceKey: String
    private let sourceKeys: [String]?

    private var results: [Movie.Video] = []
    private var searchTask: Task<Void, Never>?
    private var finished = false

    private enum QM {
        static let side: CGFloat = 80
        static let topBarH: CGFloat = 50
        static let rowH: CGFloat = 76
        static let rowGap: CGFloat = 14
    }

    private let backButton: UIButton = {
        let b = UIButton(type: .system)
        b.setTitle("← 返回", for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        b.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        b.layer.cornerRadius = 10
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 16)
        return b
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 28, weight: .bold)
        l.textColor = .white
        return l
    }()

    private let emptyLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 24)
        l.textColor = UIColor.white.withAlphaComponent(0.55)
        l.textAlignment = .center
        l.numberOfLines = 0
        l.isHidden = true
        return l
    }()
    private lazy var list: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.scrollDirection = .vertical
        l.minimumLineSpacing = QM.rowGap
        l.sectionInset = UIEdgeInsets(top: 4, left: QM.side, bottom: 60, right: QM.side)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVQuickPickRowCell.self, forCellWithReuseIdentifier: "q")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let spinner = UIActivityIndicatorView(style: .large)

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
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        backButton.addTarget(self, action: #selector(goBack), for: .primaryActionTriggered)
        titleLabel.text = DetailSpec.quickSearchCountText(keyword: keyword, count: 0,
                                                         finished: false)
        list.delegate = self
        list.dataSource = self
        spinner.color = .white
        for v in [backButton, titleLabel, list, emptyLabel, spinner] as [UIView] {
            view.addSubview(v)
        }
        startSearch()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        backButton.frame = CGRect(x: QM.side, y: 24, width: 118, height: QM.topBarH)
        titleLabel.frame = CGRect(x: backButton.frame.maxX + 24, y: 24,
                                  width: max(0, W - backButton.frame.maxX - 24 - QM.side),
                                  height: QM.topBarH)
        let top = backButton.frame.maxY + 18
        list.frame = CGRect(x: 0, y: top, width: W, height: max(0, view.bounds.height - top))
        emptyLabel.frame = CGRect(x: QM.side, y: top + 120,
                                  width: max(0, W - QM.side * 2), height: 80)
        spinner.center = CGPoint(x: W / 2, y: top + 80)
    }
    /// 结果还没来之前把焦点留在「返回」上;有结果后交给列表,遥控器一按下就能选片。
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        results.isEmpty ? [backButton] : [list]
    }

    @objc private func goBack() {
        searchTask?.cancel()
        navigationController?.popViewController(animated: true)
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
                let wasEmpty = self.results.isEmpty
                self.results.append(contentsOf: fresh)
                self.refresh()
                // 首批结果到位时把焦点从「返回」挪到列表,省一次下键。
                // 先强制布局:cell 还没生成的时候焦点引擎在 list 里找不到落点会直接放弃。
                if wasEmpty {
                    self.list.layoutIfNeeded()
                    self.setNeedsFocusUpdate()
                    self.updateFocusIfNeeded()
                }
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
        list.reloadData()
        emptyLabel.text = DetailSpec.quickSearchEmpty
        emptyLabel.isHidden = !(results.isEmpty && finished)
    }

    // MARK: 列表

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        results.count
    }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "q", for: i) as! TVQuickPickRowCell
        let v = results[i.item]
        let src = SourceNameCache.shared.get(v.sourceKey)
            ?? ApiConfig.shared.getSource(key: v.sourceKey)?.name
            ?? v.sourceKey
        cell.configure(v, sourceName: src)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        guard i.item < results.count else { return }
        searchTask?.cancel()
        onPick?(results[i.item])
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt i: IndexPath) -> CGSize {
        CGSize(width: max(1, cv.bounds.width - QM.side * 2), height: QM.rowH)
    }
}

/// 快搜结果行:片名一行 + 「源名 · 备注」一行,聚焦时整行反白放大。
private final class TVQuickPickRowCell: UICollectionViewCell {
    private let nameLabel = UILabel()
    private let noteLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        contentView.layer.cornerRadius = 10
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        contentView.clipsToBounds = true
        nameLabel.font = .systemFont(ofSize: 26, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingTail
        noteLabel.font = .systemFont(ofSize: 20)
        noteLabel.textColor = UIColor(hex: "9AA6BF")
        noteLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(nameLabel)
        contentView.addSubview(noteLabel)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ v: Movie.Video, sourceName: String) {
        nameLabel.text = v.name
        let extra = v.note.isEmpty ? v.year : v.note
        noteLabel.text = DetailSpec.quickSearchNote(source: sourceName, note: extra)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 20
        let w = max(0, contentView.bounds.width - inset * 2)
        nameLabel.frame = CGRect(x: inset, y: 10, width: w, height: 32)
        noteLabel.frame = CGRect(x: inset, y: 44, width: w, height: 24)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
            self.contentView.backgroundColor = focused
                ? UIColor(hex: DetailSpec.quickSearchColorHex).withAlphaComponent(0.85)
                : UIColor.white.withAlphaComponent(0.07)
            self.noteLabel.textColor = focused
                ? UIColor.white.withAlphaComponent(0.9)
                : UIColor(hex: "9AA6BF")
        }
    }
}
