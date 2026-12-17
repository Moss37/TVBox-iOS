import UIKit

/// 搜索页(三栏,对齐安卓 TVBox `SearchActivity` 的布局):
/// ① 左栏:[返回][指定搜索源] → 输入框 → [搜索][清空] → [远程搜索][删除] → A–Z+0–9 六列键盘网格;
/// ② 中栏:热门搜索(复用豆瓣热播榜接口,点按即搜);
/// ③ 右栏:空闲时是搜索历史,搜索后按设置里的「搜索视图」显示文字行(源名+片名+备注)或海报网格。
///
/// 本文件同时被 TVBox(手机)和 TVBoxPad(iPad)编译,尺寸差异一律走 `#if TVBOX_PAD`。
final class SearchViewController: UIViewController {

    // MARK: - 状态

    private let initialKeyword: String?
    private var results: [Movie.Video] = []
    private var hotWords: [Movie.Video] = []
    private var historyList: [String] = SearchSpec.history
    /// sourceKey → 源名。结果行左侧要显示源名,而结果条目里只有 key。
    private var sourceNames: [String: String] = [:]
    /// 「指定搜索源」弹窗的候选(可搜 + 受支持的源)
    private var pickableSources: [SourceBean] = []
    /// 已勾选的源 key;`nil` = 全选(默认)。多选,对齐安卓 `SearchCheckboxDialog`。
    private var selectedSourceKeys: Set<String>? = SearchSpec.storedSelection()
    /// 右栏形态:false=搜索历史,true=搜索结果
    private var isShowingResults = false
    /// 结果区形态:安卓 HawkConfig.SEARCH_VIEW,0=文字列表(默认)、1=缩略图
    private let textMode = SearchSpec.isTextResultMode
    private var searchTask: Task<Void, Never>?
    private var hotTask: Task<Void, Never>?

    // MARK: - 尺寸(手机 / iPad 两套常量,布局代码只有一份)

    private struct Metrics {
        var outer: CGFloat, gap: CGFloat, rowH: CGFloat, keyH: CGFloat, keyGap: CGFloat
        var hotW: CGFloat, resultRowH: CGFloat, historyRowH: CGFloat, hotRowH: CGFloat
        var titleSize: CGFloat, bodySize: CGFloat, keySize: CGFloat, corner: CGFloat
        var leftMin: CGFloat, leftMax: CGFloat, leftRatio: CGFloat, posterTarget: CGFloat
    }

    #if TVBOX_PAD
    private let m = Metrics(outer: 18, gap: 10, rowH: 44, keyH: 46, keyGap: 8,
                            hotW: 190, resultRowH: 60, historyRowH: 52, hotRowH: 46,
                            titleSize: 17, bodySize: 16, keySize: 19, corner: 10,
                            leftMin: 300, leftMax: 380, leftRatio: 0.26,
                            posterTarget: PadMetrics.posterTargetWidth)
    #else
    private let m = Metrics(outer: 12, gap: 8, rowH: 34, keyH: 34, keyGap: 6,
                            hotW: 116, resultRowH: 46, historyRowH: 40, hotRowH: 34,
                            titleSize: 14, bodySize: 14, keySize: 15, corner: 8,
                            leftMin: 216, leftMax: 280, leftRatio: 0.29,
                            posterTarget: 112)
    #endif

    // MARK: - 控件

    private let backBtn = UIButton(type: .system)
    private let sourceBtn = UIButton(type: .system)
    private let field = UITextField()
    private let searchBtn = UIButton(type: .system)
    private let clearBtn = UIButton(type: .system)
    private let remoteBtn = UIButton(type: .system)
    private let deleteBtn = UIButton(type: .system)

    private let keyGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 6; l.minimumLineSpacing = 6
        l.sectionInset = .zero
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(SearchKeyCell.self, forCellWithReuseIdentifier: "k")
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = false
        // 三栏各自贴着自己的栏宽排,安全区已经在 viewDidLayoutSubviews 里算进 frame 了,
        // 再让系统补一次就会里外重复缩进(横屏刘海机型左右各 44~59pt)。
        cv.contentInsetAdjustmentBehavior = .never
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        return cv
    }()

    private let hotTitle = UILabel()
    private let hotTable = UITableView(frame: .zero, style: .plain)
    private let rightTitle = UILabel()
    private let clearHistoryBtn = UIButton(type: .system)
    private let resultTable = UITableView(frame: .zero, style: .plain)

    private let resultGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 10; l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(VodCardCell.self, forCellWithReuseIdentifier: "v")
        cv.contentInsetAdjustmentBehavior = .never
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        return cv
    }()

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let emptyLabel = UILabel()

    // MARK: - 生命周期

    init(initialKeyword: String? = nil) {
        self.initialKeyword = initialKeyword
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.initialKeyword = nil
        super.init(coder: coder)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }
    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        searchTask?.cancel()
        hotTask?.cancel()
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        navigationController?.setNavigationBarHidden(true, animated: false)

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

    // MARK: - 搭建

    /// 普通按钮:半透明底 + 细边框;`accent=true` 用青色实底(与首页选中胶囊同一个强调色)。
    private func style(_ b: UIButton, _ title: String, accent: Bool = false) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: m.bodySize, weight: accent ? .semibold : .regular)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.8
        b.setTitleColor(accent ? .white : UIColor(hex: "D6DCEA"), for: .normal)
        b.backgroundColor = accent ? UIColor(hex: "00E5FF").withAlphaComponent(0.92)
                                   : UIColor.white.withAlphaComponent(0.08)
        b.layer.cornerRadius = m.corner
        b.layer.borderWidth = accent ? 0 : 1
        b.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        b.clipsToBounds = true
        view.addSubview(b)
    }

    private func buildLeftColumn() {
        backBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backBtn.tintColor = .white
        backBtn.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        backBtn.layer.cornerRadius = m.corner
        backBtn.layer.borderWidth = 1
        backBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        backBtn.clipsToBounds = true
        backBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(backBtn)

        style(sourceBtn, "指定搜索源")
        style(searchBtn, "搜索", accent: true)
        style(clearBtn, "清空")
        style(remoteBtn, SearchSpec.remoteSearchTitle)
        style(deleteBtn, "删除")
        sourceBtn.addTarget(self, action: #selector(pickSource), for: .touchUpInside)
        searchBtn.addTarget(self, action: #selector(submit), for: .touchUpInside)
        clearBtn.addTarget(self, action: #selector(clearInput), for: .touchUpInside)
        remoteBtn.addTarget(self, action: #selector(remoteSearch), for: .touchUpInside)
        deleteBtn.addTarget(self, action: #selector(deleteLast), for: .touchUpInside)

        field.textColor = .white
        field.tintColor = UIColor(hex: "00E5FF")
        field.font = .systemFont(ofSize: m.bodySize)
        field.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        field.layer.cornerRadius = m.corner
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        field.clipsToBounds = true
        field.returnKeyType = .search
        field.clearButtonMode = .whileEditing
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.delegate = self
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.leftViewMode = .always
        field.attributedPlaceholder = NSAttributedString(
            string: SearchSpec.fieldPlaceholder,
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.35),
                         .font: UIFont.systemFont(ofSize: m.bodySize)])
        view.addSubview(field)

        keyGrid.delegate = self; keyGrid.dataSource = self
        if let lay = keyGrid.collectionViewLayout as? UICollectionViewFlowLayout {
            lay.minimumInteritemSpacing = m.keyGap; lay.minimumLineSpacing = m.keyGap
        }
        view.addSubview(keyGrid)
        updateSourceButtonTitle()
    }

    private func buildMiddleColumn() {
        hotTitle.text = "热门搜索"
        hotTitle.textColor = .white
        hotTitle.textAlignment = .center      // 参考图里标题居中压在词条列上方
        hotTitle.font = .systemFont(ofSize: m.titleSize, weight: .semibold)
        view.addSubview(hotTitle)

        configure(table: hotTable, rowHeight: m.hotRowH)
        hotTable.register(SearchPillCell.self, forCellReuseIdentifier: "p")
        view.addSubview(hotTable)
    }

    private func buildRightColumn() {
        rightTitle.textColor = .white
        rightTitle.font = .systemFont(ofSize: m.titleSize, weight: .semibold)
        view.addSubview(rightTitle)

        style(clearHistoryBtn, "清空历史")
        clearHistoryBtn.addTarget(self, action: #selector(clearHistory), for: .touchUpInside)

        configure(table: resultTable, rowHeight: m.resultRowH)
        resultTable.register(SearchPillCell.self, forCellReuseIdentifier: "p")
        resultTable.register(SearchResultRowCell.self, forCellReuseIdentifier: "r")
        view.addSubview(resultTable)

        resultGrid.delegate = self; resultGrid.dataSource = self
        resultGrid.isHidden = true
        view.addSubview(resultGrid)

        spinner.color = UIColor(hex: "00E5FF")
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)

        emptyLabel.textColor = UIColor(hex: "6E7893")
        emptyLabel.font = .systemFont(ofSize: m.bodySize)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 2
        view.addSubview(emptyLabel)
    }

    private func configure(table: UITableView, rowHeight: CGFloat) {
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = rowHeight
        table.delegate = self
        table.dataSource = self
        table.showsVerticalScrollIndicator = true
        table.contentInsetAdjustmentBehavior = .never
        table.automaticallyAdjustsScrollIndicatorInsets = false
        table.keyboardDismissMode = .onDrag
    }

    // MARK: - 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sa = view.safeAreaInsets
        let x0 = m.outer + sa.left
        let y0 = m.outer + sa.top
        let bottom = view.bounds.height - m.outer - sa.bottom
        let totalW = max(1, view.bounds.width - x0 - m.outer - sa.right)
        let leftW = max(m.leftMin, min(m.leftMax, totalW * m.leftRatio))
        // 中栏是固定窄条(单行胶囊,超长用 … 截断),右栏吃掉剩下的全部
        let hotW = min(m.hotW, max(60, (totalW - leftW - m.gap * 2) * 0.35))
        let rightX = x0 + leftW + m.gap + hotW + m.gap
        let rightW = max(120, x0 + totalW - rightX)

        // ── 左栏
        var y = y0
        let backW = m.rowH
        backBtn.frame = CGRect(x: x0, y: y, width: backW, height: m.rowH)
        sourceBtn.frame = CGRect(x: x0 + backW + m.gap, y: y,
                                 width: max(0, leftW - backW - m.gap), height: m.rowH)
        y += m.rowH + m.gap
        field.frame = CGRect(x: x0, y: y, width: leftW, height: m.rowH)
        y += m.rowH + m.gap
        let halfW = (leftW - m.gap) / 2
        searchBtn.frame = CGRect(x: x0, y: y, width: halfW, height: m.rowH)
        clearBtn.frame = CGRect(x: x0 + halfW + m.gap, y: y, width: halfW, height: m.rowH)
        y += m.rowH + m.gap
        remoteBtn.frame = CGRect(x: x0, y: y, width: halfW, height: m.rowH)
        deleteBtn.frame = CGRect(x: x0 + halfW + m.gap, y: y, width: halfW, height: m.rowH)
        y += m.rowH + m.gap + 2

        // 键盘网格:6 列铺满左栏(余量按列均分),行高固定;手机横屏高度放不下 6 行,可上下滚。
        keyGrid.frame = CGRect(x: x0, y: y, width: leftW, height: max(0, bottom - y))
        if let lay = keyGrid.collectionViewLayout as? UICollectionViewFlowLayout {
            let cols = CGFloat(SearchSpec.keyColumns)
            let w = floor((leftW - (cols - 1) * m.keyGap) / cols)
            let size = CGSize(width: max(1, w), height: m.keyH)
            if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
                lay.itemSize = size
            }
        }

        // ── 中栏
        let hotX = x0 + leftW + m.gap
        hotTitle.frame = CGRect(x: hotX, y: y0, width: hotW, height: m.rowH)
        let hotListY = y0 + m.rowH + 4
        hotTable.frame = CGRect(x: hotX, y: hotListY, width: hotW, height: max(0, bottom - hotListY))

        // ── 右栏
        let clearW: CGFloat = m.bodySize * 5 + 16
        rightTitle.frame = CGRect(x: rightX, y: y0,
                                  width: max(0, rightW - clearW - m.gap), height: m.rowH)
        clearHistoryBtn.frame = CGRect(x: rightX + rightW - clearW, y: y0, width: clearW, height: m.rowH)
        let listY = y0 + m.rowH + 4
        let listFrame = CGRect(x: rightX, y: listY, width: rightW, height: max(0, bottom - listY))
        resultTable.frame = listFrame
        resultGrid.frame = listFrame
        emptyLabel.frame = CGRect(x: rightX, y: listY + 30, width: rightW, height: 48)
        spinner.center = CGPoint(x: rightX + rightW / 2, y: listY + 100)
        layoutPosterGrid(paneWidth: rightW)
    }

    /// 海报网格(「搜索视图 = 缩略图」时用):右栏比整屏窄,列数按目标卡宽算,别沿用首页的固定列数。
    private func layoutPosterGrid(paneWidth: CGFloat) {
        guard let lay = resultGrid.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let gap = lay.minimumInteritemSpacing
        #if TVBOX_PAD
        let grid = PadMetrics.grid(availableWidth: paneWidth, spacing: gap,
                                   targetWidth: m.posterTarget, minColumns: 2, maxColumns: 8)
        let w = grid.itemWidth
        #else
        let raw = ((paneWidth + gap) / (m.posterTarget + gap)).rounded()
        let cols = CGFloat(min(6, max(2, Int(raw.isFinite ? raw : 3))))
        let w = max(1, (paneWidth - (cols - 1) * gap) / cols)
        #endif
        let size = CGSize(width: w, height: w * 1.75)
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
    }

    // MARK: - 交互

    @objc private func goBack() { navigationController?.popViewController(animated: true) }

    @objc private func submit() {
        field.resignFirstResponder()
        doSearch(field.text ?? "")
    }

    /// 「清空」只清输入框(对齐安卓 SearchActivity),不动右栏已有结果。
    @objc private func clearInput() {
        field.text = ""
    }

    /// 「删除」= 退格一个字符(屏上键盘的配套键)。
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

    @objc private func pickSource() {
        let available = pickableSources.map(\.key)
        let picker = SearchSourcePickerViewController(
            sources: pickableSources,
            selected: selectedSourceKeys ?? Set(available),
            fontSize: m.bodySize, corner: m.corner) { [weak self] keys in
                guard let self else { return }
                self.selectedSourceKeys = SearchSpec.saveSelection(keys, available: available)
                self.updateSourceButtonTitle()
            }
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func updateSourceButtonTitle() {
        let available = pickableSources.map(\.key)
        let all = SearchSpec.isAllSelected(selectedSourceKeys, available: available)
        let title = SearchSpec.sourceButtonTitle(selectedSourceKeys, available: available,
                                                 name: { self.sourceNames[$0] ?? $0 })
        sourceBtn.setTitle(title, for: .normal)
        sourceBtn.setTitleColor(all ? UIColor(hex: "D6DCEA") : UIColor(hex: "00E5FF"), for: .normal)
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
            if isShowingResults { resultTable.reloadData() }
        }
    }

    private func loadHotWords() {
        hotTask?.cancel()
        hotTask = Task { @MainActor in
            let list = (try? await SourceService.shared.getDoubanHot()) ?? []
            guard !Task.isCancelled else { return }
            hotWords = list
            hotTable.reloadData()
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
            spinner.stopAnimating()
            reloadResults()
        }
    }

    // MARK: - 右栏两态

    private func showHistory() {
        isShowingResults = false
        rightTitle.text = "搜索历史"
        clearHistoryBtn.isHidden = historyList.isEmpty
        resultGrid.isHidden = true
        resultTable.isHidden = false
        spinner.stopAnimating()
        emptyLabel.text = historyList.isEmpty ? "还没有搜索记录\n用左侧输入框或字母键盘开始搜索" : ""
        emptyLabel.isHidden = !historyList.isEmpty
        resultTable.reloadData()
    }

    private func showResults() {
        isShowingResults = true
        clearHistoryBtn.isHidden = true
        resultTable.isHidden = !textMode
        resultGrid.isHidden = textMode
        emptyLabel.isHidden = true
        reloadResults()
    }

    private func reloadResults() {
        rightTitle.text = results.isEmpty ? "搜索结果" : "搜索结果 \(results.count)"
        if textMode { resultTable.reloadData() } else { resultGrid.reloadData() }
        if results.isEmpty {
            let searching = spinner.isAnimating
            emptyLabel.text = searching ? "" : "无搜索结果"
            emptyLabel.isHidden = searching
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
                SearchViewController(initialKeyword: video.name), animated: true)
        } else {
            navigationController?.pushViewController(DetailViewController(video: video), animated: true)
        }
    }

    private func sourceName(for video: Movie.Video) -> String {
        if let n = sourceNames[video.sourceKey], !n.isEmpty { return n }
        if let n = SourceNameCache.shared.get(video.sourceKey), !n.isEmpty { return n }
        return video.sourceKey
    }
}

// MARK: - 输入框

extension SearchViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
        submit()
        return true
    }
}

// MARK: - 中栏热门 / 右栏历史与结果行

extension SearchViewController: UITableViewDelegate, UITableViewDataSource {
    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        if tv === hotTable { return hotWords.count }
        if isShowingResults { return textMode ? results.count : 0 }
        return historyList.count
    }

    func tableView(_ tv: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        if tv === hotTable {
            let cell = tv.dequeueReusableCell(withIdentifier: "p", for: i) as! SearchPillCell
            cell.configure(hotWords[i.row].name, fontSize: m.bodySize - 1, corner: m.corner, icon: nil)
            return cell
        }
        if isShowingResults {
            let cell = tv.dequeueReusableCell(withIdentifier: "r", for: i) as! SearchResultRowCell
            let v = results[i.row]
            cell.configure(v, sourceName: sourceName(for: v), fontSize: m.bodySize, corner: m.corner)
            return cell
        }
        let cell = tv.dequeueReusableCell(withIdentifier: "p", for: i) as! SearchPillCell
        cell.configure(historyList[i.row], fontSize: m.bodySize, corner: m.corner,
                       icon: "clock.arrow.circlepath")
        return cell
    }

    func tableView(_ tv: UITableView, didSelectRowAt i: IndexPath) {
        tv.deselectRow(at: i, animated: false)
        if tv === hotTable {
            guard i.row < hotWords.count else { return }
            doSearch(hotWords[i.row].name)
            return
        }
        if isShowingResults {
            guard i.row < results.count else { return }
            open(results[i.row])
        } else {
            guard i.row < historyList.count else { return }
            doSearch(historyList[i.row])
        }
    }

    func tableView(_ tv: UITableView, heightForRowAt i: IndexPath) -> CGFloat {
        if tv === hotTable { return m.hotRowH }
        return isShowingResults ? m.resultRowH : m.historyRowH
    }
}

// MARK: - 左栏字母键盘 / 右栏海报网格

extension SearchViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        cv === keyGrid ? SearchSpec.keys.count : results.count
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        if cv === keyGrid {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "k", for: i) as! SearchKeyCell
            cell.configure(SearchSpec.keys[i.item], fontSize: m.keySize, corner: m.corner - 2)
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "v", for: i) as! VodCardCell
        cell.configure(results[i.item])
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        if cv === keyGrid {
            guard i.item < SearchSpec.keys.count else { return }
            field.text = (field.text ?? "") + SearchSpec.keys[i.item]
            return
        }
        guard i.item < results.count else { return }
        open(results[i.item])
    }
}

// MARK: - 单元格

/// 中栏热门词 / 右栏历史行:单行胶囊,超长尾部截断(中栏很窄,必须截)。
private final class SearchPillCell: UITableViewCell {
    private let pill = UIView()
    private let icon = UIImageView()
    private let label = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        pill.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        pill.layer.borderWidth = 1
        pill.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        contentView.addSubview(pill)
        icon.tintColor = UIColor(hex: "00E5FF")
        icon.contentMode = .scaleAspectFit
        label.textColor = UIColor(hex: "E4E9F5")
        label.lineBreakMode = .byTruncatingTail
        pill.addSubview(icon)
        pill.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, fontSize: CGFloat, corner: CGFloat, icon iconName: String?) {
        label.text = text
        label.font = .systemFont(ofSize: fontSize)
        // 热门词(无图标)照参考图居中;历史带时钟图标,左对齐
        label.textAlignment = iconName == nil ? .center : .left
        pill.layer.cornerRadius = corner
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
        pill.frame = contentView.bounds.insetBy(dx: 0, dy: 3)
        let inset: CGFloat = 10
        var x = inset
        if !icon.isHidden {
            let s: CGFloat = min(16, pill.bounds.height - 12)
            icon.frame = CGRect(x: x, y: (pill.bounds.height - s) / 2, width: s, height: s)
            x += s + 8
        }
        label.frame = CGRect(x: x, y: 0, width: max(0, pill.bounds.width - x - inset),
                             height: pill.bounds.height)
    }
}

/// 结果行(「搜索视图 = 文字列表」):源名 + 片名 + 备注 一行铺满右栏。
/// 三段宽度按比例分:源名最多 34%、备注最多 24%,剩下全给片名(片名是主信息,优先保长)。
private final class SearchResultRowCell: UITableViewCell {
    private let card = UIView()
    private let label = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        card.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        contentView.addSubview(card)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        card.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ video: Movie.Video, sourceName: String, fontSize: CGFloat, corner: CGFloat) {
        // 源名 + 片名 + 备注 内联一行、整体左对齐、尾部截断(对齐安卓 item_search_lite)
        let line = SearchSpec.resultLine(source: sourceName, name: video.name, note: video.note)
        let s = NSMutableAttributedString(string: line.text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize),
            .foregroundColor: UIColor.white,
        ])
        if line.sourceRange.length > 0 {
            s.addAttributes([.foregroundColor: UIColor(hex: "00E5FF"),
                             .font: UIFont.systemFont(ofSize: fontSize - 1)],
                            range: line.sourceRange)
        }
        if line.nameRange.length > 0 {
            s.addAttributes([.font: UIFont.systemFont(ofSize: fontSize, weight: .semibold)],
                            range: line.nameRange)
        }
        if line.noteRange.length > 0 {
            s.addAttributes([.foregroundColor: UIColor(hex: "9AA6BF"),
                             .font: UIFont.systemFont(ofSize: fontSize - 2)],
                            range: line.noteRange)
        }
        label.attributedText = s
        card.layer.cornerRadius = corner
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = contentView.bounds.insetBy(dx: 0, dy: 3)
        let inset: CGFloat = 12
        label.frame = CGRect(x: inset, y: 0,
                             width: max(0, card.bounds.width - inset * 2),
                             height: card.bounds.height)
    }
}

/// 字母/数字键:按下时青色高亮,松手回落。
private final class SearchKeyCell: UICollectionViewCell {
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

    override var isHighlighted: Bool {
        didSet {
            contentView.backgroundColor = isHighlighted
                ? UIColor(hex: "00E5FF").withAlphaComponent(0.9)
                : UIColor.white.withAlphaComponent(0.08)
            label.textColor = isHighlighted ? .white : UIColor(hex: "E4E9F5")
        }
    }
}

/// 「指定搜索源」选择页:顶部 [全选][全不选],下面多列勾选网格(默认全部勾上),
/// 对齐安卓 `SearchCheckboxDialog` / `dialog_checkbox_search.xml`。以 formSheet 弹出。
/// 勾选即时回调,用户直接下拉关掉也不会丢掉选择。
private final class SearchSourcePickerViewController: UIViewController,
                                                     UICollectionViewDataSource, UICollectionViewDelegate {
    private let sources: [SourceBean]
    private var selected: Set<String>
    private let fontSize: CGFloat
    private let corner: CGFloat
    private let onChange: (Set<String>) -> Void

    private let selectAllBtn = UIButton(type: .system)
    private let selectNoneBtn = UIButton(type: .system)
    private let countLabel = UILabel()

    private let grid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 8; l.minimumLineSpacing = 8
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 24, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(SearchSourceCheckCell.self, forCellWithReuseIdentifier: "c")
        cv.alwaysBounceVertical = true
        cv.contentInsetAdjustmentBehavior = .never
        return cv
    }()

    init(sources: [SourceBean], selected: Set<String>, fontSize: CGFloat, corner: CGFloat,
         onChange: @escaping (Set<String>) -> Void) {
        self.sources = sources
        self.selected = selected
        self.fontSize = fontSize
        self.corner = corner
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        title = SearchSpec.sourcePickerTitle
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done, target: self, action: #selector(close))
        navigationController?.navigationBar.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationController?.navigationBar.tintColor = UIColor(hex: "00E5FF")

        chip(selectAllBtn, SearchSpec.selectAllTitle, #selector(tapSelectAll))
        chip(selectNoneBtn, SearchSpec.selectNoneTitle, #selector(tapSelectNone))
        countLabel.textColor = UIColor(hex: "9AA6BF")
        countLabel.font = .systemFont(ofSize: max(11, fontSize - 2))
        view.addSubview(countLabel)

        grid.dataSource = self
        grid.delegate = self
        view.addSubview(grid)
        updateCount()
    }

    /// 顶部两个批量按钮长一个样。
    private func chip(_ b: UIButton, _ title: String, _ action: Selector) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .semibold)
        b.setTitleColor(.white, for: .normal)
        b.backgroundColor = UIColor.white.withAlphaComponent(0.10)
        b.layer.cornerRadius = corner
        b.layer.borderWidth = 1
        b.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        b.clipsToBounds = true
        b.addTarget(self, action: action, for: .touchUpInside)
        view.addSubview(b)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sa = view.safeAreaInsets
        let pad: CGFloat = 14
        let x0 = pad + sa.left
        let w = max(1, view.bounds.width - x0 - pad - sa.right)
        let rowH = max(38, fontSize * 2.6)
        var y = pad + sa.top
        let halfW = (w - pad) / 2
        selectAllBtn.frame = CGRect(x: x0, y: y, width: halfW, height: rowH)
        selectNoneBtn.frame = CGRect(x: x0 + halfW + pad, y: y, width: halfW, height: rowH)
        y += rowH + 8
        countLabel.frame = CGRect(x: x0, y: y, width: w, height: 18)
        y += 26
        grid.frame = CGRect(x: x0, y: y, width: w,
                            height: max(0, view.bounds.height - y - pad - sa.bottom))
        guard let lay = grid.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        // 多列铺开:一列按 150pt 估(勾选框 + 4~8 个汉字的源名),窄屏也至少两列
        let gap = lay.minimumInteritemSpacing
        let maxCols = max(2, Int((w + gap) / (150 + gap)))
        let cols = CGFloat(SearchSpec.sourceColumns(count: sources.count, maxColumns: maxCols))
        let size = CGSize(width: max(1, floor((w - (cols - 1) * gap) / cols)), height: rowH)
        // 只在真变了才写回:给 itemSize 赋值本身就会 invalidate,无条件写会来回抖
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
    }

    @objc private func close() { dismiss(animated: true) }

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
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! SearchSourceCheckCell
        let s = sources[i.item]
        cell.configure(s.name, checked: selected.contains(s.key), fontSize: fontSize, corner: corner)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        guard sources.indices.contains(i.item) else { return }
        let key = sources[i.item].key
        if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
        cv.reloadItems(at: [i])
        updateCount()
        onChange(selected)
    }
}

/// 勾选格:方框 + 源名。勾上=青色对勾 + 青色描边 + 白字,没勾=空方框 + 灰字。
private final class SearchSourceCheckCell: UICollectionViewCell {
    private let box = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        contentView.layer.borderWidth = 1
        contentView.clipsToBounds = true
        box.contentMode = .scaleAspectFit
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(box)
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ name: String, checked: Bool, fontSize: CGFloat, corner: CGFloat) {
        label.text = name
        label.font = .systemFont(ofSize: fontSize, weight: checked ? .semibold : .regular)
        label.textColor = checked ? .white : UIColor(hex: "9AA6BF")
        box.image = UIImage(systemName: checked ? "checkmark.square.fill" : "square")
        box.tintColor = checked ? UIColor(hex: "00E5FF") : UIColor.white.withAlphaComponent(0.35)
        contentView.layer.cornerRadius = corner
        contentView.layer.borderColor = (checked ? UIColor(hex: "00E5FF").withAlphaComponent(0.55)
                                                : UIColor.white.withAlphaComponent(0.12)).cgColor
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 10
        let s = max(12, min(20, contentView.bounds.height - 14))
        box.frame = CGRect(x: inset, y: (contentView.bounds.height - s) / 2, width: s, height: s)
        let lx = box.frame.maxX + 8
        label.frame = CGRect(x: lx, y: 0, width: max(0, contentView.bounds.width - lx - inset),
                             height: contentView.bounds.height)
    }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.6 : 1 }
    }
}
