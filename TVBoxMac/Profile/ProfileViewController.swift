import AppKit

/// 「我的」页:source-list 风格列表 → 收藏 / 历史 / 设置。
final class ProfileViewController: NSViewController {
    private let items: [(title: String, icon: String)] = [
        ("我的收藏", "star.fill"),
        ("播放历史", "clock.fill"),
        ("设置", "gearshape.fill"),
    ]

    private let tableView = NSTableView()
    private let scrollView = NSScrollView()

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        col.title = ""
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.dataSource = self
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        view.addSubview(scrollView)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: view.bounds.height)
        let col = tableView.tableColumns[0]
        col.width = w
    }
}

extension ProfileViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count else { return nil }
        let cell = NSTableCellView()
        let icon = NSTextField(labelWithString: items[row].icon)
        icon.font = .systemFont(ofSize: 15)
        icon.frame = NSRect(x: 16, y: 13, width: 24, height: 20)
        cell.addSubview(icon)

        let text = NSTextField(labelWithString: items[row].title)
        text.textColor = .white
        text.font = .systemFont(ofSize: 14)
        text.frame = NSRect(x: 48, y: 14, width: 200, height: 18)
        cell.addSubview(text)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        LogManager.action(String(describing: Self.self), "进入: \(items[row].title)")
        tableView.deselectAll(nil)
        guard let root = parent as? RootViewController else { return }
        switch row {
        case 0:
            root.push(FavoritesViewController(), title: "我的收藏")
        case 1:
            root.push(HistoryViewController(), title: "播放历史")
        case 2:
            root.push(SettingsViewController(), title: "")   // 设置页无标题(对齐安卓瀑布流)
        default:
            break
        }
    }
}
