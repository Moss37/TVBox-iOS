import AppKit

/// 播放历史:**海报网格**,对齐安卓 `HistoryActivity` —— 它用的就是首页那张 `item_grid` 卡,
/// 所以这里直接复用首页的 `VodCardCollectionViewItem`(海报铺满 + 左上源名角标 + 底部标题条 +
/// 标题条上方角标放播放备注「第X集」)。
///
/// 与旧版单列 `NSTableView` 的三点差异:
/// ① 单条删除:右键「删除该条」→ `DataStore.removeRecord`(落盘)。旧版 Mac 历史页只能整体清空;
/// ② 上次播放时间不再单独占一列(安卓那张卡也没有),挪进右键菜单首行的禁用标题,信息不丢;
/// ③ 网格布局照抄首页那套「崩溃安全」写法:itemSize 固定 + 文档宽度跟随 clip + 高度延后写。
///    细节见下面 `layoutGrid()` / `resizeDocument()` 的注释 —— 别按 iOS 直觉在布局回合里改 itemSize。

/// 右键菜单载体:`NSCollectionView` 没有 `NSTableView` 的 `menuForRows` 代理方法,
/// 只能按事件坐标自己反查 indexPath。空白处右击返回 nil = 不弹菜单。
private final class GridCollectionView: NSCollectionView {
    var menuProvider: ((IndexPath) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let ip = indexPathForItem(at: p) else { return nil }
        return menuProvider?(ip)
    }
}

final class HistoryViewController: NSViewController {
    private var records: [VodRecord] = []

    private let collectionView = GridCollectionView()
    private let scrollView = NSScrollView()
    private let clearButton = NSButton()
    private let emptyLabel = NSTextField(labelWithString: "")

    /// `Date.displayString` 住在 TVBoxShared 里,Mac target 编译不到它(只吃 TVBoxCore + TVBoxMac),
    /// 就地格式化,格式与手机/tvOS 历史页保持一致。
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MM/dd HH:mm"; return f
    }()

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        clearButton.title = "清空历史"
        clearButton.bezelStyle = .texturedRounded
        clearButton.target = self
        clearButton.action = #selector(clearHistory(_:))
        view.addSubview(clearButton)

        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 20
        layout.sectionInset = NSEdgeInsets(top: 14, left: 14, bottom: 24, right: 14)
        // ⚠️ 与首页同款:itemSize 固定,绝不运行时改 —— 改 NSCollectionViewFlowLayout 的 itemSize
        // 会让它在窗口布局回合里反复失效 →「Layout Window pass 超限」崩溃。列数自适应交给
        // 「文档宽度 = clip 宽度」的 autoresizing(见下),窗口变宽自动多排一列。
        layout.itemSize = NSSize(width: 164, height: 287)
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.delegate = self
        collectionView.dataSource = self
        collectionView.register(VodCardCollectionViewItem.self,
                                forItemWithIdentifier: NSUserInterfaceItemIdentifier("VodCard"))
        collectionView.menuProvider = { [weak self] ip in self?.contextMenu(for: ip) }
        scrollView.documentView = collectionView
        collectionView.autoresizingMask = [.width]
        // 首次约束求解前给非 0 帧起步;高度由 resizeDocument 按 contentSize 异步维护。
        collectionView.frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        view.addSubview(scrollView)

        emptyLabel.textColor = .gray
        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.alignment = .center
        view.addSubview(emptyLabel)

        reload()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        clearButton.frame = NSRect(x: w - 100, y: view.bounds.height - 42, width: 86, height: 28)
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: max(0, view.bounds.height - 44))
        emptyLabel.frame = NSRect(x: 40, y: view.bounds.height / 2 - 20,
                                  width: max(0, w - 80), height: 40)
        layoutGrid()
    }

    override func viewWillAppear() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear()
        reload()
    }

    // MARK: Layout(照抄首页:先定文档宽度,再把依赖 contentSize 的高度延后写)

    private func layoutGrid() {
        let w = scrollView.contentSize.width
        guard w > 0 else { return }
        // ⚠️ collection 若还是 0 宽帧(初始 32×32,clip view 不会替它 resize),flow layout
        // 会在窗口布局回合里反复失效 →「Layout Window pass 超限」崩溃。宽度定了一次即收敛。
        let docW = max(w, 32)
        if abs(docW - collectionView.frame.width) > 0.5 || collectionView.frame.height < 1 {
            collectionView.frame = NSRect(origin: .zero,
                                          size: NSSize(width: docW,
                                                       height: max(collectionView.frame.height, 32)))
        }
        scheduleResizeDocument()
    }

    /// 延到当前布局回合结束后再写文档帧:`collectionViewContentSize` 不能在 `_layoutViewTree` 里读+写。
    private func scheduleResizeDocument() {
        DispatchQueue.main.async { [weak self] in self?.resizeDocument() }
    }

    private func resizeDocument() {
        let content = collectionView.collectionViewLayout?.collectionViewContentSize ?? .zero
        let w = max(content.width, scrollView.contentSize.width).rounded()
        let h = content.height.rounded()
        // ⚠️ 容差比较 + 整点取整:contentSize 是浮点带亚像素抖动,精确判等永远为假 →
        // 每回合都 setFrame → 反复标记窗口 → 崩溃。
        if abs(w - collectionView.frame.width) > 0.5 || abs(h - collectionView.frame.height) > 0.5 {
            collectionView.frame = NSRect(origin: .zero, size: NSSize(width: w, height: h))
        }
    }

    // MARK: Data

    private func reload() {
        Task { @MainActor in
            records = await DataStore.shared.allRecords()
            collectionView.reloadData()
            resizeDocument()   // 条数变了,文档高度跟着变(此处不在布局回合里,可直接写)
            emptyLabel.isHidden = !records.isEmpty
            emptyLabel.stringValue = records.isEmpty ? "暂无播放历史" : ""
            clearButton.isHidden = records.isEmpty
        }
    }

    /// 历史记录 → 卡片数据:`playNote` 落到 `note`,也就是卡片上那个角标(与安卓 `tvNote` 同位)。
    private func video(at index: Int) -> Movie.Video {
        let r = records[index]
        var v = Movie.Video(id: r.vodId, name: r.vodName, pic: r.vodPic, sourceKey: r.sourceKey)
        v.note = r.playNote
        return v
    }

    /// 右键菜单:首行禁用项当标题用(放上次播放时间),下面一条「删除该条」。
    private func contextMenu(for ip: IndexPath) -> NSMenu? {
        guard ip.item < records.count else { return nil }
        let r = records[ip.item]
        let menu = NSMenu()
        let header = NSMenuItem(title: "上次播放 " + Self.timeFormatter.string(from: r.updateTime),
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        let del = NSMenuItem(title: "删除该条", action: #selector(deleteRecord(_:)), keyEquivalent: "")
        del.target = self
        // 带上记录本体:菜单弹出后 records 可能已被别处刷新,不能再按 index 取。
        del.representedObject = r
        menu.addItem(del)
        return menu
    }

    @objc private func deleteRecord(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? VodRecord else { return }
        LogManager.action(String(describing: Self.self), "删除历史: \(r.vodName)")
        Task { @MainActor in
            await DataStore.shared.removeRecord(vodId: r.vodId, sourceKey: r.sourceKey)
            reload()
        }
    }

    @objc private func clearHistory(_ sender: Any?) {
        LogManager.action(String(describing: Self.self), "清空播放历史")
        Task { @MainActor in
            await DataStore.shared.clearHistory()
            reload()
        }
    }
}

extension HistoryViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { records.count }

    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("VodCard"), for: ip)
        if ip.item < records.count { (item as? VodCardCollectionViewItem)?.configure(video(at: ip.item)) }
        return item
    }

    func collectionView(_ cv: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let ip = indexPaths.first, ip.item < records.count else { return }
        let r = records[ip.item]
        LogManager.action(String(describing: Self.self), "选中: \(r.vodName)")
        let v = video(at: ip.item)
        cv.deselectAll(nil)   // 不留选中态:返回历史页再点同一张卡还得能触发
        (parent as? RootViewController)?.push(DetailViewController(video: v), title: r.vodName)
    }
}
