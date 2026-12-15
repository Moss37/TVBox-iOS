import UIKit

final class SettingsViewController: UIViewController {

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let defaults = UserDefaults.standard
    private var isLoadingConfig = false
    private var hudView: UIView?

    enum Section: Int, CaseIterable {
        case home, api, player, network, history, about
        var title: String { ["首页", "接口", "播放", "网络", "数据", "关于"][rawValue] }
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a"); title = "设置"
        tableView.frame = view.bounds; tableView.backgroundColor = .clear
        tableView.delegate = self; tableView.dataSource = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        view.addSubview(tableView)
    }

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        tableView.reloadData()
    }
}

extension SettingsViewController: UITableViewDelegate, UITableViewDataSource {
    func numberOfSections(in tv: UITableView) -> Int { Section.allCases.count }
    func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? { Section(rawValue: s)?.title }
    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        [3, 5, 4, 1, 4, 4][s]
    }

    func tableView(_ tv: UITableView, cellForRowAt i: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: "c")
        cell.backgroundColor = UIColor(hex: "1a1a2e"); cell.textLabel?.textColor = .white
        cell.detailTextLabel?.textColor = .lightGray; cell.detailTextLabel?.numberOfLines = 1
        let acc = UIImageView(image: UIImage(systemName: "chevron.right")); acc.tintColor = .gray
        cell.accessoryView = acc
        configureCell(cell, for: i)
        return cell
    }

    private func configureCell(_ cell: UITableViewCell, for i: IndexPath) {
        switch (Section(rawValue: i.section)!, i.row) {
        case (.home, 0):
            cell.textLabel?.text = "首页数据源"; cell.detailTextLabel?.text = ApiConfig.shared.homeSourceBean?.name ?? "未配置"
        case (.home, 1):
            cell.textLabel?.text = "首页推荐"; cell.detailTextLabel?.text = enumName(["豆瓣热播", "站点推荐", "观看历史"], key: HawkConfig.HOME_REC, fallback: "豆瓣热播")
        case (.home, 2):
            cell.textLabel?.text = "搜索视图"; cell.detailTextLabel?.text = enumName(["文字列表", "缩略图"], key: HawkConfig.SEARCH_VIEW, fallback: "文字列表")
        case (.api, 0):
            cell.textLabel?.text = "点播接口地址"
            let url = defaults.string(forKey: "api_url") ?? ""
            cell.detailTextLabel?.text = url.isEmpty ? "未配置" : maskURL(url)
        case (.api, 1):
            cell.textLabel?.text = "直播接口地址"
            cell.accessoryView = acc()
            let liveSaved = defaults.string(forKey: "live_api_url")
            let firstLive = ApiConfig.shared.discoveredLiveUrls.first
            let liveUrl: String? = liveSaved ?? firstLive
            cell.detailTextLabel?.text = liveUrl.map { maskURL($0) } ?? "未发现"
            cell.detailTextLabel?.textColor = (liveSaved == nil && liveUrl != nil) ? UIColor.orange : UIColor.lightGray
        case (.api, 2):
            cell.textLabel?.text = "Spider 代理地址"
            cell.accessoryView = acc()
            let spSaved = defaults.string(forKey: "spider_proxy_url")
            let spUrl = spSaved ?? HawkConfig.SPIDER_PROXY_DEFAULT
            cell.detailTextLabel?.text = maskURL(spUrl)
            cell.detailTextLabel?.textColor = (spSaved == nil) ? UIColor.orange : UIColor.lightGray
        case (.api, 3):
            cell.textLabel?.text = "内置 Android 虚拟机"
            cell.accessoryView = acc()
            if LocalSpiderVMManager.currentMode == .embeddedVM {
                cell.detailTextLabel?.text = "已启用 · \(LocalSpiderVMManager.shared.state.displayText)"
                cell.detailTextLabel?.textColor = LocalSpiderVMManager.shared.state.isRunning ? .systemGreen : .orange
            } else {
                cell.detailTextLabel?.text = "远程代理模式"
                cell.detailTextLabel?.textColor = .lightGray
            }
        case (.api, 4):
            cell.textLabel?.text = "阿里云盘 Token"
            let token = defaults.string(forKey: HawkConfig.ALI_TOKEN) ?? ""
            cell.detailTextLabel?.text = token.isEmpty ? "未配置" : "已配置（\(token.count) 位）"
        case (.player, 0):
            cell.textLabel?.text = "点播播放器"
            cell.detailTextLabel?.text = PlayerEngine(rawValue: defaults.integer(forKey: HawkConfig.PLAY_TYPE_VOD))?.title ?? "系统播放器"
        case (.player, 1):
            cell.textLabel?.text = "直播播放器"
            cell.detailTextLabel?.text = PlayerEngine(rawValue: defaults.integer(forKey: HawkConfig.PLAY_TYPE_LIVE))?.title ?? "系统播放器"
        case (.player, 2):
            cell.textLabel?.text = "视频解码"
            cell.detailTextLabel?.text = VideoDecodeMode(rawValue: defaults.integer(forKey: HawkConfig.PLAY_DECODE_MODE))?.title ?? "自动"
        case (.player, 3):
            cell.textLabel?.text = "快进步长"
            let s = defaults.integer(forKey: HawkConfig.PLAY_TIME_STEP)
            cell.detailTextLabel?.text = s > 0 ? "\(s) 秒" : "10 秒"
        case (.history, 0):
            cell.textLabel?.text = "历史保留数量"; cell.detailTextLabel?.text = enumName(["30 条", "50 条", "70 条"], key: "history_num", fallback: "30 条")
        case (.history, 1):
            cell.textLabel?.text = "播放历史"; cell.accessoryView = acc()
        case (.history, 2):
            cell.textLabel?.text = "清空播放历史"; cell.detailTextLabel?.text = ""; cell.accessoryView = nil
        case (.history, 3):
            cell.textLabel?.text = "清除图片缓存"; cell.detailTextLabel?.text = ""
            cell.accessoryView = nil
        case (.network, 0):
            cell.textLabel?.text = "安全 DNS"; cell.detailTextLabel?.text = enumName(["关闭", "腾讯", "阿里", "360"], key: HawkConfig.DOH_URL, fallback: "关闭")
        case (.about, 0): cell.textLabel?.text = "版本"; cell.detailTextLabel?.text = "1.0.0"; cell.accessoryView = nil
        case (.about, 1): cell.textLabel?.text = "数据源数量"; cell.accessoryView = nil
            Task { let n = await ApiConfig.shared.sourceBeanList.count; cell.detailTextLabel?.text = "\(n) 个" }
        case (.about, 2): cell.textLabel?.text = "TVBox-iOS"; cell.detailTextLabel?.text = "UIKit"; cell.accessoryView = nil
        case (.about, 3): cell.textLabel?.text = "查看日志"
        default: break
        }
    }

    private func acc() -> UIImageView { let v = UIImageView(image: UIImage(systemName: "chevron.right")); v.tintColor = .gray; return v }
    private func enumName(_ options: [String], key: String, fallback: String) -> String {
        let value = defaults.integer(forKey: key)
        return options.indices.contains(value) ? options[value] : fallback
    }

    private func maskURL(_ url: String) -> String {
        guard url.count > 30 else { return url }
        return String(url.prefix(15)) + "…" + String(url.suffix(12))
    }

    func tableView(_ tv: UITableView, didSelectRowAt i: IndexPath) {
        tv.deselectRow(at: i, animated: true)
        switch (Section(rawValue: i.section)!, i.row) {
        case (.home, 0): showHomeSourcePicker()
        case (.home, 1): showPicker("首页推荐", opts: ["豆瓣热播", "站点推荐", "观看历史"]) { [weak self] v in self?.setInt(v, key: HawkConfig.HOME_REC); NotificationCenter.default.post(name: .configDidReload, object: nil) }
        case (.home, 2): showPicker("搜索视图", opts: ["文字列表", "缩略图"]) { [weak self] v in self?.setInt(v, key: HawkConfig.SEARCH_VIEW) }
        case (.api, 0): showAPIInput(tag: "点播", key: "api_url", loadAfter: true)
        case (.api, 1): showLiveURLPicker()
        case (.api, 2): showSpiderProxyPicker()
        case (.api, 3): navigationController?.pushViewController(SpiderVMSettingsViewController(), animated: true)
        case (.api, 4): showAliTokenInput()
        case (.player, 0): showPlayerPicker("点播播放器", key: HawkConfig.PLAY_TYPE_VOD)
        case (.player, 1): showPlayerPicker("直播播放器", key: HawkConfig.PLAY_TYPE_LIVE)
        case (.player, 2): showPicker("视频解码", opts: VideoDecodeMode.allCases.map(\.title)) { [weak self] s in self?.setInt(s, key: HawkConfig.PLAY_DECODE_MODE) }
        case (.player, 3): showPicker("快进步长", opts: ["5 秒","10 秒","15 秒","30 秒","60 秒"]) { [weak self] s in
                self?.setInt([5,10,15,30,60][s], key: HawkConfig.PLAY_TIME_STEP)
            }
        case (.network, 0): showPicker("安全 DNS", opts: ["关闭", "腾讯", "阿里", "360"]) { [weak self] v in self?.setInt(v, key: HawkConfig.DOH_URL) }
        case (.history, 0): showPicker("历史保留数量", opts: ["30 条", "50 条", "70 条"]) { [weak self] v in self?.setInt(v, key: "history_num") }
        case (.history, 1): navigationController?.pushViewController(HistoryViewController(), animated: true)
        case (.history, 2):
            LogManager.action(String(describing: Self.self), "清空播放历史")
            Task { await DataStore.shared.clearHistory(); await MainActor.run { self.showToast("已清空播放历史") } }
        case (.history, 3):
            URLCache.shared.removeAllCachedResponses()
            showToast("图片缓存已清除")
        case (.about, 3):
            LogManager.action(String(describing: Self.self), "打开日志查看器")
            navigationController?.pushViewController(LogViewerViewController(), animated: true)
        default: break
        }
    }

    private func setInt(_ v: Int, key: String) { defaults.set(v, forKey: key); tableView.reloadData() }

    private func showHomeSourcePicker() {
        let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
        guard !sources.isEmpty else { showToast("暂无可用数据源\n请先配置点播接口地址"); return }
        let alert = UIAlertController(title: "首页数据源", message: nil, preferredStyle: .actionSheet)
        let current = ApiConfig.shared.homeSourceBean?.key
        for source in sources {
            let action = UIAlertAction(title: source.name + (source.key == current ? " ✓" : ""), style: .default) { [weak self] _ in
                LogManager.action(String(describing: Self.self), "切换首页数据源: \(source.name)")
                ApiConfig.shared.setHomeSource(source)
                NotificationCenter.default.post(name: .configDidReload, object: nil)
                self?.tableView.reloadData()
            }
            if source.key == current { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView; popover.sourceRect = CGRect(x: tableView.bounds.midX, y: tableView.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    // MARK: - API Input (核心修复)

    private func showAPIInput(tag: String, key: String, loadAfter: Bool) {
        let alert = UIAlertController(title: "配置\(tag)接口地址", message: nil, preferredStyle: .alert)
        // 预填默认值
        let saved = defaults.string(forKey: key)
        let prefill: String = {
            if let s = saved, !s.isEmpty { return s }
            switch key {
            case "live_api_url":
                return ApiConfig.shared.discoveredLiveUrls.first ?? ""
            case "spider_proxy_url": return HawkConfig.SPIDER_PROXY_DEFAULT
            default: return ""
            }
        }()
        alert.addTextField { tf in
            tf.text = prefill
            tf.placeholder = "请输入\(tag)地址"
            tf.keyboardType = .URL; tf.autocapitalizationType = .none
            tf.clearButtonMode = .whileEditing
        }

        // 粘贴按钮
        alert.addAction(UIAlertAction(title: "粘贴", style: .default) { _ in
            if let text = UIPasteboard.general.string {
                alert.textFields?.first?.text = text
            }
        })

        // 确认按钮 — 带加载反馈
        let confirmAction = UIAlertAction(title: "确认", style: .default) { [weak self, weak alert] _ in
            guard let self, let alert else { return }
            guard let url = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return }

            // 保存 URL
            self.defaults.set(url, forKey: key)
            LogManager.action(String(describing: Self.self), "保存\(tag)接口地址")
            self.tableView.reloadData()

            guard loadAfter else { return }

            // ---- 加载配置（带完整反馈） ----
            self.isLoadingConfig = true
            self.showLoadingHUD("正在解析配置...")

            Task { [weak self] in
                guard let self else { return }
                do {
                    let liveUrl = self.defaults.string(forKey: "live_api_url") ?? ""
                    let resolvedLive = liveUrl.isEmpty ? url : liveUrl
                    try await ApiConfig.shared.loadConfigs(vodApiUrl: url, liveApiUrl: resolvedLive)

                    let siteCount = await ApiConfig.shared.sourceBeanList.count
                    let liveCount = await ApiConfig.shared.liveChannelGroupList.count
                    await MainActor.run {
                        self.hideLoadingHUD()
                        self.tableView.reloadData()
                        NotificationCenter.default.post(name: .configDidReload, object: nil)
                        self.showToast("✅ 配置加载成功\n\(siteCount) 个视频源, \(liveCount) 个直播分组")
                    }
                } catch {
                    await MainActor.run {
                        self.hideLoadingHUD()
                        let errAlert = UIAlertController(title: "配置加载失败", message: error.localizedDescription, preferredStyle: .alert)
                        errAlert.addAction(UIAlertAction(title: "重试", style: .default) { _ in self.showAPIInput(tag: tag, key: key, loadAfter: loadAfter) })
                        errAlert.addAction(UIAlertAction(title: "取消", style: .cancel))
                        self.present(errAlert, animated: true)
                    }
                }
            }
        }
        alert.addAction(confirmAction)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - URL List Pickers (Live / Spider Proxy)

    private func showURLListPicker(title: String, key: String, discovered: [String], defaultVal: String = "") {
        let alert = UIAlertController(title: "选择\(title)地址", message: nil, preferredStyle: .actionSheet)

        // Resolve current value: saved > first discovered > default
        let saved = defaults.string(forKey: key)
        let current = saved ?? discovered.first ?? defaultVal
        let urls = discovered.filter { !$0.isEmpty }

        // Discovered URLs
        for url in urls {
            let isSelected = url == current
            let mark = isSelected ? " ✓" : ""
            let title = "\(url.truncated(60))\(mark)"
            let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.defaults.set(url, forKey: key)
                self?.tableView.reloadData()
            }
            if isSelected {
                action.setValue(UIColor.orange, forKey: "titleTextColor")
            }
            alert.addAction(action)
        }

        // Current saved if not in discovered
        if let saved, !saved.isEmpty, !urls.contains(saved) {
            let title = "当前: \(saved.truncated(60)) ✓"
            let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.showAPIInput(tag: title, key: key, loadAfter: false)
            }
            action.setValue(UIColor.orange, forKey: "titleTextColor")
            alert.addAction(action)
        }

        alert.addAction(UIAlertAction(title: "✏️ 自定义输入...", style: .default) { [weak self] _ in
            self?.showAPIInput(tag: title, key: key, loadAfter: false)
        })
        alert.addAction(UIAlertAction(title: "📋 粘贴剪贴板", style: .default) { [weak self] _ in
            guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            self?.defaults.set(text, forKey: key)
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func showLiveURLPicker() {
        let discovered = ApiConfig.shared.discoveredLiveUrls
        if discovered.isEmpty {
            showAPIInput(tag: "直播", key: "live_api_url", loadAfter: false)
        } else {
            showURLListPicker(title: "直播接口", key: "live_api_url", discovered: discovered)
        }
    }

    private func showSpiderProxyPicker() {
        showURLListPicker(title: "Spider 代理", key: "spider_proxy_url", discovered: [HawkConfig.SPIDER_PROXY_DEFAULT])
    }

    private func showAliTokenInput() {
        let alert = UIAlertController(title: "配置阿里云盘 Token", message: "Token 仅保存在本机代理目录，不会显示完整内容。", preferredStyle: .alert)
        alert.addTextField { field in
            field.text = self.defaults.string(forKey: HawkConfig.ALI_TOKEN) ?? ""
            field.placeholder = "粘贴 Token"
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "粘贴", style: .default) { _ in
            alert.textFields?.first?.text = UIPasteboard.general.string ?? ""
        })
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self else { return }
            let token = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.defaults.set(token, forKey: HawkConfig.ALI_TOKEN)
            LogManager.action(String(describing: Self.self), "保存阿里云盘 Token: \(token.count) 位")
            self.tableView.reloadData()
            self.syncAliToken(token)
        })
        alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
            self?.defaults.removeObject(forKey: HawkConfig.ALI_TOKEN)
            self?.tableView.reloadData(); self?.syncAliToken("")
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func syncAliToken(_ token: String) {
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        guard let url = URL(string: base + "/api/token") else { return }
        var request = URLRequest(url: url); request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        URLSession.shared.dataTask(with: request).resume()
    }

    // MARK: - Picker

    private func showPicker(_ title: String, opts: [String], selected: @escaping (Int) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (i, o) in opts.enumerated() {
            alert.addAction(UIAlertAction(title: o, style: .default) { _ in selected(i) })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView
            popover.sourceRect = CGRect(x: tableView.bounds.midX, y: tableView.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    private func showPlayerPicker(_ title: String, key: String) {
        let engines = PlayerEngine.available
        let currentValue = defaults.integer(forKey: key)
        let currentEngine = PlayerEngine(rawValue: currentValue) ?? .system
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)

        for engine in engines {
            let isSelected = engine == currentEngine
            let actionTitle = isSelected ? "\(engine.title) ✓" : engine.title
            let action = UIAlertAction(title: actionTitle, style: .default) { [weak self] _ in
                self?.setInt(engine.rawValue, key: key)
            }
            if isSelected {
                action.setValue(UIColor.orange, forKey: "titleTextColor")
            }
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - HUD

    private func showLoadingHUD(_ msg: String) {
        let h = UIView(frame: CGRect(x: 0, y: 0, width: 220, height: 90))
        h.backgroundColor = UIColor.black.withAlphaComponent(0.85); h.layer.cornerRadius = 14
        h.center = view.center; h.alpha = 0
        let spinner = UIActivityIndicatorView(style: .large); spinner.tintColor = .white
        spinner.center = CGPoint(x: 110, y: 30); spinner.startAnimating(); h.addSubview(spinner)
        let lbl = UILabel(frame: CGRect(x: 10, y: 60, width: 200, height: 24))
        lbl.text = msg; lbl.textColor = .white; lbl.font = .systemFont(ofSize: 14); lbl.textAlignment = .center
        h.addSubview(lbl)
        view.addSubview(h); hudView = h
        UIView.animate(withDuration: 0.2) { h.alpha = 1 }
    }

    private func hideLoadingHUD() {
        guard let h = hudView else { return }
        UIView.animate(withDuration: 0.2, animations: { h.alpha = 0 }) { _ in
            h.removeFromSuperview(); self.hudView = nil
        }
    }

    private func showToast(_ msg: String) {
        let lbl = UILabel()
        lbl.text = msg; lbl.textColor = .white; lbl.font = .systemFont(ofSize: 14); lbl.textAlignment = .center
        lbl.numberOfLines = 0
        lbl.frame = CGRect(x: 30, y: view.bounds.midY - 40, width: view.bounds.width - 60, height: 80)
        lbl.backgroundColor = UIColor.black.withAlphaComponent(0.85); lbl.layer.cornerRadius = 12; lbl.clipsToBounds = true
        lbl.alpha = 0
        view.addSubview(lbl)
        UIView.animate(withDuration: 0.3, animations: { lbl.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.3, delay: 2.0) { lbl.alpha = 0 } completion: { _ in lbl.removeFromSuperview() }
        }
    }
}
