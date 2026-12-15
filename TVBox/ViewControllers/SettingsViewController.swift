import UIKit

/// 设置页 — 参考影视仓纯黑磁贴网格布局（上 2 行 2 列宽条 + 下 4 行 4 列功能网格），
/// 选项完全贴合 TVBox-iOS 实际功能，每项均具备真实交互逻辑。
final class SettingsViewController: UIViewController {

    private struct SettingTile {
        let id: String
        let title: String
        let value: String
        let valueColor: UIColor
        let isWide: Bool
    }

    private let defaults = UserDefaults.standard
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let scrollView = UIScrollView()
    private let contentContainer = UIView()
    private var tileViews: [SettingTileButton] = []
    private var items: [SettingTile] = []
    private var hudView: UIView?
    private var configObserver: NSObjectProtocol?

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        rebuildItems()
        configObserver = NotificationCenter.default.addObserver(
            forName: .configDidReload, object: nil, queue: .main
        ) { [weak self] _ in
            self?.rebuildItems()
        }
    }

    deinit {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
    }

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.interactivePopGestureRecognizer?.delegate = nil
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        rebuildItems()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - UI 搭建

    private func setupUI() {
        titleLabel.text = "设置"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        view.addSubview(titleLabel)

        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: cfg), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor(hex: "24262B")
        closeButton.layer.cornerRadius = 15
        closeButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        scrollView.backgroundColor = .clear
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        scrollView.addSubview(contentContainer)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let padX = max(14, max(safe.left, safe.right) + 6)
        let topPad = max(8, safe.top + 4)
        let bottomPad = max(10, safe.bottom + 6)
        let headerH: CGFloat = 34
        let contentW = max(320, view.bounds.width - padX * 2)

        titleLabel.frame = CGRect(x: padX, y: topPad, width: 120, height: headerH)
        closeButton.frame = CGRect(x: view.bounds.width - padX - 30, y: topPad + 2, width: 30, height: 30)

        let scrollY = topPad + headerH + 6
        scrollView.frame = CGRect(x: 0, y: scrollY, width: view.bounds.width, height: max(100, view.bounds.height - scrollY))

        let gapX: CGFloat = 6
        let gapY: CGFloat = 6
        let rowH: CGFloat = 38
        var y: CGFloat = 0

        let wideTiles = tileViews.filter { $0.isWide }
        let normalTiles = tileViews.filter { !$0.isWide }

        // 上部宽条区：每行 2 列
        let wideW = floor((contentW - gapX) / 2)
        for (idx, btn) in wideTiles.enumerated() {
            let col = idx % 2
            let row = idx / 2
            let x = padX + CGFloat(col) * (wideW + gapX)
            let by = y + CGFloat(row) * (rowH + gapY)
            btn.frame = CGRect(x: x, y: by, width: col == 1 ? (contentW - wideW - gapX) : wideW, height: rowH)
        }
        let wideRows = (wideTiles.count + 1) / 2
        if wideRows > 0 {
            y += CGFloat(wideRows) * (rowH + gapY) + 4
        }

        // 下部功能网格区：每行 4 列（对齐影视仓 4 列紧凑网格）
        let cols = view.bounds.width >= 560 ? 4 : 2
        let cellW = floor((contentW - gapX * CGFloat(cols - 1)) / CGFloat(cols))
        for (idx, btn) in normalTiles.enumerated() {
            let col = idx % cols
            let row = idx / cols
            let x = padX + CGFloat(col) * (cellW + gapX)
            let by = y + CGFloat(row) * (rowH + gapY)
            let w = (col == cols - 1) ? (contentW - CGFloat(cols - 1) * (cellW + gapX)) : cellW
            btn.frame = CGRect(x: x, y: by, width: w, height: rowH)
        }
        let normalRows = (normalTiles.count + cols - 1) / cols
        if normalRows > 0 {
            y += CGFloat(normalRows) * (rowH + gapY)
        }

        let totalH = max(scrollView.bounds.height, y + bottomPad)
        contentContainer.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: totalH)
        scrollView.contentSize = CGSize(width: view.bounds.width, height: totalH)
    }

    // MARK: - 构建真实设置项

    private func rebuildItems() {
        let gray = UIColor.white.withAlphaComponent(0.75)

        // 1. 配置地址
        let apiUrl = defaults.string(forKey: "api_url") ?? ""
        let configName = apiUrl.isEmpty ? "未配置" : ApiConfig.configDisplayName(for: apiUrl)

        // 2. 线路切换
        let activeRoute: String = {
            if let cur = ApiConfig.shared.multiRepoList.first(where: { ApiConfig.shared.isActiveRepo($0.url) }) {
                return cur.name
            }
            return ApiConfig.shared.homeSourceBean?.name ?? "默认线路"
        }()

        // 3. 内置 Android 虚拟机
        let vmText: String
        let vmColor: UIColor
        if LocalSpiderVMManager.currentMode == .embeddedVM {
            vmText = "已启用 · \(LocalSpiderVMManager.shared.state.displayText)"
            vmColor = LocalSpiderVMManager.shared.state.isRunning ? UIColor(hex: "4CD964") : UIColor(hex: "F5A623")
        } else {
            vmText = "远程代理模式"
            vmColor = gray
        }

        // 4. 直播地址
        let liveSaved = defaults.string(forKey: HawkConfig.LIVE_API_URL) ?? ""
        let liveDisplay: String = {
            if let opt = ApiConfig.shared.liveSourceOptions.first(where: { $0.url == liveSaved }) {
                return opt.name
            }
            if !liveSaved.isEmpty { return maskURL(liveSaved) }
            if let first = ApiConfig.shared.liveSourceOptions.first { return first.name }
            return "未配置"
        }()

        // 5~20 网格功能项
        let homeSource = ApiConfig.shared.homeSourceBean?.name ?? "未配置"
        let homeRec = enumName(["豆瓣热播", "站点推荐", "观看历史"], key: HawkConfig.HOME_REC, fallback: "豆瓣热播")
        let searchView = enumName(["文字列表", "缩略图"], key: HawkConfig.SEARCH_VIEW, fallback: "文字列表")
        let spUrl = defaults.string(forKey: "spider_proxy_url") ?? HawkConfig.SPIDER_PROXY_DEFAULT
        let vodPlayer = shortEngineName(PlayerEngine(rawValue: defaults.integer(forKey: HawkConfig.PLAY_TYPE_VOD)) ?? .system)
        let livePlayer = shortEngineName(PlayerEngine(rawValue: defaults.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)) ?? .system)
        let decodeMode = VideoDecodeMode(rawValue: defaults.integer(forKey: HawkConfig.PLAY_DECODE_MODE))?.title ?? "自动"
        let scaleMode = enumName(["默认", "16:9", "4:3", "填充", "原始", "裁剪"], key: HawkConfig.LIVE_SCALE, fallback: "默认")
        let stepSec = defaults.integer(forKey: HawkConfig.PLAY_TIME_STEP)
        let stepText = "\(stepSec > 0 ? stepSec : 10)秒"
        let timeoutSec = defaults.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil ? 10 : defaults.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        let timeoutText = "\(timeoutSec)s"
        let dnsText = enumName(["关闭", "腾讯", "阿里", "360"], key: HawkConfig.DOH_URL, fallback: "关闭")
        let aliToken = defaults.string(forKey: HawkConfig.ALI_TOKEN) ?? ""
        let aliText = aliToken.isEmpty ? "未配置" : "已配置"
        let historyKeep = enumName(["30条", "50条", "70条"], key: "history_num", fallback: "30条")
        let cacheSize = formatBytes(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"

        items = [
            // 上部 2 行 2 列宽条
            SettingTile(id: "config", title: "配置地址", value: configName, valueColor: gray, isWide: true),
            SettingTile(id: "route", title: "线路切换", value: activeRoute, valueColor: gray, isWide: true),
            SettingTile(id: "vm", title: "内置安卓虚拟机", value: vmText, valueColor: vmColor, isWide: true),
            SettingTile(id: "live_url", title: "直播地址", value: liveDisplay, valueColor: gray, isWide: true),

            // 下部 4 行 4 列功能网格
            SettingTile(id: "home_source", title: "首页数据源", value: homeSource, valueColor: gray, isWide: false),
            SettingTile(id: "home_rec", title: "首页推荐", value: homeRec, valueColor: gray, isWide: false),
            SettingTile(id: "search_view", title: "搜索展示", value: searchView, valueColor: gray, isWide: false),
            SettingTile(id: "spider_proxy", title: "Spider代理", value: maskURL(spUrl, maxLen: 16), valueColor: gray, isWide: false),

            SettingTile(id: "vod_player", title: "点播播放器", value: vodPlayer, valueColor: gray, isWide: false),
            SettingTile(id: "live_player", title: "直播播放器", value: livePlayer, valueColor: gray, isWide: false),
            SettingTile(id: "decode", title: "解码方式", value: decodeMode, valueColor: gray, isWide: false),
            SettingTile(id: "scale", title: "画面缩放", value: scaleMode, valueColor: gray, isWide: false),

            SettingTile(id: "step", title: "快进步长", value: stepText, valueColor: gray, isWide: false),
            SettingTile(id: "timeout", title: "超时换源", value: timeoutText, valueColor: gray, isWide: false),
            SettingTile(id: "dns", title: "安全DNS", value: dnsText, valueColor: gray, isWide: false),
            SettingTile(id: "ali_token", title: "阿里云盘", value: aliText, valueColor: aliToken.isEmpty ? gray : UIColor(hex: "4CD964"), isWide: false),

            SettingTile(id: "history_num", title: "历史记录", value: historyKeep, valueColor: gray, isWide: false),
            SettingTile(id: "clear_history", title: "清空历史", value: "", valueColor: gray, isWide: false),
            SettingTile(id: "clear_cache", title: "清空缓存", value: cacheSize, valueColor: gray, isWide: false),
            SettingTile(id: "logs", title: "运行日志", value: "v\(version)", valueColor: gray, isWide: false),
        ]

        tileViews.forEach { $0.removeFromSuperview() }
        tileViews = items.enumerated().map { idx, tile in
            let btn = SettingTileButton(isWide: tile.isWide)
            btn.configure(title: tile.title, value: tile.value, valueColor: tile.valueColor)
            btn.tag = idx
            btn.addTarget(self, action: #selector(tileTapped(_:)), for: .touchUpInside)
            contentContainer.addSubview(btn)
            return btn
        }
        view.setNeedsLayout()
    }

    // MARK: - 交互分发

    @objc private func backTapped() {
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc private func tileTapped(_ sender: UIButton) {
        guard items.indices.contains(sender.tag) else { return }
        let id = items[sender.tag].id
        switch id {
        case "config":
            present(ConfigManageViewController(), animated: false)
        case "route":
            present(RouteManageViewController(), animated: false)
        case "vm":
            pushWithNavBar(SpiderVMSettingsViewController())
        case "live_url":
            showLiveURLPicker()
        case "home_source":
            showHomeSourcePicker()
        case "home_rec":
            showPicker("首页推荐", opts: ["豆瓣热播", "站点推荐", "观看历史"]) { [weak self] v in
                self?.setInt(v, key: HawkConfig.HOME_REC)
                NotificationCenter.default.post(name: .configDidReload, object: nil)
            }
        case "search_view":
            showPicker("搜索展示", opts: ["文字列表", "缩略图"]) { [weak self] v in
                self?.setInt(v, key: HawkConfig.SEARCH_VIEW)
            }
        case "spider_proxy":
            showSpiderProxyPicker()
        case "vod_player":
            showPlayerPicker("点播播放器", key: HawkConfig.PLAY_TYPE_VOD)
        case "live_player":
            showPlayerPicker("直播播放器", key: HawkConfig.PLAY_TYPE_LIVE)
        case "decode":
            showPicker("解码方式", opts: VideoDecodeMode.allCases.map(\.title)) { [weak self] s in
                self?.setInt(s, key: HawkConfig.PLAY_DECODE_MODE)
                self?.defaults.set(s != VideoDecodeMode.software.rawValue, forKey: "tvbox_live_hw_decode")
            }
        case "scale":
            showPicker("画面缩放", opts: ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]) { [weak self] s in
                self?.setInt(s, key: HawkConfig.LIVE_SCALE)
            }
        case "step":
            showPicker("快进步长", opts: ["5 秒", "10 秒", "15 秒", "30 秒", "60 秒"]) { [weak self] s in
                self?.setInt([5, 10, 15, 30, 60][s], key: HawkConfig.PLAY_TIME_STEP)
            }
        case "timeout":
            let secs = [5, 10, 15, 20, 25, 30, 60]
            showPicker("超时换源", opts: secs.map { "\($0)s" }) { [weak self] s in
                self?.setInt(secs[s], key: HawkConfig.LIVE_CONNECT_TIMEOUT)
            }
        case "dns":
            showPicker("安全 DNS", opts: ["关闭", "腾讯", "阿里", "360"]) { [weak self] v in
                self?.setInt(v, key: HawkConfig.DOH_URL)
            }
        case "ali_token":
            showAliTokenInput()
        case "history_num":
            showPicker("历史保留数量", opts: ["30 条", "50 条", "70 条"]) { [weak self] v in
                self?.setInt(v, key: "history_num")
            }
        case "clear_history":
            let dlg = TVBoxConfirmDialog(
                title: "清空历史记录",
                message: "确认清空所有观看历史吗？此操作不可恢复。",
                confirmTitle: "确认清空",
                isDestructive: true
            ) { [weak self] in
                LogManager.action(String(describing: Self.self), "清空播放历史")
                Task {
                    await DataStore.shared.clearHistory()
                    await MainActor.run { self?.showToast("已清空播放历史") }
                }
            }
            present(dlg, animated: false)
        case "clear_cache":
            URLCache.shared.removeAllCachedResponses()
            rebuildItems()
            showToast("已清空图片与网络缓存")
        case "logs":
            LogManager.action(String(describing: Self.self), "打开日志查看器")
            pushWithNavBar(LogViewerViewController())
        default: break
        }
    }

    private func pushWithNavBar(_ vc: UIViewController) {
        navigationController?.setNavigationBarHidden(false, animated: true)
        navigationController?.pushViewController(vc, animated: true)
    }

    private func setInt(_ v: Int, key: String) {
        defaults.set(v, forKey: key)
        rebuildItems()
    }

    // MARK: - 辅助格式化

    private func enumName(_ options: [String], key: String, fallback: String) -> String {
        let value = defaults.integer(forKey: key)
        return options.indices.contains(value) ? options[value] : fallback
    }

    private func shortEngineName(_ engine: PlayerEngine) -> String {
        switch engine {
        case .system: return "系统"
        case .vlc: return "VLC"
        case .ijk: return "IJK"
        }
    }

    private func maskURL(_ url: String, maxLen: Int = 26) -> String {
        guard url.count > maxLen else { return url }
        let head = max(6, maxLen / 2 - 1)
        let tail = max(5, maxLen - head - 1)
        return String(url.prefix(head)) + "…" + String(url.suffix(tail))
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1fMB", Double(bytes) / 1_048_576) }
        if bytes >= 1024 { return "\(bytes / 1024)KB" }
        return "\(bytes)B"
    }

    // MARK: - 统一影视仓居中白色浮层弹窗

    private func showHomeSourcePicker() {
        let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
        guard !sources.isEmpty else { showToast("暂无可用数据源，请先配置地址"); return }
        let current = ApiConfig.shared.homeSourceBean?.key
        let activeIdx = sources.firstIndex(where: { $0.key == current }) ?? -1
        let dlg = TVBoxOptionDialog(
            title: "首页数据源",
            options: sources.map(\.name),
            selectedIndex: activeIdx
        ) { [weak self] idx in
            let source = sources[idx]
            ApiConfig.shared.setHomeSource(source)
            NotificationCenter.default.post(name: .configDidReload, object: nil)
            self?.rebuildItems()
            self?.showToast("已切换首页源：\(source.name)")
        }
        present(dlg, animated: false)
    }

    private func showLiveURLPicker() {
        let opts = ApiConfig.shared.liveSourceOptions
        let current = defaults.string(forKey: HawkConfig.LIVE_API_URL) ?? ""
        let activeIdx = opts.firstIndex(where: { $0.url == current }) ?? -1
        let dlg = TVBoxOptionDialog(
            title: "直播地址",
            options: opts.isEmpty ? ["暂未发现内置直播源"] : opts.map(\.name),
            selectedIndex: opts.isEmpty ? -1 : activeIdx,
            extraActionTitle: "自定义输入直播地址",
            onExtraAction: { [weak self] in
                self?.showAPIInput(tag: "直播", key: HawkConfig.LIVE_API_URL, isLive: true)
            }
        ) { [weak self] idx in
            guard let self, opts.indices.contains(idx) else { return }
            let opt = opts[idx]
            self.showLoadingHUD("正在加载直播源...")
            Task { @MainActor in
                let ok = await ApiConfig.shared.loadSingleLiveSource(url: opt.url)
                self.hideLoadingHUD()
                self.rebuildItems()
                self.showToast(ok ? "已切换直播源：\(opt.name)" : "直播源加载失败")
            }
        }
        present(dlg, animated: false)
    }

    private func showSpiderProxyPicker() {
        let current = defaults.string(forKey: "spider_proxy_url") ?? HawkConfig.SPIDER_PROXY_DEFAULT
        var list = [HawkConfig.SPIDER_PROXY_DEFAULT]
        if !current.isEmpty && !list.contains(current) { list.insert(current, at: 0) }
        let activeIdx = list.firstIndex(of: current) ?? 0
        let dlg = TVBoxOptionDialog(
            title: "Spider 代理地址",
            options: list,
            selectedIndex: activeIdx,
            extraActionTitle: "自定义输入代理地址",
            onExtraAction: { [weak self] in
                self?.showAPIInput(tag: "Spider 代理", key: "spider_proxy_url", isLive: false)
            }
        ) { [weak self] idx in
            self?.defaults.set(list[idx], forKey: "spider_proxy_url")
            self?.rebuildItems()
            self?.showToast("已更新 Spider 代理地址")
        }
        present(dlg, animated: false)
    }

    private func showAPIInput(tag: String, key: String, isLive: Bool) {
        let dlg = TVBoxInputDialog(
            title: "配置\(tag)地址",
            placeholder: "请输入\(tag) URL 地址",
            initialText: defaults.string(forKey: key) ?? "",
            showClear: false
        ) { [weak self] text in
            guard let self else { return }
            let url = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return }
            self.defaults.set(url, forKey: key)
            self.rebuildItems()
            if isLive {
                self.showLoadingHUD("正在加载直播源...")
                Task { @MainActor in
                    let ok = await ApiConfig.shared.loadSingleLiveSource(url: url)
                    self.hideLoadingHUD()
                    self.rebuildItems()
                    self.showToast(ok ? "直播源加载成功" : "直播源加载失败")
                }
            } else {
                self.showToast("已保存\(tag)地址")
            }
        }
        present(dlg, animated: false)
    }

    private func showAliTokenInput() {
        let dlg = TVBoxInputDialog(
            title: "阿里云盘 Token",
            placeholder: "粘贴 32 位阿里云盘 Refresh Token",
            initialText: defaults.string(forKey: HawkConfig.ALI_TOKEN) ?? "",
            showClear: true
        ) { [weak self] text in
            guard let self else { return }
            let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty {
                self.defaults.removeObject(forKey: HawkConfig.ALI_TOKEN)
                self.showToast("已清除阿里云盘 Token")
            } else {
                self.defaults.set(token, forKey: HawkConfig.ALI_TOKEN)
                self.showToast("已保存阿里云盘 Token")
            }
            self.rebuildItems()
            self.syncAliToken(token)
        }
        present(dlg, animated: false)
    }

    private func syncAliToken(_ token: String) {
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        guard let url = URL(string: base + "/api/token") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        URLSession.shared.dataTask(with: request).resume()
    }

    private func showPicker(_ title: String, opts: [String], selectedIndex: Int = -1, selected: @escaping (Int) -> Void) {
        let currentIdx: Int = {
            if selectedIndex >= 0 { return selectedIndex }
            switch title {
            case "首页推荐": return defaults.integer(forKey: HawkConfig.HOME_REC)
            case "搜索展示": return defaults.integer(forKey: HawkConfig.SEARCH_VIEW)
            case "解码方式": return defaults.integer(forKey: HawkConfig.PLAY_DECODE_MODE)
            case "画面缩放": return defaults.integer(forKey: HawkConfig.LIVE_SCALE)
            case "快进步长":
                let s = defaults.integer(forKey: HawkConfig.PLAY_TIME_STEP)
                return [5, 10, 15, 30, 60].firstIndex(of: s > 0 ? s : 10) ?? 1
            case "超时换源":
                let s = defaults.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil ? 10 : defaults.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
                return [5, 10, 15, 20, 25, 30, 60].firstIndex(of: s) ?? 1
            case "安全 DNS": return defaults.integer(forKey: HawkConfig.DOH_URL)
            case "历史保留数量": return defaults.integer(forKey: "history_num")
            default: return -1
            }
        }()
        let dlg = TVBoxOptionDialog(title: title, options: opts, selectedIndex: currentIdx) { idx in
            selected(idx)
        }
        present(dlg, animated: false)
    }

    private func showPlayerPicker(_ title: String, key: String) {
        let engines = PlayerEngine.available
        let currentEngine = PlayerEngine(rawValue: defaults.integer(forKey: key)) ?? .system
        let activeIdx = engines.firstIndex(of: currentEngine) ?? 0
        let dlg = TVBoxOptionDialog(title: title, options: engines.map(\.title), selectedIndex: activeIdx) { [weak self] idx in
            self?.setInt(engines[idx].rawValue, key: key)
            self?.showToast("\(title)：\(engines[idx].title)")
        }
        present(dlg, animated: false)
    }

    #if DEBUG
    func triggerPreviewTile(id: String) {
        if let idx = items.firstIndex(where: { $0.id == id }), tileViews.indices.contains(idx) {
            tileTapped(tileViews[idx])
        }
    }
    #endif

    // MARK: - HUD & Toast

    private func showLoadingHUD(_ msg: String) {
        hideLoadingHUD()
        let h = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 84))
        h.backgroundColor = UIColor.black.withAlphaComponent(0.88)
        h.layer.cornerRadius = 12
        h.center = view.center
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .white
        spinner.center = CGPoint(x: 100, y: 28)
        spinner.startAnimating()
        h.addSubview(spinner)
        let lbl = UILabel(frame: CGRect(x: 10, y: 52, width: 180, height: 20))
        lbl.text = msg
        lbl.textColor = .white
        lbl.font = .systemFont(ofSize: 13)
        lbl.textAlignment = .center
        h.addSubview(lbl)
        view.addSubview(h)
        hudView = h
    }

    private func hideLoadingHUD() {
        hudView?.removeFromSuperview()
        hudView = nil
    }

    private func showToast(_ msg: String) {
        let lbl = UILabel()
        lbl.text = "  \(msg)  "
        lbl.textColor = .white
        lbl.font = .systemFont(ofSize: 13, weight: .medium)
        lbl.textAlignment = .center
        lbl.backgroundColor = UIColor.black.withAlphaComponent(0.86)
        lbl.layer.cornerRadius = 14
        lbl.layer.borderWidth = 0.6
        lbl.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        lbl.clipsToBounds = true
        lbl.sizeToFit()
        let w = min(view.bounds.width - 60, lbl.bounds.width + 24)
        lbl.frame = CGRect(x: (view.bounds.width - w) / 2, y: view.bounds.height - 60, width: w, height: 32)
        lbl.alpha = 0
        view.addSubview(lbl)
        UIView.animate(withDuration: 0.2) { lbl.alpha = 1 }
        UIView.animate(withDuration: 0.25, delay: 1.8) { lbl.alpha = 0 } completion: { _ in lbl.removeFromSuperview() }
    }
}

// MARK: - 影视仓风格设置磁贴按钮（左标题 + 右取值 + > 箭头）

private final class SettingTileButton: UIButton {
    let isWide: Bool
    private let titleLbl = UILabel()
    private let valueLbl = UILabel()
    private let arrowLbl = UILabel()

    init(isWide: Bool) {
        self.isWide = isWide
        super.init(frame: .zero)
        backgroundColor = UIColor(hex: "17181B")
        layer.cornerRadius = 5
        layer.borderWidth = 0.6
        layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        clipsToBounds = true

        titleLbl.textColor = .white
        titleLbl.font = .systemFont(ofSize: 13, weight: .regular)
        titleLbl.isUserInteractionEnabled = false
        addSubview(titleLbl)

        valueLbl.font = .systemFont(ofSize: 12.5, weight: .regular)
        valueLbl.textAlignment = .right
        valueLbl.lineBreakMode = .byTruncatingTail
        valueLbl.isUserInteractionEnabled = false
        addSubview(valueLbl)

        arrowLbl.text = ">"
        arrowLbl.textColor = UIColor.white.withAlphaComponent(0.55)
        arrowLbl.font = .systemFont(ofSize: 13, weight: .medium)
        arrowLbl.textAlignment = .right
        arrowLbl.isUserInteractionEnabled = false
        addSubview(arrowLbl)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, value: String, valueColor: UIColor) {
        titleLbl.text = title
        valueLbl.text = value
        valueLbl.textColor = valueColor
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? UIColor(hex: "262930") : UIColor(hex: "17181B")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let padX: CGFloat = 10
        let h = bounds.height
        let arrowW: CGFloat = 12
        arrowLbl.frame = CGRect(x: bounds.width - padX - arrowW, y: 0, width: arrowW, height: h)

        let titleSize = titleLbl.sizeThatFits(CGSize(width: bounds.width * 0.55, height: h))
        let titleW = min(bounds.width * 0.55, ceil(titleSize.width) + 2)
        titleLbl.frame = CGRect(x: padX, y: 0, width: titleW, height: h)

        let valX = titleLbl.frame.maxX + 6
        let valW = max(0, arrowLbl.frame.minX - valX - 4)
        valueLbl.frame = CGRect(x: valX, y: 0, width: valW, height: h)
    }
}

// MARK: - 统一影视仓风格居中白色浮层弹窗组件（单选 / 输入 / 确认）

private final class TVBoxOptionDialog: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let dialogTitle: String
    private let options: [String]
    private let selectedIndex: Int
    private let extraActionTitle: String?
    private let onExtraAction: (() -> Void)?
    private let onSelect: (Int) -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let extraButton = UIButton(type: .system)

    init(title: String,
         options: [String],
         selectedIndex: Int,
         extraActionTitle: String? = nil,
         onExtraAction: (() -> Void)? = nil,
         onSelect: @escaping (Int) -> Void) {
        self.dialogTitle = title
        self.options = options
        self.selectedIndex = selectedIndex
        self.extraActionTitle = extraActionTitle
        self.onExtraAction = onExtraAction
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.insetsContentViewsToSafeArea = false
        tableView.rowHeight = 42
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(TVBoxOptionRowCell.self, forCellReuseIdentifier: "opt")
        cardView.addSubview(tableView)

        if let extra = extraActionTitle {
            extraButton.setTitle(extra, for: .normal)
            extraButton.setTitleColor(UIColor(hex: "1890FF"), for: .normal)
            extraButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
            extraButton.layer.cornerRadius = 5
            extraButton.layer.borderWidth = 1
            extraButton.layer.borderColor = UIColor(hex: "1890FF").cgColor
            extraButton.addTarget(self, action: #selector(extraTapped), for: .touchUpInside)
            cardView.addSubview(extraButton)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let pad: CGFloat = 16
        let titleH: CGFloat = 24
        let extraH: CGFloat = extraActionTitle == nil ? 0 : 38
        let extraGap: CGFloat = extraActionTitle == nil ? 0 : 10
        let maxListH = max(120, view.bounds.height - 140 - extraH)
        let listH = min(maxListH, CGFloat(options.count) * 42)
        let cardW = min(380, view.bounds.width - 120)
        let cardH = pad + titleH + 12 + listH + extraGap + extraH + pad
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        titleLabel.frame = CGRect(x: pad, y: pad, width: cardW - pad * 2, height: titleH)
        tableView.frame = CGRect(x: pad, y: titleLabel.frame.maxY + 12, width: cardW - pad * 2, height: listH)
        if extraActionTitle != nil {
            extraButton.frame = CGRect(x: pad, y: tableView.frame.maxY + extraGap, width: cardW - pad * 2, height: extraH)
        }
    }

    @objc private func dismissSelf() { dismiss(animated: false) }

    @objc private func extraTapped() {
        dismiss(animated: false) { [weak self] in self?.onExtraAction?() }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { options.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "opt", for: indexPath) as! TVBoxOptionRowCell
        cell.configure(title: options[indexPath.row], isSelected: indexPath.row == selectedIndex)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        dismiss(animated: false) { [weak self] in self?.onSelect(indexPath.row) }
    }
}

private final class TVBoxOptionRowCell: UITableViewCell {
    private let bgBox = UIView()
    private let titleLabel = UILabel()
    private let checkIcon = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        bgBox.layer.cornerRadius = 5
        bgBox.clipsToBounds = true
        contentView.addSubview(bgBox)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        bgBox.addSubview(titleLabel)

        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        checkIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: cfg)
        checkIcon.tintColor = UIColor(hex: "FF9500")
        bgBox.addSubview(checkIcon)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, isSelected: Bool) {
        titleLabel.text = title
        bgBox.backgroundColor = isSelected ? UIColor(hex: "1890FF") : UIColor(hex: "666A70")
        checkIcon.isHidden = !isSelected
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        bgBox.alpha = highlighted ? 0.72 : 1.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bgBox.frame = contentView.bounds.insetBy(dx: 0, dy: 3)
        let iconSide: CGFloat = 18
        checkIcon.frame = CGRect(x: bgBox.bounds.width - iconSide - 10,
                                 y: (bgBox.bounds.height - iconSide) / 2,
                                 width: iconSide, height: iconSide)
        titleLabel.frame = bgBox.bounds.insetBy(dx: 28, dy: 0)
    }
}

private final class TVBoxInputDialog: UIViewController {
    private let dialogTitle: String
    private let placeholder: String
    private let initialText: String
    private let showClear: Bool
    private let onConfirm: (String) -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let textField = UITextField()
    private let pasteButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)

    init(title: String, placeholder: String, initialText: String, showClear: Bool, onConfirm: @escaping (String) -> Void) {
        self.dialogTitle = title
        self.placeholder = placeholder
        self.initialText = initialText
        self.showClear = showClear
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        textField.text = initialText
        textField.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor(hex: "8E8E93")]
        )
        textField.textColor = UIColor(hex: "222222")
        textField.font = .systemFont(ofSize: 13.5)
        textField.backgroundColor = UIColor(hex: "F2F3F5")
        textField.layer.cornerRadius = 6
        textField.layer.borderWidth = 1
        textField.layer.borderColor = UIColor(hex: "DCDCE0").cgColor
        textField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        textField.leftViewMode = .always
        textField.clearButtonMode = .whileEditing
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        cardView.addSubview(textField)

        styleBtn(pasteButton, title: "粘贴", bg: UIColor(hex: "666A70"))
        pasteButton.addTarget(self, action: #selector(pasteTapped), for: .touchUpInside)
        cardView.addSubview(pasteButton)

        if showClear {
            styleBtn(clearButton, title: "清除", bg: UIColor(hex: "D9534F"))
            clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
            cardView.addSubview(clearButton)
        }

        styleBtn(cancelButton, title: "取消", bg: UIColor(hex: "8E8E93"))
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        cardView.addSubview(cancelButton)

        styleBtn(confirmButton, title: "确定", bg: UIColor(hex: "1890FF"))
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        cardView.addSubview(confirmButton)
    }

    private func styleBtn(_ b: UIButton, title: String, bg: UIColor) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        b.backgroundColor = bg
        b.layer.cornerRadius = 5
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(440, view.bounds.width - 100)
        let cardH: CGFloat = 166
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        let pad: CGFloat = 18
        titleLabel.frame = CGRect(x: pad, y: 16, width: cardW - pad * 2, height: 24)
        textField.frame = CGRect(x: pad, y: 54, width: cardW - pad * 2, height: 40)

        let btns: [UIButton] = showClear ? [pasteButton, clearButton, cancelButton, confirmButton] : [pasteButton, cancelButton, confirmButton]
        let gap: CGFloat = 10
        let btnW = floor((cardW - pad * 2 - gap * CGFloat(btns.count - 1)) / CGFloat(btns.count))
        for (i, b) in btns.enumerated() {
            b.frame = CGRect(x: pad + CGFloat(i) * (btnW + gap), y: 112, width: btnW, height: 36)
        }
    }

    @objc private func pasteTapped() {
        if let s = UIPasteboard.general.string { textField.text = s }
    }

    @objc private func clearTapped() {
        textField.text = ""
        dismiss(animated: false) { [weak self] in self?.onConfirm("") }
    }

    @objc private func confirmTapped() {
        let text = textField.text ?? ""
        dismiss(animated: false) { [weak self] in self?.onConfirm(text) }
    }

    @objc private func dismissSelf() { dismiss(animated: false) }
}

private final class TVBoxConfirmDialog: UIViewController {
    private let dialogTitle: String
    private let message: String
    private let confirmTitle: String
    private let isDestructive: Bool
    private let onConfirm: () -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)

    init(title: String, message: String, confirmTitle: String, isDestructive: Bool, onConfirm: @escaping () -> Void) {
        self.dialogTitle = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.isDestructive = isDestructive
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        messageLabel.text = message
        messageLabel.textColor = UIColor(hex: "555555")
        messageLabel.font = .systemFont(ofSize: 13.5)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        cardView.addSubview(messageLabel)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(.white, for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        cancelButton.backgroundColor = UIColor(hex: "666A70")
        cancelButton.layer.cornerRadius = 5
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        cardView.addSubview(cancelButton)

        confirmButton.setTitle(confirmTitle, for: .normal)
        confirmButton.setTitleColor(.white, for: .normal)
        confirmButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        confirmButton.backgroundColor = isDestructive ? UIColor(hex: "E53935") : UIColor(hex: "1890FF")
        confirmButton.layer.cornerRadius = 5
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        cardView.addSubview(confirmButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(360, view.bounds.width - 120)
        let cardH: CGFloat = 156
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        let pad: CGFloat = 18
        titleLabel.frame = CGRect(x: pad, y: 18, width: cardW - pad * 2, height: 24)
        messageLabel.frame = CGRect(x: pad, y: 50, width: cardW - pad * 2, height: 42)
        let btnW = (cardW - pad * 2 - 12) / 2
        cancelButton.frame = CGRect(x: pad, y: 104, width: btnW, height: 36)
        confirmButton.frame = CGRect(x: cancelButton.frame.maxX + 12, y: 104, width: btnW, height: 36)
    }

    @objc private func confirmTapped() {
        dismiss(animated: false) { [weak self] in self?.onConfirm() }
    }

    @objc private func dismissSelf() { dismiss(animated: false) }
}
