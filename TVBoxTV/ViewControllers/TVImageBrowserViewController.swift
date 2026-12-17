import UIKit

/// tvOS 图片浏览器 —— 对齐 iOS `ImageBrowserViewController`:
/// 横向分页全屏查看,双击/遥控选中缩放 1~4 倍,头部标题实时显示「文件名 (n/N)」。
/// tvOS 适配:集合单元格可聚焦(焦点翻页),内部缩放 UIScrollView 不参与焦点
/// (避免缩放滚动视图劫持焦点);加载失败显示占位提示。
final class TVImageBrowserViewController: TVFileBaseViewController {
    private let images: [Movie.Video]
    private var index: Int
    private var cellsByItem = [Int: TVImagePageCell]()

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        // tvOS 无 isPagingEnabled;分页由「焦点切页 → scrollToItem 居中」承担
        cv.backgroundColor = UIColor(hex: "0d0d1a")
        cv.showsHorizontalScrollIndicator = false
        cv.delegate = self
        cv.dataSource = self
        cv.register(TVImagePageCell.self, forCellWithReuseIdentifier: "TVImagePageCell")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let captionLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)

    init(source: SourceBean, video: Movie.Video, images: [Movie.Video], index: Int) {
        self.images = images.isEmpty ? [video] : images
        self.index = index >= 0 && index < self.images.count ? index : 0
        super.init(source: source, video: video)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        // 进来自动滚到指定页(无动画,避免首帧闪烁)
        collectionView.setContentOffset(CGPoint(x: CGFloat(index) * view.bounds.width, y: 0), animated: false)
        updateCaption()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        collectionView.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
        // 横竖屏切换后按新宽度对齐到当前页
        collectionView.setContentOffset(CGPoint(x: CGFloat(index) * view.bounds.width, y: 0), animated: false)
        captionLabel.frame = CGRect(x: 24, y: top + 6, width: view.bounds.width - 48, height: 20)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [collectionView] }

    private func setupUI() {
        view.addSubview(collectionView)

        captionLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        captionLabel.font = .systemFont(ofSize: 13)
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 1
        view.addSubview(captionLabel)

        spinner.tintColor = .orange
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        view.addSubview(spinner)
    }

    /// 当前页(按滚动偏移算出,兼顾用户拖动浏览)
    private var currentPage: Int {
        let w = max(collectionView.bounds.width, 1)
        let page = Int((collectionView.contentOffset.x + w / 2) / w)
        return min(max(page, 0), max(images.count - 1, 0))
    }

    private func updateCaption() {
        guard images.indices.contains(index) else { return }
        captionLabel.text = "\(index + 1) / \(images.count)"
        setHeaderTitle(images[index].name)
    }
}

// MARK: - 数据源 & 委托

extension TVImageBrowserViewController: UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        images.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "TVImagePageCell", for: indexPath) as! TVImagePageCell
        cellsByItem[indexPath.item] = cell
        cell.configure(source: source, video: images[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        collectionView.bounds.size
    }

    /// 焦点切页:遥控左右键在页间移动,并同步标题。
    /// tvOS 的 UIFocusUpdateContext 没有 nextFocusedIndexPath(iOS-only),改从
    /// nextFocusedItem(聚焦的单元格)反查 IndexPath。
    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let cell = context.nextFocusedItem as? UICollectionViewCell,
              let next = collectionView.indexPath(for: cell) else { return }
        if next.item != index {
            index = next.item
            updateCaption()
        }
        // 焦点落在单元格后把页滚动到可见(单元格恰好一页宽 → 对齐分页)
        collectionView.scrollToItem(at: next, at: .centeredHorizontally, animated: true)
    }

    /// 滚动结束(用户手动拖动翻页):同步当前页
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        index = currentPage
        updateCaption()
    }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        index = currentPage
        updateCaption()
    }
}

// MARK: - 分页单元格(内部缩放滚动视图不参与焦点)

/// 图片页:内部 UIScrollView 支持 1~4 倍缩放、双击/选中放大 2.5 倍。
/// tvOS 关键点:内层缩放滚动视图 `canBecomeFocused = false` —— 否则焦点会被它劫持,
/// 导致遥控操作变成滚动图片而不是翻页。整页加载时 UIActivityIndicator 转圈。
final class TVImagePageCell: UICollectionViewCell {
    /// 不参与焦点的缩放滚动视图:焦点永远留在 cell 上
    private final class ZoomScrollView: UIScrollView {
        override var canBecomeFocused: Bool { false }
    }

    private let scrollView = ZoomScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let failLabel = UILabel()
    private var loadTask: Task<Void, Never>?
    private var source: SourceBean?
    private var video: Movie.Video?
    private var doubleTapGesture: UITapGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        imageView.image = nil
        imageView.transform = .identity
        scrollView.zoomScale = 1
        scrollView.contentSize = .zero
        failLabel.isHidden = true
        spinner.stopAnimating()
    }

    override var canBecomeFocused: Bool { true }

    /// 焦点态:图片先缩放回来,再整页轻微放大提示可交互
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.contentView.transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
    }

    private func setup() {
        contentView.backgroundColor = UIColor(hex: "0d0d1a")
        contentView.clipsToBounds = true

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .clear
        contentView.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        scrollView.addSubview(imageView)

        spinner.tintColor = .orange
        contentView.addSubview(spinner)

        failLabel.textColor = .gray
        failLabel.font = .systemFont(ofSize: 15)
        failLabel.textAlignment = .center
        failLabel.text = "图片加载失败"
        failLabel.isHidden = true
        contentView.addSubview(failLabel)

        // 双击 = 放大 2.5 倍再点还原(tvOS 遥控 touch surface 的双击同样触发)
        doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTapGesture?.numberOfTapsRequired = 2
        if let doubleTapGesture { contentView.addGestureRecognizer(doubleTapGesture) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = contentView.bounds
        spinner.center = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        failLabel.frame = CGRect(x: 40, y: contentView.bounds.midY - 20, width: contentView.bounds.width - 80, height: 40)
        relayoutImage()
    }

    func configure(source: SourceBean, video: Movie.Video) {
        self.source = source
        self.video = video
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            do {
                // 先解析最终地址(网盘 CDN cookie/referer 等),再取图
                let resolved = try await SourceService.shared.resolveFileURL(source, video: video)
                try Task.checkCancellation()
                let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                try Task.checkCancellation()
                guard let image = UIImage(data: data) else { throw SourceError.parse("无效图片数据") }
                try Task.checkCancellation()
                await MainActor.run { self?.showImage(image) }
            } catch is CancellationError {
                // 复用取消,静默
            } catch {
                await MainActor.run { self?.showFail() }
            }
        }
    }

    private func showImage(_ image: UIImage) {
        spinner.stopAnimating()
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: image.size)
        scrollView.contentSize = image.size
        relayoutImage()
    }

    private func showFail() {
        spinner.stopAnimating()
        failLabel.isHidden = false
    }

    /// 图片等比适配 scrollView(留 8pt 边距),并让缩放后的 imageView 居中
    private func relayoutImage() {
        guard let image = imageView.image else {
            scrollView.contentSize = .zero
            return
        }
        let vw = scrollView.bounds.width - 16
        let vh = scrollView.bounds.height - 16
        guard vw > 0, vh > 0 else { return }
        let ratio = min(vw / image.size.width, vh / image.size.height)
        let w = image.size.width * ratio
        let h = image.size.height * ratio
        imageView.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        imageView.center = CGPoint(x: scrollView.bounds.width / 2, y: scrollView.bounds.height / 2)
        scrollView.contentSize = CGSize(width: max(w, vw), height: max(h, vh))
        // 缩放后仍保持居中(zoomScale > 1 时 imageView 尺寸按 contentSize 计算)
        centerImage()
    }

    private func centerImage() {
        let boundsSize = scrollView.bounds.size
        var frameToCenter = imageView.frame
        if frameToCenter.size.width < boundsSize.width {
            frameToCenter.origin.x = (boundsSize.width - frameToCenter.size.width) / 2
        } else {
            frameToCenter.origin.x = 0
        }
        if frameToCenter.size.height < boundsSize.height {
            frameToCenter.origin.y = (boundsSize.height - frameToCenter.size.height) / 2
        } else {
            frameToCenter.origin.y = 0
        }
        imageView.frame = frameToCenter
    }

    @objc private func handleDoubleTap() {
        if scrollView.zoomScale > 1 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            // 放大到画面中心 2.5 倍
            scrollView.setZoomScale(2.5, animated: true)
        }
    }
}

extension TVImagePageCell: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
}
