import UIKit

/// 首次配置引导页(tvOS):点播 + 直播接口地址、历史填充、加载确认。
/// 成功加载后写入 UserDefaults 并广播 `.configDidReload` —— AppDelegate 监听后切主界面(不 cast delegate)。
final class TVConfigViewController: UIViewController {
    private let vodField = UITextField()
    private let liveField = UITextField()
    private let confirmBtn = UIButton(type: .system)
    private let indicator = UIActivityIndicatorView(style: .large)
    private let historyStack = UIStackView()

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        setupUI()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [vodField] }

    private func setupUI() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let logo = UIImageView(image: UIImage(systemName: "play.tv.fill"))
        logo.tintColor = .orange
        logo.contentMode = .scaleAspectFit
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 110).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 110).isActive = true
        stack.addArrangedSubview(logo)

        let titleLabel = UILabel()
        titleLabel.text = "TVBox"
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.font = .systemFont(ofSize: 52, weight: .heavy)
        stack.addArrangedSubview(titleLabel)

        let subtitle = UILabel()
        subtitle.text = "极致视听 · 简洁至上"
        subtitle.textColor = .gray
        subtitle.textAlignment = .center
        subtitle.font = .systemFont(ofSize: 15)
        stack.addArrangedSubview(subtitle)

        stack.setCustomSpacing(36, after: subtitle)

        let vodLabel = UILabel()
        vodLabel.text = "接口配置"
        vodLabel.textColor = .white
        vodLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        stack.addArrangedSubview(vodLabel)

        let vodBox = makeFieldBox(icon: "link", field: vodField)
        vodField.placeholder = "请输入点播接口地址 (URL)"
        stack.addArrangedSubview(vodBox)

        let liveBox = makeFieldBox(icon: "tv", field: liveField)
        liveField.placeholder = "请输入直播接口地址 (URL，可留空跟随点播)"
        stack.addArrangedSubview(liveBox)

        confirmBtn.setTitle("开启影音之旅", for: .normal)
        confirmBtn.titleLabel?.font = .systemFont(ofSize: 20, weight: .bold)
        confirmBtn.setTitleColor(.white, for: .normal)
        confirmBtn.backgroundColor = .orange
        confirmBtn.layer.cornerRadius = 14
        confirmBtn.addTarget(self, action: #selector(loadConfig), for: .primaryActionTriggered)
        confirmBtn.heightAnchor.constraint(equalToConstant: 60).isActive = true
        stack.addArrangedSubview(confirmBtn)

        stack.setCustomSpacing(28, after: confirmBtn)
        historyStack.axis = .vertical
        historyStack.spacing = 10
        stack.addArrangedSubview(historyStack)
        loadHistory()

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: 860),
        ])

        indicator.tintColor = .white
        indicator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: confirmBtn.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: confirmBtn.centerYAnchor),
        ])
        indicator.isHidden = true
    }

    private func makeFieldBox(icon: String, field: UITextField) -> UIView {
        let box = UIView()
        box.backgroundColor = UIColor(hex: "1a1a2e")
        box.layer.cornerRadius = 16
        box.translatesAutoresizingMaskIntoConstraints = false
        box.heightAnchor.constraint(equalToConstant: 62).isActive = true

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = .orange
        iconView.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(iconView)

        field.textColor = .white
        field.keyboardType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.attributedPlaceholder = NSAttributedString(string: field.placeholder ?? "", attributes: [.foregroundColor: UIColor.gray])
        field.font = .systemFont(ofSize: 18)
        field.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(field)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 18),
            iconView.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            field.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -18),
            field.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func loadHistory() {
        let defaults = UserDefaults.standard
        let history = defaults.stringArray(forKey: "api_history") ?? []
        guard !history.isEmpty else { return }

        let header = UILabel()
        header.text = "最近使用"
        header.textColor = .gray
        header.font = .systemFont(ofSize: 14)
        historyStack.addArrangedSubview(header)

        for url in history.prefix(3) {
            let btn = UIButton(type: .system)
            btn.contentHorizontalAlignment = .leading
            btn.setTitle("🕐 \(url)", for: .normal)
            btn.setTitleColor(.gray, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 16)
            btn.titleLabel?.lineBreakMode = .byTruncatingTail
            btn.addAction(UIAction { [weak self] _ in
                LogManager.action(String(describing: Self.self), "填入历史地址")
                self?.vodField.text = url
            }, for: .primaryActionTriggered)
            historyStack.addArrangedSubview(btn)
        }
    }

    /// 多仓入口首次加载后:列出展开的线路让用户选择,选后 applyRepo(内部广播 configDidReload 进主界面);
    /// 取消则按入口仓直接进。
    private func presentRoutePicker(_ repos: [MultiRepoEntry]) {
        LogManager.action(String(describing: Self.self), "多仓入口,选择线路")
        let alert = UIAlertController(title: "选择线路", message: nil, preferredStyle: .alert)
        for repo in repos {
            let title = repo.name.isEmpty ? repo.url : repo.name
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                LogManager.action(String(describing: Self.self), "应用线路: \(title)")
                ApiConfig.shared.applyRepo(url: repo.url)   // 内部广播 configDidReload
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            NotificationCenter.default.post(name: .configDidReload, object: nil)
        })
        present(alert, animated: true)
    }

    @objc private func loadConfig() {
        LogManager.action(String(describing: Self.self), "保存配置")
        let vodUrl = vodField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !vodUrl.isEmpty else {
            // 静默 return 在电视上等于「按了没反应」,给一句提示
            let hint = UIAlertController(title: "请输入点播接口地址", message: nil, preferredStyle: .alert)
            hint.addAction(UIAlertAction(title: "知道了", style: .default))
            present(hint, animated: true)
            return
        }
        let liveUrl = liveField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        view.endEditing(true)
        confirmBtn.setTitle("正在解析配置...", for: .normal)
        confirmBtn.isEnabled = false
        indicator.isHidden = false; indicator.startAnimating()

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolvedLive = liveUrl.isEmpty ? vodUrl : liveUrl
                try await ApiConfig.shared.loadConfigs(vodApiUrl: vodUrl, liveApiUrl: resolvedLive)

                let defaults = UserDefaults.standard
                defaults.set(vodUrl, forKey: "api_url")
                defaults.set(resolvedLive, forKey: "live_api_url")
                var h = defaults.stringArray(forKey: "api_history") ?? []
                h.removeAll { $0 == vodUrl }; h.insert(vodUrl, at: 0)
                if h.count > 20 { h = Array(h.prefix(20)) }   // 与设置页 / 首页统一上限 20
                defaults.set(h, forKey: "api_history")

                await MainActor.run {
                    // 多仓入口:先让用户选线路再进主界面;单仓直接进
                    let repos = ApiConfig.shared.multiRepoList
                    if repos.count > 1 {
                        self.presentRoutePicker(repos)
                    } else {
                        NotificationCenter.default.post(name: .configDidReload, object: nil)
                    }
                }
            } catch {
                await MainActor.run {
                    self.confirmBtn.setTitle("开启影音之旅", for: .normal)
                    self.confirmBtn.isEnabled = true
                    self.indicator.stopAnimating(); self.indicator.isHidden = true

                    let alert = UIAlertController(title: "配置加载失败", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in self?.loadConfig() })
                    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                    self.present(alert, animated: true)
                }
            }
        }
    }
}
