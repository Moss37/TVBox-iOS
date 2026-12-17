import UIKit

final class FavoritesViewController: UIViewController {
    private var items: [VodCollect] = []

    private lazy var collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        let w = (view.bounds.width - 5 * 12) / 4; l.itemSize = CGSize(width: w, height: w * 1.5)
        l.minimumInteritemSpacing = 12; l.minimumLineSpacing = 16; l.sectionInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        let cv = UICollectionView(frame: view.bounds, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.delegate = self; cv.dataSource = self
        cv.register(FavoriteCell.self, forCellWithReuseIdentifier: "c")
        return cv
    }()
    private let emptyLabel: UILabel = {
        let l = UILabel(); l.text = "暂无收藏\n遇到喜欢的影片记得收藏哦！"; l.textColor = .gray
        l.textAlignment = .center; l.numberOfLines = 2; l.font = .systemFont(ofSize: 16)
        return l
    }()

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a"); title = "我的收藏"
        view.addSubview(collectionView); view.addSubview(emptyLabel)
        emptyLabel.frame = CGRect(x: 40, y: view.bounds.midY - 40, width: view.bounds.width - 80, height: 60)
    }

    #if TVBOX_PAD
    /// iPad:手机端 collectionView 的 frame 与 itemSize 都只在创建时算一次(懒加载里读 `view.bounds`),
    /// 4 列在 1194–1366pt 上会得到 280pt+ 的巨型卡片。这里按实际宽度重算,并把 frame 跟上 view。
    /// 手机端不编译本方法,行为不变。
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.frame = view.bounds
        emptyLabel.frame = CGRect(x: 40, y: view.bounds.midY - 40, width: view.bounds.width - 80, height: 60)
        guard let lay = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let avail = view.bounds.width - lay.sectionInset.left - lay.sectionInset.right
        let grid = PadMetrics.grid(availableWidth: avail,
                                   spacing: lay.minimumInteritemSpacing,
                                   targetWidth: PadMetrics.favoriteTargetWidth,
                                   minColumns: 4, maxColumns: 10)
        let size = CGSize(width: grid.itemWidth, height: grid.itemWidth * 1.5)
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
    }
    #endif

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        loadData()
    }

    private func loadData() {
        Task {
            let all = await DataStore.shared.allCollects()
            await MainActor.run {
                items = all; collectionView.reloadData()
                emptyLabel.isHidden = !items.isEmpty
            }
        }
    }
}

extension FavoritesViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { items.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! FavoriteCell
        let item = items[i.item]
        cell.imageView.loadImage(url: item.vodPic)
        cell.nameLabel.text = item.vodName
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        let item = items[i.item]
        LogManager.action(String(describing: Self.self), "选中: \(item.vodName)")
        let video = Movie.Video(id: item.vodId, name: item.vodName, pic: item.vodPic, sourceKey: item.sourceKey)
        navigationController?.pushViewController(DetailViewController(video: video), animated: true)
    }
    func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemAt i: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let del = UIAction(title: "取消收藏", image: UIImage(systemName: "heart.slash"), attributes: .destructive) { _ in
                let item = self?.items[i.item]
                guard let vid = item?.vodId, let sk = item?.sourceKey else { return }
                LogManager.action(String(describing: Self.self), "取消收藏: \(item?.vodName ?? "")")
                Task { await DataStore.shared.removeCollect(vodId: vid, sourceKey: sk); self?.loadData() }
            }
            return UIMenu(children: [del])
        }
    }
}

// MARK: - Favorite Cell

private final class FavoriteCell: UICollectionViewCell {
    let imageView = UIImageView()
    let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFill; imageView.clipsToBounds = true; imageView.layer.cornerRadius = 8
        imageView.frame = CGRect(x: 0, y: 0, width: frame.width, height: frame.height - 32)
        contentView.addSubview(imageView)
        nameLabel.textColor = .white; nameLabel.font = .systemFont(ofSize: 12); nameLabel.numberOfLines = 2
        nameLabel.frame = CGRect(x: 0, y: frame.height - 28, width: frame.width, height: 28)
        contentView.addSubview(nameLabel)
    }
    required init?(coder: NSCoder) { fatalError() }

    #if TVBOX_PAD
    /// iPad 的 itemSize 是按实际宽度动态算的,cell 复用后尺寸会变,必须在这里重排;
    /// 手机端 itemSize 固定,沿用 init 里那次性 frame 即可,故不编译本方法。
    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        imageView.frame = CGRect(x: 0, y: 0, width: w, height: max(0, h - 32))
        nameLabel.frame = CGRect(x: 0, y: max(0, h - 28), width: w, height: 28)
    }
    #endif
}
