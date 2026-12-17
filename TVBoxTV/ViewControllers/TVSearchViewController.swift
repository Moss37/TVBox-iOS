import UIKit

/// tvOS 搜索页(三栏,对齐安卓 TVBox `SearchActivity` 的布局):
/// ① 左栏:[返回][指定搜索源] → 输入框 → [搜索][清空] → [远程搜索][删除] → A–Z+0–9 六列键盘网格;
/// ② 中栏:热门搜索(复用豆瓣热播榜接口,选中即搜);
/// ③ 右栏:空闲时是搜索历史,搜索后按设置里的「搜索视图」显示文字行(源名+片名+备注)或海报网格。
///
/// 所有可交互元素都能聚焦,遥控左右键在三栏之间移动(UIKit 焦点引擎按几何位置自动路由,
/// 不需要手写 focusGuide);常量与偏好读写走四端共用的 `SearchSpec`。
final class TVSearchViewController: UIViewController {

    // MARK: - 状态

    private let initialKeyword: String?
    private var results: [Movie.Video] = []
    private var hotWords: [Movie.Video] = []
    private var historyList: [String] = SearchSpec.history
    /// sourceKey → 源名。结果行左侧要显示源名,而结果条目里只有 key。
    private var sourceNames: [String: String] = [:]
    /// 「指定搜索源」列表的候选(可搜 + 受支持的源)
    private var pickableSources: [SourceBean] = []
    /// 已勾选的源 key;`nil` = 全选(默认)。多选,对齐安卓 `SearchCheckboxDialog`。
    private var selectedSourceKeys: Set<String>? = SearchSpec.storedSelection()
    /// 右栏形态:false=搜索历史,true=搜索结果
    private var isShowingResults = false
    /// 结果区形态:安卓 HawkConfig.SEARCH_VIEW,0=文字列表(默认)、1=缩略图
    private let textMode = SearchSpec.isTextResultMode
    private var isSearching = false
    private var searchTask: Task<Void, Never>?
    private var hotTask: Task<Void, Never>?

    // MARK: - 尺寸(1920×1080 为准,720p 机型按比例收窄)

    private enum M {
        static let outer: CGFloat = 48
        static let gap: CGFloat = 20
        static let rowH: CGFloat = 62
        static let keyH: CGFloat = 64
        static let keyGap: CGFloat = 10
        static let leftMax: CGFloat = 470
        static let leftMin: CGFloat = 360
        static let leftRatio: CGFloat = 0.26
        static let hotW: CGFloat = 320
        static let hotRowH: CGFloat = 58
        static let historyRowH: CGFloat = 62
        static let resultRowH: CGFloat = 70
        static let corner: CGFloat = 12
        static let bodySize: CGFloat = 22
        static let titleSize: CGFloat = 26
        static let keySize: CGFloat = 26
        static let posterTarget: CGFloat = 200
    }

    // MARK: - 控件

    private let backBtn = TVSearchButton()
    private let sourceBtn = TVSearchButton()
    private let field = TVSearchField()
    private let searchBtn = TVSearchButton()
    private let clearBtn = TVSearchButton()
    private let remoteBtn = TVSearchButton()
    private let deleteBtn = TVSearchButton()
    private let clearHistoryBtn = TVSearchButton()

    private let keyGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = M.keyGap; l.minimumLineSpacing = M.keyGap
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 40, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVSearchKeyCell.self, forCellWithReuseIdentifier: "k")
        cv.remembersLastFocusedIndexPath = true
        cv.contentInsetAdjustmentBehavior = .never
        return cv
    }()

    private let hotTitle = UILabel()
    private let rightTitle = UILabel()

    private let hotCollection = TVSearchViewController.makeList(cell: TVSearchPillCell.self, id: "p")
    private let historyCollection = TVSearchViewController.makeList(cell: TVSearchPillCell.self, id: "p")

    private let resultCollection: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 80, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVSearchResultRowCell.self, forCellWithReuseIdentifier: "r")
        cv.register(TVPosterCardCell.self, forCellWithReuseIdentifier: "v")
        cv.remembersLastFocusedIndexPath = true
        cv.contentInsetAdjustmentBehavior = .never
        return cv
    }()

    private let spinner = UIActivityIndicatorView(style: .large)
    private let emptyLabel = UILabel()

    /// 中栏热门 / 右栏历史都是「单列可聚焦胶囊」,布局参数完全一样,建一个工厂省掉重复。
    private static func makeList(cell: UICollectionViewCell.Type, id: String) -> UICollectionView {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 0; l.minimumLineSpacing = 12
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 60, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(cell, forCellWithReuseIdentifier: id)
        cv.remembersLastFocusedIndexPath = true
        cv.contentInsetAdjustmentBehavior = .never
        return cv
    }

    // MARK: - 生命周期

    init(initialKeyword: String? = nil) {
        self.initialKeyword = initialKeyword
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        searchTask?.cancel()
        hotTask?.cancel()
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        buildLeftColumn()
        buildMiddleColumn()
        buildRightColumn()

        loadSourceNames()
        loadHotWords()
        showHistory()

        if let keyword = initialKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !keyword.isEmpty {
            field.text = keyword
            doSearch(keyword)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从详情/嵌套搜索返回时历史可能已变(嵌套页也会写历史)
        historyList = SearchSpec.history
        if !isShowingResults { showHistory() }
    }

    /// 首次进入把焦点放输入框;已有结果时优先结果区,
    /// 这样流式 reload 万一把焦点顶掉,也会落回结果列表而不是跳回左栏。
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if isShowingResults && !results.isEmpty { return [resultCollection, field] }
        if !isShowingResults && !historyList.isEmpty { return [field, historyCollection] }
        return [field]
    }

    // MARK: - 搭建

    private func buildLeftColumn() {
        backBtn.style("返回", icon: "chevron.left", fontSize: M.bodySize, corner: M.corner)
        sourceBtn.style("指定搜索源", fontSize: M.bodySize, corner: M.corner)
        searchBtn.style("搜索", accent: true, fontSize: M.bodySize, corner: M.corner)
        clearBtn.style("清空", fontSize: M.bodySize, corner: M.corner)
        remoteBtn.style(SearchSpec.remoteSearchTitle, fontSize: M.bodySize, corner: M.corner)
        deleteBtn.style("删除", fontSize: M.bodySize, corner: M.corner)

        backBtn.addTarget(self, action: #selector(goBack), for: .primaryActionTriggered)
        sourceBtn.addTarget(self, action: #selector(pickSource), for: .primaryActionTriggered)
        searchBtn.addTarget(self, action: #selector(submit), for: .primaryActionTriggered)
        clearBtn.addTarget(self, action: #selector(clearInput), for: .primaryActionTriggered)
        remoteBtn.addTarget(self, action: #selector(remoteSearch), for: .primaryActionTriggered)
        deleteBtn.addTarget(self, action: #selector(deleteLast), for: .primaryActionTriggered)
        [backBtn, sourceBtn, searchBtn, clearBtn, remoteBtn, deleteBtn].forEach { view.addSubview($0) }

        field.prepare(fontSize: M.bodySize, corner: M.corner)
        field.delegate = self
        view.addSubview(field)

        keyGrid.delegate = self; keyGrid.dataSource = self
        view.addSubview(keyGrid)
        updateSourceButtonTitle()
    }

    private func buildMiddleColumn() {
        hotTitle.text = "热门搜索"
        hotTitle.textColor = .white
        hotTitle.textAlignment = .center      // 参考图里标题居中压在词条列上方
        hotTitle.font = .systemFont(ofSize: M.titleSize, weight: .semibold)
        view.addSubview(hotTitle)

        hotCollection.delegate = self; hotCollection.dataSource = self
        view.addSubview(hotCollection)
    }

    private func buildRightColumn() {
        rightTitle.textColor = .white
        rightTitle.font = .systemFont(ofSize: M.titleSize, weight: .semibold)
        view.addSubview(rightTitle)

        clearHistoryBtn.style("清空历史", fontSize: M.bodySize, corner: M.corner)
        clearHistoryBtn.addTarget(self, action: #selector(clearHistory), for: .primaryActionTriggered)
        view.addSubview(clearHistoryBtn)

        historyCollection.delegate = self; historyCollection.dataSource = self
        resultCollection.delegate = self; resultCollection.dataSource = self
        view.addSubview(historyCollection)
        view.addSubview(resultCollection)

        spinner.color = UIColor(hex: "FF8C00")
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)

        emptyLabel.textColor = UIColor(hex: "6E7893")
        emptyLabel.font = .systemFont(ofSize: M.bodySize)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 2
        view.addSubview(emptyLabel)
    }

    // MARK: - 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // tvOS 不上报安全区(过扫描区已被 UIScreen 排除),这里用固定外边距;
        // 万一某些机型报了安全区就取两者较大值,免得贴边被切。
        let sa = view.safeAreaInsets
        let x0 = max(M.outer, sa.left)
        let y0 = max(M.outer, sa.top)
        let bottom = view.bounds.height - max(M.outer, sa.bottom)
        let totalW = max(1, view.bounds.width - x0 - max(M.outer, sa.right))
        let leftW = max(M.leftMin, min(M.leftMax, totalW * M.leftRatio))
        let hotW = min(M.hotW, max(120, (totalW - leftW - M.gap * 2) * 0.35))
        let rightX = x0 + leftW + M.gap + hotW + M.gap
        let rightW = max(160, x0 + totalW - rightX)

        // ── 左栏
        var y = y0
        let backW = max(120, leftW * 0.3)
        backBtn.frame = CGRect(x: x0, y: y, width: backW, height: M.rowH)
        sourceBtn.frame = CGRect(x: x0 + backW + M.gap, y: y,
                                 width: max(0, leftW - backW - M.gap), height: M.rowH)
        y += M.rowH + M.gap
        field.frame = CGRect(x: x0, y: y, width: leftW, height: M.rowH)
        y += M.rowH + M.gap
        let halfW = (leftW - M.gap) / 2
        searchBtn.frame = CGRect(x: x0, y: y, width: halfW, height: M.rowH)
        clearBtn.frame = CGRect(x: x0 + halfW + M.gap, y: y, width: halfW, height: M.rowH)
        y += M.rowH + M.gap
        remoteBtn.frame = CGRect(x: x0, y: y, width: halfW, height: M.rowH)
        deleteBtn.frame = CGRect(x: x0 + halfW + M.gap, y: y, width: halfW, height: M.rowH)
        y += M.rowH + M.gap + 4

        // 键盘网格:6 列铺满左栏,行高固定;1080p 六行放得下,720p 放不下就上下滚。
        keyGrid.frame = CGRect(x: x0, y: y, width: leftW, height: max(0, bottom - y))

        // ── 中栏
        let hotX = x0 + leftW + M.gap
        hotTitle.frame = CGRect(x: hotX, y: y0, width: hotW, height: M.rowH)
        let hotListY = y0 + M.rowH + 8
        hotCollection.frame = CGRect(x: hotX, y: hotListY, width: hotW, height: max(0, bottom - hotListY))

        // ── 右栏
        let clearW: CGFloat = 160
        rightTitle.frame = CGRect(x: rightX, y: y0,
                                  width: max(0, rightW - clearW - M.gap), height: M.rowH)
        clearHistoryBtn.frame = CGRect(x: rightX + rightW - clearW, y: y0, width: clearW, height: M.rowH)
        let listY = y0 + M.rowH + 8
        let listFrame = CGRect(x: rightX, y: listY, width: rightW, height: max(0, bottom - listY))
        historyCollection.frame = listFrame
        resultCollection.frame = listFrame
        emptyLabel.frame = CGRect(x: rightX, y: listY + 40, width: rightW, height: 80)
        spinner.center = CGPoint(x: rightX + rightW / 2, y: listY + 140)
    }

    // MARK: - 交互

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    @objc private func submit() { doSearch(field.text ?? "") }

    /// 「清空」只清输入框(对齐安卓 SearchActivity),不动右栏已有结果。
    @objc private func clearInput() { field.text = "" }

    /// 「删除」= 退格一个字符(屏上字母键盘的配套键)。
    @objc private func deleteLast() {
        guard let t = field.text, !t.isEmpty else { return }
        field.text = String(t.dropLast())
    }

    @objc private func remoteSearch() {
        let alert = UIAlertController(title: SearchSpec.remoteSearchTitle,
                                     message: SearchSpec.remoteSearchMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    @objc private func clearHistory() {
        LogManager.action(String(describing: Self.self), "清空搜索历史")
        SearchSpec.clearHistory()
        historyList = []
        showHistory()
    }

    /// 指定搜索源:tvOS 用可聚焦的多列勾选页(默认全部勾上,顶部带 全选 / 全不选)。
    @objc private func pickSource() {
        let available = pickableSources.map(\.key)
        let picker = TVSearchSourcePickerViewController(
            sources: pickableSources,
            selected: selectedSourceKeys ?? Set(available)) { [weak self] keys in
                guard let self else { return }
                self.selectedSourceKeys = SearchSpec.saveSelection(keys, available: available)
                self.updateSourceButtonTitle()
            }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func updateSourceButtonTitle() {
        let available = pickableSources.map(\.key)
        let title = SearchSpec.sourceButtonTitle(selectedSourceKeys, available: available,
                                                 name: { self.sourceNames[$0] ?? $0 })
        sourceBtn.setTitle(title, for: .normal)
        sourceBtn.setHighlightedTint(!SearchSpec.isAllSelected(selectedSourceKeys, available: available))
    }

    // MARK: - 数据

    private func loadSourceNames() {
        Task { @MainActor in
            let sources = ApiConfig.shared.sourceBeanList
            var map: [String: String] = [:]
            for s in sources { map[s.key] = s.name }
            sourceNames = map
            pickableSources = sources.filter { $0.isSupported && $0.isSearchable }
            // 配置换了、原来勾的源没了 → 交集后为空就回落「全选」,免得一直搜不出东西还看不出原因
            selectedSourceKeys = SearchSpec.reconcileSelection(selectedSourceKeys,
                                                              available: pickableSources.map(\.key))
            updateSourceButtonTitle()
            if isShowingResults && textMode { resultCollection.reloadData() }
        }
    }

    private func loadHotWords() {
        hotTask?.cancel()
        hotTask = Task { @MainActor in
            let list = (try? await SourceService.shared.getDoubanHot()) ?? []
            guard !Task.isCancelled else { return }
            hotWords = list
            hotCollection.reloadData()
        }
    }

    private func doSearch(_ keyword: String) {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        // 全不选之后点搜索:安卓那边是 Toast「没有指定搜索源」。这里必须显式拦下——
        // searchAllStream 会把空白名单当成「不过滤」,不拦就变成静默搜全部源。
        if let picked = selectedSourceKeys, picked.isEmpty {
            let alert = UIAlertController(title: SearchSpec.sourcePickerTitle,
                                          message: SearchSpec.noSourceSelectedMessage,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            present(alert, animated: true)
            return
        }
        let keys = SearchSpec.whitelist(selectedSourceKeys)
        LogManager.action(String(describing: Self.self),
                          "搜索: \(kw) 源=\(keys?.joined(separator: ",") ?? "全部")")
        searchTask?.cancel()
        field.text = kw
        historyList = SearchSpec.addHistory(kw)
        results = []
        isSearching = true
        showResults()
        spinner.startAnimating()

        searchTask = Task { @MainActor in
            let stream = await SourceService.shared.searchAllStream(keyword: kw, sourceKeys: keys)
            for await videos in stream {
                guard !Task.isCancelled else { break }
                results.append(contentsOf: videos)
                reloadResults()
            }
            guard !Task.isCancelled else { return }
            isSearching = false
            spinner.stopAnimating()
            reloadResults()
        }
    }

    // MARK: - 右栏两态

    private func showHistory() {
        isShowingResults = false
        isSearching = false
        rightTitle.text = "搜索历史"
        clearHistoryBtn.isHidden = historyList.isEmpty
        historyCollection.isHidden = false
        resultCollection.isHidden = true
        spinner.stopAnimating()
        emptyLabel.text = historyList.isEmpty ? "还没有搜索记录\n用左侧输入框或字母键盘开始搜索" : ""
        emptyLabel.isHidden = !historyList.isEmpty
        historyCollection.reloadData()
    }

    private func showResults() {
        isShowingResults = true
        clearHistoryBtn.isHidden = true
        historyCollection.isHidden = true
        resultCollection.isHidden = false
        emptyLabel.isHidden = true
        reloadResults()
    }

    private func reloadResults() {
        rightTitle.text = results.isEmpty ? "搜索结果" : "搜索结果 \(results.count)"
        resultCollection.reloadData()
        if results.isEmpty {
            emptyLabel.text = isSearching ? "" : "无搜索结果"
            emptyLabel.isHidden = isSearching
        } else {
            emptyLabel.isHidden = true
        }
    }

    private func open(_ video: Movie.Video) {
        LogManager.action(String(describing: Self.self), "选中: \(video.name)")
        // 先 trim 再按前缀判定(`contains` 会把 id 里恰好带 msearch: 的正常条目误判)
        let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedID.isEmpty || normalizedID.lowercased().hasPrefix("msearch:") {
            // 嵌套 push 而不是原地重搜:返回时还能回到上一层结果
            navigationController?.pushViewController(
                TVSearchViewController(initialKeyword: video.name), animated: true)
        } else {
            navigationController?.pushViewController(TVDetailViewController(video: video), animated: true)
        }
    }

    private func sourceName(for video: Movie.Video) -> String {
        if let n = sourceNames[video.sourceKey], !n.isEmpty { return n }
        if let n = SourceNameCache.shared.get(video.sourceKey), !n.isEmpty { return n }
        return video.sourceKey
    }
}

// MARK: - 输入框(tvOS:聚焦后按选择键弹全屏键盘)

extension TVSearchViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
        submit()
        return true
    }
}

// MARK: - 四个列表(左栏键盘 / 中栏热门 / 右栏历史 / 右栏结果)

extension TVSearchViewController: UICollectionViewDelegate, UICollectionViewDataSource,
                                  UICollectionViewDelegateFlowLayout {

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        if cv === keyGrid { return SearchSpec.keys.count }
        if cv === hotCollection { return hotWords.count }
        if cv === historyCollection { return historyList.count }
        return results.count
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        if cv === keyGrid {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "k", for: i) as! TVSearchKeyCell
            cell.configure(SearchSpec.keys[i.item], fontSize: M.keySize, corner: M.corner - 2)
            return cell
        }
        if cv === hotCollection {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "p", for: i) as! TVSearchPillCell
            cell.configure(hotWords[i.item].name, fontSize: M.bodySize - 1, corner: M.corner, icon: nil)
            return cell
        }
        if cv === historyCollection {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "p", for: i) as! TVSearchPillCell
            cell.configure(historyList[i.item], fontSize: M.bodySize, corner: M.corner,
                           icon: "clock.arrow.circlepath")
            return cell
        }
        if textMode {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "r", for: i) as! TVSearchResultRowCell
            let v = results[i.item]
            cell.configure(v, sourceName: sourceName(for: v), fontSize: M.bodySize, corner: M.corner)
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "v", for: i) as! TVPosterCardCell
        cell.configure(results[i.item])
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        if cv === keyGrid {
            guard i.item < SearchSpec.keys.count else { return }
            field.text = (field.text ?? "") + SearchSpec.keys[i.item]
            return
        }
        if cv === hotCollection {
            guard i.item < hotWords.count else { return }
            doSearch(hotWords[i.item].name)
            return
        }
        if cv === historyCollection {
            guard i.item < historyList.count else { return }
            doSearch(historyList[i.item])
            return
        }
        guard i.item < results.count else { return }
        open(results[i.item])
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt i: IndexPath) -> CGSize {
        if cv === keyGrid {
            let cols = CGFloat(SearchSpec.keyColumns)
            let w = floor((max(1, cv.bounds.width) - (cols - 1) * M.keyGap) / cols)
            return CGSize(width: max(1, w), height: M.keyH)
        }
        if cv === hotCollection { return CGSize(width: max(1, cv.bounds.width), height: M.hotRowH) }
        if cv === historyCollection { return CGSize(width: max(1, cv.bounds.width), height: M.historyRowH) }
        if textMode { return CGSize(width: max(1, cv.bounds.width), height: M.resultRowH) }
        // 海报网格:右栏比整屏窄,列数按目标卡宽算,别沿用首页的固定 5 列
        let gap = (layout as? UICollectionViewFlowLayout)?.minimumInteritemSpacing ?? 14
        let paneW = max(1, cv.bounds.width)
        let raw = ((paneW + gap) / (M.posterTarget + gap)).rounded()
        let cols = CGFloat(min(6, max(2, Int(raw.isFinite ? raw : 4))))
        let w = max(1, (paneW - (cols - 1) * gap) / cols)
        return CGSize(width: w, height: w * 1.75)
    }
}

// MARK: - 左栏控件(遥控焦点版)

/// 可聚焦按钮:未聚焦半透明底 + 细边框,聚焦橙色实底 + 轻微放大(与 tvOS 其它页焦点风格一致)。
/// `accent` 用于「搜索」主按钮(未聚焦也带一层橙),`setHighlightedTint` 用于「已指定源」的橙色文字。
private final class TVSearchButton: UIButton {
    private var accent = false
    private var tinted = false

    func style(_ title: String, icon: String? = nil, accent: Bool = false,
               fontSize: CGFloat, corner: CGFloat) {
        self.accent = accent
        setTitle(title, for: .normal)
        titleLabel?.font = .systemFont(ofSize: fontSize, weight: accent ? .semibold : .regular)
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.75
        titleLabel?.lineBreakMode = .byTruncatingTail
        if let icon { setImage(UIImage(systemName: icon), for: .normal) }
        layer.cornerRadius = corner
        layer.borderWidth = accent ? 0 : 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        clipsToBounds = true
        apply(focused: false)
    }

    func setHighlightedTint(_ on: Bool) {
        tinted = on
        apply(focused: isFocused)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
            self.apply(focused: focused)
        }
    }

    private func apply(focused: Bool) {
        if focused {
            backgroundColor = UIColor(hex: "FF8C00")
            setTitleColor(.white, for: .normal)
            tintColor = .white
        } else {
            backgroundColor = accent ? UIColor(hex: "FF8C00").withAlphaComponent(0.55)
                                     : UIColor.white.withAlphaComponent(0.08)
            let normal = accent ? UIColor.white
                                : (tinted ? UIColor(hex: "FF8C00") : UIColor(hex: "D6DCEA"))
            setTitleColor(normal, for: .normal)
            tintColor = normal
        }
    }
}

/// 可聚焦输入框:聚焦时橙色描边;按遥控选择键弹 tvOS 全屏键盘输入。
private final class TVSearchField: UITextField {
    func prepare(fontSize: CGFloat, corner: CGFloat) {
        textColor = .white
        font = .systemFont(ofSize: fontSize)
        backgroundColor = UIColor.white.withAlphaComponent(0.06)
        layer.cornerRadius = corner
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        clipsToBounds = true
        returnKeyType = .search
        autocorrectionType = .no
        autocapitalizationType = .none
        leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        leftViewMode = .always
        attributedPlaceholder = NSAttributedString(
            string: SearchSpec.fieldPlaceholder,
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.35),
                         .font: UIFont.systemFont(ofSize: fontSize)])
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.layer.borderWidth = focused ? 3 : 1
            self.layer.borderColor = focused ? UIColor(hex: "FF8C00").cgColor
                                             : UIColor.white.withAlphaComponent(0.22).cgColor
            self.backgroundColor = UIColor.white.withAlphaComponent(focused ? 0.12 : 0.06)
        }
    }
}

// MARK: - 单元格

/// 中栏热门词 / 右栏历史行:单行胶囊,超长尾部截断(中栏很窄,必须截);聚焦橙色实底。
private final class TVSearchPillCell: UICollectionViewCell {
    private let icon = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        contentView.clipsToBounds = true
        icon.tintColor = UIColor(hex: "FF8C00")
        icon.contentMode = .scaleAspectFit
        label.textColor = UIColor(hex: "E4E9F5")
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(icon)
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, fontSize: CGFloat, corner: CGFloat, icon iconName: String?) {
        label.text = text
        label.font = .systemFont(ofSize: fontSize)
        // 热门词(无图标)照参考图居中;历史带时钟图标,左对齐
        label.textAlignment = iconName == nil ? .center : .left
        contentView.layer.cornerRadius = corner
        if let iconName {
            icon.image = UIImage(systemName: iconName)
            icon.isHidden = false
        } else {
            icon.image = nil
            icon.isHidden = true
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 16
        var x = inset
        if !icon.isHidden {
            let s: CGFloat = min(24, contentView.bounds.height - 16)
            icon.frame = CGRect(x: x, y: (contentView.bounds.height - s) / 2, width: s, height: s)
            x += s + 10
        }
        label.frame = CGRect(x: x, y: 0, width: max(0, contentView.bounds.width - x - inset),
                             height: contentView.bounds.height)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.04, y: 1.04) : .identity
            self.contentView.backgroundColor = focused ? UIColor(hex: "FF8C00").withAlphaComponent(0.85)
                                                       : UIColor.white.withAlphaComponent(0.07)
            self.label.textColor = focused ? .white : UIColor(hex: "E4E9F5")
            self.icon.tintColor = focused ? .white : UIColor(hex: "FF8C00")
        }
    }
}

/// 结果行(「搜索视图 = 文字列表」):源名 + 片名 + 备注 内联排成一行、整体左对齐、尾部截断,
/// 对齐安卓 `item_search_lite.xml`(按比例分栏在长源名下会把片名挤断,这里改成顺排)。
private final class TVSearchResultRowCell: UICollectionViewCell {
    private let label = UILabel()
    /// 聚焦时整行反白,需要按当前配色重排一次富文本,故把三段与字号留着。
    private var source = ""
    private var title = ""
    private var note = ""
    private var fontSize: CGFloat = 22

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        contentView.clipsToBounds = true
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ video: Movie.Video, sourceName: String, fontSize: CGFloat, corner: CGFloat) {
        source = sourceName
        title = video.name
        note = video.note
        self.fontSize = fontSize
        contentView.layer.cornerRadius = corner
        render(focused: false)
        setNeedsLayout()
    }

    private func render(focused: Bool) {
        let line = SearchSpec.resultLine(source: source, name: title, note: note)
        let s = NSMutableAttributedString(string: line.text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize),
            .foregroundColor: UIColor.white,
        ])
        if line.sourceRange.length > 0 {
            s.addAttributes([.foregroundColor: focused ? .white : UIColor(hex: "FF8C00"),
                             .font: UIFont.systemFont(ofSize: fontSize - 2)],
                            range: line.sourceRange)
        }
        if line.nameRange.length > 0 {
            s.addAttributes([.font: UIFont.systemFont(ofSize: fontSize, weight: .semibold)],
                            range: line.nameRange)
        }
        if line.noteRange.length > 0 {
            s.addAttributes([.foregroundColor: focused ? UIColor.white.withAlphaComponent(0.9)
                                                       : UIColor(hex: "9AA6BF"),
                             .font: UIFont.systemFont(ofSize: fontSize - 4)],
                            range: line.noteRange)
        }
        label.attributedText = s
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 18
        label.frame = CGRect(x: inset, y: 0,
                             width: max(0, contentView.bounds.width - inset * 2),
                             height: contentView.bounds.height)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
            self.contentView.backgroundColor = focused ? UIColor(hex: "FF8C00").withAlphaComponent(0.85)
                                                       : UIColor.white.withAlphaComponent(0.07)
            self.render(focused: focused)
        }
    }
}

/// 字母/数字键:聚焦橙色实底 + 放大,按一次往输入框追加一个字符。
private final class TVSearchKeyCell: UICollectionViewCell {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        contentView.clipsToBounds = true
        label.textColor = UIColor(hex: "E4E9F5")
        label.textAlignment = .center
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, fontSize: CGFloat, corner: CGFloat) {
        label.text = text
        label.font = .systemFont(ofSize: fontSize, weight: .medium)
        contentView.layer.cornerRadius = max(4, corner)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.12, y: 1.12) : .identity
            self.contentView.backgroundColor = focused ? UIColor(hex: "FF8C00")
                                                       : UIColor.white.withAlphaComponent(0.08)
            self.label.textColor = focused ? .white : UIColor(hex: "E4E9F5")
        }
    }
}

// MARK: - 指定搜索源(多选)

/// tvOS「指定搜索源」页:顶部 [返回][全选][全不选] + 已勾选计数,下面多列可聚焦勾选网格。
/// 默认全部勾上;每次勾/取消都即时回调保存,遥控按「返回」直接走也不会丢。
/// 放在本文件里是为了复用 file-private 的 `TVSearchButton`。
private final class TVSearchSourcePickerViewController: UIViewController,
                                                       UICollectionViewDataSource, UICollectionViewDelegate {
    private let sources: [SourceBean]
    private var selected: Set<String>
    private let onChange: (Set<String>) -> Void

    private let backBtn = TVSearchButton()
    private let selectAllBtn = TVSearchButton()
    private let selectNoneBtn = TVSearchButton()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()

    private let grid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 60, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVSearchCheckCell.self, forCellWithReuseIdentifier: "c")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    init(sources: [SourceBean], selected: Set<String>, onChange: @escaping (Set<String>) -> Void) {
        self.sources = sources
        self.selected = selected
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // 外层 VC 的 `M` 是它私有的,这里自带一套(和 M.rowH/corner/bodySize/titleSize 取值一致)
    private let outer: CGFloat = 48
    private let gap: CGFloat = 20
    private let rowH: CGFloat = 62
    private let corner: CGFloat = 12
    private let bodySize: CGFloat = 22

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        backBtn.style("返回", icon: "chevron.left", fontSize: bodySize, corner: corner)
        backBtn.addTarget(self, action: #selector(goBack), for: .primaryActionTriggered)
        selectAllBtn.style(SearchSpec.selectAllTitle, fontSize: bodySize, corner: corner)
        selectAllBtn.addTarget(self, action: #selector(tapSelectAll), for: .primaryActionTriggered)
        selectNoneBtn.style(SearchSpec.selectNoneTitle, fontSize: bodySize, corner: corner)
        selectNoneBtn.addTarget(self, action: #selector(tapSelectNone), for: .primaryActionTriggered)

        titleLabel.text = SearchSpec.sourcePickerTitle
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        countLabel.textColor = UIColor(hex: "9AA6BF")
        countLabel.font = .systemFont(ofSize: bodySize - 2)
        countLabel.textAlignment = .right

        grid.dataSource = self
        grid.delegate = self
        [backBtn, selectAllBtn, selectNoneBtn, titleLabel, countLabel, grid].forEach { view.addSubview($0) }
        updateCount()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [grid] }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        let y0 = outer * 0.6
        let btnW: CGFloat = 150
        backBtn.frame = CGRect(x: outer, y: y0, width: btnW, height: rowH)
        selectAllBtn.frame = CGRect(x: backBtn.frame.maxX + gap, y: y0, width: btnW, height: rowH)
        selectNoneBtn.frame = CGRect(x: selectAllBtn.frame.maxX + gap, y: y0, width: btnW, height: rowH)
        let titleX = selectNoneBtn.frame.maxX + gap * 1.5
        titleLabel.frame = CGRect(x: titleX, y: y0, width: max(0, W * 0.28), height: rowH)
        let countX = titleLabel.frame.maxX + gap
        countLabel.frame = CGRect(x: countX, y: y0, width: max(0, W - countX - outer), height: rowH)

        let top = y0 + rowH + gap
        let w = max(1, W - outer * 2)
        // 多列铺开:一列按 300pt 估(勾选框 + 源名),1080p 上大概 5~6 列
        let lay = grid.collectionViewLayout as! UICollectionViewFlowLayout
        let itemGap = lay.minimumInteritemSpacing
        let maxCols = max(2, Int((w + itemGap) / (300 + itemGap)))
        let cols = CGFloat(SearchSpec.sourceColumns(count: sources.count, maxColumns: maxCols))
        let size = CGSize(width: max(1, floor((w - (cols - 1) * itemGap) / cols)), height: rowH)
        // 只在真变了才写回:给 itemSize 赋值本身就会 invalidate,无条件写会来回抖
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
        grid.frame = CGRect(x: outer, y: top, width: w, height: max(0, view.bounds.height - top))
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    /// 名字不能叫 `selectAll` —— `UIResponder` 自带 `selectAll(_:)`,`#selector` 会报 ambiguous。
    @objc private func tapSelectAll() {
        selected = Set(sources.map(\.key))
        grid.reloadData(); updateCount(); onChange(selected)
        LogManager.action(String(describing: Self.self), "全选搜索源(\(selected.count))")
    }

    @objc private func tapSelectNone() {
        selected = []
        grid.reloadData(); updateCount(); onChange(selected)
        LogManager.action(String(describing: Self.self), "全不选搜索源")
    }

    private func updateCount() {
        countLabel.text = SearchSpec.sourceCountText(selected, available: sources.map(\.key))
    }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { sources.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! TVSearchCheckCell
        let s = sources[i.item]
        cell.configure(s.name, checked: selected.contains(s.key), fontSize: bodySize, corner: corner)
        return cell
    }

    /// 勾/取消:留在本页(不 pop),遥控可以连着勾好几个。
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        guard sources.indices.contains(i.item) else { return }
        let key = sources[i.item].key
        if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
        (cv.cellForItem(at: i) as? TVSearchCheckCell)?
            .configure(sources[i.item].name, checked: selected.contains(key),
                       fontSize: bodySize, corner: corner)
        updateCount()
        onChange(selected)
    }
}

/// 可聚焦勾选格:方框 + 源名。勾上=橙色对勾 + 橙色描边;聚焦=橙色实底 + 放大。
private final class TVSearchCheckCell: UICollectionViewCell {
    private let box = UIImageView()
    private let label = UILabel()
    private var checked = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.borderWidth = 1
        contentView.clipsToBounds = true
        box.contentMode = .scaleAspectFit
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(box)
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ name: String, checked: Bool, fontSize: CGFloat, corner: CGFloat) {
        self.checked = checked
        label.text = name
        label.font = .systemFont(ofSize: fontSize, weight: checked ? .semibold : .regular)
        box.image = UIImage(systemName: checked ? "checkmark.square.fill" : "square")
        contentView.layer.cornerRadius = corner
        apply(focused: isFocused)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 18
        let s = max(16, min(30, contentView.bounds.height - 26))
        box.frame = CGRect(x: inset, y: (contentView.bounds.height - s) / 2, width: s, height: s)
        let lx = box.frame.maxX + 12
        label.frame = CGRect(x: lx, y: 0, width: max(0, contentView.bounds.width - lx - inset),
                             height: contentView.bounds.height)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.06, y: 1.06) : .identity
            self.apply(focused: focused)
        }
    }

    private func apply(focused: Bool) {
        let orange = UIColor(hex: "FF8C00")
        contentView.backgroundColor = focused ? orange : UIColor.white.withAlphaComponent(0.08)
        contentView.layer.borderColor = (focused ? orange
                                         : (checked ? orange.withAlphaComponent(0.6)
                                                    : UIColor.white.withAlphaComponent(0.14))).cgColor
        label.textColor = focused ? .white : (checked ? .white : UIColor(hex: "9AA6BF"))
        box.tintColor = focused ? .white : (checked ? orange : UIColor.white.withAlphaComponent(0.35))
    }
}
