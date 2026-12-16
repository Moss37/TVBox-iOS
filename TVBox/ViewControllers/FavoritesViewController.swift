import UIKit

/// 收藏夹页（像素级对齐影视仓 `CollectActivity`）：
/// - 纯黑底 `#000000`，无系统导航栏；
/// - 顶栏：左侧大字白粗体「收藏夹」（点击/左滑返回），右侧深灰圆角按钮 `[删除收藏]`；
/// - `[删除收藏]` 切换删除模式（高亮为「完成删除」，卡片出现红叉角标，点卡片即取消收藏并落盘）；
/// - 5 列满铺海报网格：左上天蓝色 `#0CADE2` 实心源角标 + 底部半透明黑条左对齐片名 + 选中白框。
final class FavoritesViewController: UIViewController {
    private var items: [VodCollect] = []
    private var isDeleteMode = false

    private let titleBtn = UIButton(type: .system)
    private let deleteModeBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)

    private lazy var collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 12
        l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 6, left: 20, bottom: 24, right: 20)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.contentInsetAdjustmentBehavior = .never
        cv.automaticallyAdjustsScrollIndicatorInsets = false
        cv.delegate = self
        cv.dataSource = self
        cv.register(MediaGridRecordCell.self, forCellWithReuseIdentifier: "c")
        return cv
    }()

    private let emptyLabel: UILabel = {
        let l = UILabel()
        l.text = "暂无收藏\n遇到喜欢的影片记得收藏哦！"
        l.textColor = UIColor.white.withAlphaComponent(0.5)
        l.textAlignment = .center
        l.numberOfLines = 2
        l.font = .systemFont(ofSize: 15)
        return l
    }()

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
        navigationController?.setNavigationBarHidden(true, animated: false)

        titleBtn.setTitle("收藏夹", for: .normal)
        titleBtn.setTitleColor(.white, for: .normal)
        titleBtn.titleLabel?.font = .systemFont(ofSize: 21, weight: .bold)
        titleBtn.contentHorizontalAlignment = .left
        titleBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(titleBtn)

        deleteModeBtn.setTitle("删除收藏", for: .normal)
        deleteModeBtn.setTitleColor(.white, for: .normal)
        deleteModeBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        deleteModeBtn.backgroundColor = UIColor(hex: "1E1E20")
        deleteModeBtn.layer.cornerRadius = 6
        deleteModeBtn.clipsToBounds = true
        deleteModeBtn.addTarget(self, action: #selector(toggleDeleteMode), for: .touchUpInside)
        view.addSubview(deleteModeBtn)

        TVBoxCloseButtonHelper.style(closeBtn)
        closeBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(closeBtn)

        view.addSubview(collectionView)
        view.addSubview(emptyLabel)
    }

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        loadData()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sa = view.safeAreaInsets
        let side = max(20, max(sa.left, sa.right))
        let topY = max(10, sa.top + 4)
        let W = view.bounds.width
        let headerH: CGFloat = 34
        let closeSize: CGFloat = 34
        let delW: CGFloat = 84
        let gap: CGFloat = 8

        closeBtn.frame = CGRect(x: W - side - closeSize, y: topY, width: closeSize, height: closeSize)
        deleteModeBtn.frame = CGRect(x: closeBtn.frame.minX - gap - delW, y: topY + 2, width: delW, height: 30)
        titleBtn.frame = CGRect(x: side, y: topY, width: max(120, deleteModeBtn.frame.minX - side - 12), height: headerH)
        view.bringSubviewToFront(closeBtn)

        let gridY = topY + headerH + 8
        collectionView.frame = CGRect(x: 0, y: gridY, width: W, height: max(0, view.bounds.height - gridY))
        emptyLabel.frame = CGRect(x: 40, y: gridY + (collectionView.bounds.height - 44) / 2, width: W - 80, height: 44)

        guard let lay = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        if lay.sectionInset.left != side {
            lay.sectionInset = UIEdgeInsets(top: 6, left: side, bottom: 24, right: side)
        }
        let avail = W - side * 2
        let cols: CGFloat = 5
        let w = floor(max(60, (avail - (cols - 1) * lay.minimumInteritemSpacing) / cols))
        let size = CGSize(width: w, height: floor(w * 1.31))
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
    }

    #if DEBUG
    func applyPreviewCollects(_ collects: [VodCollect]) {
        self.items = collects
        self.collectionView.reloadData()
        self.emptyLabel.isHidden = !collects.isEmpty
    }
    #endif

    private func loadData() {
        Task { @MainActor [weak self] in
            let all = await DataStore.shared.allCollects()
            guard let self else { return }
            if !all.isEmpty || self.items.isEmpty {
                self.items = all
                self.collectionView.reloadData()
                self.emptyLabel.isHidden = !self.items.isEmpty
            }
        }
    }

    @objc private func goBack() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func toggleDeleteMode() {
        isDeleteMode.toggle()
        deleteModeBtn.setTitle(isDeleteMode ? "完成删除" : "删除收藏", for: .normal)
        deleteModeBtn.backgroundColor = isDeleteMode ? UIColor(hex: "D93025") : UIColor(hex: "1E1E20")
        collectionView.reloadData()
    }

    private func removeItem(at index: Int) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        LogManager.action(String(describing: Self.self), "取消收藏: \(item.vodName)")
        items.remove(at: index)
        collectionView.reloadData()
        emptyLabel.isHidden = !items.isEmpty
        Task { await DataStore.shared.removeCollect(vodId: item.vodId, sourceKey: item.sourceKey) }
    }
}

extension FavoritesViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! MediaGridRecordCell
        let item = items[i.item]
        let srcName = SourceNameCache.shared.get(item.sourceKey) ?? item.sourceKey
        cell.configure(
            title: item.vodName,
            pic: item.vodPic,
            sourceBadge: srcName,
            note: "",
            deleteMode: isDeleteMode
        )
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        guard items.indices.contains(i.item) else { return }
        if isDeleteMode {
            removeItem(at: i.item)
            return
        }
        let item = items[i.item]
        LogManager.action(String(describing: Self.self), "打开收藏: \(item.vodName)")
        let video = Movie.Video(id: item.vodId, name: item.vodName, pic: item.vodPic, sourceKey: item.sourceKey)
        navigationController?.pushViewController(DetailViewController(video: video), animated: true)
    }
}
