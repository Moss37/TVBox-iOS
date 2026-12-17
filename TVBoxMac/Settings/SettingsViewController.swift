import AppKit

/// 设置页 —— 严格对齐安卓 TVBoxOS 的设置「瀑布流」:纯卡片平铺、无标题
/// (无页面标题、无分组小标题;顶部仅保留返回条)。
///
/// 与安卓 `fragment_model.xml` 一致的行分组(每行按权重把卡片铺满整行宽):
///   整行一张(首页数据源)→ 3.08:1(配置地址/配置历史)→ 2 列 → 4 列 → 2 列 → 2 列 → 4 列。
/// 每张卡片 = 圆角卡片(左:项名,右:当前值 + "›"),点击弹出对应编辑弹窗。
///
/// 引擎列表 = PlayerEngine.available.filter { $0 != .ijk }(macOS 无 IJK)。
/// 安全DNS(DOH_URL)与安卓一致:仅存储+展示所选项,Apple 端未把 DoH 实际接入 URLSession。
final class SettingsViewController: NSViewController {

    /// 历史保留条数键(安卓 HawkConfig.HISTORY_NUM = "history_num");
    /// 不改 TVBoxCore 共享层,本地常量即可(仅 Mac/iPad 端使用)。
    private static let historyNumKey = "history_num"

    // MARK: - 卡片模型

    private struct SettingCard {
        enum Action {
            case string(key: String)
            case enumKey(key: String, options: [(title: String, raw: Int)], reloadHome: Bool)
            case homeSource
            case liveSource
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

    // MARK: - 视图

    private let scrollView = NSScrollView()
    private let flowView = SettingsCardFlowView()
    private var rows: [SettingRow] = []
    private var logPanel: NSPanel?

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(hex: "0F1115").cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        flowView.autoresizingMask = []
        scrollView.documentView = flowView
        view.addSubview(scrollView)
        rebuild()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        scrollView.frame = view.bounds
        let clipW = scrollView.contentSize.width
        if clipW > 0 {
            flowView.frame = NSRect(x: 0, y: 0, width: clipW, height: max(flowView.frame.height, 1))
        }
        flowView.needsLayout = true
    }

    // MARK: - 构建

    private func rebuild() {
        rows = buildRows()
        let cards = rows.map { $0.cards.map(makeCard) }
        let weights = rows.map { $0.weights }
        flowView.setCards(cards, weights: weights, cardHeight: 56, spacing: 10, padding: 18)
    }

    /// 重新读取各卡片当前值(编辑后调用,等价于安卓 setText 刷新)。
    private func refresh() {
        for row in flowView.cardRows { for card in row { card.refresh() } }
    }

    private func makeCard(_ card: SettingCard) -> SettingsCardView {
        let view = SettingsCardView()
        view.set(title: card.label, value: card.value, destructive: card.destructive)
        switch card.action {
        case .string(let key):
            view.onClick = { [weak self] in self?.editString(key: key, label: card.label) }
        case .enumKey(let key, let options, let reloadHome):
            view.onClick = { [weak self] in self?.editEnum(key: key, label: card.label, options: options, reloadHome: reloadHome) }
        case .homeSource:
            view.onClick = { [weak self] in self?.editHomeSource() }
        case .liveSource:
            view.onClick = { [weak self] in self?.editLiveSource() }
        case .apiHistory:
            view.onClick = { [weak self] in self?.showApiHistory() }
        case .run(let fn):
            view.onClick = fn
        case .about:
            view.onClick = { [weak self] in self?.showAbout() }
        }
        return view
    }

    private func buildRows() -> [SettingRow] {
        let defaults = UserDefaults.standard

        let engineOptions: [(title: String, raw: Int)] =
            PlayerEngine.available.filter { $0 != .ijk }.map { (title: $0.title, raw: $0.rawValue) }
        let decodeOptions: [(title: String, raw: Int)] =
            VideoDecodeMode.allCases.map { (title: $0.title, raw: $0.rawValue) }
        let stepOptions: [(title: String, raw: Int)] =
            [5, 10, 15, 30, 60].map { (title: "\($0) 秒", raw: $0) }
        // 与安卓取值一一对应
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
                            action: .liveSource, destructive: false),
                SettingCard(label: "Spider 代理地址",
                            value: { strValue(HawkConfig.SPIDER_PROXY_URL, fallback: HawkConfig.SPIDER_PROXY_DEFAULT) },
                            action: .string(key: HawkConfig.SPIDER_PROXY_URL), destructive: false),
            ]),
            SettingRow(weights: [1, 1, 1, 1], cards: [
                SettingCard(label: "首页推荐",
                            value: { enumValue(homeRecOptions, HawkConfig.HOME_REC, fallback: "豆瓣热播") },
                            action: .enumKey(key: HawkConfig.HOME_REC, options: homeRecOptions, reloadHome: true), destructive: false),
                SettingCard(label: "搜索展示",
                            value: { enumValue(searchViewOptions, HawkConfig.SEARCH_VIEW, fallback: "文字列表") },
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
                            action: .enumKey(key: HawkConfig.SEARCH_CONCURRENCY,
                                             options: [(title: "自动 (默认 \(SourceService.defaultSearchConcurrency))", raw: 0),
                                                       (title: "4 并发", raw: 4), (title: "8 并发", raw: 8),
                                                       (title: "10 并发", raw: 10), (title: "12 并发", raw: 12),
                                                       (title: "16 并发", raw: 16), (title: "20 并发", raw: 20)],
                                             reloadHome: false), destructive: false),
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
                            action: .run { [weak self] in self?.showLogViewer() }, destructive: false),
            ]),
        ]
    }

    // MARK: - 当前值

    private static func apiHistorySummary() -> String {
        let h = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        return h.isEmpty ? "无" : "\(h.count) 条"
    }

    private static func liveUrlValue() -> String {
        // 显式记住的直播源优先;否则当前配置 lives 第一条(配置加载时 reconcile 已写入);配置未加载/无 lives → 跟随点播
        if let s = UserDefaults.standard.string(forKey: "live_api_url"), !s.isEmpty { return s }
        return ApiConfig.shared.liveSourceOptions.first?.url ?? "跟随点播"
    }

    private static func stepSeconds() -> Int {
        let s = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TIME_STEP)
        return s > 0 ? s : 10
    }

    private static func searchConcurrencyValue() -> String {
        let saved = UserDefaults.standard.integer(forKey: HawkConfig.SEARCH_CONCURRENCY)
        return saved > 0 ? "\(SourceService.effectiveSearchConcurrency) 并发" : "默认(\(SourceService.defaultSearchConcurrency))"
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

    private static func engineName(_ key: String) -> String {
        let raw = UserDefaults.standard.integer(forKey: key)
        return PlayerEngine(rawValue: raw)?.title ?? "系统播放器"
    }

    private static func decodeName() -> String {
        let raw = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_DECODE_MODE)
        return VideoDecodeMode(rawValue: raw)?.title ?? "自动"
    }

    private static func aliTokenValue() -> String {
        let t = UserDefaults.standard.string(forKey: HawkConfig.ALI_TOKEN) ?? ""
        return t.isEmpty ? "未配置" : "已配置(\(t.count) 位)"
    }

    // MARK: - 编辑弹窗

    private func editString(key: String, label: String) {
        let defaults = UserDefaults.standard
        let alert = NSAlert()
        alert.messageText = label
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 440, height: 26))
        let prefill: String = {
            if let s = defaults.string(forKey: key), !s.isEmpty { return s }
            if key == "live_api_url" { return ApiConfig.shared.liveSourceOptions.first?.url ?? "" }
            if key == HawkConfig.SPIDER_PROXY_URL { return HawkConfig.SPIDER_PROXY_DEFAULT }
            return ""
        }()
        field.stringValue = prefill
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "live_api_url" {
                ApiConfig.shared.setLiveSource(value)   // 直播源:记住 + 绑定当前配置(切配置自动回落)
            } else {
                defaults.set(value, forKey: key)
            }
            if key == HawkConfig.API_URL, !value.isEmpty { recordApiHistory(value) }
            if key == HawkConfig.API_URL || key == "live_api_url" {
                reloadConfigAfterChange(key: key, value: value)
            }
            refresh()
        }
    }

    private func editEnum(key: String, label: String, options: [(title: String, raw: Int)], reloadHome: Bool) {
        let alert = NSAlert()
        alert.messageText = label
        // 当前选中的选项 = 默认按钮(Return 触发)+ 标题加 ✓;而不是无脑默认第一个。
        let current = UserDefaults.standard.integer(forKey: key)
        let currentIdx = options.firstIndex { $0.raw == current } ?? 0
        for (i, (title, _)) in options.enumerated() {
            alert.addButton(withTitle: i == currentIdx ? "\(title) ✓" : title)
        }
        alert.addButton(withTitle: "取消")
        for b in alert.buttons { b.keyEquivalent = "" }           // 清掉首按钮默认的 Return
        alert.buttons[currentIdx].keyEquivalent = "\r"            // 当前项 → Return
        alert.buttons[alert.buttons.count - 1].keyEquivalent = "\u{1b}"   // 取消 → Esc
        let resp = alert.runModal()
        // 按钮从 alertFirstButtonReturn(=1000)起排:点中第 i 个选项 → 1000+i
        let first = NSApplication.ModalResponse.alertFirstButtonReturn
        let idx = Int(resp.rawValue - first.rawValue)
        if idx >= 0, idx < options.count {
            UserDefaults.standard.set(options[idx].raw, forKey: key)
            // 首页推荐变更需重载首页(其余枚举仅存储,读取时生效)
            if reloadHome { NotificationCenter.default.post(name: .configDidReload, object: nil) }
            refresh()
        }
    }

    /// 首页数据源:源列表可能较长,用带下拉框的 NSAlert;选中后 setHomeSource + 通知首页重载。
    private func editHomeSource() {
        LogManager.action(String(describing: Self.self), "切换首页数据源")
        let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
        guard !sources.isEmpty else {
            showMessage("暂无可用数据源\n请先配置点播接口地址")
            return
        }
        let alert = NSAlert()
        alert.messageText = "首页数据源"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 440, height: 26))
        for s in sources { popup.addItem(withTitle: "\(s.name) [\(s.typeDesc)]") }
        let currentKey = ApiConfig.shared.homeSourceBean?.key
        if let idx = sources.firstIndex(where: { $0.key == currentKey }) { popup.selectItem(at: idx) }
        alert.accessoryView = popup
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let sel = popup.indexOfSelectedItem
            if sel >= 0, sel < sources.count {
                ApiConfig.shared.setHomeSource(sources[sel])
                NotificationCenter.default.post(name: .configDidReload, object: nil)
                refresh()
            }
        }
    }

    /// 直播接口地址:下拉列出当前配置的直播源(config.lives 顺序,首条为默认)+ 跟随点播 + 自定义。
    /// 切换后记住并绑定当前配置(切配置自动回落该配置 lives 第一条)。
    private func editLiveSource() {
        LogManager.action(String(describing: Self.self), "切换直播源")
        let defaults = UserDefaults.standard
        let options = ApiConfig.shared.liveSourceOptions
        let current = defaults.string(forKey: "live_api_url") ?? ""
        let alert = NSAlert()
        alert.messageText = "直播接口地址"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 460, height: 26))
        var matched = false
        if let first = options.first {
            let shown = current.isEmpty ? first.url : current   // 当前为空 → 等同配置默认第一条
            for (i, opt) in options.enumerated() {
                popup.addItem(withTitle: opt.name)
                popup.item(at: i)?.toolTip = opt.url
                if opt.url == shown { popup.selectItem(at: i); matched = true }
            }
        }
        let followIdx = popup.itemArray.count
        popup.addItem(withTitle: "跟随点播(使用点播地址)")
        popup.item(at: followIdx)?.tag = -1
        if current.isEmpty { popup.selectItem(at: followIdx); matched = true }
        if !matched {
            popup.addItem(withTitle: "自定义…")
            popup.item(at: popup.itemArray.count - 1)?.tag = -2
            popup.selectItem(at: popup.itemArray.count - 1)
        }
        alert.accessoryView = popup
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let idx = popup.indexOfSelectedItem
            let tag = popup.item(at: idx)?.tag ?? -1
            if tag == -1 {
                ApiConfig.shared.setLiveSource("")
                reloadConfigAfterChange(key: "live_api_url", value: "")
            } else if tag == -2 {
                editString(key: "live_api_url", label: "直播接口地址")   // 自定义:prefill 当前值
            } else if idx >= 0, idx < options.count {
                ApiConfig.shared.setLiveSource(options[idx].url)
                reloadConfigAfterChange(key: "live_api_url", value: options[idx].url)
            }
            refresh()
        }
    }

    /// 配置历史:下拉列出 api_history,选中应用 + 重载配置(安卓 ApiHistoryDialog 等价)。
    private func showApiHistory() {
        LogManager.action(String(describing: Self.self), "应用配置历史")
        let history = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        guard !history.isEmpty else { showMessage("暂无历史配置"); return }
        let alert = NSAlert()
        alert.messageText = "配置历史"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 460, height: 26))
        let current = UserDefaults.standard.string(forKey: HawkConfig.API_URL) ?? ""
        var selected = 0
        for (i, url) in history.enumerated() {
            popup.addItem(withTitle: url)
            if url == current { selected = i }
        }
        popup.selectItem(at: selected)
        alert.accessoryView = popup
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let idx = popup.indexOfSelectedItem
            guard idx >= 0, idx < history.count else { return }
            let url = history[idx]
            UserDefaults.standard.set(url, forKey: HawkConfig.API_URL)
            recordApiHistory(url)
            reloadConfigAfterChange(key: HawkConfig.API_URL, value: url)
            refresh()
        }
    }

    private func recordApiHistory(_ url: String) {
        var h = UserDefaults.standard.stringArray(forKey: "api_history") ?? []
        h.removeAll { $0 == url }
        h.insert(url, at: 0)
        if h.count > 20 { h = Array(h.prefix(20)) }
        UserDefaults.standard.set(h, forKey: "api_history")
    }

    private func reloadConfigAfterChange(key: String, value: String) {
        let defaults = UserDefaults.standard
        let vod = key == HawkConfig.API_URL
            ? value
            : (defaults.string(forKey: HawkConfig.API_URL) ?? "")
        guard !vod.isEmpty else { return }
        (NSApp.delegate as? AppDelegate)?.loadConfigs(vodApiUrl: vod)
    }

    // MARK: - 动作

    private func confirmClearHistory() {
        LogManager.action(String(describing: Self.self), "清空播放历史")
        let alert = NSAlert()
        alert.messageText = "清空播放历史"
        alert.informativeText = "确定清空全部播放历史?"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            Task {
                await DataStore.shared.clearHistory()
                showMessage("已清空播放历史")
            }
        }
    }

    private func clearImageCache() {
        // 只清 URLCache 是不够的:海报走 `TVBoxMac/Support/NSImage+Load` 里的私有 NSCache,
        // 不清它的话已加载过的海报仍从内存直出,用户会以为没生效。
        URLCache.shared.removeAllCachedResponses()
        NSImageView.clearImageCache()
        showMessage("图片缓存已清除")
    }

    private func showAbout() {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        // macOS 只有系统引擎与 VLC(无 IJK),别把不存在的引擎列出来
        let engines = PlayerEngine.available.filter { $0 != .ijk }.map(\.title).joined(separator: " / ")
        // 多行内容放 informativeText:messageText 是加粗标题样式,多行会很难看
        let alert = NSAlert()
        alert.messageText = "关于"
        alert.informativeText = """
        TVBox Mac 版 · 多平台播放器
        版本 \(ver)
        数据源 \(ApiConfig.shared.sourceBeanList.count) 个
        技术栈 AppKit
        播放引擎 \(engines)
        """
        alert.addButton(withTitle: "确定")
        alert.runModal()
    }

    /// 打开日志查看器:NSPanel + NSTextView 显示内存环最近日志 + 打开日志文件夹按钮。
    private func showLogViewer() {
        LogManager.action(String(describing: Self.self), "打开日志查看器")
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                            styleMask: [.titled, .closable, .resizable],
                            backing: .buffered, defer: false)
        panel.title = "日志"
        panel.minSize = NSSize(width: 420, height: 300)
        panel.center()
        let content = panel.contentView!

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 480))
        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.autoresizingMask = [.width]
        let logs = LogManager.currentLogs()
        textView.string = logs.isEmpty ? "暂无日志" : logs.joined(separator: "\n")

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = textView
        content.addSubview(scroll)

        let openButton = NSButton(title: "打开日志文件夹", target: self, action: #selector(openLogsFolder))
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.bezelStyle = .rounded
        content.addSubview(openButton)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: openButton.topAnchor, constant: -10),
            openButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            openButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            openButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])

        logPanel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openLogsFolder() {
        let dir = LogManager.logsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    private func showMessage(_ msg: String) {
        let alert = NSAlert()
        alert.messageText = msg
        alert.runModal()
    }
}

// MARK: - 卡片平铺容器

/// 设置卡片平铺容器(flipped,自上而下)。每行按权重把卡片铺满整行宽,
/// 行高固定、行间留隙 —— 对齐安卓「瀑布流」设置的平铺方式。
final class SettingsCardFlowView: NSView {
    override var isFlipped: Bool { true }

    private(set) var cardRows: [[SettingsCardView]] = []
    private var rowWeights: [[CGFloat]] = []
    private var cardHeight: CGFloat = 56
    private var spacing: CGFloat = 10
    private var padding: CGFloat = 18

    func setCards(_ rows: [[SettingsCardView]], weights: [[CGFloat]],
                  cardHeight: CGFloat, spacing: CGFloat, padding: CGFloat) {
        for row in cardRows { for card in row { card.removeFromSuperview() } }
        cardRows = rows
        rowWeights = weights
        self.cardHeight = cardHeight
        self.spacing = spacing
        self.padding = padding
        for row in rows { for card in row { addSubview(card) } }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        var y = padding
        for (ri, row) in cardRows.enumerated() {
            let ws = rowWeights.indices.contains(ri) ? rowWeights[ri] : Array(repeating: 1, count: row.count)
            let sum = ws.reduce(0, +)
            let inner = max(0, w - padding * 2 - spacing * CGFloat(max(0, row.count - 1)))
            var x = padding
            for (ci, card) in row.enumerated() {
                // 权重数组与卡片数不一致时按 1 兜底,避免越界崩溃(行级同理见上)
                let weight = ws.indices.contains(ci) ? ws[ci] : 1
                let cw = inner * weight / sum
                card.frame = NSRect(x: x, y: y, width: max(cw, 1), height: cardHeight)
                x += cw + spacing
            }
            y += cardHeight + spacing
        }
        let total = y + padding
        if abs(total - frame.height) > 0.5 { frame.size.height = total }
    }
}

// MARK: - 设置卡片

final class SettingsCardView: NSView {
    var onClick: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let chevronLabel = NSTextField(labelWithString: "›")
    private var valueProvider: (() -> String)?
    private var trackingArea: NSTrackingArea?

    private let normalColor = NSColor(hex: "242B44")
    private let hoverColor = NSColor(hex: "2C3452")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = normalColor.cgColor

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        valueLabel.textColor = NSColor(hex: "B9C2D6")
        valueLabel.font = .systemFont(ofSize: 13)
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingMiddle

        chevronLabel.textColor = NSColor(hex: "6E7893")
        chevronLabel.font = .systemFont(ofSize: 17)
        chevronLabel.alignment = .center

        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(chevronLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(title: String, value: @escaping () -> String, destructive: Bool) {
        titleLabel.stringValue = title
        titleLabel.textColor = destructive ? NSColor(hex: "E24A4A") : .white
        valueProvider = value
        valueLabel.stringValue = value()
    }

    func refresh() {
        valueLabel.stringValue = valueProvider?() ?? ""
    }

    override func layout() {
        super.layout()
        let b = bounds
        let midY = (b.height - 18) / 2
        // 标题优先完整显示:宽度 = 实际渲染宽 + 6pt 缓冲,但不超过「给值留最小空间」的上限。
        // (intrinsicContentSize 对中英混排比真实绘制窄,frame 恰好等于它会被 byTruncatingTail 截尾,
        //  实测全宽卡片也截;再用固定 50% 上限会让 4 列窄卡(206pt)截掉「阿里云盘Token」这类长标题。)
        let titleX: CGFloat = 16
        let valueRight = b.width - 38          // 值右缘(chevron 左侧)
        let valueMin: CGFloat = 28             // 值的最小区宽,再窄就由标题让步
        let titleMax = max(0, valueRight - titleX - 10 - valueMin)
        let titleW = min(titleLabel.intrinsicContentSize.width + 6, titleMax)
        titleLabel.frame = NSRect(x: titleX, y: midY, width: max(titleW, 0), height: 18)
        chevronLabel.frame = NSRect(x: b.width - 30, y: midY, width: 14, height: 18)
        let valueW = max(0, valueRight - titleLabel.frame.maxX - 10)
        valueLabel.frame = NSRect(x: valueRight - valueW, y: midY, width: valueW, height: 18)
    }

    // MARK: 交互

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: .zero,
                                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = hoverColor.cgColor
    }
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = normalColor.cgColor
    }
    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
