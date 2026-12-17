import UIKit

/// tvOS 历史页:DataStore.allRecords 海报网格;底部动作条(聚焦集名称 + 播放/删除该条/清空历史)。
final class TVHistoryViewController: UIViewController {
    private var records: [VodRecord] = []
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
        l.text = "播放历史"; l.textColor = .white
        l.font = .systemFont(ofSize: 22, weight: .bold)
        return l
    }()

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 24
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 190, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVPosterCardCell.self, forCellWithReuseIdentifier: "r")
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
    private lazy var deleteButton = TVActionButton(title: "删除该条", icon: "trash")
    private lazy var clearButton = TVActionButton(title: "清空历史", icon: "xmark.circle")

    private let emptyLabel: UILabel = {
        let l = UILabel()
        l.text = "暂无播放历史"; l.textColor = .gray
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
        clearButton.addTarget(self, action: #selector(clearAll), for: .primaryActionTriggered)

        [backButton, titleLabel, collectionView, bottomBar, emptyLabel].forEach { view.addSubview($0) }
        bottomBar.addSubview(selectedNameLabel)
        bottomBar.addSubview(playButton)
        bottomBar.addSubview(deleteButton)
        bottomBar.addSubview(clearButton)

        let divider = UIView()
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        divider.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(divider)
        bottomBar.backgroundColor = UIColor(hex: "1a1a2e")

        NSLayoutConstraint.activate([
            selectedNameLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 24),
            selectedNameLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            selectedNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: playButton.leadingAnchor, constant: -16),
            playButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            playButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -18),
            deleteButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -18),
            clearButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -24),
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

    /// `DataStore` 是 actor,读历史必须 await,所以刷新是异步的。
    private func reload() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await DataStore.shared.ensureLoaded()
            self.records = await DataStore.shared.allRecords()
            if !self.records.isEmpty && self.selectedIndex >= self.records.count {
                self.selectedIndex = 0
            }
            self.collectionView.reloadData()
            self.emptyLabel.isHidden = !self.records.isEmpty
            self.bottomBar.isHidden = self.records.isEmpty
            self.refreshBottomBar()
        }
    }

    private func refreshBottomBar() {
        guard !records.isEmpty else { return }
        let r = records[min(selectedIndex, records.count - 1)]
        let note = r.playNote.isEmpty ? "" : " · \(r.playNote)"
        selectedNameLabel.text = r.vodName + note
    }

    private func video(at i: Int) -> Movie.Video {
        let r = records[i]
        return Movie.Video(id: r.vodId, name: r.vodName, pic: r.vodPic, sourceKey: r.sourceKey)
    }

    @objc private func playSelected() {
        guard !records.isEmpty else { return }
        let v = video(at: min(selectedIndex, records.count - 1))
        LogManager.action(String(describing: Self.self), "播放: \(v.name)")
        navigationController?.pushViewController(TVDetailViewController(video: v), animated: true)
    }

    @objc private func deleteSelected() {
        guard !records.isEmpty else { return }
        let r = records[min(selectedIndex, records.count - 1)]
        LogManager.action(String(describing: Self.self), "删除历史: \(r.vodName)")
        Task { @MainActor [weak self] in
            await DataStore.shared.removeRecord(vodId: r.vodId, sourceKey: r.sourceKey)
            self?.reload()
        }
    }

    @objc private func clearAll() {
        LogManager.action(String(describing: Self.self), "清空历史")
        Task { @MainActor [weak self] in
            await DataStore.shared.clearHistory()
            self?.reload()
        }
    }
}

extension TVHistoryViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { records.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "r", for: i) as! TVPosterCardCell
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
