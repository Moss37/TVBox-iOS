import AppKit

/// 首页「配置 / 线路」两个弹窗(对齐安卓多仓弹窗):
/// - 配置:api_history 地址列表(设置里输入过的每个不同地址一条),每行 名称+链接 两行,
///   双击行应用、底部输入添加、右侧「改名/删除所选」。
/// - 线路:当前多仓展开的 name+url 列表,每行 名称+链接 两行,选中哪条即切到哪条(保留线路列表,可来回切)。
@MainActor
enum RepoPopups {

    // MARK: - 线路(切换当前仓库)

    static func showRoute() {
        let api = ApiConfig.shared
        var lines = api.multiRepoList
        if lines.isEmpty, let cur = UserDefaults.standard.string(forKey: HawkConfig.API_URL), !cur.isEmpty {
            lines = [MultiRepoEntry(name: "当前配置", url: cur)]
        }
        guard !lines.isEmpty else {
            showMessage("暂无线路\n请先在 设置 里配置点播接口(支持多仓地址)")
            return
        }
        let source = RepoTableSource(lines, activeUrl: api.activeRepoUrl)
        let (accessory, table) = makeTableAccessory(source: source, height: 320)
        let alert = NSAlert()
        alert.messageText = "线路"
        alert.informativeText = "当前: \(currentLineName(lines, active: api.activeRepoUrl))\n选中要切换的仓库,点「切换」。"
        alert.accessoryView = accessory
        alert.addButton(withTitle: "切换")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let row = table.selectedRow
            guard row >= 0, row < source.entries.count else { return }
            api.applyRepo(url: source.entries[row].url)
        }
    }

    // MARK: - 配置(api_history 地址列表管理)

    static func showConfig() {
        let configView = ConfigPopupView()
        let alert = NSAlert()
        alert.messageText = "配置"
        alert.informativeText = "每个不同地址一条(名称可改,链接在其下方)\n双击行应用;底部输入添加;右侧「改名/删除所选」。"
        alert.accessoryView = configView
        alert.addButton(withTitle: "关闭")
        _ = alert.runModal()
    }

    // MARK: - Helpers

    private static func makeTableAccessory(source: RepoTableSource, height: CGFloat) -> (NSView, NSTableView) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: height))
        let scroll = NSScrollView(frame: container.bounds)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = 46
        table.frame = container.bounds
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        col.width = 464
        table.addTableColumn(col)
        table.dataSource = source
        table.delegate = source
        scroll.documentView = table
        container.addSubview(scroll)
        return (container, table)
    }

    private static func currentLineName(_ lines: [MultiRepoEntry], active: String) -> String {
        if let e = lines.first(where: { ApiConfig.shared.isActiveRepo($0.url) }) {
            return e.name.isEmpty ? ApiConfig.configDisplayName(for: e.url) : e.name
        }
        return active.isEmpty ? "未生效" : active
    }

    private static func showMessage(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }
}

/// 线路弹窗表格数据源:多仓条目,当前生效行高亮橙色。
@MainActor
private final class RepoTableSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var entries: [MultiRepoEntry]
    let activeUrl: String
    init(_ entries: [MultiRepoEntry], activeUrl: String) {
        self.entries = entries
        self.activeUrl = activeUrl
    }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = RepoPopupCell.make(in: tableView, owner: self)
        guard row < entries.count else { return cell }
        let e = entries[row]
        cell.nameLabel.stringValue = e.name.isEmpty ? ApiConfig.configDisplayName(for: e.url) : e.name
        cell.urlLabel.stringValue = e.url
        cell.nameLabel.textColor = ApiConfig.shared.isActiveRepo(e.url) ? .orange : .labelColor
        return cell
    }
}

/// 配置弹窗:api_history 列表(名称+链接两行)+ 底部输入框添加 + 改名/删除所选。
private final class ConfigPopupView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let addField = NSTextField()
    private var history: [String] = []

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        history = UserDefaults.standard.stringArray(forKey: "api_history") ?? []

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 54, width: 480, height: 266))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        table.headerView = nil
        table.rowHeight = 46
        table.frame = scroll.bounds
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("addr"))
        col.width = 464
        table.addTableColumn(col)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(applySelected)
        scroll.documentView = table

        addField.frame = NSRect(x: 0, y: 16, width: 250, height: 26)
        addField.placeholderString = "输入配置地址,回车添加并应用"
        addField.target = self
        addField.action = #selector(addTapped)

        let renameBtn = NSButton(title: "改名", target: self, action: #selector(renameSelected))
        renameBtn.frame = NSRect(x: 258, y: 16, width: 92, height: 26)
        renameBtn.bezelStyle = .rounded

        let delBtn = NSButton(title: "删除所选", target: self, action: #selector(deleteSelected))
        delBtn.frame = NSRect(x: 358, y: 16, width: 122, height: 26)
        delBtn.bezelStyle = .rounded

        addSubview(scroll)
        addSubview(addField)
        addSubview(renameBtn)
        addSubview(delBtn)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func addTapped() {
        let url = addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        ApiConfig.shared.applyRepo(url: url)
        addField.stringValue = ""
        refreshHistory()
    }

    @objc private func applySelected() {
        let row = table.clickedRow
        guard row >= 0, row < history.count else { return }
        ApiConfig.shared.applyRepo(url: history[row])
    }

    @objc private func deleteSelected() {
        let row = table.selectedRow
        guard row >= 0, row < history.count else { return }
        history.remove(at: row)
        UserDefaults.standard.set(history, forKey: "api_history")
        table.reloadData()
    }

    /// 改名:弹出输入框,预填当前显示名;留空则清除自定义名(回退自动站点名/域名)。
    @objc private func renameSelected() {
        let row = table.selectedRow
        guard row >= 0, row < history.count else { return }
        let url = history[row]
        let alert = NSAlert()
        alert.messageText = "修改名称"
        alert.informativeText = "\(url)\n留空则恢复自动名称(站点名/域名)。"
        let field = NSTextField(string: ApiConfig.configDisplayName(for: url))
        field.placeholderString = "名称"
        field.frame = NSRect(x: 0, y: 0, width: 380, height: 26)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            ApiConfig.setHistoryName(field.stringValue, for: url)
            table.reloadData()
        }
    }

    private func refreshHistory() {
        history = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        table.reloadData()
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { history.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = RepoPopupCell.make(in: tableView, owner: self)
        guard row < history.count else { return cell }
        let url = history[row]
        cell.nameLabel.stringValue = ApiConfig.configDisplayName(for: url)
        cell.urlLabel.stringValue = url
        let cur = UserDefaults.standard.string(forKey: HawkConfig.API_URL)
        cell.nameLabel.textColor = (url == cur) ? .orange : .labelColor
        return cell
    }
}

/// 复用的 view-based 行:两行 —— 上:名称(左对齐,当前生效行橙色);下:链接(小字、中间截断)。
private final class RepoPopupCell: NSTableCellView {
    let nameLabel = NSTextField(labelWithString: "")
    let urlLabel = NSTextField(labelWithString: "")

    static func make(in tableView: NSTableView, owner: Any?) -> RepoPopupCell {
        let id = NSUserInterfaceItemIdentifier("RepoPopupCell")
        if let c = tableView.makeView(withIdentifier: id, owner: owner) as? RepoPopupCell { return c }
        let c = RepoPopupCell()
        c.identifier = id

        c.nameLabel.translatesAutoresizingMaskIntoConstraints = false
        c.nameLabel.lineBreakMode = .byTruncatingTail
        c.nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        c.addSubview(c.nameLabel)

        c.urlLabel.translatesAutoresizingMaskIntoConstraints = false
        c.urlLabel.lineBreakMode = .byTruncatingMiddle
        c.urlLabel.font = .systemFont(ofSize: 11)
        c.urlLabel.textColor = .secondaryLabelColor
        c.addSubview(c.urlLabel)

        NSLayoutConstraint.activate([
            c.nameLabel.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10),
            c.nameLabel.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -10),
            c.nameLabel.topAnchor.constraint(equalTo: c.topAnchor, constant: 6),
            c.urlLabel.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 10),
            c.urlLabel.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -10),
            c.urlLabel.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -5),
        ])
        return c
    }
}
