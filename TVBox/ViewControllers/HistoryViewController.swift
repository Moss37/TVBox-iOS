import UIKit

/// 历史记录页（像素级对齐影视仓 `HistoryActivity`）：
/// - 纯黑底 `#000000`，无系统导航栏；
/// - 顶栏：左侧大字白粗体「历史记录」（点击/左滑返回），右侧两个深灰圆角按钮 `[删除记录]`、`[一键删除所有记录]`；
/// - `[删除记录]` 切换单条删除模式（按钮高亮为「完成删除」，每张卡片右上角显示红色删除角标，点卡片即删并落盘）；
/// - `[一键删除所有记录]` 弹出确认框，确认后清空全部历史并落盘；
/// - 5 列满铺海报网格：左上天蓝色 `#0CADE2` 实心源角标 + 片名上方黑底 `上次看到...` 备注胶囊 + 底部半透明黑条片名 + 选中白框。
final class HistoryViewController: UIViewController {
    private var items: [VodRecord] = []
    private var isDeleteMode = false

    private let titleBtn = UIButton(type: .system)
    private let deleteModeBtn = UIButton(type: .system)
    private let clearAllBtn = UIButton(type: .system)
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
        l.text = "暂无历史记录"
        l.textColor = UIColor.white.withAlphaComponent(0.5)
        l.textAlignment = .center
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

        titleBtn.setTitle("历史记录", for: .normal)
        titleBtn.setTitleColor(.white, for: .normal)
        titleBtn.titleLabel?.font = .systemFont(ofSize: 21, weight: .bold)
        titleBtn.contentHorizontalAlignment = .left
        titleBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(titleBtn)

        styleTopButton(deleteModeBtn, title: "删除记录", action: #selector(toggleDeleteMode))
        styleTopButton(clearAllBtn, title: "一键删除所有记录", action: #selector(confirmClearAll))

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
        let clearW: CGFloat = 132
        let delW: CGFloat = 84
        let gap: CGFloat = 8

        closeBtn.frame = CGRect(x: W - side - closeSize, y: topY, width: closeSize, height: closeSize)
        clearAllBtn.frame = CGRect(x: closeBtn.frame.minX - gap - clearW, y: topY + 2, width: clearW, height: 30)
        deleteModeBtn.frame = CGRect(x: clearAllBtn.frame.minX - gap - delW, y: topY + 2, width: delW, height: 30)
        titleBtn.frame = CGRect(x: side, y: topY, width: max(120, deleteModeBtn.frame.minX - side - 12), height: headerH)
        view.bringSubviewToFront(closeBtn)

        let gridY = topY + headerH + 8
        collectionView.frame = CGRect(x: 0, y: gridY, width: W, height: max(0, view.bounds.height - gridY))
        emptyLabel.frame = CGRect(x: 40, y: gridY + (collectionView.bounds.height - 32) / 2, width: W - 80, height: 32)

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

    private func styleTopButton(_ b: UIButton, title: String, action: Selector) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        b.backgroundColor = UIColor(hex: "1E1E20")
        b.layer.cornerRadius = 6
        b.clipsToBounds = true
        b.addTarget(self, action: action, for: .touchUpInside)
        view.addSubview(b)
    }

    #if DEBUG
    func applyPreviewRecords(_ records: [VodRecord]) {
        self.items = records
        self.collectionView.reloadData()
        self.emptyLabel.isHidden = !records.isEmpty
    }
    #endif

    private func loadData() {
        Task { @MainActor [weak self] in
            let all = await DataStore.shared.allRecords()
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
        deleteModeBtn.setTitle(isDeleteMode ? "完成删除" : "删除记录", for: .normal)
        deleteModeBtn.backgroundColor = isDeleteMode ? UIColor(hex: "D93025") : UIColor(hex: "1E1E20")
        collectionView.reloadData()
    }

    @objc private func confirmClearAll() {
        guard !items.isEmpty else { return }
        let alert = UIAlertController(title: "一键删除所有记录", message: "确定清空全部播放历史记录吗？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            LogManager.action(String(describing: Self.self), "一键删除所有播放历史")
            Task { @MainActor [weak self] in
                await DataStore.shared.clearHistory()
                guard let self else { return }
                self.items = []
                self.isDeleteMode = false
                self.deleteModeBtn.setTitle("删除记录", for: .normal)
                self.deleteModeBtn.backgroundColor = UIColor(hex: "1E1E20")
                self.collectionView.reloadData()
                self.emptyLabel.isHidden = false
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func deleteItem(at index: Int) {
        guard items.indices.contains(index) else { return }
        let rec = items[index]
        LogManager.action(String(describing: Self.self), "删除单条历史: \(rec.vodName)")
        items.remove(at: index)
        collectionView.reloadData()
        emptyLabel.isHidden = !items.isEmpty
        Task { await DataStore.shared.removeRecord(vodId: rec.vodId, sourceKey: rec.sourceKey) }
    }
}

extension HistoryViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! MediaGridRecordCell
        let r = items[i.item]
        let srcName = SourceNameCache.shared.get(r.sourceKey) ?? r.sourceKey
        let noteText = r.playNote.isEmpty ? "" : "上次看到\(r.vodName)\(r.playNote)"
        cell.configure(
            title: r.vodName,
            pic: r.vodPic,
            sourceBadge: srcName,
            note: noteText,
            deleteMode: isDeleteMode
        )
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        guard items.indices.contains(i.item) else { return }
        if isDeleteMode {
            deleteItem(at: i.item)
            return
        }
        let r = items[i.item]
        LogManager.action(String(describing: Self.self), "打开历史: \(r.vodName)")
        let video = Movie.Video(id: r.vodId, name: r.vodName, pic: r.vodPic, sourceKey: r.sourceKey)
        navigationController?.pushViewController(DetailViewController(video: video), animated: true)
    }
}

// MARK: - 历史记录 / 收藏夹通用影视仓海报卡片（天蓝源角标 + 底部黑条片名 + 可选上次看到胶囊 + 删除模式红叉）

final class MediaGridRecordCell: UICollectionViewCell {
    private let card = UIView()
    private let imageView = UIImageView()
    private let titleBar = UIView()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()
    private let sourceBadge = UILabel()
    private let deleteBadge = UIImageView()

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
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleBar.addSubview(titleLabel)

        noteLabel.font = .systemFont(ofSize: 9.5, weight: .medium)
        noteLabel.textColor = .white
        noteLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        noteLabel.textAlignment = .left
        noteLabel.numberOfLines = 2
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

        deleteBadge.image = UIImage(systemName: "xmark.circle.fill")
        deleteBadge.tintColor = UIColor(hex: "FF3B30")
        deleteBadge.backgroundColor = .white
        deleteBadge.layer.cornerRadius = 11
        deleteBadge.clipsToBounds = true
        deleteBadge.isHidden = true
        card.addSubview(deleteBadge)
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

        let barH: CGFloat = 26
        titleBar.frame = CGRect(x: 0, y: card.bounds.height - barH, width: card.bounds.width, height: barH)
        titleLabel.frame = CGRect(x: 6, y: 0, width: titleBar.bounds.width - 12, height: barH)

        if !sourceBadge.isHidden {
            let maxW = card.bounds.width - 10
            let fit = sourceBadge.sizeThatFits(CGSize(width: maxW, height: 18))
            sourceBadge.frame = CGRect(x: 5, y: 5, width: min(maxW, fit.width + 10), height: 18)
        }
        if !noteLabel.isHidden {
            let maxW = card.bounds.width - 10
            let fit = noteLabel.sizeThatFits(CGSize(width: maxW - 8, height: 34))
            let h = max(18, min(34, ceil(fit.height) + 4))
            let w = min(maxW, ceil(fit.width) + 10)
            noteLabel.frame = CGRect(x: 5, y: titleBar.frame.minY - h - 4, width: w, height: h)
        }
        deleteBadge.frame = CGRect(x: card.bounds.width - 26, y: 4, width: 22, height: 22)
    }

    func configure(title: String, pic: String, sourceBadge src: String, note: String, deleteMode: Bool) {
        titleLabel.text = title
        sourceBadge.text = src
        sourceBadge.isHidden = src.isEmpty
        noteLabel.text = note.isEmpty ? "" : " \(note) "
        noteLabel.isHidden = note.isEmpty
        deleteBadge.isHidden = !deleteMode
        imageView.image = UIImage(named: "placeholder")
        if !pic.isEmpty { imageView.loadImage(url: pic) }
        setNeedsLayout()
    }
}
