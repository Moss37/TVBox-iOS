import UIKit

/// 首页「配置」管理弹窗(iPad):列出 api_history(设置里输入过的每个不同地址一条),
/// 每行 名称+链接 两行;点行应用 + 重载配置;底部输入框添加并应用;左滑改名/删除。
final class ConfigManageViewController: UITableViewController {
    private var history: [String] = []
    private let addField = UITextField()

    init() {
        super.init(style: .insetGrouped)
        history = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        title = "配置"
        view.backgroundColor = UIColor(hex: "0d0d1a")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeTapped))
        navigationController?.navigationBar.tintColor = .orange
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.tableHeaderView = makeHeader()
    }

    private func makeHeader() -> UIView {
        let h = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 96))
        addField.borderStyle = .roundedRect
        addField.placeholder = "输入配置地址,添加并应用"
        addField.returnKeyType = .done
        addField.autocapitalizationType = .none
        addField.keyboardType = .URL
        addField.autocorrectionType = .no
        addField.clearButtonMode = .whileEditing
        addField.delegate = self
        addField.backgroundColor = UIColor(hex: "1a1a2e")
        addField.textColor = .white
        addField.translatesAutoresizingMaskIntoConstraints = false

        let addBtn = UIButton(type: .system)
        addBtn.setTitle("添加", for: .normal)
        addBtn.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        addBtn.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
        addBtn.translatesAutoresizingMaskIntoConstraints = false

        let hint = UILabel()
        hint.text = "点行应用;左滑改名/删除。名称可改,链接在下方。"
        hint.textColor = .gray
        hint.font = .systemFont(ofSize: 12)
        hint.translatesAutoresizingMaskIntoConstraints = false

        h.addSubview(addField)
        h.addSubview(addBtn)
        h.addSubview(hint)
        NSLayoutConstraint.activate([
            addField.leadingAnchor.constraint(equalTo: h.leadingAnchor, constant: 16),
            addField.topAnchor.constraint(equalTo: h.topAnchor, constant: 16),
            addField.heightAnchor.constraint(equalToConstant: 36),
            addField.trailingAnchor.constraint(equalTo: addBtn.leadingAnchor, constant: -10),
            addBtn.trailingAnchor.constraint(equalTo: h.trailingAnchor, constant: -16),
            addBtn.centerYAnchor.constraint(equalTo: addField.centerYAnchor),
            addBtn.widthAnchor.constraint(equalToConstant: 60),
            hint.leadingAnchor.constraint(equalTo: h.leadingAnchor, constant: 16),
            hint.topAnchor.constraint(equalTo: addField.bottomAnchor, constant: 10),
            hint.heightAnchor.constraint(equalToConstant: 18),
        ])
        return h
    }

    @objc private func addTapped() {
        LogManager.action(String(describing: Self.self), "添加配置")
        let url = addField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { return }
        addField.text = ""
        addField.resignFirstResponder()
        ApiConfig.shared.applyRepo(url: url)   // 同步先写 api_history,再异步重载
        refreshHistory()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    private func refreshHistory() {
        history = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        tableView.reloadData()
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { history.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let url = history[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = ApiConfig.configDisplayName(for: url)
        content.secondaryText = url
        content.textProperties.font = .systemFont(ofSize: 16, weight: .medium)
        content.textProperties.color = (url == UserDefaults.standard.string(forKey: HawkConfig.API_URL))
            ? .orange : .white
        content.secondaryTextProperties.font = .systemFont(ofSize: 12)
        content.secondaryTextProperties.color = .gray
        cell.contentConfiguration = content
        cell.backgroundColor = UIColor(hex: "1a1a2e")
        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let url = history[indexPath.row]
        LogManager.action(String(describing: Self.self), "应用配置: \(url)")
        ApiConfig.shared.applyRepo(url: url)
        dismiss(animated: true)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let url = history[indexPath.row]
        let rename = UIContextualAction(style: .normal, title: "改名") { [weak self] _, _, done in
            self?.promptRename(url: url)
            done(true)
        }
        rename.backgroundColor = .systemBlue
        let del = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            guard let self else { done(true); return }
            self.history.remove(at: indexPath.row)
            UserDefaults.standard.set(self.history, forKey: "api_history")
            self.tableView.deleteRows(at: [indexPath], with: .automatic)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [del, rename])
    }

    /// 改名弹窗:预填当前显示名;留空清除自定义名(回退自动站点名/域名)。
    private func promptRename(url: String) {
        let alert = UIAlertController(title: "修改名称", message: url, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = ApiConfig.configDisplayName(for: url)
            tf.placeholder = "留空恢复自动名称"
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            let name = alert.textFields?.first?.text ?? ""
            ApiConfig.setHistoryName(name, for: url)
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }
}

/// 首页「线路」管理弹窗(iPad):列出多仓展开的 名称+链接 两行,点行即切换,当前生效行橙色标 ✓。
final class RouteManageViewController: UITableViewController {
    private var lines: [MultiRepoEntry] = []

    init() {
        super.init(style: .insetGrouped)
        let api = ApiConfig.shared
        lines = api.multiRepoList
        if lines.isEmpty, let cur = UserDefaults.standard.string(forKey: HawkConfig.API_URL), !cur.isEmpty {
            lines = [MultiRepoEntry(name: "当前配置", url: cur)]
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        title = "线路"
        view.backgroundColor = UIColor(hex: "0d0d1a")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeTapped))
        navigationController?.navigationBar.tintColor = .orange
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { lines.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let e = lines[indexPath.row]
        let active = ApiConfig.shared.isActiveRepo(e.url)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = (e.name.isEmpty ? ApiConfig.configDisplayName(for: e.url) : e.name) + (active ? " ✓" : "")
        content.secondaryText = e.url
        content.textProperties.font = .systemFont(ofSize: 16, weight: .medium)
        content.textProperties.color = active ? .orange : .white
        content.secondaryTextProperties.font = .systemFont(ofSize: 12)
        content.secondaryTextProperties.color = .gray
        cell.contentConfiguration = content
        cell.backgroundColor = UIColor(hex: "1a1a2e")
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        LogManager.action(String(describing: Self.self), "切换线路: \(lines[indexPath.row].name)")
        ApiConfig.shared.applyRepo(url: lines[indexPath.row].url)
        dismiss(animated: true)
    }
}

extension ConfigManageViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        addTapped()
        return true
    }
}
