import UIKit

/// 播放历史:**5 列海报网格**,对齐安卓 `HistoryActivity` —— 它用的就是首页那张 `item_grid` 卡
/// (`V7GridLayoutManager(isBaseOnWidth() ? 5 : 6)`,横屏取 5),`tvNote` 放播放备注、`tvYear` 位置放源名。
/// 所以这里直接复用首页的 `VodCardCell`:海报 + 左上源名角标 + 左下橙色「播放到第X集」角标 + 下方两行名称。
///
/// 与旧版单列 `UITableView` 的三点差异:
/// ① 单条删除由「左滑」改成**长按菜单**(网格没有滑动删除语义),并且**真的落盘** ——
///    旧代码只 `items.remove(at:)` 动内存数组,退出重进历史全都回来了;`DataStore.removeRecord`
///    早就有(tvOS 历史页一直在用),这次一并接上,顺手修掉那个既有 bug;
/// ② 上次播放时间不再占卡片空间(安卓那张卡也没有),挪到长按菜单的标题里,信息不丢;
/// ③ `itemSize` 在 `viewDidLayoutSubviews` 里按**实际宽度**算。旧版收藏/历史那种「懒加载闭包里读一次
///    `view.bounds`」的写法在首次布局前拿到的是初始尺寸,横屏手机与 iPad 上都会算歪。
final class HistoryViewController: UIViewController {
    private var items: [VodRecord] = []

    private lazy var collectionView: UICollectionView = {
        // 间距/内缩与首页海报网格一致,两个页面滚起来是同一种节奏。
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 12
        l.minimumLineSpacing = 20
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 24, right: 14)
        let cv = UICollectionView(frame: view.bounds, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.delegate = self
        cv.dataSource = self
        cv.register(VodCardCell.self, forCellWithReuseIdentifier: "c")
        return cv
    }()
    private let emptyLabel: UILabel = {
        let l = UILabel(); l.text = "暂无播放记录"; l.textColor = .gray
        l.textAlignment = .center; l.font = .systemFont(ofSize: 16)
        return l
    }()

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a"); title = "播放历史"
        view.addSubview(collectionView); view.addSubview(emptyLabel)

        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "清空", style: .plain,
            target: self, action: #selector(clearAll))
        navigationItem.rightBarButtonItem?.tintColor = .orange
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collectionView.frame = view.bounds
        emptyLabel.frame = CGRect(x: 40, y: view.bounds.midY - 20, width: view.bounds.width - 80, height: 40)
        guard let lay = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let size = gridItemSize(lay)
        // 写 itemSize 会触发重新布局(又回到这里),不设阈值就是无限循环。
        if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
            lay.itemSize = size
        }
    }

    /// 海报卡尺寸,1.75 的高宽比与首页同款。
    /// 手机固定 5 列(同首页 `gridItemSize()`);iPad 全屏 1194–1366pt 下 5 列会得到 220pt+ 的巨型卡,
    /// 所以按目标卡宽自适应列数(与 iPad 首页一致,夹在 5–8 列)。`PadMetrics` 是 TVBoxPad 专属,
    /// 必须待在 `#if TVBOX_PAD` 里 —— 这是共享文件,手机 target 也要编译它。
    private func gridItemSize(_ lay: UICollectionViewFlowLayout) -> CGSize {
        let avail = collectionView.bounds.width - lay.sectionInset.left - lay.sectionInset.right
        #if TVBOX_PAD
        let w = PadMetrics.grid(availableWidth: avail,
                                spacing: lay.minimumInteritemSpacing,
                                targetWidth: PadMetrics.posterTargetWidth,
                                minColumns: 5, maxColumns: 8).itemWidth
        #else
        let w = max(1, (avail - 4 * lay.minimumInteritemSpacing) / 5)
        #endif
        return CGSize(width: w, height: w * 1.75)
    }

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        loadData()
    }

    private func loadData() {
        Task { @MainActor [weak self] in
            let all = await DataStore.shared.allRecords()
            guard let self else { return }
            self.items = all
            self.collectionView.reloadData()
            self.emptyLabel.isHidden = !self.items.isEmpty
        }
    }

    /// 历史记录 → 卡片数据。`note` 就是安卓那张卡的 `tvNote`(橙色角标),这里放播放备注「第X集」。
    private func video(at index: Int) -> Movie.Video {
        let r = items[index]
        var v = Movie.Video(id: r.vodId, name: r.vodName, pic: r.vodPic, sourceKey: r.sourceKey)
        v.note = r.playNote
        return v
    }

    @objc private func clearAll() {
        LogManager.action(String(describing: Self.self), "清空播放历史")
        Task { @MainActor [weak self] in
            await DataStore.shared.clearHistory()
            guard let self else { return }
            self.items = []
            self.collectionView.reloadData()
            self.emptyLabel.isHidden = false
        }
    }
}

extension HistoryViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! VodCardCell
        cell.configure(video(at: i.item))
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        guard i.item < items.count else { return }
        let v = video(at: i.item)
        LogManager.action(String(describing: Self.self), "选中: \(v.name)")
        navigationController?.pushViewController(DetailViewController(video: v), animated: true)
    }

    /// 长按 = 删除该条(替代旧版左滑删除)。菜单标题带上次播放时间,卡片上就不用再挤一行小字。
    func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemAt i: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard i.item < items.count else { return nil }
        let r = items[i.item]   // 先取出来:菜单弹出后 items 可能已被别处刷新,不能再按 index 取
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let del = UIAction(title: "删除该条", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                self?.deleteRecord(r)
            }
            return UIMenu(title: "上次播放 " + r.updateTime.displayString, children: [del])
        }
    }

    /// **落盘**删除,不再只改内存数组 —— 旧版左滑删除只 `items.remove(at:)`,退出重进历史又全回来了。
    private func deleteRecord(_ r: VodRecord) {
        LogManager.action(String(describing: Self.self), "删除历史: \(r.vodName)")
        Task { @MainActor [weak self] in
            await DataStore.shared.removeRecord(vodId: r.vodId, sourceKey: r.sourceKey)
            self?.loadData()
        }
    }
}
