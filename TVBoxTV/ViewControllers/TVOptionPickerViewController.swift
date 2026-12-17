import UIKit

/// 通用可聚焦选项列表(替代 iOS 的 action sheet / 设置双列表):
/// 一列圆角卡片,选中项橙色高亮;点按回调 onSelect(index)。
/// 用于:直播设置取值、播放器/首页源/配置历史/多仓线路、设置页枚举选择等。
final class TVOptionPickerViewController: UIViewController {
    private let options: [String]
    private let selectedIndex: Int
    private let onSelect: ((Int) -> Void)?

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

    private let collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 0; l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 14, left: 14, bottom: 60, right: 14)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVOptionCell.self, forCellWithReuseIdentifier: "o")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let navTitle: String
    private var didScrollToSelected = false

    init(title: String, options: [String], selectedIndex: Int = -1, onSelect: ((Int) -> Void)?) {
        self.navTitle = title
        self.options = options
        self.selectedIndex = selectedIndex
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0F1115")
        installWallpaperBackground()

        titleLabel.text = navTitle
        collectionView.delegate = self; collectionView.dataSource = self
        [backButton, titleLabel, collectionView].forEach { view.addSubview($0) }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [collectionView] }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        backButton.frame = CGRect(x: 24, y: 16, width: 118, height: 46)
        titleLabel.frame = CGRect(x: backButton.frame.maxX + 20, y: 16, width: W - backButton.frame.maxX - 60, height: 46)

        let cols: CGFloat = W > 1400 ? 3 : 2
        let top: CGFloat = 80
        let lay = collectionView.collectionViewLayout as! UICollectionViewFlowLayout
        let pad = lay.sectionInset.left + lay.sectionInset.right
        let gap = lay.minimumInteritemSpacing
        let w = (W - pad - (cols - 1) * gap) / cols
        lay.itemSize = CGSize(width: w, height: 56)
        collectionView.frame = CGRect(x: 0, y: top, width: W, height: view.bounds.height - top)
        if !didScrollToSelected, collectionView.bounds.height > 0,
           selectedIndex >= 0, selectedIndex < options.count {
            didScrollToSelected = true
            collectionView.layoutIfNeeded()
            collectionView.scrollToItem(at: IndexPath(item: selectedIndex, section: 0), at: .centeredVertically, animated: false)
        }
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }
}

extension TVOptionPickerViewController: UICollectionViewDelegate, UICollectionViewDataSource {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { options.count }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "o", for: i) as! TVOptionCell
        cell.configure(options[i.item], selected: i.item == selectedIndex)
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        LogManager.action(String(describing: Self.self), "选择: \(options[i.item])")
        onSelect?(i.item)
        navigationController?.popViewController(animated: true)
    }
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        guard selectedIndex >= 0, selectedIndex < options.count else { return nil }
        return IndexPath(item: selectedIndex, section: 0)
    }
}

/// 选项卡片:圆角 + 选中橙色高亮,焦点缩放 + 阴影。
private final class TVOptionCell: UICollectionViewCell {
    private let label = UILabel()
    private var selectedState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 10
        contentView.clipsToBounds = true
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        label.font = .systemFont(ofSize: 18, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, constant: -20),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ text: String, selected: Bool) {
        label.text = text
        selectedState = selected
        contentView.backgroundColor = selected ? UIColor(hex: "FF8C00").withAlphaComponent(0.85)
                                               : UIColor.white.withAlphaComponent(0.08)
    }

    override var canBecomeFocused: Bool { true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
            if focused {
                self.contentView.backgroundColor = UIColor(hex: "FF8C00")
                self.layer.shadowOpacity = 0.5; self.layer.shadowRadius = 8
            } else {
                self.contentView.backgroundColor = self.selectedState ? UIColor(hex: "FF8C00").withAlphaComponent(0.85)
                                                                      : UIColor.white.withAlphaComponent(0.08)
                self.layer.shadowOpacity = 0
            }
        }
    }
}
