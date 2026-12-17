import UIKit

/// tvOS 目录/分类下钻页 —— 网盘/文件夹型源(Alist/WebDAV/LocalSpider)与普通分类列表。
/// 与 iPad/iOS `CategoryListViewController` 语义一致:
/// - folder/cover → 以该条目的 id 作为新 tid 继续下钻
/// - id 为空 / msearch: 前缀 → 走搜索
/// - 文件条目 → 按 fileCategory 分发到对应查看器(视频→详情页,音频/图片/电子书→Phase F 查看器,
///   压缩包/其他 → 下载确认)
/// tvOS 适配:表格改为可聚焦海报网格;菜单用 UIAlertController 替代 action sheet;分享降级为下载确认。
final class TVCategoryViewController: UIViewController {
    private let source: SourceBean
    private let tid: String
    private let titleText: String

    private var items: [Movie.Video] = []
    private var currentPage = 1; private var hasMore = true; private var isLoading = false

    private let backButton: UIButton = {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        b.setTitle(" 返回", for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.tintColor = .white
        b.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        b.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        b.layer.cornerRadius = 10
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 16)
        b.addTarget(nil, action: #selector(goBack), for: .primaryActionTriggered)
        return b
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white
        l.font = .systemFont(ofSize: 22, weight: .bold)
        l.lineBreakMode = .byTruncatingTail
        return l
    }()

    private let sourceLabel: UILabel = {
        let l = UILabel()
        l.textColor = UIColor(hex: "FF8C00")
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textAlignment = .right
        return l
    }()

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 24
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 80, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVPosterCardCell.self, forCellWithReuseIdentifier: "v")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let indicator = UIActivityIndicatorView(style: .large)
    private let emptyLabel: UILabel = {
        let l = UILabel(); l.text = "暂无数据"; l.textColor = .gray
        l.textAlignment = .center; l.numberOfLines = 2; l.font = .systemFont(ofSize: 20)
        return l
    }()

    init(source: SourceBean, tid: String, title: String) {
        self.source = source; self.tid = tid; self.titleText = title
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        titleLabel.text = titleText
        sourceLabel.text = source.name

        collectionView.delegate = self; collectionView.dataSource = self
        [backButton, titleLabel, sourceLabel, collectionView, indicator, emptyLabel].forEach { view.addSubview($0) }
        indicator.tintColor = .orange
        emptyLabel.isHidden = true

        Task { await load(page: 1) }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [backButton, collectionView] }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        let topBarH: CGFloat = 64

        backButton.frame = CGRect(x: 24, y: 12, width: 118, height: 46)
        sourceLabel.frame = CGRect(x: W - 24 - 300, y: 18, width: 300, height: 34)
        titleLabel.frame = CGRect(x: backButton.frame.maxX + 20, y: 14,
                                  width: max(0, sourceLabel.frame.minX - backButton.frame.maxX - 40), height: 42)

        collectionView.frame = CGRect(x: 0, y: topBarH, width: W, height: view.bounds.height - topBarH)
        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let width = W - lay.sectionInset.left - lay.sectionInset.right - 4 * lay.minimumInteritemSpacing
        let w = width / 5
        lay.itemSize = CGSize(width: w, height: w * 1.75)

        indicator.center = view.center
        emptyLabel.frame = CGRect(x: 60, y: view.bounds.midY - 30, width: W - 120, height: 60)
    }

    deinit { LogManager.lifecycle(String(describing: Self.self), #function) }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    // MARK: - Data

    private func load(page: Int) async {
        guard !isLoading else { return }
        await MainActor.run {
            isLoading = true
            if page == 1 { indicator.startAnimating() }
        }
        do {
            let sort = MovieSort.SortData(id: tid, name: titleText, flag: "1")
            let (list, pagecount) = try await SourceService.shared.getCategoryList(source, sort: sort, page: page)
            await MainActor.run {
                isLoading = false
                if page == 1 { items = list } else { items.append(contentsOf: list) }
                currentPage = page
                hasMore = (pagecount > 0 && page < pagecount) || (pagecount == 0 && !list.isEmpty)
                collectionView.reloadData()
                indicator.stopAnimating()
                emptyLabel.isHidden = !items.isEmpty
            }
        } catch {
            await MainActor.run {
                isLoading = false
                indicator.stopAnimating()
                emptyLabel.isHidden = false
                emptyLabel.text = "加载失败"
            }
        }
    }

    // MARK: - 点按分发

    private func open(_ video: Movie.Video) {
        LogManager.action(String(describing: Self.self), "选中: \(video.name)")
        let normalizedID = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if video.tag == "folder" || video.tag == "cover" {
            tvboxLog("目录下钻: sourceKey=\(video.sourceKey), tid=\(normalizedID)")
            navigationController?.pushViewController(
                TVCategoryViewController(source: source, tid: normalizedID, title: video.name),
                animated: true)
            return
        }
        if normalizedID.isEmpty || normalizedID.lowercased().hasPrefix("msearch:") {
            navigationController?.pushViewController(TVSearchViewController(initialKeyword: video.name), animated: true)
            return
        }
        // 已下载的文件 → 弹操作菜单(打开/重新下载),不直接进查看器
        if let localURL = DownloadManager.existingDownloadURL(for: video.name) {
            presentDownloadedFileMenu(video, localURL: localURL)
            return
        }
        openFile(video)
    }

    private func openFile(_ video: Movie.Video) {
        switch video.fileCategory {
        case .folder:
            break
        case .video:
            navigationController?.pushViewController(TVDetailViewController(video: video), animated: true)
        case .audio:
            let audios = items.filter { $0.fileCategory == .audio }
            let idx = audios.firstIndex(where: { $0.id == video.id }) ?? 0
            navigationController?.pushViewController(
                TVAudioPlayerViewController(source: source, video: video, playlist: audios, index: idx),
                animated: true)
        case .image:
            let imgs = items.filter { $0.fileCategory == .image }
            let idx = imgs.firstIndex(where: { $0.id == video.id }) ?? 0
            navigationController?.pushViewController(
                TVImageBrowserViewController(source: source, video: video, images: imgs, index: idx),
                animated: true)
        case .ebook:
            if video.isReadableEbook {
                navigationController?.pushViewController(TVEbookReaderViewController(source: source, video: video), animated: true)
            } else {
                presentDownloadConfirm(video)   // mobi/azw3/azw 等暂不支持解析 → 下载
            }
        case .code, .office:
            navigationController?.pushViewController(TVEbookReaderViewController(source: source, video: video), animated: true)
        case .archive, .other:
            presentDownloadConfirm(video)
        }
    }

    /// 已下载文件的操作菜单(无分享,tvOS 用 alert)。
    private func presentDownloadedFileMenu(_ video: Movie.Video, localURL: URL) {
        LogManager.action(String(describing: Self.self), "已下载文件操作: \(video.name)")
        let alert = UIAlertController(title: video.name, message: "该文件已下载到本机", preferredStyle: .alert)
        let previewable: Bool
        switch video.fileCategory {
        case .video, .audio, .image, .code, .office: previewable = true
        case .ebook: previewable = video.isReadableEbook
        case .archive, .other, .folder: previewable = false
        }
        if previewable {
            alert.addAction(UIAlertAction(title: "打开", style: .default) { [weak self] _ in self?.openFile(video) })
        }
        // 压缩包:tvOS 没有「文件」App,不给解压入口的话下载下来就成了死文件。
        if TVArchiveExtractor.isSupported(localURL.lastPathComponent) {
            alert.addAction(UIAlertAction(title: "解压到「下载」", style: .default) { [weak self] _ in
                self?.unzip(localURL)
            })
        }
        alert.addAction(UIAlertAction(title: "重新下载", style: .default) { [weak self] _ in
            guard let self else { return }
            self.navigationController?.pushViewController(TVDownloadViewController(source: self.source, video: video), animated: true)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 解压已下载的压缩包(与下载页共用 `TVArchiveExtractor`,解到「下载/<文件名>/」)。
    private func unzip(_ localURL: URL) {
        LogManager.action(String(describing: Self.self), "解压: \(localURL.lastPathComponent)")
        let waiting = UIAlertController(title: "正在解压…", message: localURL.lastPathComponent, preferredStyle: .alert)
        present(waiting, animated: true)
        // 解压是重 IO,放后台执行;只把字符串带回主线程(沿用本仓既有写法,不跨线程传对象)。
        Task.detached(priority: .userInitiated) { [weak self] in
            var folder: String?
            var errMsg: String?
            do { folder = try TVArchiveExtractor.extract(at: localURL) }
            catch { errMsg = error.localizedDescription }
            await MainActor.run {
                guard let self else { return }
                // dismiss 落在本页上,等效于关掉刚才那个「正在解压…」
                self.dismiss(animated: true) {
                    if let folder {
                        self.presentInfo("解压完成", "已解压到:\n下载/\(folder)/")
                    } else {
                        self.presentInfo("解压失败", errMsg ?? "未知错误")
                    }
                }
            }
        }
    }

    private func presentInfo(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    /// 不支持在线预览的类型 → 弹窗确认下载。
    private func presentDownloadConfirm(_ video: Movie.Video) {
        let alert = UIAlertController(title: "下载文件",
                                      message: "「\(video.name)」\n该文件类型暂不支持在线预览,是否下载到本机?",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "下载", style: .default) { [weak self] _ in
            guard let self else { return }
            self.navigationController?.pushViewController(TVDownloadViewController(source: self.source, video: video), animated: true)
        })
        present(alert, animated: true)
    }

    private func gridItemSize() -> CGSize {
        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let width = collectionView.bounds.width - lay.sectionInset.left - lay.sectionInset.right
                    - 4 * lay.minimumInteritemSpacing
        let w = width / 5
        return CGSize(width: w, height: w * 1.75)
    }
}

// MARK: - CollectionView

extension TVCategoryViewController: UICollectionViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "v", for: i) as! TVPosterCardCell
        cell.configure(items[i.item])
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        open(items[i.item])
    }
    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt i: IndexPath) {
        guard hasMore, !isLoading, i.item >= items.count - 6 else { return }
        Task { await load(page: currentPage + 1) }
    }
    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize { gridItemSize() }
}
