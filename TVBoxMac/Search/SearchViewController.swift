import AppKit

/// 搜索页(三栏,对齐安卓 TVBox `SearchActivity`,与手机/iPad/tvOS 同一套信息结构):
/// ① 左栏:[指定搜索源] → 输入框 → [搜索][清空] → [远程搜索][删除] → A–Z+0–9 六列字母键盘;
/// ② 中栏:热门搜索(复用豆瓣热播榜接口,点按即搜);
/// ③ 右栏:空闲时是搜索历史(可清空),搜索后按设置里的「搜索视图」显示文字行(源名+片名+备注)
///    或海报网格。
///
/// Mac 的「返回」由 RootViewController 顶栏统一提供,左栏不再重复放返回键;
/// 常量与偏好(字母键位、指定源、历史、结果形态)走四端共用的 `SearchSpec`。
final class SearchViewController: NSViewController {

    // MARK: - 状态

    /// 历史 key 四端统一为 `SearchSpec.historyKey`;Mac 早期用过 `mac_search_history`,首次读取时搬迁。
    private let legacyHistoryKey = "mac_search_history"

    private var results: [Movie.Video] = []
    private var hotWords: [Movie.Video] = []
    private var historyList: [String] = []
    /// sourceKey → 源名。结果行左侧要显示源名,而结果条目里只有 key。
    private var sourceNames: [String: String] = [:]
    /// 「指定搜索源」菜单的候选(可搜 + 受支持的源)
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

    // MARK: - 尺寸

    private enum M {
        static let outer: CGFloat = 16
        static let gap: CGFloat = 8
        static let rowH: CGFloat = 28
        static let keyH: CGFloat = 30
        static let keyGap: CGFloat = 6
        static let leftMin: CGFloat = 240
        static let leftMax: CGFloat = 330
        static let leftRatio: CGFloat = 0.24
        static let hotW: CGFloat = 180
        static let hotRowH: CGFloat = 30
        static let historyRowH: CGFloat = 30
        static let resultRowH: CGFloat = 40
        static let titleSize: CGFloat = 14
        static let bodySize: CGFloat = 13
        static let corner: CGFloat = 6
        static let posterTarget: CGFloat = 180
    }

    // MARK: - 控件

    private let sourceButton = NSButton()
    private let searchField = NSSearchField()
    private let searchButton = NSButton()
    private let clearButton = NSButton()
    private let remoteButton = NSButton()
    private let deleteButton = NSButton()
    private let clearHistoryButton = NSButton()

    /// 字母键盘:36 个按钮放在可滚动的翻转容器里,窗口矮的时候能滚而不是被切掉。
    private let keyScroll = NSScrollView()
    private let keyContainer = MacFlippedView()
    private var keyButtons: [NSButton] = []

    private let hotTitle = NSTextField(labelWithString: "热门搜索")
    private let rightTitle = NSTextField(labelWithString: "搜索历史")

    private let hotScroll = NSScrollView()
    private let hotTable = NSTableView()
    private let rightScroll = NSScrollView()
    private let rightTable = NSTableView()

    private let resultsScroll = NSScrollView()
    private let collectionView = NSCollectionView()

    private let spinner = NSProgressIndicator()
    private let emptyLabel = NSTextField(labelWithString: "")

    // MARK: - 生命周期

    deinit {
        searchTask?.cancel()
        hotTask?.cancel()
    }

    override func loadView() {
        // 翻转坐标系:三栏都是自上而下堆行,和手机/tvOS 的布局代码写法保持一致,免得两套 y 轴心算。
        let root = MacFlippedView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        buildLeftColumn()
        buildMiddleColumn()
        buildRightColumn()

        migrateLegacyHistoryIfNeeded()
        historyList = SearchSpec.history
        loadSourceNames()
        loadHotWords()
        showHistory()
    }

    // MARK: - 搭建

    private func style(_ b: NSButton, _ title: String, action: Selector, accent: Bool = false) {
        b.title = title
        b.bezelStyle = .rounded
        b.font = .systemFont(ofSize: M.bodySize)
        b.target = self
        b.action = action
        if accent {
            b.bezelColor = NSColor(hex: "00E5FF")
            b.keyEquivalent = "\r"      // 回车即搜索
        }
        view.addSubview(b)
    }

    private func buildLeftColumn() {
        sourceButton.bezelStyle = .rounded
        sourceButton.font = .systemFont(ofSize: M.bodySize)
        sourceButton.target = self
        sourceButton.action = #selector(pickSource(_:))
        view.addSubview(sourceButton)

        searchField.placeholderString = SearchSpec.fieldPlaceholder
        searchField.font = .systemFont(ofSize: M.bodySize)
        // 默认逐字回调会让每敲一个字就全源搜一遍,这里改成只在回车/点放大镜时触发
        searchField.sendsWholeSearchString = true
        searchField.sendsSearchStringImmediately = false
        searchField.target = self
        searchField.action = #selector(submitSearch(_:))
        view.addSubview(searchField)

        style(searchButton, "搜索", action: #selector(submitSearch(_:)), accent: true)
        style(clearButton, "清空", action: #selector(clearInput(_:)))
        style(remoteButton, SearchSpec.remoteSearchTitle, action: #selector(remoteSearch(_:)))
        style(deleteButton, "删除", action: #selector(deleteLast(_:)))

        for (i, key) in SearchSpec.keys.enumerated() {
            let b = NSButton(title: key, target: self, action: #selector(keyTapped(_:)))
            b.bezelStyle = .rounded
            b.font = .systemFont(ofSize: M.bodySize, weight: .medium)
            b.tag = i
            keyButtons.append(b)
            keyContainer.addSubview(b)
        }
        keyScroll.documentView = keyContainer
        keyScroll.drawsBackground = false
        keyScroll.hasVerticalScroller = true
        view.addSubview(keyScroll)
        updateSourceButtonTitle()
    }

    private func buildMiddleColumn() {
        hotTitle.textColor = .white
        hotTitle.font = .systemFont(ofSize: M.titleSize, weight: .semibold)
        hotTitle.alignment = .center      // 参考图里标题居中压在词条列上方
        view.addSubview(hotTitle)

        configure(table: hotTable, scroll: hotScroll, rowHeight: M.hotRowH)
    }

    private func buildRightColumn() {
        rightTitle.textColor = .white
        rightTitle.font = .systemFont(ofSize: M.titleSize, weight: .semibold)
        view.addSubview(rightTitle)

        style(clearHistoryButton, "清空历史", action: #selector(clearHistory(_:)))
        configure(table: rightTable, scroll: rightScroll, rowHeight: M.historyRowH)

        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 14
        layout.sectionInset = NSEdgeInsets(top: 0, left: 0, bottom: 40, right: 0)
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.delegate = self
        collectionView.dataSource = self
        collectionView.register(VodCardCollectionViewItem.self,
                                forItemWithIdentifier: NSUserInterfaceItemIdentifier("VodCard"))
        resultsScroll.documentView = collectionView
        resultsScroll.drawsBackground = false
        resultsScroll.hasVerticalScroller = true
        resultsScroll.isHidden = true
        view.addSubview(resultsScroll)

        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        view.addSubview(spinner)

        emptyLabel.textColor = NSColor(hex: "6E7893")
        emptyLabel.font = .systemFont(ofSize: M.bodySize)
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        view.addSubview(emptyLabel)
    }

    /// 中栏热门 / 右栏历史与结果都是单列表格,配置完全一样。
    private func configure(table: NSTableView, scroll: NSScrollView, rowHeight: CGFloat) {
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
        table.headerView = nil
        table.rowHeight = rowHeight
        table.style = .plain
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        // 选中高亮会盖住我们自己画的圆角卡片,禁掉;点击仍然走 selectionDidChange
        table.selectionHighlightStyle = .none
        table.intercellSpacing = NSSize(width: 0, height: 6)
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        view.addSubview(scroll)
    }

    // MARK: - 布局(翻转坐标系,自上而下)

    override func viewDidLayout() {
        super.viewDidLayout()
        let x0 = M.outer, y0 = M.outer
        let bottom = view.bounds.height - M.outer
        let totalW = max(1, view.bounds.width - M.outer * 2)
        let leftW = max(M.leftMin, min(M.leftMax, totalW * M.leftRatio))
        let hotW = min(M.hotW, max(110, (totalW - leftW - M.gap * 2) * 0.35))
        let rightX = x0 + leftW + M.gap + hotW + M.gap
        let rightW = max(160, x0 + totalW - rightX)

        // ── 左栏
        var y = y0
        sourceButton.frame = NSRect(x: x0, y: y, width: leftW, height: M.rowH)
        y += M.rowH + M.gap
        searchField.frame = NSRect(x: x0, y: y, width: leftW, height: M.rowH)
        y += M.rowH + M.gap
        let halfW = (leftW - M.gap) / 2
        searchButton.frame = NSRect(x: x0, y: y, width: halfW, height: M.rowH)
        clearButton.frame = NSRect(x: x0 + halfW + M.gap, y: y, width: halfW, height: M.rowH)
        y += M.rowH + M.gap
        remoteButton.frame = NSRect(x: x0, y: y, width: halfW, height: M.rowH)
        deleteButton.frame = NSRect(x: x0 + halfW + M.gap, y: y, width: halfW, height: M.rowH)
        y += M.rowH + M.gap + 2
        keyScroll.frame = NSRect(x: x0, y: y, width: leftW, height: max(0, bottom - y))
        layoutKeys(width: leftW)

        // ── 中栏
        let hotX = x0 + leftW + M.gap
        hotTitle.frame = NSRect(x: hotX, y: y0 + 5, width: hotW, height: 20)
        let listY = y0 + M.rowH + 4
        hotScroll.frame = NSRect(x: hotX, y: listY, width: hotW, height: max(0, bottom - listY))
        hotTable.sizeLastColumnToFit()

        // ── 右栏
        let clearW: CGFloat = 84
        rightTitle.frame = NSRect(x: rightX, y: y0 + 5,
                                  width: max(0, rightW - clearW - M.gap), height: 20)
        clearHistoryButton.frame = NSRect(x: rightX + rightW - clearW, y: y0,
                                          width: clearW, height: M.rowH)
        let listFrame = NSRect(x: rightX, y: listY, width: rightW, height: max(0, bottom - listY))
        rightScroll.frame = listFrame
        resultsScroll.frame = listFrame
        rightTable.sizeLastColumnToFit()
        emptyLabel.frame = NSRect(x: rightX, y: listY + 24, width: rightW, height: 36)
        spinner.frame = NSRect(x: rightX + rightW / 2 - 16, y: listY + 80, width: 32, height: 32)
        layoutGrid()
    }

    /// 6 列铺满左栏,余量按列均分;容器高度按行数算,放不下就靠 keyScroll 滚动。
    private func layoutKeys(width: CGFloat) {
        let cols = SearchSpec.keyColumns
        guard cols > 0, !keyButtons.isEmpty else { return }
        let keyW = floor((width - CGFloat(cols - 1) * M.keyGap) / CGFloat(cols))
        guard keyW > 1 else { return }
        let rows = Int(ceil(Double(keyButtons.count) / Double(cols)))
        let containerH = CGFloat(rows) * M.keyH + CGFloat(max(0, rows - 1)) * M.keyGap
        let newFrame = NSRect(x: 0, y: 0, width: width, height: containerH)
        if !keyContainer.frame.equalTo(newFrame) { keyContainer.frame = newFrame }
        for (i, b) in keyButtons.enumerated() {
            let r = i / cols, c = i % cols
            b.frame = NSRect(x: CGFloat(c) * (keyW + M.keyGap),
                             y: CGFloat(r) * (M.keyH + M.keyGap),
                             width: keyW, height: M.keyH)
        }
    }

    /// 海报网格(「搜索视图 = 缩略图」时用):右栏比整窗窄,列数按目标卡宽算。
    private func layoutGrid() {
        guard let lay = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let w = resultsScroll.contentSize.width
        guard w > 0 else { return }
        let gap = lay.minimumInteritemSpacing
        let raw = ((w + gap) / (M.posterTarget + gap)).rounded()
        let cols = CGFloat(min(8, max(2, Int(raw.isFinite ? raw : 3))))
        let itemW = max(80, (w - (cols - 1) * gap) / cols)
        let newSize = NSSize(width: itemW, height: itemW * 1.75)
        // ⚠️ 仅在尺寸变化时才 invalidate,且不在布局回合里置 needsLayout=true——
        // 无条件置脏会让每个 Layout Window pass 都触发下一轮,无限循环致 AppKit 崩溃。
        if abs(lay.itemSize.width - newSize.width) > 0.5 || abs(lay.itemSize.height - newSize.height) > 0.5 {
            lay.itemSize = newSize
            lay.invalidateLayout()
            collectionView.layoutSubtreeIfNeeded()
        }
        let content = collectionView.collectionViewLayout?.collectionViewContentSize ?? .zero
        let newFrame = NSRect(origin: .zero,
                              size: NSSize(width: max(content.width, resultsScroll.contentSize.width),
                                           height: content.height))
        if !collectionView.frame.equalTo(newFrame) {
            collectionView.frame = newFrame
        }
    }

    // MARK: - 对外接口(RootViewController 调用)

    /// 从搜索框/历史/外部(首页 msearch 卡、嵌套搜索)进入搜索
    func search(keyword: String) {
        searchField.stringValue = keyword
        doSearch(keyword: keyword)
    }

    func didBecomeVisible() {
        historyList = SearchSpec.history
        if hotWords.isEmpty { loadHotWords() }
        loadSourceNames()
        if searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            showHistory()
        }
    }

    // MARK: - 交互

    @objc private func submitSearch(_ sender: Any?) {
        let kw = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        doSearch(keyword: kw)
    }

    /// 「清空」只清输入框(对齐安卓 SearchActivity),不动右栏已有结果。
    @objc private func clearInput(_ sender: Any?) {
        searchField.stringValue = ""
    }

    /// 「删除」= 退格一个字符(字母键盘的配套键)。
    @objc private func deleteLast(_ sender: Any?) {
        let s = searchField.stringValue
        guard !s.isEmpty else { return }
        searchField.stringValue = String(s.dropLast())
    }

    @objc private func keyTapped(_ sender: NSButton) {
        guard SearchSpec.keys.indices.contains(sender.tag) else { return }
        searchField.stringValue += SearchSpec.keys[sender.tag]
    }

    @objc private func remoteSearch(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = SearchSpec.remoteSearchTitle
        alert.informativeText = SearchSpec.remoteSearchMessage
        alert.addButton(withTitle: "知道了")
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func clearHistory(_ sender: Any?) {
        LogManager.action(String(describing: Self.self), "清空搜索历史")
        SearchSpec.clearHistory()
        historyList = []
        showHistory()
    }

    /// 指定搜索源:Mac 用 sheet 面板(顶部 全选 / 全不选,下面多列勾选,默认全部勾上)。
    @objc private func pickSource(_ sender: NSButton) {
        let available = pickableSources.map(\.key)
        let picker = MacSourcePickerViewController(
            sources: pickableSources,
            selected: selectedSourceKeys ?? Set(available)) { [weak self] keys in
                guard let self else { return }
                self.selectedSourceKeys = SearchSpec.saveSelection(keys, available: available)
                self.updateSourceButtonTitle()
            }
        presentAsSheet(picker)
    }

    private func updateSourceButtonTitle() {
        let available = pickableSources.map(\.key)
        sourceButton.title = SearchSpec.sourceButtonTitle(selectedSourceKeys, available: available,
                                                          name: { self.sourceNames[$0] ?? $0 })
        sourceButton.contentTintColor = SearchSpec.isAllSelected(selectedSourceKeys, available: available)
            ? nil : NSColor(hex: "00E5FF")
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
            if isShowingResults && textMode { rightTable.reloadData() }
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

    private func doSearch(keyword: String) {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        // 全不选之后点搜索:安卓那边是 Toast「没有指定搜索源」。这里必须显式拦下——
        // searchAllStream 会把空白名单当成「不过滤」,不拦就变成静默搜全部源。
        if let picked = selectedSourceKeys, picked.isEmpty {
            let alert = NSAlert()
            alert.messageText = SearchSpec.sourcePickerTitle
            alert.informativeText = SearchSpec.noSourceSelectedMessage
            alert.addButton(withTitle: "知道了")
            if let window = view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
            return
        }
        let keys = SearchSpec.whitelist(selectedSourceKeys)
        LogManager.action(String(describing: Self.self),
                          "搜索: \(kw) 源=\(keys?.joined(separator: ",") ?? "全部")")
        searchTask?.cancel()
        searchField.stringValue = kw
        historyList = SearchSpec.addHistory(kw)
        results = []
        isSearching = true
        showResults()
        spinner.startAnimation(nil)

        searchTask = Task { @MainActor in
            let stream = await SourceService.shared.searchAllStream(keyword: kw, sourceKeys: keys)
            for await batch in stream {
                guard !Task.isCancelled else { break }
                results += batch
                reloadResults()
            }
            guard !Task.isCancelled else { return }
            isSearching = false
            spinner.stopAnimation(nil)
            reloadResults()
        }
    }

    /// 改 key 后老用户的搜索历史不该凭空消失:旧 key 有值且新 key 为空时搬过去,搬完删旧 key。
    private func migrateLegacyHistoryIfNeeded() {
        let ud = UserDefaults.standard
        guard let legacy = ud.stringArray(forKey: legacyHistoryKey), !legacy.isEmpty else { return }
        if (ud.stringArray(forKey: SearchSpec.historyKey) ?? []).isEmpty {
            ud.set(legacy, forKey: SearchSpec.historyKey)
        }
        ud.removeObject(forKey: legacyHistoryKey)
    }

    // MARK: - 右栏两态

    private func showHistory() {
        isShowingResults = false
        isSearching = false
        rightTitle.stringValue = "搜索历史"
        clearHistoryButton.isHidden = historyList.isEmpty
        rightScroll.isHidden = false
        resultsScroll.isHidden = true
        spinner.stopAnimation(nil)
        rightTable.rowHeight = M.historyRowH
        emptyLabel.stringValue = historyList.isEmpty ? "还没有搜索记录,用左侧输入框或字母键盘开始搜索" : ""
        emptyLabel.isHidden = !historyList.isEmpty
        rightTable.reloadData()
    }

    private func showResults() {
        isShowingResults = true
        clearHistoryButton.isHidden = true
        rightScroll.isHidden = !textMode
        resultsScroll.isHidden = textMode
        rightTable.rowHeight = M.resultRowH
        emptyLabel.isHidden = true
        reloadResults()
    }

    private func reloadResults() {
        rightTitle.stringValue = results.isEmpty ? "搜索结果" : "搜索结果 \(results.count)"
        if textMode {
            rightTable.reloadData()
        } else {
            collectionView.reloadData()
            layoutGrid()
        }
        if results.isEmpty {
            emptyLabel.stringValue = isSearching ? "" : "无搜索结果"
            emptyLabel.isHidden = isSearching
        } else {
            emptyLabel.isHidden = true
        }
    }

    private func open(_ video: Movie.Video) {
        LogManager.action(String(describing: Self.self), "选中: \(video.name)")
        // 与手机端一致:先 trim 再按前缀判定(`contains` 会把 id 里恰好带 msearch: 的正常条目误判)
        let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedID.isEmpty || normalizedID.lowercased().hasPrefix("msearch:") {
            // 嵌套 push 而不是原地重搜,返回时能回到上一层结果(对齐手机端)
            (parent as? RootViewController)?.pushNestedSearch(keyword: video.name)
            return
        }
        (parent as? RootViewController)?.push(DetailViewController(video: video), title: video.name)
    }

    private func sourceName(for video: Movie.Video) -> String {
        if let n = sourceNames[video.sourceKey], !n.isEmpty { return n }
        if let n = SourceNameCache.shared.get(video.sourceKey), !n.isEmpty { return n }
        return video.sourceKey
    }
}

// MARK: - 海报网格(SEARCH_VIEW == 1)

extension SearchViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        results.count
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("VodCard"),
                                           for: indexPath) as! VodCardCollectionViewItem
        item.configure(results[indexPath.item])
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let ip = indexPaths.first, ip.item < results.count else { return }
        collectionView.deselectItems(at: indexPaths)
        open(results[ip.item])
    }
}

// MARK: - 热门搜索 / 历史 / 文字结果三张表
//
// 三块内容共用两张 NSTableView(中栏 hotTable、右栏 rightTable),
// 右栏那张按 isShowingResults 在「历史」和「文字结果」之间切内容,所以每个回调都要先分表再分态。

extension SearchViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === hotTable { return hotWords.count }
        return isShowingResults ? results.count : historyList.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === hotTable { return M.hotRowH }
        return isShowingResults ? M.resultRowH : M.historyRowH
    }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === hotTable {
            guard row < hotWords.count else { return nil }
            let cell = pillRow(in: tableView)
            cell.configure(hotWords[row].name, showClock: false)
            return cell
        }

        if isShowingResults {
            guard row < results.count else { return nil }
            let v = results[row]
            let cell = resultRow(in: tableView)
            cell.configure(source: sourceName(for: v), name: v.name, note: v.note)
            return cell
        }

        guard row < historyList.count else { return nil }
        let cell = pillRow(in: tableView)
        cell.configure(historyList[row], showClock: true)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        let row = table.selectedRow
        guard row >= 0 else { return }
        table.deselectAll(nil)   // 只当按钮用,不留高亮

        if table === hotTable {
            guard row < hotWords.count else { return }
            let kw = hotWords[row].name
            searchField.stringValue = kw
            doSearch(keyword: kw)
            return
        }

        if isShowingResults {
            guard row < results.count else { return }
            open(results[row])
        } else {
            guard row < historyList.count else { return }
            let kw = historyList[row]
            searchField.stringValue = kw
            doSearch(keyword: kw)
        }
    }

    // NSTableView 的复用池按 identifier 取,两种行样式各自一个 id
    private func pillRow(in tableView: NSTableView) -> MacSearchPillRow {
        let id = NSUserInterfaceItemIdentifier("pill")
        if let v = tableView.makeView(withIdentifier: id, owner: self) as? MacSearchPillRow { return v }
        let v = MacSearchPillRow()
        v.identifier = id
        return v
    }

    private func resultRow(in tableView: NSTableView) -> MacSearchResultRow {
        let id = NSUserInterfaceItemIdentifier("result")
        if let v = tableView.makeView(withIdentifier: id, owner: self) as? MacSearchResultRow { return v }
        let v = MacSearchResultRow()
        v.identifier = id
        return v
    }
}

// MARK: - 私有视图

/// 顶左原点的容器。AppKit 默认原点在左下,而三栏布局的数学(以及手机/tvOS 的同款代码)都按
/// 「y 向下增长」写的,翻转后两边可以共用同一套 frame 计算,不必到处 `height - y - h`。
final class MacFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 中栏「热门搜索」与右栏「搜索历史」的行:圆角深色卡片 + 单行文字(尾部截断)。
/// 热门词照参考图居中排;历史多一个时钟图标,故改成左对齐。
private final class MacSearchPillRow: NSView {
    private let card = NSView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var showsIcon = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        card.wantsLayer = true
        card.layer?.cornerRadius = 6
        card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        addSubview(card)

        icon.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        icon.contentTintColor = NSColor.white.withAlphaComponent(0.45)
        icon.imageScaling = .scaleProportionallyUpOrDown
        card.addSubview(icon)

        label.font = .systemFont(ofSize: 13)
        label.textColor = NSColor.white.withAlphaComponent(0.9)
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        card.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, showClock: Bool) {
        label.stringValue = text
        label.alignment = showClock ? .left : .center
        showsIcon = showClock
        icon.isHidden = !showClock
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // 行高由表格给定,卡片上下各留 2pt 让相邻行之间有呼吸感
        card.frame = NSRect(x: 0, y: 2, width: bounds.width, height: max(0, bounds.height - 4))
        let h = card.bounds.height
        var textX: CGFloat = 8
        if showsIcon {
            let s: CGFloat = 12
            icon.frame = NSRect(x: 8, y: (h - s) / 2, width: s, height: s)
            textX = 8 + s + 5
        }
        label.frame = NSRect(x: textX, y: 0, width: max(0, card.bounds.width - textX - 8), height: h)
    }
}
/// 文字结果行(SEARCH_VIEW == 0):源名 + 片名 + 备注 内联排在一行、整体左对齐、尾部截断,
/// 对齐安卓 `item_search_lite.xml`(不是按比例分栏——分栏在长源名下会把片名挤成两截)。
private final class MacSearchResultRow: NSView {
    private let card = NSView()
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        card.wantsLayer = true
        card.layer?.cornerRadius = 6
        card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        addSubview(card)

        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        card.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(source: String, name: String, note: String) {
        let line = SearchSpec.resultLine(source: source, name: name, note: note)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let s = NSMutableAttributedString(string: line.text, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.white,
            .paragraphStyle: para,
        ])
        if line.sourceRange.length > 0 {
            s.addAttributes([.foregroundColor: NSColor.white.withAlphaComponent(0.62)],
                            range: line.sourceRange)
        }
        if line.nameRange.length > 0 {
            s.addAttributes([.font: NSFont.systemFont(ofSize: 13, weight: .semibold)],
                            range: line.nameRange)
        }
        if line.noteRange.length > 0 {
            s.addAttributes([.foregroundColor: NSColor.white.withAlphaComponent(0.5),
                             .font: NSFont.systemFont(ofSize: 12)],
                            range: line.noteRange)
        }
        label.attributedStringValue = s
        needsLayout = true
    }

    override func layout() {
        super.layout()
        card.frame = NSRect(x: 0, y: 2, width: bounds.width, height: max(0, bounds.height - 4))
        let inner: CGFloat = 10
        label.frame = NSRect(x: inner, y: 0,
                             width: max(0, card.bounds.width - inner * 2),
                             height: card.bounds.height)
    }
}

// MARK: - 指定搜索源(多选)

/// Mac「指定搜索源」面板:sheet 弹出,顶部 [全选][全不选] … [完成] + 已勾选计数,
/// 下面是多列复选框(默认全部勾上),对齐安卓 `SearchCheckboxDialog`。
/// 勾一下就回调保存一次,直接点「完成」关掉也不会丢。
private final class MacSourcePickerViewController: NSViewController {
    private let sources: [SourceBean]
    private var selected: Set<String>
    private let onChange: (Set<String>) -> Void

    private let titleLabel = NSTextField(labelWithString: SearchSpec.sourcePickerTitle)
    private let countLabel = NSTextField(labelWithString: "")
    private let selectAllButton = NSButton()
    private let selectNoneButton = NSButton()
    private let doneButton = NSButton()
    private let scroll = NSScrollView()
    private let grid = MacFlippedView()
    private var checkboxes: [NSButton] = []

    private let outer: CGFloat = 16
    private let gap: CGFloat = 8
    private let rowH: CGFloat = 26
    /// 一列的估算宽度(复选框 + 4~8 个汉字的源名)
    private let colW: CGFloat = 180

    init(sources: [SourceBean], selected: Set<String>, onChange: @escaping (Set<String>) -> Void) {
        self.sources = sources
        self.selected = selected
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = MacFlippedView()
        root.frame = NSRect(x: 0, y: 0, width: 660, height: 440)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .labelColor
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        view.addSubview(titleLabel)
        view.addSubview(countLabel)
        style(selectAllButton, SearchSpec.selectAllTitle, #selector(tapSelectAll(_:)))
        style(selectNoneButton, SearchSpec.selectNoneTitle, #selector(tapSelectNone(_:)))
        style(doneButton, "完成", #selector(closeSheet(_:)))
        doneButton.keyEquivalent = "\r"

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        view.addSubview(scroll)

        for (i, s) in sources.enumerated() {
            let b = NSButton(checkboxWithTitle: s.name, target: self, action: #selector(toggleSource(_:)))
            b.tag = i
            b.font = .systemFont(ofSize: 13)
            b.state = selected.contains(s.key) ? .on : .off
            if let c = b.cell as? NSButtonCell {
                c.lineBreakMode = .byTruncatingTail
                c.usesSingleLineMode = true
            }
            grid.addSubview(b)
            checkboxes.append(b)
        }
        updateCount()
    }

    /// 顶部三个按钮长一个样。
    private func style(_ b: NSButton, _ title: String, _ action: Selector) {
        b.title = title
        b.bezelStyle = .rounded
        b.font = .systemFont(ofSize: 13)
        b.target = self
        b.action = action
        view.addSubview(b)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let W = view.bounds.width
        let btnW: CGFloat = 88
        var y = outer
        titleLabel.frame = NSRect(x: outer, y: y + 4, width: 120, height: 18)
        selectAllButton.frame = NSRect(x: titleLabel.frame.maxX + gap, y: y, width: btnW, height: rowH)
        selectNoneButton.frame = NSRect(x: selectAllButton.frame.maxX + gap, y: y,
                                        width: btnW, height: rowH)
        doneButton.frame = NSRect(x: max(selectNoneButton.frame.maxX + gap, W - outer - btnW), y: y,
                                  width: btnW, height: rowH)
        y += rowH + 4
        countLabel.frame = NSRect(x: outer, y: y, width: max(0, W - outer * 2), height: 16)
        y += 16 + gap

        let listW = max(1, W - outer * 2)
        scroll.frame = NSRect(x: outer, y: y, width: listW, height: max(0, view.bounds.height - y - outer))

        // 多列铺开:列数按容器宽度算,窄窗至少两列
        let inner = max(1, listW - 2)   // 留出滚动条
        let maxCols = max(2, Int((inner + gap) / (colW + gap)))
        let cols = max(1, SearchSpec.sourceColumns(count: sources.count, maxColumns: maxCols))
        let cw = floor((inner - CGFloat(cols - 1) * gap) / CGFloat(cols))
        for (i, b) in checkboxes.enumerated() {
            let r = i / cols, c = i % cols
            b.frame = NSRect(x: CGFloat(c) * (cw + gap), y: CGFloat(r) * (rowH + gap),
                             width: cw, height: rowH)
        }
        let rows = checkboxes.isEmpty ? 0 : (checkboxes.count + cols - 1) / cols
        grid.frame = NSRect(x: 0, y: 0, width: inner,
                            height: max(scroll.bounds.height, CGFloat(rows) * (rowH + gap)))
    }

    @objc private func closeSheet(_ sender: Any?) { dismiss(nil) }

    @objc private func toggleSource(_ sender: NSButton) {
        guard sources.indices.contains(sender.tag) else { return }
        let key = sources[sender.tag].key
        if sender.state == .on { selected.insert(key) } else { selected.remove(key) }
        updateCount()
        onChange(selected)
    }

    /// 名字不能叫 `selectAll` —— `NSResponder` 自带 `selectAll(_:)`,`#selector` 会报 ambiguous。
    @objc private func tapSelectAll(_ sender: Any?) {
        selected = Set(sources.map(\.key))
        checkboxes.forEach { $0.state = .on }
        updateCount(); onChange(selected)
        LogManager.action(String(describing: Self.self), "全选搜索源(\(selected.count))")
    }

    @objc private func tapSelectNone(_ sender: Any?) {
        selected = []
        checkboxes.forEach { $0.state = .off }
        updateCount(); onChange(selected)
        LogManager.action(String(describing: Self.self), "全不选搜索源")
    }

    private func updateCount() {
        countLabel.stringValue = SearchSpec.sourceCountText(selected, available: sources.map(\.key))
    }
}
