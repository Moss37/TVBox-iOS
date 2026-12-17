import UIKit
import CoreImage
import UniformTypeIdentifiers

// MARK: - 首页「配置（仓库管理）」居中白色浮层弹窗（像素级对齐影视仓 `geny_config.png`）

/// 影视仓「配置」弹窗：
/// - 居中白色圆角卡片（12pt 圆角 + 半透明黑遮罩，点击空白处关闭）；
/// - 左侧：扫码远程推送标题 + 本机/当前地址 + 黑白二维码；
/// - 右侧：「推送链接」标题 + 仓库列表（每行深灰圆角块 `#666A70`，选中带橙色圆形对勾，右侧独立深灰垃圾桶删除按钮；长按可改名）；
/// - 底部：`[输入名字]` 下划线输入框 + `[输入推送链接]` 下划线输入框 + 深灰 `[确定]` 按钮，提交即保存名称并应用该仓库。
final class ConfigManageViewController: UIViewController {
    private var history: [String] = []
    private var pushObserver: NSObjectProtocol?

    private let dimView = UIView()
    private let cardView = UIView()

    // 左侧二维码区
    private let qrTitleLabel = UILabel()
    private let qrSubLabel = UILabel()
    private let qrImageView = UIImageView()

    // 右侧仓库列表区
    private let listTitleLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)

    // 底部输入栏
    private let nameField = UITextField()
    private let nameLine = UIView()
    private let urlField = UITextField()
    private let urlLine = UIView()
    private let confirmBtn = UIButton(type: .system)

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        reloadHistoryData()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersStatusBarHidden: Bool { true }

    private func reloadHistoryData() {
        var list = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        let active = ApiConfig.shared.activeConfigUrl
        if !active.isEmpty && !list.contains(active) {
            list.insert(active, at: 0)
        }
        history = list
    }

    private var pushLease: RemotePushServer.Lease?

    deinit {
        pushLease?.invalidate()
        pushLease = nil
        if let obs = pushObserver { NotificationCenter.default.removeObserver(obs) }
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .clear

        // 仅在配置弹窗展示期间开启 9978 局域网扫码远程推送监听
        pushLease = RemotePushServer.shared.acquire(owner: "ConfigManage")

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 12
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        // 左侧二维码区：显示本机真实局域网推送地址 http://<Wi-Fi IP>:9978/
        qrTitleLabel.text = "扫码远程推送"
        qrTitleLabel.textColor = UIColor(hex: "222222")
        qrTitleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        qrTitleLabel.textAlignment = .center
        cardView.addSubview(qrTitleLabel)

        let pushURL = RemotePushServer.shared.baseURLString
        qrSubLabel.text = pushURL
        qrSubLabel.textColor = UIColor(hex: "444444")
        qrSubLabel.font = .systemFont(ofSize: 11)
        qrSubLabel.textAlignment = .center
        qrSubLabel.lineBreakMode = .byTruncatingMiddle
        cardView.addSubview(qrSubLabel)

        qrImageView.contentMode = .scaleAspectFit
        qrImageView.layer.magnificationFilter = .nearest
        qrImageView.image = Self.makeQRCode(pushURL)
        cardView.addSubview(qrImageView)

        pushObserver = NotificationCenter.default.addObserver(
            forName: .remotePushApiReceived,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            if let url = note.userInfo?["url"] as? String {
                self.urlField.text = url
            }
            if let name = note.userInfo?["name"] as? String {
                self.nameField.text = name
            }
            self.reloadHistoryData()
            self.tableView.reloadData()
            self.dismiss(animated: true)
        }

        // 右侧列表区
        listTitleLabel.text = "推送链接"
        listTitleLabel.textColor = UIColor(hex: "222222")
        listTitleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        cardView.addSubview(listTitleLabel)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.register(ConfigRepoCell.self, forCellReuseIdentifier: "repo")
        tableView.dataSource = self
        tableView.delegate = self
        cardView.addSubview(tableView)

        // 底部输入栏
        styleUnderlineField(nameField, placeholder: "输入名字", line: nameLine)
        styleUnderlineField(urlField, placeholder: "输入推送链接", line: urlLine)
        urlField.keyboardType = .URL
        urlField.returnKeyType = .done
        urlField.delegate = self
        nameField.returnKeyType = .next
        nameField.delegate = self

        confirmBtn.setTitle("确定", for: .normal)
        confirmBtn.setTitleColor(.white, for: .normal)
        confirmBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        confirmBtn.backgroundColor = UIColor(hex: "666A70")
        confirmBtn.layer.cornerRadius = 5
        confirmBtn.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        cardView.addSubview(confirmBtn)
    }

    private func styleUnderlineField(_ tf: UITextField, placeholder: String, line: UIView) {
        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor(hex: "999999")]
        )
        tf.textColor = UIColor(hex: "222222")
        tf.font = .systemFont(ofSize: 14)
        tf.textAlignment = .center
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.clearButtonMode = .whileEditing
        cardView.addSubview(tf)

        line.backgroundColor = UIColor(hex: "DDDDDD")
        cardView.addSubview(line)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pushLease?.invalidate()
        pushLease = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds

        let W = view.bounds.width
        let H = view.bounds.height
        let cardW = min(max(460, W * 0.62), W - 40)
        let cardH = min(max(280, H * 0.80), H - 24)
        cardView.frame = CGRect(x: (W - cardW) / 2, y: (H - cardH) / 2, width: cardW, height: cardH)

        let pad: CGFloat = 14
        let bottomBarH: CGFloat = 38
        let bottomY = cardH - pad - bottomBarH

        // 左侧二维码区域（宽 36%）
        let leftW = floor((cardW - pad * 3) * 0.36)
        qrTitleLabel.frame = CGRect(x: pad, y: pad + 2, width: leftW, height: 18)
        qrSubLabel.frame = CGRect(x: pad, y: qrTitleLabel.frame.maxY + 2, width: leftW, height: 16)
        let qrTop = qrSubLabel.frame.maxY + 8
        let qrAvailH = max(60, bottomY - qrTop - 10)
        let qrSide = min(leftW - 12, qrAvailH)
        qrImageView.frame = CGRect(
            x: pad + (leftW - qrSide) / 2,
            y: qrTop + (qrAvailH - qrSide) / 2,
            width: qrSide,
            height: qrSide
        )

        // 右侧列表区域
        let rightX = pad + leftW + pad
        let rightW = cardW - rightX - pad
        listTitleLabel.frame = CGRect(x: rightX, y: pad + 2, width: rightW, height: 22)
        let tableTop = listTitleLabel.frame.maxY + 10
        tableView.frame = CGRect(x: rightX, y: tableTop, width: rightW, height: max(40, bottomY - tableTop - 8))

        // 底部：[输入名字] [输入推送链接] [确定]
        let btnW: CGFloat = 68
        let gap: CGFloat = 10
        let nameW = floor((cardW - pad * 2 - btnW - gap * 2) * 0.36)
        let urlW = cardW - pad * 2 - btnW - gap * 2 - nameW

        nameField.frame = CGRect(x: pad, y: bottomY, width: nameW, height: bottomBarH - 2)
        nameLine.frame = CGRect(x: pad, y: nameField.frame.maxY, width: nameW, height: 1)

        let urlX = pad + nameW + gap
        urlField.frame = CGRect(x: urlX, y: bottomY, width: urlW, height: bottomBarH - 2)
        urlLine.frame = CGRect(x: urlX, y: urlField.frame.maxY, width: urlW, height: 1)

        confirmBtn.frame = CGRect(x: cardW - pad - btnW, y: bottomY + 2, width: btnW, height: bottomBarH - 4)
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    @objc private func confirmTapped() {
        let url = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            dismissSelf()
            return
        }
        view.endEditing(true)
        LogManager.action(String(describing: Self.self), "添加并应用仓库配置: \(name.isEmpty ? url : name)")
        ApiConfig.shared.applyConfig(url: url, name: name.isEmpty ? nil : name)
        dismiss(animated: true)
    }

    private func deleteRepo(at index: Int) {
        guard history.indices.contains(index) else { return }
        history.remove(at: index)
        UserDefaults.standard.set(history, forKey: "api_history")
        tableView.reloadData()
    }

    private func promptRename(url: String) {
        let alert = UIAlertController(title: "修改仓库名称", message: url, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = ApiConfig.configDisplayName(for: url)
            tf.placeholder = "留空恢复自动名称"
        }
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            ApiConfig.setHistoryName(alert.textFields?.first?.text ?? "", for: url)
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private static func makeQRCode(_ string: String) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return UIImage(ciImage: scaled)
    }
}

extension ConfigManageViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === nameField {
            urlField.becomeFirstResponder()
        } else {
            confirmTapped()
        }
        return true
    }
}

extension ConfigManageViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { history.count }
    func tableView(_ tv: UITableView, heightForRowAt i: IndexPath) -> CGFloat { 46 }

    func tableView(_ tv: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: "repo", for: i) as! ConfigRepoCell
        let url = history[i.row]
        let name = ApiConfig.configDisplayName(for: url)
        let active = ApiConfig.shared.isActiveConfig(url)
        cell.configure(name: name, selected: active, onSelect: { [weak self] in
            LogManager.action(String(describing: Self.self), "切换配置仓库: \(name)")
            ApiConfig.shared.applyConfig(url: url, name: nil)
            self?.dismiss(animated: true)
        }, onDelete: { [weak self] in
            self?.deleteRepo(at: i.row)
        }, onLongPress: { [weak self] in
            self?.promptRename(url: url)
        })
        return cell
    }
}

private final class ConfigRepoCell: UITableViewCell {
    private let mainBtn = UIButton(type: .system)
    private let delBtn = UIButton(type: .system)
    private var onSelect: (() -> Void)?
    private var onDelete: (() -> Void)?
    private var onLongPress: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none

        mainBtn.backgroundColor = UIColor(hex: "666A70")
        mainBtn.setTitleColor(.white, for: .normal)
        mainBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        mainBtn.titleLabel?.lineBreakMode = .byTruncatingTail
        mainBtn.layer.cornerRadius = 5
        mainBtn.clipsToBounds = true
        mainBtn.addTarget(self, action: #selector(handleSelect), for: .touchUpInside)
        mainBtn.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:))))
        contentView.addSubview(mainBtn)

        delBtn.backgroundColor = UIColor(hex: "666A70")
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        delBtn.setImage(UIImage(systemName: "trash", withConfiguration: cfg), for: .normal)
        delBtn.tintColor = .white
        delBtn.layer.cornerRadius = 5
        delBtn.clipsToBounds = true
        delBtn.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
        contentView.addSubview(delBtn)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(name: String, selected: Bool,
                   onSelect: @escaping () -> Void,
                   onDelete: @escaping () -> Void,
                   onLongPress: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onDelete = onDelete
        self.onLongPress = onLongPress

        if selected {
            let att = NSMutableAttributedString()
            if let img = UIImage(systemName: "checkmark.circle.fill")?
                .withTintColor(UIColor(hex: "FF6B00"), renderingMode: .alwaysOriginal) {
                let attach = NSTextAttachment()
                attach.image = img
                attach.bounds = CGRect(x: 0, y: -3, width: 16, height: 16)
                att.append(NSAttributedString(attachment: attach))
                att.append(NSAttributedString(string: "  "))
            }
            att.append(NSAttributedString(string: name, attributes: [
                .foregroundColor: UIColor.white,
                .font: UIFont.systemFont(ofSize: 15, weight: .medium),
            ]))
            mainBtn.setAttributedTitle(att, for: .normal)
        } else {
            mainBtn.setAttributedTitle(nil, for: .normal)
            mainBtn.setTitle(name, for: .normal)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = contentView.bounds.height - 6
        let delW: CGFloat = 38
        let gap: CGFloat = 6
        mainBtn.frame = CGRect(x: 0, y: 0, width: max(40, contentView.bounds.width - delW - gap), height: h)
        delBtn.frame = CGRect(x: contentView.bounds.width - delW, y: 0, width: delW, height: h)
    }

    @objc private func handleSelect() { onSelect?() }
    @objc private func handleDelete() { onDelete?() }
    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        if g.state == .began { onLongPress?() }
    }
}

// MARK: - 首页「线路（选择线路）」居中白色浮层弹窗（像素级对齐影视仓 `geny_route.png`）

/// 影视仓「选择线路」弹窗：
/// - 居中白色圆角卡片（宽 42%、12pt 圆角 + 半透明黑遮罩，点击空白处关闭）；
/// - 顶部居中黑色标题「选择线路」+ 下方红色副标题「当前使用接口数据」；
/// - 竖排圆角大按钮列表：当前选中线路为亮蓝色 `#1890FF` + 橙色圆形对勾 + 白字，其余为深灰色 `#666A70` + 白字；
/// - 点击调用 `ApiConfig.shared.applyRoute(url:)` 仅切子线路，绝不污染「配置」仓库列表。
final class RouteManageViewController: UIViewController {
    private var lines: [MultiRepoEntry] = []
    private var didScrollToActiveRoute = false

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve

        let api = ApiConfig.shared
        lines = api.multiRepoList
        if lines.isEmpty, let cur = UserDefaults.standard.string(forKey: HawkConfig.API_URL), !cur.isEmpty {
            lines = [MultiRepoEntry(name: ApiConfig.configDisplayName(for: cur), url: cur)]
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 12
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = "选择线路"
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        subLabel.text = "当前使用接口数据"
        subLabel.textColor = UIColor(hex: "D93025")
        subLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subLabel.textAlignment = .center
        cardView.addSubview(subLabel)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.register(RouteLineCell.self, forCellReuseIdentifier: "line")
        tableView.dataSource = self
        tableView.delegate = self
        cardView.addSubview(tableView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds

        let W = view.bounds.width
        let H = view.bounds.height
        let cardW = min(max(280, W * 0.42), W - 40)
        let cardH = min(max(240, H * 0.86), H - 24)
        cardView.frame = CGRect(x: (W - cardW) / 2, y: (H - cardH) / 2, width: cardW, height: cardH)

        let pad: CGFloat = 12
        titleLabel.frame = CGRect(x: pad, y: 12, width: cardW - pad * 2, height: 22)
        subLabel.frame = CGRect(x: pad, y: titleLabel.frame.maxY + 2, width: cardW - pad * 2, height: 16)
        let tableY = subLabel.frame.maxY + 8
        tableView.frame = CGRect(x: pad, y: tableY, width: cardW - pad * 2, height: max(40, cardH - tableY - pad))

        if !didScrollToActiveRoute, tableView.bounds.height > 0,
           let activeIdx = lines.firstIndex(where: { ApiConfig.shared.isActiveRepo($0.url) }) {
            didScrollToActiveRoute = true
            tableView.layoutIfNeeded()
            tableView.scrollToRow(at: IndexPath(row: activeIdx, section: 0), at: .middle, animated: false)
        }
    }

    @objc private func dismissSelf() { dismiss(animated: true) }
}

extension RouteManageViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { lines.count }
    func tableView(_ tv: UITableView, heightForRowAt i: IndexPath) -> CGFloat { 46 }

    func tableView(_ tv: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: "line", for: i) as! RouteLineCell
        let e = lines[i.row]
        let active = ApiConfig.shared.isActiveRepo(e.url)
        let display = e.name.isEmpty ? ApiConfig.configDisplayName(for: e.url) : e.name
        cell.configure(title: display, selected: active)
        return cell
    }

    func tableView(_ tv: UITableView, didSelectRowAt i: IndexPath) {
        let entry = lines[i.row]
        LogManager.action(String(describing: Self.self), "切换线路: \(entry.name)")
        ApiConfig.shared.applyRoute(url: entry.url)
        dismiss(animated: true)
    }
}

private final class RouteLineCell: UITableViewCell {
    private let pill = UIView()
    private let label = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none

        pill.layer.cornerRadius = 5
        pill.clipsToBounds = true
        contentView.addSubview(pill)

        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        pill.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, selected: Bool) {
        pill.backgroundColor = selected ? UIColor(hex: "1890FF") : UIColor(hex: "666A70")
        if selected {
            let att = NSMutableAttributedString()
            if let img = UIImage(systemName: "checkmark.circle.fill")?
                .withTintColor(UIColor(hex: "FF6B00"), renderingMode: .alwaysOriginal) {
                let attach = NSTextAttachment()
                attach.image = img
                attach.bounds = CGRect(x: 0, y: -3, width: 16, height: 16)
                att.append(NSAttributedString(attachment: attach))
                att.append(NSAttributedString(string: "  "))
            }
            att.append(NSAttributedString(string: title, attributes: [
                .foregroundColor: UIColor.white,
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            ]))
            label.attributedText = att
        } else {
            label.attributedText = nil
            label.text = title
            label.textColor = .white
            label.font = .systemFont(ofSize: 15, weight: .medium)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = contentView.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: 6, right: 0))
        label.frame = pill.bounds.insetBy(dx: 10, dy: 0)
    }
}

// MARK: - 本地 / 存储空间页（像素级对齐影视仓 `DriveActivity` + `请选择存盘类型` 弹窗）

struct UserDriveEntry: Codable, Equatable {
    enum Kind: String, Codable {
        case local
        case webdav
        case alist
    }
    var id: String
    var name: String
    var kind: Kind
    var pathOrURL: String
    var username: String?
    var password: String?
    var locked: Bool = false
}

final class DriveViewController: UIViewController {
    private static let storageKey = "tvbox_user_drives_v1"

    private var drives: [UserDriveEntry] = []
    private var isDeleteMode = false
    private var privacyLocked = false

    private let accentBar = UIView()
    private let titleBtn = UIButton(type: .system)
    private let lockBtn = UIButton(type: .system)
    private let homeBtn = UIButton(type: .system)
    private let addBtn = UIButton(type: .system)
    private let deleteBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)

    private lazy var collectionView: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 12
        l.minimumLineSpacing = 14
        l.sectionInset = UIEdgeInsets(top: 10, left: 20, bottom: 24, right: 20)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.contentInsetAdjustmentBehavior = .never
        cv.delegate = self
        cv.dataSource = self
        cv.register(DriveItemCell.self, forCellWithReuseIdentifier: "d")
        return cv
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

        accentBar.backgroundColor = UIColor(hex: "1890FF")
        accentBar.layer.cornerRadius = 2
        view.addSubview(accentBar)

        titleBtn.setTitle("存储空间", for: .normal)
        titleBtn.setTitleColor(.white, for: .normal)
        titleBtn.titleLabel?.font = .systemFont(ofSize: 20, weight: .bold)
        titleBtn.contentHorizontalAlignment = .left
        titleBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(titleBtn)

        styleIconButton(lockBtn, icon: "lock", action: #selector(toggleLock))
        styleIconButton(homeBtn, icon: "house.fill", action: #selector(goHomeRoot))
        styleIconButton(addBtn, icon: "plus.square.on.square", action: #selector(showAddDriveDialog))
        styleIconButton(deleteBtn, icon: "trash.fill", action: #selector(toggleDeleteMode))

        TVBoxCloseButtonHelper.style(closeBtn)
        closeBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(closeBtn)

        view.addSubview(collectionView)
        loadDrives()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    private func styleIconButton(_ b: UIButton, icon: String, action: Selector) {
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        b.setImage(UIImage(systemName: icon, withConfiguration: cfg), for: .normal)
        b.tintColor = .white
        b.backgroundColor = UIColor(hex: "1C1C1E")
        b.layer.cornerRadius = 7
        b.clipsToBounds = true
        b.addTarget(self, action: action, for: .touchUpInside)
        view.addSubview(b)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sa = view.safeAreaInsets
        let side = max(20, max(sa.left, sa.right))
        let topY = max(12, sa.top + 6)
        let W = view.bounds.width
        let btnSize: CGFloat = 34
        let gap: CGFloat = 8

        let buttons = [lockBtn, homeBtn, addBtn, deleteBtn, closeBtn]
        var rx = W - side
        for b in buttons.reversed() {
            rx -= btnSize
            b.frame = CGRect(x: rx, y: topY, width: btnSize, height: btnSize)
            rx -= gap
        }
        view.bringSubviewToFront(closeBtn)

        accentBar.frame = CGRect(x: side, y: topY + 7, width: 3.5, height: 20)
        titleBtn.frame = CGRect(x: accentBar.frame.maxX + 8, y: topY, width: max(120, rx - accentBar.frame.maxX - 16), height: btnSize)

        let gridY = topY + btnSize + 10
        collectionView.frame = CGRect(x: 0, y: gridY, width: W, height: max(0, view.bounds.height - gridY))
        if let lay = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            if lay.sectionInset.left != side {
                lay.sectionInset = UIEdgeInsets(top: 10, left: side, bottom: 24, right: side)
            }
            let avail = W - side * 2
            let cols: CGFloat = 4
            let w = floor(max(120, (avail - (cols - 1) * lay.minimumInteritemSpacing) / cols))
            let size = CGSize(width: w, height: 74)
            if abs(lay.itemSize.width - size.width) > 0.5 || abs(lay.itemSize.height - size.height) > 0.5 {
                lay.itemSize = size
            }
        }
    }

    private func loadDrives() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([UserDriveEntry].self, from: data) {
            drives = decoded
        } else {
            drives = []
        }
        collectionView.reloadData()
    }

    private func persistDrives() {
        if let data = try? JSONEncoder().encode(drives) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    private func visibleDrives() -> [UserDriveEntry] {
        privacyLocked ? drives.filter { !$0.locked } : drives
    }

    @objc private func goBack() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func toggleLock() {
        privacyLocked.toggle()
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        lockBtn.setImage(UIImage(systemName: privacyLocked ? "lock.fill" : "lock", withConfiguration: cfg), for: .normal)
        lockBtn.backgroundColor = privacyLocked ? UIColor(hex: "1890FF") : UIColor(hex: "1C1C1E")
        collectionView.reloadData()
    }

    @objc private func goHomeRoot() {
        isDeleteMode = false
        deleteBtn.backgroundColor = UIColor(hex: "1C1C1E")
        collectionView.reloadData()
    }

    @objc private func toggleDeleteMode() {
        isDeleteMode.toggle()
        deleteBtn.backgroundColor = isDeleteMode ? UIColor(hex: "D93025") : UIColor(hex: "1C1C1E")
        collectionView.reloadData()
    }

    @objc func showAddDriveDialog() {
        let dialog = DriveAddTypeDialog { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .local:
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
                picker.delegate = self
                picker.allowsMultipleSelection = false
                self.present(picker, animated: true)
            case .webdav:
                self.promptWebDAVForm()
            case .alist:
                self.promptAlistForm()
            }
        }
        present(dialog, animated: true)
    }

    private func promptWebDAVForm() {
        let alert = UIAlertController(title: "添加 Webdav 存盘", message: "输入 WebDAV 服务地址与账号信息", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "名称（如：家庭 NAS）" }
        alert.addTextField { $0.placeholder = "地址（如：http://192.168.1.2:5244/dav）"; $0.keyboardType = .URL }
        alert.addTextField { $0.placeholder = "用户名（可选）" }
        alert.addTextField { $0.placeholder = "密码（可选）"; $0.isSecureTextEntry = true }
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in
            guard let self else { return }
            let fields = alert.textFields ?? []
            let name = (fields[safe: 0]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (fields[safe: 1]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return }
            let entry = UserDriveEntry(
                id: UUID().uuidString,
                name: name.isEmpty ? "Webdav" : name,
                kind: .webdav,
                pathOrURL: url,
                username: fields[safe: 2]?.text,
                password: fields[safe: 3]?.text
            )
            self.drives.append(entry)
            self.persistDrives()
            self.collectionView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func promptAlistForm() {
        let alert = UIAlertController(title: "添加 Alist 网页存盘", message: "输入 Alist 站点地址", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "名称（如：Alist 网盘）" }
        alert.addTextField { $0.placeholder = "地址（如：https://alist.example.com）"; $0.keyboardType = .URL }
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in
            guard let self else { return }
            let fields = alert.textFields ?? []
            let name = (fields[safe: 0]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (fields[safe: 1]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return }
            let entry = UserDriveEntry(
                id: UUID().uuidString,
                name: name.isEmpty ? "Alist" : name,
                kind: .alist,
                pathOrURL: url
            )
            self.drives.append(entry)
            self.persistDrives()
            self.collectionView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }
}

extension DriveViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        _ = url.startAccessingSecurityScopedResource()
        let entry = UserDriveEntry(
            id: UUID().uuidString,
            name: url.lastPathComponent.isEmpty ? "本地目录" : url.lastPathComponent,
            kind: .local,
            pathOrURL: url.path
        )
        drives.append(entry)
        persistDrives()
        collectionView.reloadData()
    }
}

extension DriveViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { visibleDrives().count }

    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "d", for: i) as! DriveItemCell
        cell.configure(visibleDrives()[i.item], deleteMode: isDeleteMode)
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        let list = visibleDrives()
        guard list.indices.contains(i.item) else { return }
        let item = list[i.item]
        if isDeleteMode {
            drives.removeAll { $0.id == item.id }
            persistDrives()
            collectionView.reloadData()
            return
        }
        switch item.kind {
        case .local:
            let bean = SourceBean(key: "csp_Local", name: item.name, api: "csp_Local", type: 3)
            navigationController?.pushViewController(
                CategoryListViewController(source: bean, tid: item.pathOrURL, title: item.name),
                animated: true
            )
        case .webdav:
            let extObj: [String: Any] = [
                "drives": [[
                    "name": item.name,
                    "server": item.pathOrURL,
                    "user": item.username ?? "",
                    "pass": item.password ?? ""
                ]]
            ]
            let extStr = (try? String(data: JSONSerialization.data(withJSONObject: extObj), encoding: .utf8)) ?? ""
            let bean = SourceBean(key: "csp_WebDAV_\(item.id)", name: item.name, api: "csp_WebDAV", type: 3, ext: extStr)
            navigationController?.pushViewController(
                CategoryListViewController(source: bean, tid: "", title: item.name),
                animated: true
            )
        case .alist:
            let bean = SourceBean(key: "csp_Alist_\(item.id)", name: item.name, api: "csp_Alist", type: 3, ext: item.pathOrURL)
            navigationController?.pushViewController(
                CategoryListViewController(source: bean, tid: "", title: item.name),
                animated: true
            )
        }
    }
}

private final class DriveItemCell: UICollectionViewCell {
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let subLabel = UILabel()
    private let deleteBadge = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(hex: "1C1C1E")
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true

        iconView.tintColor = UIColor(hex: "1890FF")
        iconView.contentMode = .scaleAspectFit
        contentView.addSubview(iconView)

        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        contentView.addSubview(nameLabel)

        subLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.lineBreakMode = .byTruncatingMiddle
        contentView.addSubview(subLabel)

        deleteBadge.image = UIImage(systemName: "xmark.circle.fill")
        deleteBadge.tintColor = UIColor(hex: "FF3B30")
        deleteBadge.backgroundColor = .white
        deleteBadge.layer.cornerRadius = 10
        deleteBadge.clipsToBounds = true
        deleteBadge.isHidden = true
        contentView.addSubview(deleteBadge)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ entry: UserDriveEntry, deleteMode: Bool) {
        nameLabel.text = entry.name
        subLabel.text = entry.pathOrURL
        switch entry.kind {
        case .local: iconView.image = UIImage(systemName: "folder.fill")
        case .webdav: iconView.image = UIImage(systemName: "externaldrive.connected.to.line.below.fill")
        case .alist: iconView.image = UIImage(systemName: "globe")
        }
        deleteBadge.isHidden = !deleteMode
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.frame = CGRect(x: 12, y: (bounds.height - 28) / 2, width: 28, height: 28)
        let tx = iconView.frame.maxX + 10
        let tw = max(40, bounds.width - tx - 12)
        nameLabel.frame = CGRect(x: tx, y: 16, width: tw, height: 20)
        subLabel.frame = CGRect(x: tx, y: 38, width: tw, height: 16)
        deleteBadge.frame = CGRect(x: bounds.width - 24, y: 4, width: 20, height: 20)
    }
}

/// 影视仓居中白色浮层弹窗：「请选择存盘类型」（本地目录 / Webdav / Alist网页）
final class DriveAddTypeDialog: UIViewController {
    private let onSelect: (UserDriveEntry.Kind) -> Void
    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let buttons: [UIButton]
    private let kinds: [UserDriveEntry.Kind] = [.local, .webdav, .alist]

    init(onSelect: @escaping (UserDriveEntry.Kind) -> Void) {
        self.onSelect = onSelect
        let titles = ["本地目录", "Webdav", "Alist网页"]
        self.buttons = titles.enumerated().map { idx, t in
            let b = UIButton(type: .system)
            b.tag = idx
            b.setTitle(t, for: .normal)
            b.setTitleColor(.white, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            b.backgroundColor = UIColor(hex: "666A70")
            b.layer.cornerRadius = 5
            b.clipsToBounds = true
            return b
        }
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 12
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = "请选择存盘类型"
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        for b in buttons {
            b.addTarget(self, action: #selector(optionTapped(_:)), for: .touchUpInside)
            cardView.addSubview(b)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(max(260, view.bounds.width * 0.38), view.bounds.width - 40)
        let cardH: CGFloat = 196
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2, y: (view.bounds.height - cardH) / 2, width: cardW, height: cardH)
        let pad: CGFloat = 12
        titleLabel.frame = CGRect(x: pad, y: 12, width: cardW - pad * 2, height: 22)
        var y: CGFloat = titleLabel.frame.maxY + 10
        for b in buttons {
            b.frame = CGRect(x: pad, y: y, width: cardW - pad * 2, height: 42)
            y += 48
        }
    }

    @objc private func dismissSelf() { dismiss(animated: true) }

    @objc private func optionTapped(_ sender: UIButton) {
        let kind = kinds[sender.tag]
        dismiss(animated: true) { [onSelect] in
            onSelect(kind)
        }
    }
}

// MARK: - 独立推送页（像素级对齐影视仓 `PushActivity`：`geny_push.png`）

final class PushViewController: UIViewController, UITextViewDelegate {
    private let qrContainer = UIView()
    private let qrImageView = UIImageView()
    private let qrHintLabel = UILabel()
    private let qrAddressLabel = UILabel()
    private let pastePushBtn = UIButton(type: .system)

    private let linkTextView = UITextView()
    private let linkPlaceholder = UILabel()
    private let confirmBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)

    private var pushObserver: NSObjectProtocol?
    private var pushLease: RemotePushServer.Lease?

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    deinit {
        pushLease?.invalidate()
        pushLease = nil
        if let obs = pushObserver { NotificationCenter.default.removeObserver(obs) }
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
        navigationController?.setNavigationBarHidden(true, animated: false)

        pushLease = RemotePushServer.shared.acquire(owner: "PushPage")
        let pushURL = RemotePushServer.shared.baseURLString

        TVBoxCloseButtonHelper.style(closeBtn)
        closeBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(closeBtn)

        qrContainer.backgroundColor = .white
        qrContainer.layer.cornerRadius = 4
        qrContainer.clipsToBounds = true
        view.addSubview(qrContainer)

        qrImageView.contentMode = .scaleAspectFit
        qrImageView.layer.magnificationFilter = .nearest
        qrImageView.image = Self.makeQRCode(pushURL)
        qrContainer.addSubview(qrImageView)

        qrHintLabel.text = "扫描上方二维码访问地址"
        qrHintLabel.textColor = .white
        qrHintLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        qrHintLabel.textAlignment = .center
        view.addSubview(qrHintLabel)

        qrAddressLabel.text = pushURL
        qrAddressLabel.textColor = .white
        qrAddressLabel.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .regular)
        qrAddressLabel.textAlignment = .center
        view.addSubview(qrAddressLabel)

        styleDarkButton(pastePushBtn, title: "推送剪贴板内容", action: #selector(pushClipboard))

        linkTextView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        linkTextView.textColor = .white
        linkTextView.tintColor = .white
        linkTextView.font = .systemFont(ofSize: 14)
        linkTextView.layer.cornerRadius = 8
        linkTextView.layer.borderWidth = 1
        linkTextView.layer.borderColor = UIColor.white.withAlphaComponent(0.65).cgColor
        linkTextView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        linkTextView.delegate = self
        view.addSubview(linkTextView)

        linkPlaceholder.text = "粘贴播放链接"
        linkPlaceholder.textColor = UIColor.white.withAlphaComponent(0.55)
        linkPlaceholder.font = .systemFont(ofSize: 14)
        linkTextView.addSubview(linkPlaceholder)

        styleDarkButton(confirmBtn, title: "确定", action: #selector(confirmPush))

        pushObserver = NotificationCenter.default.addObserver(
            forName: .remotePushVideoReceived,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let url = note.userInfo?["url"] as? String, !url.isEmpty else { return }
            self.linkTextView.text = url
            self.linkPlaceholder.isHidden = true
            self.handlePushedURL(url)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    private func styleDarkButton(_ b: UIButton, title: String, action: Selector) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        b.backgroundColor = UIColor(hex: "1E1E20")
        b.layer.cornerRadius = 6
        b.clipsToBounds = true
        b.addTarget(self, action: action, for: .touchUpInside)
        view.addSubview(b)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pushLease?.invalidate()
        pushLease = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        let H = view.bounds.height
        let sa = view.safeAreaInsets
        closeBtn.frame = CGRect(x: W - max(16, sa.right) - 28, y: max(10, sa.top + 4), width: 28, height: 28)

        let qrSide = min(190, floor(H * 0.48))
        let rightW = min(280, floor(W * 0.34))
        let gap: CGFloat = 20
        let totalW = qrSide + gap + rightW
        let startX = (W - totalW) / 2
        let topY = max(24, (H - (qrSide + 112)) / 2)

        qrContainer.frame = CGRect(x: startX, y: topY, width: qrSide, height: qrSide)
        qrImageView.frame = qrContainer.bounds.insetBy(dx: 12, dy: 12)
        qrHintLabel.frame = CGRect(x: startX - 20, y: qrContainer.frame.maxY + 12, width: qrSide + 40, height: 20)
        qrAddressLabel.frame = CGRect(x: startX - 20, y: qrHintLabel.frame.maxY + 6, width: qrSide + 40, height: 20)
        pastePushBtn.frame = CGRect(x: startX + (qrSide - 128) / 2, y: qrAddressLabel.frame.maxY + 12, width: 128, height: 34)

        let rightX = startX + qrSide + gap
        let textH = qrSide + 70
        linkTextView.frame = CGRect(x: rightX, y: topY, width: rightW, height: textH)
        linkPlaceholder.frame = CGRect(x: 14, y: 10, width: rightW - 28, height: 20)
        confirmBtn.frame = CGRect(x: rightX + (rightW - 104) / 2, y: linkTextView.frame.maxY + 10, width: 104, height: 34)
    }

    func textViewDidChange(_ textView: UITextView) {
        linkPlaceholder.isHidden = !textView.text.isEmpty
    }

    @objc private func goBack() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func pushClipboard() {
        guard let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            let a = UIAlertController(title: nil, message: "剪贴板为空", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "知道了", style: .default))
            present(a, animated: true)
            return
        }
        linkTextView.text = str
        linkPlaceholder.isHidden = true
        handlePushedURL(str)
    }

    @objc private func confirmPush() {
        view.endEditing(true)
        let str = (linkTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !str.isEmpty else { return }
        handlePushedURL(str)
    }

    private func handlePushedURL(_ url: String) {
        LogManager.action(String(describing: Self.self), "推送播放链接: \(url)")
        if url.lowercased().hasSuffix(".json") {
            let a = UIAlertController(title: "检测到配置地址", message: "是否将其作为点播仓库配置加载？\n\(url)", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "应用配置", style: .default) { [weak self] _ in
                ApiConfig.shared.applyConfig(url: url, name: nil)
                self?.navigationController?.popViewController(animated: true)
            })
            a.addAction(UIAlertAction(title: "按视频播放", style: .default) { [weak self] _ in
                self?.openVideoPlayer(url: url)
            })
            a.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(a, animated: true)
            return
        }
        openVideoPlayer(url: url)
    }

    private func openVideoPlayer(url: String) {
        let title = URL(string: url)?.lastPathComponent
        let video = Movie.Video(
            id: url,
            name: (title?.isEmpty == false ? title! : "推送视频"),
            pic: "",
            sourceKey: "push_agent"
        )
        navigationController?.pushViewController(DetailViewController(video: video), animated: true)
    }

    private static func makeQRCode(_ string: String) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        return UIImage(ciImage: output.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
