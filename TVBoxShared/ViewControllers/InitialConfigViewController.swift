import UIKit

// MARK: - 首次配置引导页

final class InitialConfigViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let vodField = UITextField()
    private let liveField = UITextField()
    private let confirmBtn = UIButton(type: .system)
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let historyStack = UIStackView()

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        setupUI()
    }

    private func setupUI() {
        scrollView.frame = view.bounds; view.addSubview(scrollView)

        // Logo
        let logo = UIImageView(image: UIImage(systemName: "play.tv.fill"))
        logo.tintColor = .orange; logo.frame = CGRect(x: (view.bounds.width - 80)/2, y: 80, width: 80, height: 80)
        scrollView.addSubview(logo)

        let titleLabel = UILabel(frame: CGRect(x: 0, y: 170, width: view.bounds.width, height: 50))
        titleLabel.text = "TVBox"; titleLabel.textColor = .white; titleLabel.textAlignment = .center
        titleLabel.font = .systemFont(ofSize: 40, weight: .heavy)
        scrollView.addSubview(titleLabel)

        let subtitle = UILabel(frame: CGRect(x: 0, y: 220, width: view.bounds.width, height: 20))
        subtitle.text = "极致视听 · 简洁至上"; subtitle.textColor = .gray; subtitle.textAlignment = .center
        subtitle.font = .systemFont(ofSize: 13)
        scrollView.addSubview(subtitle)

        // 点播地址
        let vodLabel = UILabel(frame: CGRect(x: 30, y: 280, width: view.bounds.width - 60, height: 20))
        vodLabel.text = "接口配置"; vodLabel.textColor = .white; vodLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        scrollView.addSubview(vodLabel)

        let vodBox = UIView(frame: CGRect(x: 30, y: 308, width: view.bounds.width - 60, height: 50))
        vodBox.backgroundColor = UIColor(hex: "1a1a2e"); vodBox.layer.cornerRadius = 14
        let linkIcon = UIImageView(frame: CGRect(x: 14, y: 14, width: 22, height: 22))
        linkIcon.image = UIImage(systemName: "link"); linkIcon.tintColor = .orange
        vodBox.addSubview(linkIcon)
        vodField.frame = CGRect(x: 44, y: 0, width: vodBox.bounds.width - 56, height: 50)
        vodField.textColor = .white; vodField.placeholder = "请输入点播接口地址 (URL)"
        vodField.keyboardType = .URL; vodField.autocapitalizationType = .none
        vodField.attributedPlaceholder = NSAttributedString(string: "请输入点播接口地址 (URL)", attributes: [.foregroundColor: UIColor.gray])
        vodBox.addSubview(vodField); scrollView.addSubview(vodBox)

        // 直播地址
        let liveBox = UIView(frame: CGRect(x: 30, y: 370, width: view.bounds.width - 60, height: 50))
        liveBox.backgroundColor = UIColor(hex: "1a1a2e"); liveBox.layer.cornerRadius = 14
        let tvIcon = UIImageView(frame: CGRect(x: 14, y: 14, width: 22, height: 22))
        tvIcon.image = UIImage(systemName: "tv"); tvIcon.tintColor = .orange
        liveBox.addSubview(tvIcon)
        liveField.frame = CGRect(x: 44, y: 0, width: liveBox.bounds.width - 56, height: 50)
        liveField.textColor = .white; liveField.placeholder = "请输入直播接口地址 (URL，可留空跟随点播)"
        liveField.keyboardType = .URL; liveField.autocapitalizationType = .none
        liveField.attributedPlaceholder = NSAttributedString(string: "请输入直播接口地址 (URL，可留空跟随点播)", attributes: [.foregroundColor: UIColor.gray])
        liveBox.addSubview(liveField); scrollView.addSubview(liveBox)

        // 确认按钮
        confirmBtn.frame = CGRect(x: 30, y: 450, width: view.bounds.width - 60, height: 52)
        confirmBtn.setTitle("开启影音之旅", for: .normal); confirmBtn.titleLabel?.font = .systemFont(ofSize: 17, weight: .bold)
        confirmBtn.setTitleColor(.white, for: .normal)
        confirmBtn.backgroundColor = UIColor.orange; confirmBtn.layer.cornerRadius = 26
        confirmBtn.addTarget(self, action: #selector(loadConfig), for: .touchUpInside)
        scrollView.addSubview(confirmBtn)

        // 加载指示器
        indicator.tintColor = .white; indicator.center = CGPoint(x: confirmBtn.center.x, y: 455); indicator.isHidden = true
        scrollView.addSubview(indicator)

        // 历史记录
        historyStack.axis = .vertical; historyStack.spacing = 8
        historyStack.frame = CGRect(x: 30, y: 520, width: view.bounds.width - 60, height: 0)
        scrollView.addSubview(historyStack)
        loadHistory()

        scrollView.contentSize = CGSize(width: view.bounds.width, height: 650)
    }

    private func loadHistory() {
        let defaults = UserDefaults.standard
        let history = defaults.stringArray(forKey: "api_history") ?? []
        guard !history.isEmpty else { return }

        let header = UILabel()
        header.text = "最近使用"; header.textColor = .gray; header.font = .systemFont(ofSize: 12)
        historyStack.addArrangedSubview(header)

        for url in history.prefix(3) {
            let btn = UIButton(type: .system)
            btn.contentHorizontalAlignment = .leading
            btn.setTitle("🕐 \(url)", for: .normal)
            btn.setTitleColor(.gray, for: .normal); btn.titleLabel?.font = .systemFont(ofSize: 12)
            btn.titleLabel?.lineBreakMode = .byTruncatingTail
            btn.addAction(UIAction { [weak self] _ in
                LogManager.action(String(describing: Self.self), "填入历史地址")
                self?.vodField.text = url
            }, for: .touchUpInside)
            historyStack.addArrangedSubview(btn)
        }
    }

    @objc private func loadConfig() {
        LogManager.action(String(describing: Self.self), "保存配置")
        let vodUrl = vodField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !vodUrl.isEmpty else { return }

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

                // 保存
                let defaults = UserDefaults.standard
                defaults.set(vodUrl, forKey: "api_url")
                defaults.set(resolvedLive, forKey: "live_api_url")

                // 添加历史
                var h = defaults.stringArray(forKey: "api_history") ?? []
                h.removeAll { $0 == vodUrl }; h.insert(vodUrl, at: 0)
                if h.count > 10 { h = Array(h.prefix(10)) }
                defaults.set(h, forKey: "api_history")

                await MainActor.run {
                    guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
                    appDelegate.showMain()
                    NotificationCenter.default.post(name: .configDidReload, object: nil)
                }
            } catch {
                await MainActor.run {
                    confirmBtn.setTitle("开启影音之旅", for: .normal)
                    confirmBtn.isEnabled = true
                    indicator.stopAnimating(); indicator.isHidden = true

                    let alert = UIAlertController(title: "配置加载失败", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in self?.loadConfig() })
                    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                    present(alert, animated: true)
                }
            }
        }
    }
}
