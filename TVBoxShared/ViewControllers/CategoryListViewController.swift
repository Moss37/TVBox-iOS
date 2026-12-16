import UIKit

// MARK: - Category List (目录下钻)

/// 目录列表浏览页 —— 网盘/文件夹型源(如 Alist)的目录下钻。
/// 一行一条:左图标 + 名称 + 尾部(创建日期 / 文件大小)。
/// 与 Android GridFragment.changeView(vod_id, isFolder) 语义一致:
/// - folder/cover → 以该条目 vod_id 作为新 tid 继续下钻(目录列表形式)
/// - id 为空 / msearch: → 走搜索
/// - 其余 → 详情页
final class CategoryListViewController: UIViewController {
    private let source: SourceBean
    private let tid: String
    private let titleText: String

    private var items: [Movie.Video] = []
    private var currentPage = 1; private var hasMore = true; private var isLoading = false

    private let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.backgroundColor = UIColor(hex: "0d0d1a")
        tv.separatorColor = UIColor.white.withAlphaComponent(0.08)
        #if TVBOX_PAD
        tv.rowHeight = PadMetrics.directoryRowHeight
        #else
        tv.rowHeight = 58
        #endif
        tv.register(DirItemCell.self, forCellReuseIdentifier: "d")
        return tv
    }()
    private let indicator = UIActivityIndicatorView(style: .large)
    /// 翻页加载时挂在表格底部的 loading
    private let footerSpinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.tintColor = .orange
        s.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        return s
    }()
    private let emptyLabel: UILabel = {
        let l = UILabel(); l.text = "暂无数据"; l.textColor = .gray
        l.textAlignment = .center; l.numberOfLines = 2; l.font = .systemFont(ofSize: 15)
        return l
    }()

    init(source: SourceBean, tid: String, title: String) {
        self.source = source; self.tid = tid; self.titleText = title
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        installWallpaperBackground()
        navigationController?.setNavigationBarHidden(true, animated: false)
        setupNavBar()

        tableView.delegate = self; tableView.dataSource = self
        [tableView, indicator, emptyLabel].forEach { view.addSubview($0) }
        indicator.tintColor = .orange
        emptyLabel.isHidden = true

        Task { await load(page: 1) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = view.safeAreaInsets.top + 48
        tableView.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
        indicator.center = view.center
        emptyLabel.frame = CGRect(x: 40, y: view.bounds.midY - 30, width: view.bounds.width - 80, height: 60)
    }

    private func setupNavBar() {
        let backBtn = UIButton(type: .system)
        backBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal); backBtn.tintColor = .white
        backBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(backBtn)
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            backBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            backBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            backBtn.widthAnchor.constraint(equalToConstant: 40), backBtn.heightAnchor.constraint(equalToConstant: 40),
        ])
        let tl = UILabel(); tl.text = titleText; tl.textColor = .white; tl.font = .systemFont(ofSize: 17, weight: .bold)
        tl.textAlignment = .center; tl.lineBreakMode = .byTruncatingTail
        view.addSubview(tl); tl.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tl.centerYAnchor.constraint(equalTo: backBtn.centerYAnchor),
            tl.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 8),
            tl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -56),
        ])
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    // MARK: - Data

    private func load(page: Int) async {
        guard !isLoading else { return }
        await MainActor.run {
            isLoading = true
            // 首屏加载 → 居中大菊花;翻页加载 → 表格底部小菊花
            if page == 1 { indicator.startAnimating() }
            else { footerSpinner.startAnimating(); tableView.tableFooterView = footerSpinner }
        }
        do {
            let sort = MovieSort.SortData(id: tid, name: titleText, flag: "1")
            let (list, pagecount) = try await SourceService.shared.getCategoryList(source, sort: sort, page: page)
            await MainActor.run {
                isLoading = false
                if page == 1 { items = list } else { items.append(contentsOf: list) }
                currentPage = page
                hasMore = (pagecount > 0 && page < pagecount) || (pagecount == 0 && !list.isEmpty)
                tableView.reloadData()
                indicator.stopAnimating()
                footerSpinner.stopAnimating(); tableView.tableFooterView = nil
                emptyLabel.isHidden = !items.isEmpty
            }
        } catch {
            await MainActor.run {
                isLoading = false
                indicator.stopAnimating()
                footerSpinner.stopAnimating(); tableView.tableFooterView = nil
                emptyLabel.isHidden = false; emptyLabel.text = "加载失败"
            }
        }
    }
}

// MARK: - CategoryListViewController: UITableView

extension CategoryListViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: "d", for: indexPath) as! DirItemCell
        cell.configure(items[indexPath.row])
        return cell
    }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        let video = items[indexPath.row]
        LogManager.action(String(describing: Self.self), "选中: \(video.name)")
        let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if video.tag == "folder" || video.tag == "cover" {
            navigationController?.pushViewController(
                CategoryListViewController(source: source, tid: normalizedID, title: video.name), animated: true)
            return
        }
        if normalizedID.isEmpty || normalizedID.lowercased().hasPrefix("msearch:") {
            navigationController?.pushViewController(SearchViewController(initialKeyword: video.name), animated: true)
            return
        }
        // 已下载的文件 → 弹操作菜单(打开/解压/分享/重新下载/取消),不直接进查看器/下载页
        if let localURL = DownloadManager.existingDownloadURL(for: video.name) {
            presentDownloadedFileMenu(video, localURL: localURL)
            return
        }
        // 目录型源的文件按类型分发到对应查看器;不支持的/压缩包 → 弹窗确认下载(不跳视频播放器)
        openFile(video)
    }

    private func openFile(_ video: Movie.Video) {
        switch video.fileCategory {
        case .folder:
            break
        case .video:
            navigationController?.pushViewController(DetailViewController(video: video), animated: true)
        case .audio:
            let audios = items.filter { $0.fileCategory == .audio }
            let idx = audios.firstIndex(where: { $0.id == video.id }) ?? 0
            navigationController?.pushViewController(
                AudioPlayerViewController(source: source, video: video, playlist: audios, index: idx), animated: true)
        case .image:
            let imgs = items.filter { $0.fileCategory == .image }
            let idx = imgs.firstIndex(where: { $0.id == video.id }) ?? 0
            navigationController?.pushViewController(
                ImageBrowserViewController(source: source, video: video, images: imgs, index: idx), animated: true)
        case .ebook:
            if video.isReadableEbook {
                navigationController?.pushViewController(EbookReaderViewController(source: source, video: video), animated: true)
            } else {
                presentDownloadConfirm(video)   // mobi/azw3/azw 等暂不支持解析 → 下载
            }
        case .code:
            navigationController?.pushViewController(EbookReaderViewController(source: source, video: video), animated: true)
        case .office:
            navigationController?.pushViewController(EbookReaderViewController(source: source, video: video), animated: true)
        case .archive, .other:
            presentDownloadConfirm(video)
        }
    }

    /// 已下载文件的操作菜单:打开/解压(按类型)/分享/重新下载/取消。
    private func presentDownloadedFileMenu(_ video: Movie.Video, localURL: URL) {
        LogManager.action(String(describing: Self.self), "已下载文件操作: \(video.name)")
        let sheet = UIAlertController(title: video.name, message: "该文件已下载到本机", preferredStyle: .actionSheet)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)

        // 可在线预览的类型 → 提供「打开」
        let previewable: Bool
        switch video.fileCategory {
        case .video, .audio, .image, .code, .office: previewable = true
        case .ebook: previewable = video.isReadableEbook
        case .archive, .other, .folder: previewable = false
        }
        if previewable {
            sheet.addAction(UIAlertAction(title: "打开", style: .default) { [weak self] _ in self?.openFile(video) })
        }
        let lower = video.name.lowercased()
        if lower.hasSuffix(".zip") || lower.hasSuffix(".gz") || lower.hasSuffix(".gzip") {
            sheet.addAction(UIAlertAction(title: "解压", style: .default) { [weak self] _ in
                self?.extractDownloaded(localURL)
            })
        }
        sheet.addAction(UIAlertAction(title: "分享", style: .default) { [weak self] _ in self?.shareDownloaded(localURL) })
        sheet.addAction(UIAlertAction(title: "重新下载", style: .default) { [weak self] _ in
            guard let self else { return }
            self.navigationController?.pushViewController(DownloadViewController(source: self.source, video: video), animated: true)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func shareDownloaded(_ localURL: URL) {
        let avc = UIActivityViewController(activityItems: [localURL], applicationActivities: nil)
        avc.popoverPresentationController?.sourceView = view
        avc.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(avc, animated: true)
    }

    private func extractDownloaded(_ localURL: URL) {
        let name = localURL.lastPathComponent
        let lower = name.lowercased()
        let folderName = (name as NSString).deletingPathExtension
        let destDir = DownloadManager.downloadsDirectory.appendingPathComponent(folderName, isDirectory: true)
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let data = try Data(contentsOf: localURL)
                try? FileManager.default.removeItem(at: destDir)
                try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                if lower.hasSuffix(".zip") {
                    try ZipUnarchiver.unzip(data, to: destDir)
                } else {
                    let out = try ZipUnarchiver.decompressGzip(data)
                    try out.write(to: destDir)
                }
                await MainActor.run {
                    self.presentAlert("解压完成", "已解压到:\n下载/\(folderName)/")
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    self.presentAlert("解压失败", msg)
                }
            }
        }
    }

    private func presentAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    /// 不支持在线预览的类型(压缩包/其他/未实现解析的电子书)→ 弹窗确认下载。
    private func presentDownloadConfirm(_ video: Movie.Video) {
        let alert = UIAlertController(title: "下载文件",
                                      message: "「\(video.name)」\n该文件类型暂不支持在线预览,是否下载到本机?",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "下载", style: .default) { [weak self] _ in
            guard let self else { return }
            self.navigationController?.pushViewController(DownloadViewController(source: self.source, video: video), animated: true)
        })
        present(alert, animated: true)
    }

    func tableView(_ tv: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard hasMore, !isLoading, indexPath.row >= items.count - 4 else { return }
        Task { await load(page: currentPage + 1) }
    }
}

// MARK: - 目录行 Cell:图标 + 名称 + 尾部(创建日期/大小)

private final class DirItemCell: UITableViewCell {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        #if TVBOX_PAD
        // iPad:行高从 58 提到 66,图标与字号同比放大一档(纯尺寸微调,布局约束不变)。
        let iconSize = PadMetrics.directoryIconSize
        let titleSize = PadMetrics.directoryTitleFontSize
        let metaSize = PadMetrics.directoryMetaFontSize
        #else
        let iconSize: CGFloat = 26
        let titleSize: CGFloat = 15
        let metaSize: CGFloat = 12
        #endif

        iconView.contentMode = .scaleAspectFit

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: titleSize, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metaLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        metaLabel.font = .systemFont(ofSize: metaSize)
        metaLabel.textAlignment = .right
        metaLabel.setContentHuggingPriority(.required, for: .horizontal)

        [iconView, titleLabel, metaLabel].forEach { contentView.addSubview($0) }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: iconSize), iconView.heightAnchor.constraint(equalToConstant: iconSize),

            metaLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            metaLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            metaLabel.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.centerXAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: metaLabel.leadingAnchor, constant: -12),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ video: Movie.Video) {
        titleLabel.text = video.name
        let date = DirItemCell.displayDate(video.last)
        let meta = Self.merge(date, DirItemCell.formatBytes(video.size))
        switch video.fileCategory {
        case .folder:
            iconView.image = UIImage(systemName: "folder.fill")
            iconView.tintColor = UIColor(red: 0.95, green: 0.72, blue: 0.22, alpha: 1)
            metaLabel.text = date
        case .video:
            iconView.image = UIImage(systemName: "film.fill")
            iconView.tintColor = .systemOrange
            metaLabel.text = meta
        case .audio:
            iconView.image = UIImage(systemName: "music.note")
            iconView.tintColor = .systemPink
            metaLabel.text = meta
        case .image:
            iconView.image = UIImage(systemName: "photo")
            iconView.tintColor = .systemTeal
            metaLabel.text = meta
        case .ebook:
            iconView.image = UIImage(systemName: "book.fill")
            iconView.tintColor = .systemBlue
            metaLabel.text = meta
        case .archive:
            iconView.image = UIImage(systemName: "archivebox.fill")
            iconView.tintColor = .systemBrown
            metaLabel.text = meta
        case .code:
            iconView.image = UIImage(systemName: "chevron.left.forwardslash.chevron.right")
            iconView.tintColor = .systemIndigo
            metaLabel.text = meta
        case .office:
            iconView.image = UIImage(systemName: "doc.richtext")
            iconView.tintColor = .systemGreen
            metaLabel.text = meta
        case .other:
            iconView.image = UIImage(systemName: "doc.fill")
            iconView.tintColor = UIColor.white.withAlphaComponent(0.7)
            metaLabel.text = meta
        }
    }

    /// "日期" 和 "大小" 拼接,任一段为空则只显示另一段。
    private static func merge(_ a: String, _ b: String) -> String {
        switch (a.isEmpty, b.isEmpty) {
        case (false, false): return "\(a)  \(b)"
        case (false, true):  return a
        case (true, false):  return b
        case (true, true):   return ""
        }
    }

    static func formatBytes(_ b: Int) -> String {
        guard b > 0 else { return "" }
        let f = ByteCountFormatter(); f.countStyle = .file
        return f.string(fromByteCount: Int64(b))
    }

    /// vod_time "2026-02-25 14:47:36" → 取日期部分 "2026-02-25"
    static func displayDate(_ t: String) -> String {
        let parts = t.split(separator: " ")
        return parts.first.map(String.init) ?? t
    }
}
