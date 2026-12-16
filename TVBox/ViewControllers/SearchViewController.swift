import UIKit

/// 影视仓风格三栏搜索页（像素级对齐 `SearchActivity`）：
/// - 左栏（25%）：搜索历史 — 顶部 [搜索历史] [清空] 等宽深灰按钮，下方流式自动换行胶囊标签；
/// - 中栏（31%）：输入与全键盘 — [指定搜索源] → 白灰框输入框 → [搜索][清空] → [远程搜索][删除] → 6 列 A-Z+1-9+0 键盘；
/// - 右栏（44%）：热门搜索 — 居中「热门搜索」标题，下方黄绿色 `#A8D830` 分榜单标题（电视榜/电影榜/综艺榜）+ 流式胶囊标签。
/// 点击搜索/历史/热搜标签均跳入独立的 `FastSearchViewController`（对齐影视仓 `FastSearchActivity`）。
final class SearchViewController: UIViewController {

    // MARK: - 状态

    private let initialKeyword: String?
    private var historyList: [String] = SearchSpec.history
    private var pickableSources: [SourceBean] = []
    private var selectedSourceKeys: Set<String>? = SearchSpec.storedSelection()
    private var hotBoards: [(title: String, items: [String])] = []
    private var hotTask: Task<Void, Never>?
    private var suggestWords: [String] = []
    private var suggestTask: Task<Void, Never>?
    private var isShowingSuggestions = false
    private var didAutoPushInitial = false
    private var remoteSearchObserver: NSObjectProtocol?

    // MARK: - 尺寸

    private struct Metrics {
        var pad: CGFloat, colGap: CGFloat, gap: CGFloat, rowH: CGFloat
        var corner: CGFloat, fontSize: CGFloat, keyFontSize: CGFloat, boardTitleSize: CGFloat
    }

    #if TVBOX_PAD
    private let m = Metrics(pad: 18, colGap: 16, gap: 8, rowH: 42,
                            corner: 7, fontSize: 15, keyFontSize: 17, boardTitleSize: 19)
    #else
    private let m = Metrics(pad: 12, colGap: 14, gap: 6, rowH: 32,
                            corner: 6, fontSize: 13, keyFontSize: 14, boardTitleSize: 15)
    #endif

    // MARK: - 控件

    private let historyHeaderBtn = UIButton(type: .system)
    private let clearHistoryBtn = UIButton(type: .system)
    private let historyScroll = UIScrollView()
    private let historyWrap = FlowTagContainerView()

    private let sourceBtn = UIButton(type: .system)
    private let field = UITextField()
    private let searchBtn = UIButton(type: .system)
    private let clearBtn = UIButton(type: .system)
    private let remoteBtn = UIButton(type: .system)
    private let deleteBtn = UIButton(type: .system)

    private let keyGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 6; l.minimumLineSpacing = 6
        l.sectionInset = UIEdgeInsets(top: 0, left: 0, bottom: 16, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(SearchKeyCell.self, forCellWithReuseIdentifier: "k")
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = false
        cv.contentInsetAdjustmentBehavior = .never
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        return cv
    }()

    private let hotHeaderLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let hotScroll = UIScrollView()
    private let hotStack = UIStackView()

    private static let keys: [String] =
        (65...90).map { String(UnicodeScalar($0)) } + (1...9).map(String.init) + ["0"]

    // MARK: - 生命周期

    init(initialKeyword: String? = nil) {
        self.initialKeyword = initialKeyword
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.initialKeyword = nil
        super.init(nibName: nil, bundle: nil)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    private var remotePushLease: RemotePushServer.Lease?

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        remotePushLease?.invalidate()
        remotePushLease = nil
        hotTask?.cancel()
        suggestTask?.cancel()
        if let obs = remoteSearchObserver { NotificationCenter.default.removeObserver(obs) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed {
            remotePushLease?.invalidate()
            remotePushLease = nil
        }
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
        navigationController?.setNavigationBarHidden(true, animated: false)

        buildLeftHistoryColumn()
        buildMiddleKeyboardColumn()
        buildRightHotColumn()

        loadSources()
        reloadHistoryTags()
        loadHotBoards()

        remoteSearchObserver = NotificationCenter.default.addObserver(
            forName: .remotePushSearchReceived,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let word = note.userInfo?["word"] as? String, !word.isEmpty else { return }
            self.field.text = word
            self.openFastSearch(keyword: word)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        historyList = SearchSpec.history
        reloadHistoryTags()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didAutoPushInitial,
           let kw = initialKeyword?.trimmingCharacters(in: .whitespacesAndNewlines),
           !kw.isEmpty {
            didAutoPushInitial = true
            field.text = kw
            openFastSearch(keyword: kw)
        }
    }

    // MARK: - 搭建三栏

    private func styleDarkButton(_ b: UIButton, _ title: String) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: m.fontSize, weight: .medium)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.8
        b.backgroundColor = UIColor(hex: "1C1C1E")
        b.layer.cornerRadius = m.corner
        b.clipsToBounds = true
        view.addSubview(b)
    }

    private func buildLeftHistoryColumn() {
        styleDarkButton(historyHeaderBtn, "搜索历史")
        historyHeaderBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)

        styleDarkButton(clearHistoryBtn, "清空")
        clearHistoryBtn.addTarget(self, action: #selector(clearHistory), for: .touchUpInside)

        historyScroll.showsVerticalScrollIndicator = false
        historyScroll.alwaysBounceVertical = true
        historyScroll.contentInsetAdjustmentBehavior = .never
        historyScroll.addSubview(historyWrap)
        view.addSubview(historyScroll)
    }

    private func buildMiddleKeyboardColumn() {
        styleDarkButton(sourceBtn, "指定搜索源")
        sourceBtn.addTarget(self, action: #selector(pickSources), for: .touchUpInside)

        field.backgroundColor = .clear
        field.textColor = .white
        field.tintColor = .white
        field.font = .systemFont(ofSize: m.fontSize)
        field.attributedPlaceholder = NSAttributedString(
            string: "请输入要搜索的内容",
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.55)]
        )
        field.layer.cornerRadius = m.corner
        field.layer.borderWidth = 1.2
        field.layer.borderColor = UIColor.white.withAlphaComponent(0.70).cgColor
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.leftViewMode = .always
        field.returnKeyType = .search
        field.delegate = self
        field.addTarget(self, action: #selector(fieldTextChanged), for: .editingChanged)
        view.addSubview(field)

        styleDarkButton(searchBtn, "搜索")
        styleDarkButton(clearBtn, "清空")
        styleDarkButton(remoteBtn, "远程搜索")
        styleDarkButton(deleteBtn, "删除")
        searchBtn.addTarget(self, action: #selector(tapSearch), for: .touchUpInside)
        clearBtn.addTarget(self, action: #selector(tapClear), for: .touchUpInside)
        remoteBtn.addTarget(self, action: #selector(tapRemote), for: .touchUpInside)
        deleteBtn.addTarget(self, action: #selector(tapDelete), for: .touchUpInside)

        keyGrid.dataSource = self
        keyGrid.delegate = self
        view.addSubview(keyGrid)
    }

    private func buildRightHotColumn() {
        hotHeaderLabel.text = "热门搜索"
        hotHeaderLabel.textColor = .white
        hotHeaderLabel.font = .systemFont(ofSize: m.fontSize + 1, weight: .medium)
        hotHeaderLabel.textAlignment = .center
        view.addSubview(hotHeaderLabel)

        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: cfg), for: .normal)
        closeBtn.tintColor = UIColor.white.withAlphaComponent(0.55)
        closeBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(closeBtn)

        hotScroll.showsVerticalScrollIndicator = false
        hotScroll.alwaysBounceVertical = true
        hotScroll.contentInsetAdjustmentBehavior = .never
        hotStack.axis = .vertical
        hotStack.spacing = 10
        hotStack.alignment = .fill
        hotScroll.addSubview(hotStack)
        view.addSubview(hotScroll)
    }

    // MARK: - 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sa = view.safeAreaInsets
        let side = max(m.pad, max(sa.left, sa.right))
        let topY = max(m.pad, sa.top + 6)
        let bottomY = view.bounds.height - max(8, sa.bottom)
        let totalW = max(1, view.bounds.width - side * 2)

        let leftW = floor((totalW - m.colGap * 2) * 0.25)
        let midW = floor((totalW - m.colGap * 2) * 0.31)
        let rightW = max(1, totalW - leftW - midW - m.colGap * 2)

        let leftX = side
        let midX = leftX + leftW + m.colGap
        let rightX = midX + midW + m.colGap

        // ① 左栏：搜索历史
        let histHalfW = (leftW - m.gap) / 2
        historyHeaderBtn.frame = CGRect(x: leftX, y: topY, width: histHalfW, height: m.rowH)
        clearHistoryBtn.frame = CGRect(x: leftX + histHalfW + m.gap, y: topY, width: histHalfW, height: m.rowH)
        let histScrollY = topY + m.rowH + m.gap + 2
        historyScroll.frame = CGRect(x: leftX, y: histScrollY, width: leftW, height: max(0, bottomY - histScrollY))
        let histContentH = historyWrap.layoutTags(maxWidth: leftW)
        historyWrap.frame = CGRect(x: 0, y: 0, width: leftW, height: histContentH)
        historyScroll.contentSize = CGSize(width: leftW, height: max(histContentH + 12, 1))

        // ② 中栏：输入 + 按钮 + 6 列全键盘
        var y = topY
        sourceBtn.frame = CGRect(x: midX, y: y, width: midW, height: m.rowH); y += m.rowH + m.gap
        field.frame = CGRect(x: midX, y: y, width: midW, height: m.rowH); y += m.rowH + m.gap
        let midHalfW = (midW - m.gap) / 2
        searchBtn.frame = CGRect(x: midX, y: y, width: midHalfW, height: m.rowH)
        clearBtn.frame = CGRect(x: midX + midHalfW + m.gap, y: y, width: midHalfW, height: m.rowH); y += m.rowH + m.gap
        remoteBtn.frame = CGRect(x: midX, y: y, width: midHalfW, height: m.rowH)
        deleteBtn.frame = CGRect(x: midX + midHalfW + m.gap, y: y, width: midHalfW, height: m.rowH); y += m.rowH + m.gap + 2

        keyGrid.frame = CGRect(x: midX, y: y, width: midW, height: max(0, bottomY - y))
        if let lay = keyGrid.collectionViewLayout as? UICollectionViewFlowLayout {
            let keyW = floor((midW - 5 * lay.minimumInteritemSpacing) / 6)
            let keyH = max(28, min(36, keyW * 0.96))
            let newSize = CGSize(width: max(1, keyW), height: keyH)
            if abs(lay.itemSize.width - newSize.width) > 0.5 || abs(lay.itemSize.height - newSize.height) > 0.5 {
                lay.itemSize = newSize
            }
        }

        // ③ 右栏：热门搜索多榜单
        hotHeaderLabel.frame = CGRect(x: rightX, y: topY, width: rightW, height: 24)
        closeBtn.frame = CGRect(x: rightX + rightW - 28, y: topY - 2, width: 28, height: 28)
        let hotScrollY = topY + 26
        hotScroll.frame = CGRect(x: rightX, y: hotScrollY, width: rightW, height: max(0, bottomY - hotScrollY))
        layoutHotBoards(width: rightW)
    }

    private func layoutHotBoards(width: CGFloat) {
        var y: CGFloat = 0
        for sub in hotScroll.subviews where sub !== hotStack {
            sub.removeFromSuperview()
        }
        // 使用 hotStack 手动定位每个榜单标签组，精确计算高度
        hotStack.arrangedSubviews.forEach { view in
            if let wrap = view as? FlowTagContainerView {
                let h = wrap.layoutTags(maxWidth: width)
                wrap.constraints.filter { $0.firstAttribute == .height }.forEach { $0.isActive = false }
                wrap.heightAnchor.constraint(equalToConstant: h).isActive = true
                y += h
            } else {
                y += 24
            }
        }
        hotStack.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        hotStack.layoutIfNeeded()
        let fit = hotStack.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        hotStack.frame = CGRect(x: 0, y: 0, width: width, height: fit.height)
        hotScroll.contentSize = CGSize(width: width, height: fit.height + 16)
    }

    // MARK: - 数据加载

    private func loadSources() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let list = await ApiConfig.shared.sourceBeanList
            pickableSources = list.filter { $0.searchable != 0 }
            updateSourceButtonTitle()
        }
    }

    private func updateSourceButtonTitle() {
        guard let sel = selectedSourceKeys else {
            sourceBtn.setTitle("指定搜索源", for: .normal)
            return
        }
        let valid = sel.intersection(Set(pickableSources.map(\.key)))
        if valid.isEmpty || valid.count == pickableSources.count {
            sourceBtn.setTitle("指定搜索源", for: .normal)
        } else {
            sourceBtn.setTitle("指定搜索源(\(valid.count))", for: .normal)
        }
    }

    private func reloadHistoryTags() {
        historyWrap.configure(
            tags: historyList,
            fontSize: m.fontSize,
            cornerRadius: m.corner,
            onTap: { [weak self] kw in
                self?.field.text = kw
                self?.openFastSearch(keyword: kw)
            }
        )
        view.setNeedsLayout()
    }

    private func loadHotBoards() {
        hotTask?.cancel()
        hotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let douban = (try? await SourceService.shared.getDoubanHot()) ?? []
            if Task.isCancelled { return }
            let names = douban.map(\.name).filter { !$0.isEmpty }
            if names.count >= 12 {
                let tv = Array(names.prefix(10))
                let movie = Array(names.dropFirst(10).prefix(10))
                let variety = Array(names.dropFirst(20).prefix(8))
                var boards: [(String, [String])] = [("电视榜", tv), ("电影榜", movie)]
                if !variety.isEmpty { boards.append(("综艺榜", variety)) }
                self.hotBoards = boards
            } else {
                self.hotBoards = [
                    ("电视榜", names.isEmpty ? ["三国演义", "庆余年", "繁花", "狂飙", "三体", "漫长的季节"] : names),
                    ("电影榜", ["沙丘2", "抓娃娃", "飞驰人生2", "热辣滚烫", "流浪地球2", "战狼2"]),
                    ("综艺榜", ["现在就出发", "歌手", "向往的生活", "奔跑吧"]),
                ]
            }
            self.rebuildHotBoardsUI()
        }
    }

    private func rebuildHotBoardsUI() {
        hotStack.arrangedSubviews.forEach {
            hotStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        if isShowingSuggestions {
            // 输入关键词时：对齐影视仓，右侧直接展示流式联想胶囊标签（无分榜标题）
            let wrap = FlowTagContainerView()
            wrap.configure(
                tags: suggestWords,
                fontSize: m.fontSize,
                cornerRadius: m.corner,
                onTap: { [weak self] kw in
                    self?.field.text = kw
                    self?.openFastSearch(keyword: kw)
                }
            )
            hotStack.addArrangedSubview(wrap)
            hotScroll.setContentOffset(.zero, animated: false)
            view.setNeedsLayout()
            return
        }
        for board in hotBoards {
            let title = UILabel()
            title.text = board.title
            title.textColor = UIColor(hex: "A8D830")
            title.font = .systemFont(ofSize: m.boardTitleSize, weight: .medium)
            hotStack.addArrangedSubview(title)

            let wrap = FlowTagContainerView()
            wrap.configure(
                tags: board.items,
                fontSize: m.fontSize,
                cornerRadius: m.corner,
                onTap: { [weak self] kw in
                    self?.field.text = kw
                    self?.openFastSearch(keyword: kw)
                }
            )
            hotStack.addArrangedSubview(wrap)
        }
        view.setNeedsLayout()
    }

    @objc private func fieldTextChanged() {
        onKeywordChanged()
    }

    private func onKeywordChanged() {
        suggestTask?.cancel()
        let kw = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            if isShowingSuggestions {
                isShowingSuggestions = false
                suggestWords = []
                rebuildHotBoardsUI()
            }
            return
        }
        suggestTask = Task { [weak self] in
            // 轻量防抖，避免快速连续按键触发多余请求
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let words = await Self.fetchSearchSuggestions(keyword: kw)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let latest = (self.field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard latest == kw else { return }
                self.isShowingSuggestions = true
                self.suggestWords = words
                self.rebuildHotBoardsUI()
            }
        }
    }

    /// 影视仓同款爱奇艺实时搜索联想（支持拼音首字母如 QY 与中文关键词）。
    private static func fetchSearchSuggestions(keyword: String) async -> [String] {
        guard let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://suggest.video.iqiyi.com/?if=mobile&rltnum=24&key=\(encoded)") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["data"] as? [[String: Any]] else {
                return []
            }
            var seen = Set<String>()
            var out: [String] = []
            for item in arr {
                guard let raw = item["name"] as? String else { continue }
                let cleaned = raw
                    .replacingOccurrences(of: "<", with: "")
                    .replacingOccurrences(of: ">", with: "")
                    .replacingOccurrences(of: "《", with: "")
                    .replacingOccurrences(of: "》", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty, seen.insert(cleaned).inserted {
                    out.append(cleaned)
                }
            }
            return out
        } catch {
            return []
        }
    }

    // MARK: - 交互

    @objc private func goBack() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func clearHistory() {
        SearchSpec.clearHistory()
        historyList = []
        reloadHistoryTags()
    }

    @objc private func tapSearch() {
        field.resignFirstResponder()
        let kw = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        openFastSearch(keyword: kw)
    }

    @objc private func tapClear() {
        field.text = ""
        onKeywordChanged()
    }

    @objc private func tapDelete() {
        guard var t = field.text, !t.isEmpty else { return }
        t.removeLast()
        field.text = t
        onKeywordChanged()
    }

    @objc private func tapRemote() {
        if remotePushLease == nil {
            remotePushLease = RemotePushServer.shared.acquire(owner: "RemoteSearch")
        }
        let url = RemotePushServer.shared.baseURLString + "?tab=push"
        let alert = UIAlertController(
            title: "远程搜索",
            message: "同一 Wi-Fi 下用手机或电脑浏览器访问：\n\(url)\n输入片名推送即可自动开始搜索。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "复制地址", style: .default) { _ in
            UIPasteboard.general.string = url
        })
        alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func pickSources() {
        let initial = selectedSourceKeys ?? Set(pickableSources.map(\.key))
        let picker = SearchSourcePickerViewController(
            sources: pickableSources,
            selected: initial,
            fontSize: m.fontSize,
            corner: m.corner
        ) { [weak self] newSel in
            guard let self else { return }
            let allKeys = self.pickableSources.map(\.key)
            self.selectedSourceKeys = SearchSpec.saveSelection(newSel, available: allKeys)
            self.updateSourceButtonTitle()
        }
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func openFastSearch(keyword: String) {
        historyList = SearchSpec.addHistory(keyword)
        reloadHistoryTags()
        let fastVC = FastSearchViewController(
            keyword: keyword,
            selectedSourceKeys: selectedSourceKeys
        )
        navigationController?.pushViewController(fastVC, animated: true)
    }
}

extension SearchViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        tapSearch()
        return true
    }
}

extension SearchViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { Self.keys.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "k", for: i) as! SearchKeyCell
        cell.configure(Self.keys[i.item], fontSize: m.keyFontSize, corner: m.corner)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        field.text = (field.text ?? "") + Self.keys[i.item]
        onKeywordChanged()
    }
}

// MARK: - 独立搜索结果页（像素级对齐影视仓 `FastSearchActivity`）

final class FastSearchViewController: UIViewController {
    private let keyword: String
    private let selectedSourceKeys: Set<String>?

    private var allResults: [Movie.Video] = []
    /// 左侧源列表：第 0 项固定 `("", "全部显示")`，其余为 `(sourceKey, sourceName)`
    private var hitSources: [(key: String, name: String)] = [("", "全部显示")]
    private var activeSourceKey: String = ""   // "" = 全部显示
    private var sourceNameMap: [String: String] = [:]
    private var totalSearchSourceCount: Int = 0
    private var searchTask: Task<Void, Never>?

    private let headerLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let sourceTable = UITableView(frame: .zero, style: .plain)
    private let resultGrid: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 10
        l.minimumLineSpacing = 12
        l.sectionInset = UIEdgeInsets(top: 2, left: 0, bottom: 20, right: 0)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(FastSearchCardCell.self, forCellWithReuseIdentifier: "c")
        cv.contentInsetAdjustmentBehavior = .never
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        return cv
    }()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let emptyLabel = UILabel()

    init(keyword: String, selectedSourceKeys: Set<String>? = nil) {
        self.keyword = keyword
        self.selectedSourceKeys = selectedSourceKeys
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    deinit {
        searchTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
        navigationController?.setNavigationBarHidden(true, animated: false)

        headerLabel.text = "搜索(0/0)"
        headerLabel.textColor = .white
        headerLabel.font = .systemFont(ofSize: 15, weight: .medium)
        view.addSubview(headerLabel)

        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: cfg), for: .normal)
        closeBtn.tintColor = UIColor.white.withAlphaComponent(0.65)
        closeBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(closeBtn)

        sourceTable.backgroundColor = .clear
        sourceTable.separatorStyle = .none
        sourceTable.showsVerticalScrollIndicator = false
        sourceTable.contentInsetAdjustmentBehavior = .never
        sourceTable.register(FastSourceFilterCell.self, forCellReuseIdentifier: "s")
        sourceTable.dataSource = self
        sourceTable.delegate = self
        view.addSubview(sourceTable)

        resultGrid.dataSource = self
        resultGrid.delegate = self
        view.addSubview(resultGrid)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)

        emptyLabel.text = "未找到「\(keyword)」相关结果"
        emptyLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        startSearch()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sa = view.safeAreaInsets
        let side = max(14, max(sa.left, sa.right))
        let topY = max(10, sa.top + 4)
        let bottomY = view.bounds.height - max(8, sa.bottom)
        let totalW = max(1, view.bounds.width - side * 2)

        let headerH: CGFloat = 28
        headerLabel.frame = CGRect(x: side, y: topY, width: totalW - 40, height: headerH)
        closeBtn.frame = CGRect(x: side + totalW - 28, y: topY, width: 28, height: headerH)

        let bodyY = topY + headerH + 6
        let bodyH = max(0, bottomY - bodyY)
        let leftW: CGFloat = max(96, min(132, floor(totalW * 0.145)))
        let gap: CGFloat = 12
        let rightX = side + leftW + gap
        let rightW = max(1, totalW - leftW - gap)

        sourceTable.frame = CGRect(x: side, y: bodyY, width: leftW, height: bodyH)
        resultGrid.frame = CGRect(x: rightX, y: bodyY, width: rightW, height: bodyH)

        if let lay = resultGrid.collectionViewLayout as? UICollectionViewFlowLayout {
            let cols: CGFloat = 5
            let w = floor(max(60, (rightW - (cols - 1) * lay.minimumInteritemSpacing) / cols))
            let newSize = CGSize(width: w, height: floor(w * 1.31))
            if abs(lay.itemSize.width - newSize.width) > 0.5 || abs(lay.itemSize.height - newSize.height) > 0.5 {
                lay.itemSize = newSize
            }
        }

        spinner.center = CGPoint(x: rightX + rightW / 2, y: bodyY + bodyH / 2)
        emptyLabel.frame = CGRect(x: rightX, y: bodyY + bodyH / 2 - 16, width: rightW, height: 32)
    }

    @objc private func goBack() {
        navigationController?.popViewController(animated: true)
    }

    private func filteredResults() -> [Movie.Video] {
        if activeSourceKey.isEmpty { return allResults }
        return allResults.filter { $0.sourceKey == activeSourceKey }
    }

    private func updateHeader() {
        let hitCount = max(0, hitSources.count - 1)
        headerLabel.text = "搜索(\(hitCount)/\(totalSearchSourceCount))"
    }

    #if DEBUG
    func applyPreviewData(sources: [(String, String)], results: [Movie.Video], totalSources: Int) {
        searchTask?.cancel()
        spinner.stopAnimating()
        emptyLabel.isHidden = true
        self.totalSearchSourceCount = totalSources
        self.hitSources = [("", "全部显示")] + sources
        for (k, n) in sources { sourceNameMap[k] = n }
        self.allResults = results
        updateHeader()
        sourceTable.reloadData()
        resultGrid.reloadData()
    }
    #endif

    private func startSearch() {
        searchTask?.cancel()
        spinner.startAnimating()
        emptyLabel.isHidden = true
        LogManager.action(String(describing: Self.self), "搜索: \(keyword) 源=\(selectedSourceKeys == nil ? "全部" : "\(selectedSourceKeys!.count)个")")

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let allBeans = await ApiConfig.shared.sourceBeanList
            for b in allBeans {
                self.sourceNameMap[b.key] = b.name
            }
            let searchable = allBeans.filter { $0.searchable != 0 }
            if let sel = self.selectedSourceKeys {
                self.totalSearchSourceCount = searchable.filter { sel.contains($0.key) }.count
            } else {
                self.totalSearchSourceCount = searchable.count
            }
            self.updateHeader()

            let keysParam = self.selectedSourceKeys.map(Array.init)
            let stream = await SourceService.shared.searchAllStream(keyword: self.keyword, sourceKeys: keysParam)
            for await batch in stream {
                if Task.isCancelled { return }
                guard !batch.isEmpty else { continue }
                self.spinner.stopAnimating()
                self.allResults.append(contentsOf: batch)

                var addedSource = false
                for v in batch {
                    if !self.hitSources.contains(where: { $0.key == v.sourceKey }) {
                        let name = self.sourceNameMap[v.sourceKey] ?? SourceNameCache.shared.get(v.sourceKey) ?? v.sourceKey
                        self.hitSources.append((v.sourceKey, name))
                        addedSource = true
                    }
                }
                if addedSource {
                    self.updateHeader()
                    self.sourceTable.reloadData()
                }
                self.resultGrid.reloadData()
            }
            self.spinner.stopAnimating()
            self.emptyLabel.isHidden = !self.allResults.isEmpty
        }
    }
}

extension FastSearchViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { hitSources.count }
    func tableView(_ tv: UITableView, heightForRowAt i: IndexPath) -> CGFloat { 36 }

    func tableView(_ tv: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: "s", for: i) as! FastSourceFilterCell
        let item = hitSources[i.row]
        cell.configure(title: item.name, selected: item.key == activeSourceKey)
        return cell
    }

    func tableView(_ tv: UITableView, didSelectRowAt i: IndexPath) {
        activeSourceKey = hitSources[i.row].key
        sourceTable.reloadData()
        resultGrid.reloadData()
        resultGrid.setContentOffset(.zero, animated: false)
    }
}

extension FastSearchViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        filteredResults().count
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! FastSearchCardCell
        let v = filteredResults()[i.item]
        let srcName = sourceNameMap[v.sourceKey] ?? SourceNameCache.shared.get(v.sourceKey) ?? v.sourceKey
        cell.configure(v, sourceName: srcName)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        let list = filteredResults()
        guard list.indices.contains(i.item) else { return }
        navigationController?.pushViewController(DetailViewController(video: list[i.item]), animated: true)
    }
}

// MARK: - 流式标签容器（用于搜索历史与热门搜索多榜单）

private final class FlowTagContainerView: UIView {
    private var buttons: [UIButton] = []
    private var onTap: ((String) -> Void)?
    private var tagValues: [String] = []
    private var fontSize: CGFloat = 13
    private var cornerRadius: CGFloat = 6

    func configure(tags: [String], fontSize: CGFloat, cornerRadius: CGFloat, onTap: @escaping (String) -> Void) {
        self.tagValues = tags
        self.fontSize = fontSize
        self.cornerRadius = cornerRadius
        self.onTap = onTap

        buttons.forEach { $0.removeFromSuperview() }
        buttons.removeAll()

        for (idx, text) in tags.enumerated() {
            let b = UIButton(type: .system)
            b.tag = idx
            b.setTitle(text, for: .normal)
            b.setTitleColor(.white, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .regular)
            b.titleLabel?.lineBreakMode = .byTruncatingTail
            b.backgroundColor = UIColor(hex: "1C1C1E")
            b.layer.cornerRadius = cornerRadius
            b.clipsToBounds = true
            b.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
            b.addTarget(self, action: #selector(tagTapped(_:)), for: .touchUpInside)
            addSubview(b)
            buttons.append(b)
        }
    }

    @objc private func tagTapped(_ sender: UIButton) {
        guard tagValues.indices.contains(sender.tag) else { return }
        onTap?(tagValues[sender.tag])
    }

    @discardableResult
    func layoutTags(maxWidth: CGFloat) -> CGFloat {
        guard maxWidth > 0 else { return 0 }
        let hGap: CGFloat = 6
        let vGap: CGFloat = 6
        let rowH: CGFloat = max(28, fontSize + 15)
        var x: CGFloat = 0
        var y: CGFloat = 0
        for b in buttons {
            let fitW = min(maxWidth, ceil(b.intrinsicContentSize.width))
            if x > 0 && x + fitW > maxWidth {
                x = 0
                y += rowH + vGap
            }
            b.frame = CGRect(x: x, y: y, width: fitW, height: rowH)
            x += fitW + hGap
        }
        return buttons.isEmpty ? 0 : (y + rowH)
    }
}

// MARK: - 搜索结果页左侧源筛选 Cell

private final class FastSourceFilterCell: UITableViewCell {
    private let pill = UIView()
    private let titleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none

        pill.backgroundColor = UIColor(hex: "1C1C1E")
        pill.layer.cornerRadius = 6
        pill.clipsToBounds = true
        contentView.addSubview(pill)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        pill.addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, selected: Bool) {
        titleLabel.text = title
        pill.backgroundColor = selected ? UIColor(hex: "2B2B2E") : UIColor(hex: "1C1C1E")
        pill.layer.borderWidth = selected ? 1.5 : 0
        pill.layer.borderColor = selected ? UIColor.white.cgColor : UIColor.clear.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = contentView.bounds.inset(by: UIEdgeInsets(top: 2, left: 0, bottom: 4, right: 0))
        titleLabel.frame = pill.bounds.insetBy(dx: 6, dy: 0)
    }
}

// MARK: - 搜索结果页海报卡片（左上天蓝 `#0CADE2` 实底源角标 + 底部黑条片名 + 左下黑底备注）

private final class FastSearchCardCell: UICollectionViewCell {
    private let card = UIView()
    private let imageView = UIImageView()
    private let titleBar = UIView()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()
    private let sourceBadge = UILabel()

    override var isHighlighted: Bool {
        didSet { updateBorder(isHighlighted || isSelected) }
    }

    override var isSelected: Bool {
        didSet { updateBorder(isHighlighted || isSelected) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.clipsToBounds = true
        card.layer.cornerRadius = 8
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
        card.backgroundColor = UIColor(hex: "161618")
        contentView.addSubview(card)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        card.addSubview(imageView)

        titleBar.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        card.addSubview(titleBar)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleBar.addSubview(titleLabel)

        noteLabel.font = .systemFont(ofSize: 9.5, weight: .medium)
        noteLabel.textColor = .white
        noteLabel.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        noteLabel.textAlignment = .center
        noteLabel.layer.cornerRadius = 4
        noteLabel.clipsToBounds = true
        card.addSubview(noteLabel)

        sourceBadge.font = .systemFont(ofSize: 10, weight: .medium)
        sourceBadge.textColor = .white
        sourceBadge.backgroundColor = UIColor(hex: "0CADE2")
        sourceBadge.textAlignment = .center
        sourceBadge.layer.cornerRadius = 4
        sourceBadge.clipsToBounds = true
        card.addSubview(sourceBadge)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBorder(_ focused: Bool) {
        card.layer.borderWidth = focused ? 2 : 1
        card.layer.borderColor = focused ? UIColor.white.cgColor : UIColor.white.withAlphaComponent(0.10).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = contentView.bounds
        imageView.frame = card.bounds

        let barH: CGFloat = 25
        titleBar.frame = CGRect(x: 0, y: card.bounds.height - barH, width: card.bounds.width, height: barH)
        titleLabel.frame = CGRect(x: 6, y: 0, width: titleBar.bounds.width - 12, height: barH)

        if !sourceBadge.isHidden {
            let maxW = card.bounds.width - 10
            let fit = sourceBadge.sizeThatFits(CGSize(width: maxW, height: 18))
            sourceBadge.frame = CGRect(x: 5, y: 5, width: min(maxW, fit.width + 10), height: 18)
        }
        if !noteLabel.isHidden {
            let maxW = card.bounds.width - 10
            let fit = noteLabel.sizeThatFits(CGSize(width: maxW, height: 17))
            noteLabel.frame = CGRect(x: 5, y: titleBar.frame.minY - 21, width: min(maxW, fit.width + 10), height: 17)
        }
    }

    func configure(_ video: Movie.Video, sourceName: String) {
        titleLabel.text = video.name
        sourceBadge.text = sourceName
        sourceBadge.isHidden = sourceName.isEmpty
        let note = video.note.trimmingCharacters(in: .whitespacesAndNewlines)
        noteLabel.text = note
        noteLabel.isHidden = note.isEmpty
        imageView.image = UIImage(named: "placeholder")
        if !video.pic.isEmpty { imageView.loadImage(url: video.pic) }
        setNeedsLayout()
    }
}

// MARK: - 键盘按键 Cell（影视仓深灰圆角方块）

private final class SearchKeyCell: UICollectionViewCell {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(hex: "1C1C1E")
        contentView.clipsToBounds = true
        label.textColor = .white
        label.textAlignment = .center
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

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
            contentView.backgroundColor = isHighlighted ? UIColor(hex: "3A3A3C") : UIColor(hex: "1C1C1E")
            contentView.layer.borderWidth = isHighlighted ? 1.2 : 0
            contentView.layer.borderColor = isHighlighted ? UIColor.white.cgColor : UIColor.clear.cgColor
        }
    }
}

// MARK: - 「指定搜索源」多选弹窗（对齐影视仓深黑风）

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
        view.backgroundColor = .black
        title = SearchSpec.sourcePickerTitle
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done, target: self, action: #selector(close))
        navigationController?.navigationBar.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationController?.navigationBar.tintColor = UIColor(hex: "0CADE2")

        chip(selectAllBtn, SearchSpec.selectAllTitle, #selector(tapSelectAll))
        chip(selectNoneBtn, SearchSpec.selectNoneTitle, #selector(tapSelectNone))
        countLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        countLabel.font = .systemFont(ofSize: max(11, fontSize - 1))
        view.addSubview(countLabel)

        grid.dataSource = self
        grid.delegate = self
        view.addSubview(grid)
        updateCount()
    }

    private func chip(_ b: UIButton, _ title: String, _ action: Selector) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .semibold)
        b.setTitleColor(.white, for: .normal)
        b.backgroundColor = UIColor(hex: "1C1C1E")
        b.layer.cornerRadius = corner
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
        let rowH = max(36, fontSize * 2.5)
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
        let gap = lay.minimumInteritemSpacing
        let maxCols = max(2, Int((w + gap) / (150 + gap)))
        let cols = CGFloat(SearchSpec.sourceColumns(count: sources.count, maxColumns: maxCols))
        let size = CGSize(width: max(1, floor((w - (cols - 1) * gap) / cols)), height: rowH)
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
    }

    @objc private func close() { dismiss(animated: true) }

    @objc private func tapSelectAll() {
        selected = Set(sources.map(\.key))
        grid.reloadData(); updateCount(); onChange(selected)
    }

    @objc private func tapSelectNone() {
        selected = []
        grid.reloadData(); updateCount(); onChange(selected)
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

private final class SearchSourceCheckCell: UICollectionViewCell {
    private let box = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(hex: "1C1C1E")
        contentView.layer.borderWidth = 1
        contentView.clipsToBounds = true
        box.contentMode = .scaleAspectFit
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(box)
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ name: String, checked: Bool, fontSize: CGFloat, corner: CGFloat) {
        label.text = name
        label.font = .systemFont(ofSize: fontSize, weight: checked ? .semibold : .regular)
        label.textColor = checked ? .white : UIColor.white.withAlphaComponent(0.55)
        box.image = UIImage(systemName: checked ? "checkmark.square.fill" : "square")
        box.tintColor = checked ? UIColor(hex: "0CADE2") : UIColor.white.withAlphaComponent(0.35)
        contentView.layer.cornerRadius = corner
        contentView.layer.borderColor = (checked ? UIColor(hex: "0CADE2").withAlphaComponent(0.75)
                                                : UIColor.white.withAlphaComponent(0.10)).cgColor
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 10
        let s = max(12, min(18, contentView.bounds.height - 14))
        box.frame = CGRect(x: inset, y: (contentView.bounds.height - s) / 2, width: s, height: s)
        let lx = box.frame.maxX + 8
        label.frame = CGRect(x: lx, y: 0, width: max(0, contentView.bounds.width - lx - inset),
                             height: contentView.bounds.height)
    }
}
