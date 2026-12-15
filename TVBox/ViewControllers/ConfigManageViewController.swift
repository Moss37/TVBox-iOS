import UIKit
import CoreImage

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

    deinit {
        if let obs = pushObserver { NotificationCenter.default.removeObserver(obs) }
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .clear

        // 启动本机 9978 局域网扫码远程推送服务
        RemotePushServer.shared.start()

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
