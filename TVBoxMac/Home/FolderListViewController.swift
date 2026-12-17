import AppKit

/// 目录型源(网盘/Alist/本地存储)的列表浏览页:一行一条,文件夹可下钻,
/// 文件按类型点按(媒体→播放/下载、文本→系统预览、其他→下载)。
final class FolderListViewController: NSViewController {
    private let video: Movie.Video
    private var source: SourceBean?
    private var items: [Movie.Video] = []
    private var folderStack: [Movie.Video] = []

    private let titleLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let spinner = NSProgressIndicator()

    init(video: Movie.Video) {
        self.video = video
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0d0d1a").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        view.addSubview(titleLabel)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.title = "名称"
        col.width = 300
        tableView.addTableColumn(col)
        let sizeCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        sizeCol.title = "大小"
        sizeCol.width = 120
        tableView.addTableColumn(sizeCol)
        tableView.headerView = nil
        tableView.rowHeight = 34
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.dataSource = self
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        view.addSubview(scrollView)

        spinner.style = .spinning
        spinner.controlSize = .large
        spinner.isDisplayedWhenStopped = false
        view.addSubview(spinner)

        source = ApiConfig.shared.getSource(key: video.sourceKey)
        openFolder(video)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        titleLabel.frame = NSRect(x: 16, y: view.bounds.height - 40, width: w - 32, height: 24)
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: view.bounds.height - 40)
        spinner.frame = NSRect(x: w / 2 - 16, y: view.bounds.height / 2 - 16, width: 32, height: 32)
        if items.isEmpty {
            spinner.isHidden = false
            spinner.startAnimation(nil)
        }
    }

    private func openFolder(_ target: Movie.Video) {
        folderStack.append(target)
        titleLabel.stringValue = target.name
        guard let source else { return }
        let sort = MovieSort.SortData(id: target.id, name: target.name)
        spinner.startAnimation(nil)
        spinner.isHidden = false
        Task { @MainActor in
            do {
                let (videos, _) = try await SourceService.shared.getCategoryList(source, sort: sort, page: 1)
                items = videos
                tableView.reloadData()
            } catch {
                items = []
                tableView.reloadData()
                titleLabel.stringValue = "加载失败: \(error.localizedDescription)"
            }
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
    }

    private func goBack() {
        folderStack.removeLast()
        if folderStack.isEmpty {
            (parent as? RootViewController)?.pop()
            return
        }
        guard let source else { return }
        let target = folderStack.last!
        titleLabel.stringValue = target.name
        let sort = MovieSort.SortData(id: target.id, name: target.name)
        Task { @MainActor in
            if let (videos, _) = try? await SourceService.shared.getCategoryList(source, sort: sort, page: 1) {
                items = videos
            } else {
                items = []
            }
            tableView.reloadData()
        }
    }

    private func openItem(_ item: Movie.Video) {
        switch item.fileCategory {
        case .folder:
            openFolder(item)
        case .video:
            (parent as? RootViewController)?.push(DetailViewController(video: item), title: item.name)
        case .audio:
            (parent as? RootViewController)?.push(DetailViewController(video: item), title: item.name)
        case .image, .code, .office, .ebook:
            downloadAndReveal(item, message: "此类型在 macOS 版以本地文件打开")
        default:
            downloadAndReveal(item, message: "开始下载")
        }
    }

    /// 非媒体条目:下载到 ~/Downloads/下载 后用 Finder 打开(Finder 有预览能力)。
    private func downloadAndReveal(_ item: Movie.Video, message: String) {
        guard let source else { return }
        let show = { (text: String) in
            let alert = NSAlert()
            alert.messageText = text
            alert.runModal()
        }
        Task { @MainActor in
            do {
                let result = try await SourceService.shared.getPlay(source, flag: "", url: item.id)
                let ustr = (result["url"] as? String) ?? item.id
                guard let u = URL(string: ustr) else { show("无效地址"); return }
                let headers = (result["header"] as? [String: String]) ?? [:]
                show("\(message)…")
                DownloadManager.shared.download(name: item.name, from: u, headers: headers) { _ in } completion: { result in
                    switch result {
                    case .success(let fileURL):
                        DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                    case .failure(let err):
                        DispatchQueue.main.async {
                            let a = NSAlert(); a.messageText = "下载失败: \(err.localizedDescription)"; a.runModal()
                        }
                    }
                }
            } catch {
                show("获取地址失败: \(error.localizedDescription)")
            }
        }
    }

    private func presentFolderActions(_ item: Movie.Video) {
        LogManager.action(String(describing: Self.self), "文件操作: \(item.name)")
        let alert = NSAlert()
        alert.messageText = item.name
        alert.addButton(withTitle: "打开")
        alert.addButton(withTitle: "下载")
        alert.addButton(withTitle: "取消")
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            openItem(item)
        } else if resp == .alertSecondButtonReturn {
            downloadAndReveal(item, message: "开始下载")
        }
    }
}

// MARK: - NSTableViewDataSource / Delegate

extension FolderListViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count else { return nil }
        let item = items[row]
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: "")
        text.textColor = .white
        text.font = .systemFont(ofSize: 13)
        text.lineBreakMode = .byTruncatingTail
        if tableColumn?.identifier.rawValue == "size", item.size > 0 {
            text.stringValue = ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
        } else {
            text.stringValue = (item.isDirectoryItem ? "📁 " : "") + item.name
        }
        text.frame = NSRect(x: 8, y: 7, width: (tableColumn?.width ?? 200) - 16, height: 20)
        text.autoresizingMask = [.width]
        cell.addSubview(text)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        LogManager.action(String(describing: Self.self), "选中: \(item.name)")
        tableView.deselectAll(nil)
        if item.isDirectoryItem {
            openItem(item)
        } else {
            presentFolderActions(item)
        }
    }
}
