import UIKit

/// iPad 专用设置页 —— 严格对齐安卓 TVBoxOS 的设置「瀑布流」:纯卡片平铺、无标题
/// (无页面标题、无分组小标题;系统导航栏仅保留返回)。
///
/// 行分组与安卓 `fragment_model.xml` 一致(每行按权重把卡片铺满整行宽):
///   整行一张(首页数据源)→ 3.08:1(配置地址/配置历史)→ 2 列 → 4 列 → 2 列 → 2 列 → 2 列 → 4 列。
/// 每张卡片 = 圆角卡片(左:项名,右:当前值 + "›"),点击弹出对应编辑弹窗。
///
/// 仅供 TVBoxPad(iPad)目标使用 —— 手机端(TVBox)仍走共享的 `SettingsViewController`,不受影响。
final class PadSettingsViewController: UIViewController {

    /// 历史保留条数键(安卓 HawkConfig.HISTORY_NUM = "history_num");不改共享层,本地常量即可。
    private static let historyNumKey = "history_num"

    private let defaults = UserDefaults.standard

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private var cardViews: [SettingsCardView] = []
    private var rows: [SettingRow] = []
    private var contentHeight: CGFloat = 0
    /// 解析配置时的转圈遮罩(对齐手机端 SettingsViewController 的 HUD)
    private var hudView: UIView?

    // MARK: - 卡片模型(与 Mac 端一致)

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
        view.backgroundColor = UIColor(hex: "0d0d1a")
        title = ""   // 无标题(对齐安卓设置页无标题栏)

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
        let cardH: CGFloat = 56, gap: CGFloat = 10, pad: CGFloat = 18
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
        contentHeight = y + pad
        contentView.frame = CGRect(x: 0, y: 0, width: w, height: contentHeight)
    }

    private func makeCard(_ card: SettingCard) -> SettingsCardView {
        let cv = SettingsCardView()
        cv.set(title: card.label, value: card.value, destructive: card.destructive)
        switch card.action {
        case .string(let key):
            cv.onTap = { [weak self] in self?.handleString(key: key) }
        case .enumKey(let key, let options, let reloadHome):
            cv.onTap = { [weak self] in self?.handleEnum(key: key, label: card.label, options: options, reloadHome: reloadHome, from: cv) }
        case .homeSource:
            cv.onTap = { [weak self] in self?.showHomeSourcePicker(from: cv) }
        case .apiHistory:
            cv.onTap = { [weak self] in self?.showApiHistory(from: cv) }
        case .run(let fn):
            cv.onTap = fn
        case .about:
            cv.onTap = { [weak self] in self?.showAbout() }
        }
        return cv
    }

    private func buildRows() -> [SettingRow] {
        let engineOptions: [(title: String, raw: Int)] =
            PlayerEngine.available.map { (title: $0.title, raw: $0.rawValue) }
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
                            action: .string(key: "live_api_url"), destructive: false),
                SettingCard(label: "Spider 代理地址",
                            value: { strValue(HawkConfig.SPIDER_PROXY_URL, fallback: HawkConfig.SPIDER_PROXY_DEFAULT) },
                            action: .string(key: HawkConfig.SPIDER_PROXY_URL), destructive: false),
            ]),
            SettingRow(weights: [1], cards: [
                SettingCard(label: "内置 Android 虚拟机",
                            value: {
                                if LocalSpiderVMManager.currentMode == .embeddedVM {
                                    return "已启用 · \(LocalSpiderVMManager.shared.state.displayText)"
                                }
                                return "远程代理模式（点击切换）"
                            },
                            action: .run { [weak self] in
                                self?.navigationController?.pushViewController(SpiderVMSettingsViewController(), animated: true)
                            },
                            destructive: false),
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
            // 「阿里云盘Token」标题长且带当前值,与「播放历史」同排两列,避免挤成 5 列时被截尾。
            SettingRow(weights: [1, 1], cards: [
                SettingCard(label: "阿里云盘Token",
                            value: { Self.aliTokenValue() },
                            action: .string(key: HawkConfig.ALI_TOKEN), destructive: false),
                SettingCard(label: "播放历史",
                            value: { "" },
                            action: .run { [weak self] in
                                LogManager.action(String(describing: Self.self), "打开播放历史")
                                self?.navigationController?.pushViewController(HistoryViewController(), animated: true)
                            }, destructive: false),
            ]),
            SettingRow(weights: [1, 1, 1, 1], cards: [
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
                                self?.navigationController?.pushViewController(LogViewerViewController(), animated: true)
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
        // 显式记住的直播源优先;否则当前配置 lives 第一条(配置加载时 reconcile 已写入);配置未加载/无 lives → 跟随点播
        if let s = UserDefaults.standard.string(forKey: "live_api_url"), !s.isEmpty { return s }
        return ApiConfig.shared.liveSourceOptions.first?.url ?? "跟随点播"
    }

    private static func stepSeconds() -> Int {
        let s = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TIME_STEP)
        return s > 0 ? s : 10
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

    // MARK: - 分发

    private func handleString(key: String) {
        switch key {
        case "live_api_url": showLiveURLPicker()
        case HawkConfig.SPIDER_PROXY_URL: showSpiderProxyPicker()
        case HawkConfig.ALI_TOKEN: showAliTokenInput()
        default: showAPIInput(tag: "点播", key: key, loadAfter: true)   // api_url:保存后立即解析并反馈
        }
    }

    private func handleEnum(key: String, label: String, options: [(title: String, raw: Int)],
                            reloadHome: Bool, from view: UIView?) {
        switch key {
        case HawkConfig.PLAY_TYPE_VOD:
            showPlayerPicker("点播播放器", key: key, from: view)
        case HawkConfig.PLAY_TYPE_LIVE:
            showPlayerPicker("直播播放器", key: key, from: view)
        case HawkConfig.PLAY_TIME_STEP:
            let steps = [5, 10, 15, 30, 60]
            let curIdx = steps.firstIndex(of: defaults.integer(forKey: HawkConfig.PLAY_TIME_STEP)) ?? 1   // 默认 10 秒
            let stepOpts = steps.enumerated().map { "\($1) 秒" + ($0 == curIdx ? " ✓" : "") }
            showPicker("快进步长", opts: stepOpts, from: view) { [weak self] s in
                self?.setInt(steps[s], key: HawkConfig.PLAY_TIME_STEP)
            }
        default:
            showEnumPicker(label, key: key, options: options, reloadHome: reloadHome, from: view)
        }
    }

    private func setInt(_ v: Int, key: String) { defaults.set(v, forKey: key); refresh() }

    // MARK: - 首页数据源

    private func showHomeSourcePicker(from view: UIView?) {
        LogManager.action(String(describing: Self.self), "切换首页数据源")
        let sources = ApiConfig.shared.sourceBeanList.filter { $0.isSupported }
        guard !sources.isEmpty else {
            showToast("暂无可用数据源\n请先配置点播接口地址"); return
        }
        let alert = UIAlertController(title: "首页数据源", message: nil, preferredStyle: .actionSheet)
        let currentKey = ApiConfig.shared.homeSourceBean?.key
        for s in sources {
            let marked = s.key == currentKey ? " ✓" : ""
            let action = UIAlertAction(title: "\(s.name) [\(s.typeDesc)]\(marked)", style: .default) { [weak self] _ in
                // 与安卓 reHome 一致:只 setHomeSource + 通知首页重载
                ApiConfig.shared.setHomeSource(s)
                NotificationCenter.default.post(name: .configDidReload, object: nil)
                self?.refresh()
            }
            if s.key == currentKey { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: view)
    }

    // MARK: - 配置历史

    private func showApiHistory(from view: UIView?) {
        let history = defaults.stringArray(forKey: "api_history") ?? []
        guard !history.isEmpty else { showToast("暂无历史配置"); return }
        let alert = UIAlertController(title: "配置历史", message: nil, preferredStyle: .actionSheet)
        let current = defaults.string(forKey: HawkConfig.API_URL) ?? ""
        for url in history {
            let mark = url == current ? " ✓" : ""
            let action = UIAlertAction(title: "\(url.truncated(60))\(mark)", style: .default) { [weak self] _ in
                guard let self else { return }
                self.defaults.set(url, forKey: HawkConfig.API_URL)
                self.recordApiHistory(url)
                // 仅保存;返回首页时首页检测到 api_url 变化再加载(不在设置页立即加载)。
                self.refresh()
            }
            if url == current { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: view)
    }

    private func recordApiHistory(_ url: String) {
        var h = defaults.stringArray(forKey: "api_history") ?? []
        h.removeAll { $0 == url }
        h.insert(url, at: 0)
        if h.count > 20 { h = Array(h.prefix(20)) }
        defaults.set(h, forKey: "api_history")
    }

    // MARK: - 枚举选择

    private func showEnumPicker(_ title: String, key: String, options: [(title: String, raw: Int)],
                                reloadHome: Bool, from view: UIView?) {
        let current = defaults.integer(forKey: key)
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for opt in options {
            let marked = opt.raw == current ? " ✓" : ""
            let action = UIAlertAction(title: "\(opt.title)\(marked)", style: .default) { [weak self] _ in
                guard let self else { return }
                self.defaults.set(opt.raw, forKey: key)
                if reloadHome { NotificationCenter.default.post(name: .configDidReload, object: nil) }
                self.refresh()
            }
            if opt.raw == current { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: view)
    }

    // MARK: - API Input(沿用手机端已验证实现)

    /// `loadAfter=true`(点播接口地址)—— 对齐手机端:保存后立即解析配置,
    /// 转圈 HUD + 成功 toast(源数量/直播分组数)+ 失败弹窗(可重试)。
    /// 成功后 post `.configDidReload`,首页会据此重载并把 `appliedConfigURL` 标成当前地址,
    /// 所以返回首页时不会再触发一次重复加载;失败则不 post,返回首页时由首页自己再试一次。
    ///
    /// `loadAfter=false`(直播/代理/自定义输入)—— 只保存,返回首页时首页检测到地址变化再重载。
    private func showAPIInput(tag: String, key: String, loadAfter: Bool = false) {
        let alert = UIAlertController(title: "配置\(tag)接口地址", message: nil, preferredStyle: .alert)
        let saved = defaults.string(forKey: key)
        let prefill: String = {
            if let s = saved, !s.isEmpty { return s }
            switch key {
            case "live_api_url": return ApiConfig.shared.liveSourceOptions.first?.url ?? ""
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
        alert.addAction(UIAlertAction(title: "粘贴", style: .default) { _ in
            if let text = UIPasteboard.general.string { alert.textFields?.first?.text = text }
        })
        let confirmAction = UIAlertAction(title: "确认", style: .default) { [weak self, weak alert] _ in
            guard let self, let alert else { return }
            guard let url = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return }
            LogManager.action(String(describing: Self.self), "保存接口地址: \(tag)")
            if key == "live_api_url" {
                ApiConfig.shared.setLiveSource(url)   // 直播源:记住 + 绑定当前配置(切配置自动回落)
            } else {
                self.defaults.set(url, forKey: key)
            }
            if key == HawkConfig.API_URL { self.recordApiHistory(url) }
            self.refresh()
            guard loadAfter else { return }
            self.loadConfig(vodApiUrl: url, retryTag: tag, retryKey: key)
        }
        alert.addAction(confirmAction)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    /// 解析点播配置并给出反馈(HUD → toast / 失败弹窗可重试)。
    private func loadConfig(vodApiUrl url: String, retryTag: String, retryKey: String) {
        showLoadingHUD("正在解析配置...")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let live = self.defaults.string(forKey: "live_api_url") ?? ""
                let resolvedLive = live.isEmpty ? url : live
                try await ApiConfig.shared.loadConfigs(vodApiUrl: url, liveApiUrl: resolvedLive)
                let siteCount = ApiConfig.shared.sourceBeanList.count
                let liveCount = ApiConfig.shared.liveChannelGroupList.count
                self.hideLoadingHUD()
                self.refresh()
                // 首页的 configDidReload 观察者会 loadSorts() 并把 appliedConfigURL 标成当前地址,
                // 所以返回首页时 viewWillAppear 不会再重复加载一遍(失败时不 post,留给首页自己重试)。
                NotificationCenter.default.post(name: .configDidReload, object: nil)
                self.showToast("✅ 配置加载成功\n\(siteCount) 个视频源, \(liveCount) 个直播分组")
            } catch {
                self.hideLoadingHUD()
                let errAlert = UIAlertController(title: "配置加载失败",
                                                 message: error.localizedDescription, preferredStyle: .alert)
                errAlert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
                    self?.showAPIInput(tag: retryTag, key: retryKey, loadAfter: true)
                })
                errAlert.addAction(UIAlertAction(title: "取消", style: .cancel))
                self.present(errAlert, animated: true)
            }
        }
    }

    private func showURLListPicker(title: String, key: String, discovered: [String], defaultVal: String = "") {
        let alert = UIAlertController(title: "选择\(title)地址", message: nil, preferredStyle: .actionSheet)
        let saved = defaults.string(forKey: key)
        let current = saved ?? discovered.first ?? defaultVal
        let urls = discovered.filter { !$0.isEmpty }
        for url in urls {
            let isSelected = url == current
            let mark = isSelected ? " ✓" : ""
            let action = UIAlertAction(title: "\(url.truncated(60))\(mark)", style: .default) { [weak self] _ in
                self?.defaults.set(url, forKey: key)
                self?.refresh()
            }
            if isSelected { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        if let saved, !saved.isEmpty, !urls.contains(saved) {
            let action = UIAlertAction(title: "当前: \(saved.truncated(60)) ✓", style: .default) { [weak self] _ in
                self?.showAPIInput(tag: title, key: key)
            }
            action.setValue(UIColor.orange, forKey: "titleTextColor")
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "✏️ 自定义输入...", style: .default) { [weak self] _ in
            self?.showAPIInput(tag: title, key: key)
        })
        alert.addAction(UIAlertAction(title: "📋 粘贴剪贴板", style: .default) { [weak self] _ in
            guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            self?.defaults.set(text, forKey: key)
            self?.refresh()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: nil)
    }

    /// 直播接口地址:按名字列出当前配置的直播源(config.lives 顺序,首条为默认)+ 跟随点播 + 自定义。
    /// 切换后记住并绑定当前配置(切配置自动回落该配置 lives 第一条);只保存,返回首页时首页重载生效。
    private func showLiveURLPicker() {
        let options = ApiConfig.shared.liveSourceOptions
        let current = defaults.string(forKey: "live_api_url") ?? ""
        let alert = UIAlertController(title: "直播接口地址", message: nil, preferredStyle: .actionSheet)
        let shown = current.isEmpty ? options.first?.url : current   // 当前为空 → 等同配置默认第一条
        for opt in options {
            let isSelected = opt.url == shown
            let mark = isSelected ? " ✓" : ""
            let action = UIAlertAction(title: "\(opt.name)\(mark)", style: .default) { [weak self] _ in
                guard let self else { return }
                self.applyLiveSource(opt.url)
            }
            if isSelected { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        let follow = current.isEmpty ? "跟随点播(使用点播地址) ✓" : "跟随点播(使用点播地址)"
        let followAction = UIAlertAction(title: follow, style: .default) { [weak self] _ in
            self?.applyLiveSource("")   // 空 = 跟随点播
        }
        if current.isEmpty { followAction.setValue(UIColor.orange, forKey: "titleTextColor") }
        alert.addAction(followAction)
        alert.addAction(UIAlertAction(title: "✏️ 自定义输入...", style: .default) { [weak self] _ in
            self?.showAPIInput(tag: "直播", key: "live_api_url")
        })
        // 直播地址常来自浏览器/群里复制,补一个直接吃剪贴板的入口(对齐 showURLListPicker)。
        alert.addAction(UIAlertAction(title: "📋 粘贴剪贴板", style: .default) { [weak self] _ in
            guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                self?.showToast("剪贴板为空")
                return
            }
            self?.applyLiveSource(text)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: nil)
    }

    private func applyLiveSource(_ url: String) {
        ApiConfig.shared.setLiveSource(url)   // 记住 + 绑定当前配置
        refresh()
        // 只保存;返回首页时首页检测 live_api_url 变化再重载配置(对齐 api_url 的既有设计)。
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
            LogManager.action(String(describing: Self.self), "保存阿里云盘 Token")
            self.defaults.set(token, forKey: HawkConfig.ALI_TOKEN)
            self.refresh()
            self.syncAliToken(token)
        })
        alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
            self?.defaults.removeObject(forKey: HawkConfig.ALI_TOKEN)
            self?.refresh(); self?.syncAliToken("")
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

    private func showPicker(_ title: String, opts: [String], from view: UIView?, selected: @escaping (Int) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (i, o) in opts.enumerated() {
            alert.addAction(UIAlertAction(title: o, style: .default) { _ in selected(i) })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: view)
    }

    private func showPlayerPicker(_ title: String, key: String, from view: UIView?) {
        let engines = PlayerEngine.available
        let currentEngine = PlayerEngine(rawValue: defaults.integer(forKey: key)) ?? .system
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for engine in engines {
            let isSelected = engine == currentEngine
            let action = UIAlertAction(title: isSelected ? "\(engine.title) ✓" : engine.title, style: .default) { [weak self] _ in
                self?.setInt(engine.rawValue, key: key)
            }
            if isSelected { action.setValue(UIColor.orange, forKey: "titleTextColor") }
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentPopover(alert, from: view)
    }

    // MARK: - 动作

    private func confirmClearHistory() {
        LogManager.action(String(describing: Self.self), "清空播放历史")
        let alert = UIAlertController(title: "清空播放历史", message: "确定清空全部播放历史?", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            Task { await DataStore.shared.clearHistory(); await MainActor.run { self?.showToast("已清空播放历史") } }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func clearImageCache() {
        // 只清 URLCache 是不够的:海报走 `UIImageView+loadImage` 里的私有 NSCache,
        // 不清它的话已加载过的海报仍从内存直出,用户会以为没生效。
        URLCache.shared.removeAllCachedResponses()
        UIImageView.clearImageCache()
        showToast("图片缓存已清除")
    }

    private func showAbout() {
        let engines = PlayerEngine.available.map(\.title).joined(separator: " / ")
        let message = """
        TVBox iPad 版 · 多平台播放器
        版本 1.0.0
        数据源 \(ApiConfig.shared.sourceBeanList.count) 个
        技术栈 UIKit
        播放引擎 \(engines)
        """
        let alert = UIAlertController(title: "关于", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: - HUD(与手机端 SettingsViewController 一致)

    private func showLoadingHUD(_ msg: String) {
        let h = UIView(frame: CGRect(x: 0, y: 0, width: 220, height: 90))
        h.backgroundColor = UIColor.black.withAlphaComponent(0.85); h.layer.cornerRadius = 14
        h.center = view.center; h.alpha = 0
        let spinner = UIActivityIndicatorView(style: .large); spinner.color = .white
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

    /// iPad 上 actionSheet 必须提供 popover 锚点,否则会崩溃。
    private func presentPopover(_ alert: UIAlertController, from view: UIView?) {
        if let pop = alert.popoverPresentationController {
            let anchor = view ?? scrollView
            pop.sourceView = anchor
            pop.sourceRect = anchor.bounds
        }
        present(alert, animated: true)
    }

    // MARK: - Toast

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

// MARK: - 设置卡片

final class SettingsCardView: UIControl {
    var onTap: (() -> Void)?

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let chevronLabel = UILabel()
    private var valueProvider: (() -> String)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(hex: "242B44")
        layer.cornerRadius = 8
        layer.masksToBounds = true

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        valueLabel.textColor = UIColor(hex: "B9C2D6")
        valueLabel.font = .systemFont(ofSize: 14)
        valueLabel.textAlignment = .right
        valueLabel.lineBreakMode = .byTruncatingMiddle

        chevronLabel.text = "›"
        chevronLabel.textColor = UIColor(hex: "6E7893")
        chevronLabel.font = .systemFont(ofSize: 17)
        chevronLabel.textAlignment = .center

        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(chevronLabel)

        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap?() }

    func set(title: String, value: @escaping () -> String, destructive: Bool) {
        titleLabel.text = title
        titleLabel.textColor = destructive ? UIColor(hex: "E24A4A") : .white
        valueProvider = value
        valueLabel.text = value()
    }

    func refresh() {
        valueLabel.text = valueProvider?() ?? ""
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let midY = (b.height - 20) / 2
        // 标题优先完整显示:宽度 = 实际渲染宽 + 6pt 缓冲,但不超过「给值留最小空间」的上限。
        // (intrinsicContentSize 对中英混排比真实绘制窄,frame 恰好等于它会被 byTruncatingTail 截尾,
        //  再用固定 50% 上限会让 4 列窄卡截掉「阿里云盘Token」这类长标题。)
        let titleX: CGFloat = 16
        let valueRight = b.width - 38          // 值右缘(chevron 左侧)
        let valueMin: CGFloat = 28             // 值的最小区宽,再窄就由标题让步
        let titleMax = max(0, valueRight - titleX - 10 - valueMin)
        let titleW = min(titleLabel.intrinsicContentSize.width + 6, titleMax)
        titleLabel.frame = CGRect(x: titleX, y: midY, width: max(titleW, 0), height: 20)
        chevronLabel.frame = CGRect(x: b.width - 30, y: midY, width: 14, height: 20)
        let valueW = max(0, valueRight - titleLabel.frame.maxX - 10)
        valueLabel.frame = CGRect(x: valueRight - valueW, y: midY, width: valueW, height: 20)
    }
}
