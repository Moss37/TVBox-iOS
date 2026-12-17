import AppKit

/// 我的收藏:DataStore.allCollects 列表,点行进详情,右键可取消收藏。
final class FavoritesViewController: NSViewController {
    private var collects: [VodCollect] = []

    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.title = "名称"
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 48
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.dataSource = self
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        view.addSubview(scrollView)

        emptyLabel.textColor = .gray
        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.alignment = .center
        view.addSubview(emptyLabel)

        reload()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        scrollView.frame = view.bounds
        tableView.tableColumns[0].width = view.bounds.width
        emptyLabel.frame = NSRect(x: 40, y: view.bounds.height / 2 - 20,
                                  width: view.bounds.width - 80, height: 40)
    }

    override func viewWillAppear() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear()
        reload()
    }

    private func reload() {
        Task { @MainActor in
            collects = await DataStore.shared.allCollects()
            tableView.reloadData()
            emptyLabel.isHidden = !collects.isEmpty
            emptyLabel.stringValue = collects.isEmpty ? "暂无收藏" : ""
        }
    }

    private func remove(_ collect: VodCollect) {
        Task {
            await DataStore.shared.removeCollect(vodId: collect.vodId, sourceKey: collect.sourceKey)
            await MainActor.run { reload() }
        }
    }
}

extension FavoritesViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { collects.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < collects.count else { return nil }
        let collect = collects[row]
        let cell = NSTableCellView()

        let poster = NSImageView()
        poster.imageScaling = .scaleProportionallyUpOrDown
        poster.wantsLayer = true
        poster.layer?.cornerRadius = 4
        poster.layer?.masksToBounds = true
        poster.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor
        poster.frame = NSRect(x: 8, y: 8, width: 32, height: 32)
        if !collect.vodPic.isEmpty { poster.loadImage(url: collect.vodPic) }
        cell.addSubview(poster)

        let text = NSTextField(labelWithString: collect.vodName)
        text.textColor = .white
        text.font = .systemFont(ofSize: 14)
        text.lineBreakMode = .byTruncatingTail
        text.frame = NSRect(x: 48, y: 14, width: max(0, tableView.bounds.width - 60), height: 20)
        text.autoresizingMask = [.width]
        cell.addSubview(text)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row < collects.count else { return }
        LogManager.action(String(describing: Self.self), "选中: \(collects[row].vodName)")
        tableView.deselectAll(nil)
        let c = collects[row]
        let video = Movie.Video(id: c.vodId, name: c.vodName, pic: c.vodPic, sourceKey: c.sourceKey)
        (parent as? RootViewController)?.push(DetailViewController(video: video), title: c.vodName)
    }

    func tableView(_ tableView: NSTableView, menuForRows rows: IndexSet) -> NSMenu? {
        guard let row = rows.first, row < collects.count else { return nil }
        let collect = collects[row]
        let menu = NSMenu()
        let removeItem = NSMenuItem(title: "取消收藏", action: #selector(removeFav(_:)), keyEquivalent: "")
        removeItem.target = self
        removeItem.representedObject = collect
        menu.addItem(removeItem)
        return menu
    }

    @objc private func removeFav(_ sender: NSMenuItem) {
        guard let collect = sender.representedObject as? VodCollect else { return }
        LogManager.action(String(describing: Self.self), "取消收藏: \(collect.vodName)")
        remove(collect)
    }
}
