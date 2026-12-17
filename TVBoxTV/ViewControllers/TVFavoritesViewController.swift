import UIKit

/// tvOS 收藏页:DataStore.allCollects 海报网格;底部动作条(聚焦集显示名称 + 播放/删除)。
final class TVFavoritesViewController: UIViewController {
    private var collects: [VodCollect] = []
    private var selectedIndex = 0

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
        l.text = "我的收藏"; l.textColor = .white
        l.font = .systemFont(ofSize: 22, weight: .bold)
        return l
    }()

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 24
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 190, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVPosterCardCell.self, forCellWithReuseIdentifier: "c")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let bottomBar = UIView()
    private let selectedNameLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white; l.font = .systemFont(ofSize: 19, weight: .medium)
        l.lineBreakMode = .byTruncatingTail
        return l
    }()
    private lazy var playButton = TVActionButton(title: "播放", icon: "play.fill")
    private lazy var deleteButton = TVActionButton(title: "取消收藏", icon: "star.slash")

    private let emptyLabel: UILabel = {
        let l = UILabel()
        l.text = "暂无收藏"; l.textColor = .gray
        l.textAlignment = .center; l.font = .systemFont(ofSize: 20)
        return l
    }()

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        collectionView.delegate = self; collectionView.dataSource = self
        playButton.addTarget(self, action: #selector(playSelected), for: .primaryActionTriggered)
        deleteButton.addTarget(self, action: #selector(deleteSelected), for: .primaryActionTriggered)

        [backButton, titleLabel, collectionView, bottomBar, emptyLabel].forEach { view.addSubview($0) }
        bottomBar.addSubview(selectedNameLabel)
        bottomBar.addSubview(playButton)
        bottomBar.addSubview(deleteButton)

        let divider = UIView()
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        divider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(divider)
        bottomBar.backgroundColor = UIColor(hex: "1a1a2e")

        NSLayoutConstraint.activate([
            selectedNameLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 24),
            selectedNameLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            selectedNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -16),
            playButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            playButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -18),
            deleteButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -24),
            divider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
        ])

        reload()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [collectionView] }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width, H = view.bounds.height
        backButton.frame = CGRect(x: 24, y: 16, width: 118, height: 46)
        titleLabel.frame = CGRect(x: backButton.frame.maxX + 20, y: 16, width: 300, height: 46)
        collectionView.frame = CGRect(x: 0, y: 80, width: W, height: H - 80)

        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let pad = lay.sectionInset.left + lay.sectionInset.right
        let gap = lay.minimumInteritemSpacing
        let w = (W - pad - 4 * gap) / 5
        lay.itemSize = CGSize(width: w, height: w * 1.75)

        bottomBar.frame = CGRect(x: 0, y: H - 120, width: W, height: 120)
        emptyLabel.frame = CGRect(x: 60, y: view.bounds.midY - 30, width: W - 120, height: 60)
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    /// `DataStore` 是 actor,读收藏必须 await,所以刷新是异步的。
    private func reload() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.collects = await DataStore.shared.allCollects()
            if !self.collects.isEmpty && self.selectedIndex >= self.collects.count {
                self.selectedIndex = 0
            }
            self.collectionView.reloadData()
            self.emptyLabel.isHidden = !self.collects.isEmpty
            self.bottomBar.isHidden = self.collects.isEmpty
            self.refreshBottomBar()
        }
    }

    private func refreshBottomBar() {
        guard !collects.isEmpty else { return }
        let c = collects[min(selectedIndex, collects.count - 1)]
        selectedNameLabel.text = c.vodName
    }

    private func video(at i: Int) -> Movie.Video {
        let c = collects[i]
        return Movie.Video(id: c.vodId, name: c.vodName, pic: c.vodPic, sourceKey: c.sourceKey)
    }

    @objc private func playSelected() {
        guard !collects.isEmpty else { return }
        let v = video(at: min(selectedIndex, collects.count - 1))
        LogManager.action(String(describing: Self.self), "播放: \(v.name)")
        navigationController?.pushViewController(TVDetailViewController(video: v), animated: true)
    }

    @objc private func deleteSelected() {
        guard !collects.isEmpty else { return }
        let c = collects[min(selectedIndex, collects.count - 1)]
        LogManager.action(String(describing: Self.self), "取消收藏: \(c.vodName)")
        Task { @MainActor [weak self] in
            await DataStore.shared.removeCollect(vodId: c.vodId, sourceKey: c.sourceKey)
            self?.reload()
        }
    }
}

extension TVFavoritesViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { collects.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! TVPosterCardCell
        cell.configure(video(at: i.item))
        cell.onFocus = { [weak self] in self?.selectedIndex = i.item; self?.refreshBottomBar() }
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        let v = video(at: i.item)
        LogManager.action(String(describing: Self.self), "打开: \(v.name)")
        navigationController?.pushViewController(TVDetailViewController(video: v), animated: true)
    }
}
