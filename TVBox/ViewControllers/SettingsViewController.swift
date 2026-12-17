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
    private var tileViews: [TVBoxSettingTileButton] = []
    private var items: [SettingTile] = []
    private var hudView: UIView?
    private var configObserver: NSObjectProtocol?

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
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
        rebuildItems()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - UI 搭建

    private func setupUI() {
        scrollView.backgroundColor = .clear
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        scrollView.addSubview(contentContainer)

        titleLabel.text = "设置"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        view.addSubview(titleLabel)

        TVBoxCloseButtonHelper.style(closeButton)
        closeButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        view.addSubview(closeButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let padX = max(16, max(safe.left, safe.right) + 8)
        let topPad = max(12, safe.top + 8)
        let bottomPad = max(10, safe.bottom + 6)
        let headerH: CGFloat = 44
        let contentW = max(320, view.bounds.width - padX * 2)

        titleLabel.frame = CGRect(x: padX, y: topPad, width: 140, height: headerH)
        closeButton.frame = CGRect(x: view.bounds.width - padX - 44, y: topPad, width: 44, height: 44)
        view.bringSubviewToFront(closeButton)

        let scrollY = topPad + headerH + 4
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
        let savedConcurrency = defaults.integer(forKey: HawkConfig.SEARCH_CONCURRENCY)
        let concurrencyText = savedConcurrency > 0
            ? "\(SourceService.effectiveSearchConcurrency) 并发"
            : "默认(\(SourceService.defaultSearchConcurrency))"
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

            SettingTile(id: "wallpaper_change", title: "换张壁纸", value: "", valueColor: gray, isWide: false),
            SettingTile(id: "wallpaper_reset", title: "重置壁纸", value: "", valueColor: gray, isWide: false),
            SettingTile(id: "dns", title: "安全DNS", value: dnsText, valueColor: gray, isWide: false),
            SettingTile(id: "history_num", title: "历史记录", value: historyKeep, valueColor: gray, isWide: false),

            SettingTile(id: "step", title: "快进步长", value: stepText, valueColor: gray, isWide: false),
            SettingTile(id: "timeout", title: "超时换源", value: timeoutText, valueColor: gray, isWide: false),
            SettingTile(id: "ali_token", title: "阿里云盘", value: aliText, valueColor: aliToken.isEmpty ? gray : UIColor(hex: "4CD964"), isWide: false),
            SettingTile(id: "danmaku", title: "弹幕", value: DanmakuConfig.isEnabled ? "开" : "关", valueColor: DanmakuConfig.isEnabled ? UIColor(hex: "4CD964") : gray, isWide: false),

            SettingTile(id: "clear_history", title: "清空历史", value: "", valueColor: gray, isWide: false),
            SettingTile(id: "clear_cache", title: "清空缓存", value: cacheSize, valueColor: gray, isWide: false),
            SettingTile(id: "clear_pan_cookie", title: "清理网盘Cookie", value: "", valueColor: gray, isWide: false),
            SettingTile(id: "search_concurrency", title: "搜索并发", value: concurrencyText, valueColor: gray, isWide: false),

            SettingTile(id: "logs", title: "运行日志", value: "v\(version)", valueColor: gray, isWide: false),
        ]

        tileViews.forEach { $0.removeFromSuperview() }
        tileViews = items.enumerated().map { idx, tile in
            let btn = TVBoxSettingTileButton(isWide: tile.isWide)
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
            navigationController?.pushViewController(SpiderVMSettingsViewController(), animated: true)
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
        case "wallpaper_change":
            changeWallpaperTapped()
        case "wallpaper_reset":
            WallpaperManager.shared.resetWallpaper()
            LogManager.action(String(describing: Self.self), "重置壁纸")
            showToast("已重置默认壁纸")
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
        case "clear_pan_cookie":
            let dlg = TVBoxConfirmDialog(
                title: "清理网盘 Cookie",
                message: "确认清除夸克、UC 等网盘登录态吗？清除后可在播放时换账号重新扫码授权。",
                confirmTitle: "确认清理",
                isDestructive: true
            ) { [weak self] in
                self?.clearPanCookies()
            }
            present(dlg, animated: false)
        case "danmaku":
            DanmakuConfig.isEnabled.toggle()
            rebuildItems()
            showToast(DanmakuConfig.isEnabled ? "已开启弹幕" : "已关闭弹幕")
        case "search_concurrency":
            showSearchConcurrencyPicker()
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

    private func changeWallpaperTapped() {
        let wpURL = ApiConfig.shared.wallpaper.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wpURL.isEmpty else {
            showToast("当前线路未配置壁纸地址")
            return
        }
        LogManager.action(String(describing: Self.self), "换张壁纸: \(wpURL)")
        showLoadingHUD("正在获取新壁纸…")
        Task {
            do {
                _ = try await WallpaperManager.shared.refreshWallpaper(from: wpURL)
                await MainActor.run { [weak self] in
                    self?.hideLoadingHUD()
                    self?.showToast("壁纸已更新")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.hideLoadingHUD()
                    self?.showToast("壁纸加载失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func clearPanCookies() {
        LogManager.action(String(describing: Self.self), "清理网盘 Cookie")
        // 1. 清除本地所有源的已授权标记，下次进入详情页可重新触发扫码
        SpiderAuthAlert.clearAllAuthorized()
        // 2. 清除本地 HTTP Cookie 存储中的网盘域名 Cookie
        let panDomains = ["quark.cn", "uc.cn", "aliyundrive.com", "alipan.com"]
        if let cookies = HTTPCookieStorage.shared.cookies {
            for c in cookies where panDomains.contains(where: { c.domain.lowercased().contains($0) }) {
                HTTPCookieStorage.shared.deleteCookie(c)
            }
        }
        // 3. 通知内置虚拟机 / 远程 Spider worker 清空内存、SharedPreferences 及 Cloud-drive.txt 中的网盘 Cookie
        let endpoint = "\(LocalSpiderVMManager.effectiveSpiderProxyURL)/api/spider/clearCookies"
        Task {
            _ = try? await NetworkManager.shared.postJSON(endpoint, body: [:], timeout: 8)
            await MainActor.run { [weak self] in
                self?.showToast("已清理网盘 Cookie，播放时可重新扫码")
            }
        }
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

    private func showSearchConcurrencyPicker() {
        let presets = [0, 4, 8, 10, 12, 16, 20]
        var opts = presets.map { v -> String in
            v == 0 ? "自动 (默认 \(SourceService.defaultSearchConcurrency))" : "\(v) 并发"
        }
        opts.append("自定义输入 (1~32)…")
        showPicker("搜索并发数", opts: opts) { [weak self] idx in
            guard let self else { return }
            if idx < presets.count {
                let val = presets[idx]
                if val == 0 {
                    self.defaults.removeObject(forKey: HawkConfig.SEARCH_CONCURRENCY)
                    self.showToast("已恢复默认并发 (\(SourceService.defaultSearchConcurrency))")
                } else {
                    self.defaults.set(val, forKey: HawkConfig.SEARCH_CONCURRENCY)
                    self.showToast("已设置搜索并发数为 \(val)")
                }
                self.rebuildItems()
            } else {
                let cur = self.defaults.integer(forKey: HawkConfig.SEARCH_CONCURRENCY)
                let dlg = TVBoxInputDialog(
                    title: "自定义搜索并发数",
                    placeholder: "输入 1~32 的整数（留空恢复默认）",
                    initialText: cur > 0 ? "\(cur)" : "",
                    showClear: true
                ) { [weak self] text in
                    guard let self else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        self.defaults.removeObject(forKey: HawkConfig.SEARCH_CONCURRENCY)
                        self.showToast("已恢复默认并发 (\(SourceService.defaultSearchConcurrency))")
                        self.rebuildItems()
                        return
                    }
                    guard let n = Int(trimmed), (1...32).contains(n) else {
                        self.showToast("请输入 1~32 之间的整数")
                        return
                    }
                    self.defaults.set(n, forKey: HawkConfig.SEARCH_CONCURRENCY)
                    self.showToast("已设置搜索并发数为 \(n)")
                    self.rebuildItems()
                }
                self.present(dlg, animated: false)
            }
        }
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

