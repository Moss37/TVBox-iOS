import UIKit

/// tvOS 设置页 —— 对齐 iPad PadSettingsViewController / 安卓 TVBoxOS 设置「瀑布流」:
/// 纯卡片平铺、无标题,每行按权重铺满整行宽;卡片可聚焦,点击 push TVOptionPickerViewController
/// 或弹文本 UIAlertController(tvOS 屏上键盘),不再用 action sheet。
final class TVSettingsViewController: UIViewController {

    /// 历史保留条数键(安卓 HawkConfig.HISTORY_NUM = "history_num")。
    private static let historyNumKey = "history_num"

    private let defaults = UserDefaults.standard

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private var cardViews: [TVSettingsCard] = []
    private var rows: [SettingRow] = []
    private var contentHeight: CGFloat = 0
    /// 解析配置时的转圈遮罩(对齐手机端 SettingsViewController / iPad 的 HUD)
    private var hudView: UIView?
    /// 从 `TVOptionPickerViewController` 回调里要弹的窗:那时选择器正在 pop,
    /// 直接 present 会撞上转场,先记下来,等 `viewDidAppear` 再弹。
    private var pendingPresent: (() -> Void)?

    // MARK: - 卡片模型(与 iPad / Mac 一致)

    private struct SettingCard {
        enum Action {
            case string(key: String)
            case enumKey(key: String, options: [(title: String, raw: Int)], reloadHome: Bool)
            case homeSource
            case apiHistory
            case run(() -> Void)
            case about
        }
        let label: String
        let value: () -> String
        let action: Action
        let destructive: Bool
    }
    private struct SettingRow { let weights: [CGFloat]; let cards: [SettingCard] }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0F1115")
        installWallpaperBackground()

        scrollView.backgroundColor = .clear
        scrollView.showsVerticalScrollIndicator = false
        contentView.backgroundColor = .clear
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        rebuild()
    }

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let pending = pendingPresent {
            pendingPresent = nil
            pending()
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        cardViews.first.map { [$0] } ?? [view]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        layoutCards()
        scrollView.contentSize = CGSize(width: scrollView.frame.width, height: contentHeight)
    }

    // MARK: - 构建 / 布局

    private func rebuild() {
        rows = buildRows()
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews = []
        for row in rows {
            for card in row.cards {
                let cv = makeCard(card)
                contentView.addSubview(cv)
                cardViews.append(cv)
            }
        }
        layoutCards()
    }

    private func refresh() {
        for cv in cardViews { cv.refresh() }
    }

    private func layoutCards() {
        let w = scrollView.bounds.width
        guard w > 0 else { return }
        let cardH: CGFloat = 68, gap: CGFloat = 12, pad: CGFloat = 28
        var y = pad
        var idx = 0
        for row in rows {
            let sum = row.weights.reduce(0, +)
            let inner = max(0, w - pad * 2 - gap * CGFloat(max(0, row.cards.count - 1)))
            var x = pad
            for (ci, _) in row.cards.enumerated() {
                guard idx < cardViews.count else { break }
                // 权重数组与卡片数不一致时按 1 兜底,避免越界崩溃
                let weight = row.weights.indices.contains(ci) ? row.weights[ci] : 1
                let cw = inner * weight / sum
                cardViews[idx].frame = CGRect(x: x, y: y, width: max(cw, 1), height: cardH)
                x += cw + gap
                idx += 1
            }
            y += cardH + gap
        }
        contentHeight = y + pad + 80
        contentView.frame = CGRect(x: 0, y: 0, width: w, height: contentHeight)
    }

    private func makeCard(_ card: SettingCard) -> TVSettingsCard {
        let cv = TVSettingsCard()
        cv.set(title: card.label, value: card.value, destructive: card.destructive)
        switch card.action {
        case .string(let key):
            cv.onTap = { [weak self] in self?.handleString(key: key) }
        case .enumKey(let key, let options, let reloadHome):
            cv.onTap = { [weak self] in self?.handleEnum(key: key, label: card.label, options: options, reloadHome: reloadHome) }
        case .homeSource:
            cv.onTap = { [weak self] in self?.showHomeSourcePicker() }
        case .apiHistory:
            cv.onTap = { [weak self] in self?.showApiHistory() }
        case .run(let fn):
            cv.onTap = fn
        case .about:
            cv.onTap = { [weak self] in self?.showAbout() }
        }
        return cv
    }

    private func buildRows() -> [SettingRow] {
        let engineOptions: [(title: String, raw: Int)] =
            PlayerEngine.available.filter { $0 != .ijk }.map { (title: $0.title, raw: $0.rawValue) }
        let decodeOptions: [(title: String, raw: Int)] =
            VideoDecodeMode.allCases.map { (title: $0.title, raw: $0.rawValue) }
        let stepOptions: [(title: String, raw: Int)] =
            [5, 10, 15, 30, 60].map { (title: "\($0) 秒", raw: $0) }
        let homeRecOptions: [(title: String, raw: Int)] =
            [("豆瓣热播", 0), ("站点推荐", 1), ("观看历史", 2)]
        let searchViewOptions: [(title: String, raw: Int)] =
            [("文字列表", 0), ("缩略图", 1)]
        let dohOptions: [(title: String, raw: Int)] =
            [("关闭", 0), ("腾讯", 1), ("阿里", 2), ("360", 3)]
        let historyNumOptions: [(title: String, raw: Int)] =
            [("30 条", 0), ("50 条", 1), ("70 条", 2)]

        func enumValue(_ options: [(title: String, raw: Int)], _ key: String, fallback: String) -> String {
            let raw = defaults.integer(forKey: key)
            return options.first { $0.raw == raw }?.title ?? fallback
        }
        func strValue(_ key: String, fallback: String = "未配置") -> String {
            let s = defaults.string(forKey: key) ?? ""
            return s.isEmpty ? fallback : s
        }

        return [
            SettingRow(weights: [1], cards: [
                SettingCard(label: "首页数据源",
                            value: { ApiConfig.shared.homeSourceBean?.name ?? "未配置" },
                            action: .homeSource, destructive: false),
            ]),
            SettingRow(weights: [3.08, 1], cards: [
                SettingCard(label: "配置地址",
                            value: { strValue(HawkConfig.API_URL) },
                            action: .string(key: HawkConfig.API_URL), destructive: false),
                SettingCard(label: "配置历史",
                            value: { Self.apiHistorySummary() },
                            action: .apiHistory, destructive: false),
            ]),
            SettingRow(weights: [1, 1], cards: [
                SettingCard(label: "直播接口地址",
                            value: { Self.liveUrlValue() },
                            action: .string(key: HawkConfig.LIVE_API_URL), destructive: false),
                SettingCard(label: "Spider 代理地址",
                            value: { Self.spiderProxyValue() },
                            action: .string(key: HawkConfig.SPIDER_PROXY_URL), destructive: false),
            ]),
            SettingRow(weights: [1, 1, 1, 1], cards: [
                SettingCard(label: "首页推荐",
                            value: { enumValue(homeRecOptions, HawkConfig.HOME_REC, fallback: "豆瓣热播") },
                            action: .enumKey(key: HawkConfig.HOME_REC, options: homeRecOptions, reloadHome: true), destructive: false),
                SettingCard(label: "搜索展示",
                            value: { enumValue(searchViewOptions, HawkConfig.SEARCH_VIEW, fallback: "缩略图") },
                            action: .enumKey(key: HawkConfig.SEARCH_VIEW, options: searchViewOptions, reloadHome: false), destructive: false),
                SettingCard(label: "历史记录",
                            value: { enumValue(historyNumOptions, Self.historyNumKey, fallback: "30 条") },
                            action: .enumKey(key: Self.historyNumKey, options: historyNumOptions, reloadHome: false), destructive: false),
                SettingCard(label: "快进步长",
                            value: { "\(Self.stepSeconds()) 秒" },
                            action: .enumKey(key: HawkConfig.PLAY_TIME_STEP, options: stepOptions, reloadHome: false), destructive: false),
            ]),
            SettingRow(weights: [1, 1], cards: [
                SettingCard(label: "点播播放器",
                            value: { Self.engineName(HawkConfig.PLAY_TYPE_VOD) },
                            action: .enumKey(key: HawkConfig.PLAY_TYPE_VOD, options: engineOptions, reloadHome: false), destructive: false),
                SettingCard(label: "直播播放器",
                            value: { Self.engineName(HawkConfig.PLAY_TYPE_LIVE) },
                            action: .enumKey(key: HawkConfig.PLAY_TYPE_LIVE, options: engineOptions, reloadHome: false), destructive: false),
            ]),
            SettingRow(weights: [1, 1], cards: [
                SettingCard(label: "解码模式",
                            value: { Self.decodeName() },
                            action: .enumKey(key: HawkConfig.PLAY_DECODE_MODE, options: decodeOptions, reloadHome: false), destructive: false),
                SettingCard(label: "安全DNS",
                            value: { enumValue(dohOptions, HawkConfig.DOH_URL, fallback: "关闭") },
                            action: .enumKey(key: HawkConfig.DOH_URL, options: dohOptions, reloadHome: false), destructive: false),
            ]),
            SettingRow(weights: [1, 1, 1, 1], cards: [
                SettingCard(label: "搜索并发",
                            value: { Self.searchConcurrencyValue() },
                            action: .run { [weak self] in self?.showSearchConcurrencyPicker() }, destructive: false),
                SettingCard(label: "换张壁纸",
                            value: { WallpaperManager.shared.hasCustomWallpaper ? "已自定义" : "默认" },
                            action: .run { [weak self] in self?.changeWallpaperTapped() }, destructive: false),
                SettingCard(label: "重置壁纸",
                            value: { "" },
                            action: .run { [weak self] in
                                WallpaperManager.shared.resetWallpaper()
                                self?.refresh()
                            }, destructive: false),
                SettingCard(label: "清理网盘Cookie",
                            value: { "" },
                            action: .run { [weak self] in self?.clearPanCookies() }, destructive: true),
            ]),
            SettingRow(weights: [1, 1, 1, 1, 1], cards: [
                SettingCard(label: "阿里云盘Token",
                            value: { Self.aliTokenValue() },
                            action: .string(key: HawkConfig.ALI_TOKEN), destructive: false),
                SettingCard(label: "清空播放历史",
                            value: { "" },
                            action: .run { [weak self] in self?.confirmClearHistory() }, destructive: true),
                SettingCard(label: "清除图片缓存",
                            value: { "" },
                            action: .run { [weak self] in self?.clearImageCache() }, destructive: false),
                SettingCard(label: "关于",
                            value: { "" },
                            action: .about, destructive: false),
                SettingCard(label: "查看日志",
                            value: { "" },
                            action: .run { [weak self] in
                                LogManager.action(String(describing: Self.self), "打开日志查看器")
                                self?.navigationController?.pushViewController(TVLogViewerViewController(), animated: true)
                            }, destructive: false),
            ]),
        ]
    }

    // MARK: - 当前值

    private static func apiHistorySummary() -> String {
        let h = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        return h.isEmpty ? "无" : "\(h.count) 条"
    }

    private static func liveUrlValue() -> String {
        if let s = UserDefaults.standard.string(forKey: HawkConfig.LIVE_API_URL), !s.isEmpty { return s }
        return ApiConfig.shared.liveSourceOptions.first?.url ?? "跟随点播"
    }

    private static func spiderProxyValue() -> String {
        let s = UserDefaults.standard.string(forKey: HawkConfig.SPIDER_PROXY_URL) ?? ""
        return s.isEmpty ? "局域网默认" : s
    }

    private static func stepSeconds() -> Int {
        let s = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TIME_STEP)
        return s > 0 ? s : 10
    }

    private static func engineName(_ key: String) -> String {
        let raw = UserDefaults.standard.integer(forKey: key)
        guard let e = PlayerEngine(rawValue: raw), e != .ijk else { return "系统播放器" }
        return e.title
    }

    private static func decodeName() -> String {
        let raw = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_DECODE_MODE)
        return VideoDecodeMode(rawValue: raw)?.title ?? "自动"
    }

    private static func aliTokenValue() -> String {
        let t = UserDefaults.standard.string(forKey: HawkConfig.ALI_TOKEN) ?? ""
        return t.isEmpty ? "未配置" : "已配置(\(t.count) 位)"
    }

    private static func searchConcurrencyValue() -> String {
        let saved = UserDefaults.standard.integer(forKey: HawkConfig.SEARCH_CONCURRENCY)
        return saved > 0 ? "\(SourceService.effectiveSearchConcurrency) 并发" : "默认(\(SourceService.defaultSearchConcurrency))"
    }

    private func showSearchConcurrencyPicker() {
        let presets = [0, 4, 8, 10, 12, 16, 20]
        let opts = presets.map { v -> String in
            v == 0 ? "自动 (默认 \(SourceService.defaultSearchConcurrency))" : "\(v) 并发"
        }
        let cur = defaults.integer(forKey: HawkConfig.SEARCH_CONCURRENCY)
        let sel = presets.firstIndex(of: cur) ?? 0
        let picker = TVOptionPickerViewController(title: "搜索并发数", options: opts, selectedIndex: sel) { [weak self] idx in
            guard let self, presets.indices.contains(idx) else { return }
            let val = presets[idx]
            if val == 0 { self.defaults.removeObject(forKey: HawkConfig.SEARCH_CONCURRENCY) }
            else { self.defaults.set(val, forKey: HawkConfig.SEARCH_CONCURRENCY) }
            self.refresh()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func changeWallpaperTapped() {
        let wp = ApiConfig.shared.wallpaper.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wp.isEmpty else { return }
        Task {
            _ = try? await WallpaperManager.shared.refreshWallpaper(from: wp)
            await MainActor.run { self.refresh() }
        }
    }

    private func clearPanCookies() {
        let base = LocalSpiderVMManager.effectiveSpiderProxyURL
        guard let url = URL(string: "\(base)/api/spider/clearCookies") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"drive\":\"\"}".utf8)
        URLSession.shared.dataTask(with: req).resume()
    }

    // MARK: - 分发

    private func handleString(key: String) {
        switch key {
        case HawkConfig.API_URL: showAPIInput(title: "配置点播接口地址", key: key, isLive: false, isToken: false)
        case HawkConfig.LIVE_API_URL: showLiveURLPicker()
        case HawkConfig.SPIDER_PROXY_URL: showAPIInput(title: "Spider 代理地址", key: key, isLive: false, isToken: false)
        case HawkConfig.ALI_TOKEN: showAliTokenActions()
        default: showAPIInput(title: "配置", key: key, isLive: false, isToken: false)
        }
    }

    private func handleEnum(key: String, label: String, options: [(title: String, raw: Int)], reloadHome: Bool) {
        let titles = options.map(\.title)
        let current = defaults.integer(forKey: key)
        let selected = options.firstIndex { $0.raw == current } ?? -1
        let picker = TVOptionPickerViewController(title: label, options: titles, selectedIndex: selected) { [weak self] idx in
            guard let self, options.indices.contains(idx) else { return }
            self.defaults.set(options[idx].raw, forKey: key)
            if reloadHome { NotificationCenter.default.post(name: .configDidReload, object: nil) }
            self.refresh()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    // MARK: - 文本输入(tvOS UIAlertController + 屏上键盘;无 UIPasteboard)

    private func showAPIInput(title: String, key: String, isLive: Bool, isToken: Bool) {
        let alert = UIAlertController(title: title, message: isToken ? "Token 仅保存在本机代理目录,不会显示完整内容。" : nil, preferredStyle: .alert)
        let prefill: String = {
            if let s = defaults.string(forKey: key), !s.isEmpty { return s }
            if isLive { return ApiConfig.shared.liveSourceOptions.first?.url ?? "" }
            if key == HawkConfig.SPIDER_PROXY_URL { return HawkConfig.SPIDER_PROXY_DEFAULT }
            return ""
        }()
        alert.addTextField { tf in
            tf.text = prefill
            tf.placeholder = isToken ? "粘贴 Token" : "请输入地址"
            tf.keyboardType = isToken ? .default : .URL
            tf.autocapitalizationType = .none
            tf.clearButtonMode = .whileEditing
        }
        let confirm = UIAlertAction(title: isToken ? "保存" : "确认", style: .default) { [weak self, weak alert] _ in
            guard let self, let alert else { return }
            let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            LogManager.action(String(describing: Self.self), "保存: \(title)")
            if isLive {
                ApiConfig.shared.setLiveSource(text)
                self.refresh()
            } else if key == HawkConfig.API_URL {
                // 遥控器屏上键盘极易误触「确认」,空地址会把配置清成不可用状态,这里挡掉。
                guard !text.isEmpty else { self.showToast("地址不能为空"); return }
                self.defaults.set(text, forKey: key)
                self.recordApiHistory(text)
                self.refresh()
                // 对齐手机/iPad:保存后立即解析并反馈,不用退回首页才知道成没成。
                self.loadConfig(vodApiUrl: text, retryTitle: title)
            } else {
                self.defaults.set(text, forKey: key)
                if isToken { self.syncAliToken(text) }
                self.refresh()
            }
        }
        alert.addAction(confirm)
        if isToken {
            alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.defaults.removeObject(forKey: HawkConfig.ALI_TOKEN)
                self.refresh(); self.syncAliToken("")
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 保存点播地址后立即解析配置并反馈(HUD → toast / 失败可重试)。
    ///
    /// 成功后 post `.configDidReload`:首页观察者会 `loadSorts()` 并把 `appliedConfigURL`
    /// 标成当前地址,所以返回首页时 `viewWillAppear` 不会再重复加载一遍;
    /// 失败则**不** post,留给首页 `viewWillAppear` 自己再试一次并显示它的失败浮层。
    private func loadConfig(vodApiUrl url: String, retryTitle: String) {
        showLoadingHUD("正在解析配置...")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let live = self.defaults.string(forKey: HawkConfig.LIVE_API_URL) ?? ""
                let resolvedLive = live.isEmpty ? url : live
                try await ApiConfig.shared.loadConfigs(vodApiUrl: url, liveApiUrl: resolvedLive)
                ApiConfig.shared.configDidLoad = true
                let siteCount = ApiConfig.shared.sourceBeanList.count
                let liveCount = ApiConfig.shared.liveChannelGroupList.count
                self.hideLoadingHUD()
                self.refresh()
                NotificationCenter.default.post(name: .configDidReload, object: nil)
                self.showToast("✅ 配置加载成功\n\(siteCount) 个视频源, \(liveCount) 个直播分组")
            } catch {
                self.hideLoadingHUD()
                let errAlert = UIAlertController(title: "配置加载失败",
                                                 message: error.localizedDescription, preferredStyle: .alert)
                errAlert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
                    self?.showAPIInput(title: retryTitle, key: HawkConfig.API_URL, isLive: false, isToken: false)
                })
                errAlert.addAction(UIAlertAction(title: "取消", style: .cancel))
                self.present(errAlert, animated: true)
            }
        }
    }

    /// 直播接口地址:先给配置里发现的直播源列表(带 ✓),再给「跟随点播」和自定义输入。
    /// 电视上手输地址成本极高,能选就别让用户敲(tvOS 无剪贴板,所以没有粘贴入口)。
    private func showLiveURLPicker() {
        let options = ApiConfig.shared.liveSourceOptions
        let current = defaults.string(forKey: HawkConfig.LIVE_API_URL) ?? ""
        // 当前为空 = 跟随点播,等效于配置里的第一条
        let shown = current.isEmpty ? options.first?.url : current
        var titles = options.map { opt -> String in
            opt.url == shown ? "\(opt.name) ✓" : opt.name
        }
        titles.append(current.isEmpty ? "跟随点播(使用点播地址) ✓" : "跟随点播(使用点播地址)")
        titles.append("✏️ 自定义输入…")
        let followIdx = options.count, customIdx = options.count + 1
        let selected = options.firstIndex { $0.url == shown } ?? (current.isEmpty ? followIdx : -1)

        let picker = TVOptionPickerViewController(title: "直播接口地址", options: titles,
                                                 selectedIndex: selected) { [weak self] idx in
            guard let self else { return }
            switch idx {
            case customIdx:
                // 选择器正在 pop,推迟到本页 viewDidAppear 再弹输入框
                self.pendingPresent = { [weak self] in
                    self?.showAPIInput(title: "配置直播接口地址", key: HawkConfig.LIVE_API_URL,
                                       isLive: true, isToken: false)
                }
            case followIdx:
                self.applyLiveSource("")   // 空 = 跟随点播
            default:
                guard options.indices.contains(idx) else { return }
                self.applyLiveSource(options[idx].url)
            }
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func applyLiveSource(_ url: String) {
        ApiConfig.shared.setLiveSource(url)   // 记住 + 绑定当前配置
        refresh()
        // 只保存;返回首页时首页比对 live_api_url 变化再重载配置(对齐 iPad 的既有设计)。
    }

    // MARK: - HUD(与手机端 SettingsViewController 一致,尺寸按 10-foot UI 放大)

    private func showLoadingHUD(_ msg: String) {
        hideLoadingHUD()
        let hud = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 130))
        hud.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        hud.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        hud.layer.cornerRadius = 16
        hud.alpha = 0

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .white
        spinner.center = CGPoint(x: hud.bounds.midX, y: 48)
        spinner.startAnimating()
        hud.addSubview(spinner)

        let label = UILabel(frame: CGRect(x: 12, y: 82, width: hud.bounds.width - 24, height: 30))
        label.text = msg
        label.textColor = .white
        label.font = .systemFont(ofSize: 18)
        label.textAlignment = .center
        hud.addSubview(label)

        view.addSubview(hud)
        hudView = hud
        UIView.animate(withDuration: 0.2) { hud.alpha = 1 }
    }

    private func hideLoadingHUD() {
        guard let hud = hudView else { return }
        hudView = nil
        UIView.animate(withDuration: 0.2, animations: { hud.alpha = 0 }) { _ in hud.removeFromSuperview() }
    }

    private func syncAliToken(_ token: String) {
        let base = defaults.string(forKey: HawkConfig.SPIDER_PROXY_URL) ?? HawkConfig.SPIDER_PROXY_DEFAULT
        guard let url = URL(string: base + "/api/token") else { return }
        var request = URLRequest(url: url); request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        URLSession.shared.dataTask(with: request).resume()
    }

    /// 阿里云盘 Token 动作:扫码登录(tvOS 全屏 QR)/ 输入 Token / 清除。
    private func showAliTokenActions() {
        let alert = UIAlertController(title: "阿里云盘 Token", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "📱 扫码登录", style: .default) { [weak self] _ in
            self?.presentQRLoginOverlay()
        })
        alert.addAction(UIAlertAction(title: "⌨️ 输入 Token", style: .default) { [weak self] _ in
            self?.showAPIInput(title: "配置阿里云盘 Token", key: HawkConfig.ALI_TOKEN, isLive: false, isToken: true)
        })
        let hasToken = (UserDefaults.standard.string(forKey: HawkConfig.ALI_TOKEN) ?? "").isEmpty == false
        if hasToken {
            alert.addAction(UIAlertAction(title: "🗑 清除", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.defaults.removeObject(forKey: HawkConfig.ALI_TOKEN)
                self.refresh(); self.syncAliToken("")
                self.showToast("已清除 Token")
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 全屏扫码登录浮层(tvOS 模态 VC,焦点在关闭按钮)。成功 → 存 token + 同步网关 + 清 spider 缓存。
    private func presentQRLoginOverlay() {
        LogManager.action(String(describing: Self.self), "阿里云盘扫码登录")
        let overlay = TVAliyunQRLoginOverlay()
        overlay.onSuccess = { [weak self] token in
            guard let self else { return }
            LogManager.action(String(describing: Self.self), "阿里云盘扫码登录成功")
            self.defaults.set(token, forKey: HawkConfig.ALI_TOKEN)
            SourceService.syncAliToken(token)
            SourceService.clearSpiderCache()
            self.refresh()
            self.showToast("阿里云盘登录成功")
        }
        overlay.onCancel = { [weak self] in self?.showToast("已取消登录") }
        present(overlay, animated: true)
    }

    // MARK: - 首页数据源 / 配置历史(推 TVOptionPickerViewController)

    private func showHomeSourcePicker() {
        LogManager.action(String(describing: Self.self), "切换首页数据源")
        let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
        guard !sources.isEmpty else {
            showToast("暂无可用数据源\n请先配置点播接口地址"); return
        }
        let titles = sources.map { "\($0.name) [\($0.typeDesc)]" }
        let currentKey = ApiConfig.shared.homeSourceBean?.key
        let selected = sources.firstIndex { $0.key == currentKey } ?? -1
        let picker = TVOptionPickerViewController(title: "首页数据源", options: titles, selectedIndex: selected) { [weak self] idx in
            guard let self, sources.indices.contains(idx) else { return }
            // 与安卓 reHome 一致:只 setHomeSource + 通知首页重载
            ApiConfig.shared.setHomeSource(sources[idx])
            NotificationCenter.default.post(name: .configDidReload, object: nil)
            self.refresh()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func showApiHistory() {
        let history = defaults.stringArray(forKey: "api_history") ?? []
        guard !history.isEmpty else { showToast("暂无历史配置"); return }
        let current = defaults.string(forKey: HawkConfig.API_URL) ?? ""
        let selected = history.firstIndex { $0 == current } ?? -1
        let picker = TVOptionPickerViewController(title: "配置历史", options: history, selectedIndex: selected) { [weak self] idx in
            guard let self, history.indices.contains(idx) else { return }
            self.defaults.set(history[idx], forKey: HawkConfig.API_URL)
            self.recordApiHistory(history[idx])
            self.refresh()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func recordApiHistory(_ url: String) {
        guard !url.isEmpty else { return }
        var h = defaults.stringArray(forKey: "api_history") ?? []
        h.removeAll { $0 == url }
        h.insert(url, at: 0)
        if h.count > 20 { h = Array(h.prefix(20)) }
        defaults.set(h, forKey: "api_history")
    }

    // MARK: - 动作

    private func confirmClearHistory() {
        LogManager.action(String(describing: Self.self), "清空播放历史")
        let alert = UIAlertController(title: "清空播放历史", message: "确定清空全部播放历史?", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            // DataStore 现在是 actor,清空要 await;这里 self 已是弱引用,Task 只在存活时提示
            Task { @MainActor in
                await DataStore.shared.clearHistory()
                self?.showToast("已清空播放历史")
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func clearImageCache() {
        // 只清 URLCache 是不够的:海报走 `TVBoxTV/Views/UIImageView+loadImage` 里的私有 NSCache,
        // 不清它的话已加载过的海报仍从内存直出,用户会以为没生效。
        URLCache.shared.removeAllCachedResponses()
        UIImageView.clearImageCache()
        showToast("图片缓存已清除")
    }

    private func showAbout() {
        let engines = PlayerEngine.available.filter { $0 != .ijk }.map(\.title).joined(separator: " / ")
        let message = """
        TVBox tvOS 版 · 多平台播放器
        版本 1.0.0
        数据源 \(ApiConfig.shared.sourceBeanList.count) 个
        技术栈 UIKit for tvOS
        播放引擎 \(engines)
        """
        let alert = UIAlertController(title: "关于", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - Toast

    private func showToast(_ msg: String) {
        let lbl = UILabel()
        lbl.text = msg; lbl.textColor = .white; lbl.font = .systemFont(ofSize: 16); lbl.textAlignment = .center
        lbl.numberOfLines = 0
        lbl.frame = CGRect(x: 60, y: view.bounds.midY - 40, width: view.bounds.width - 120, height: 80)
        lbl.backgroundColor = UIColor.black.withAlphaComponent(0.85); lbl.layer.cornerRadius = 12; lbl.clipsToBounds = true
        lbl.alpha = 0
        view.addSubview(lbl)
        UIView.animate(withDuration: 0.3, animations: { lbl.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.3, delay: 2.0) { lbl.alpha = 0 } completion: { _ in lbl.removeFromSuperview() }
        }
    }
}
