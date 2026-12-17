import AppKit

/// 直播页:直接是全屏直播播放器,左右侧可唤出面板(对齐安卓 TVBoxOS LivePlayActivity)。
/// - 左侧面板 = 分类列表 + 频道列表 两列(tvLeftChannelListLayout)。
/// - 右侧面板 = 取值 + 设置组 两列(对齐安卓:二级取值在左、一级设置组在右)。
/// - 屏幕分左/中/右三区:左区开左侧列表、右区开右侧设置、中区收起;闲置 6 秒自动隐藏。
/// - ↑/↓ 换频道,←/→ 换线路;Space 播放/暂停;Esc 收起面板。
/// - 画面无控制条/频道名/按钮;加载/卡顿显示无遮罩 loading。
/// - 悬浮信息(偏好设置开关):左上角分辨率 / 右上角时间 / 右下角网速。
/// - 播放失败不自动切换,直接黑屏;进入自动恢复上次频道。
final class LiveViewController: NSViewController {
    // MARK: 数据
    private var groups: [LiveChannelGroup] = []
    private var currentGroupIndex = 0
    private var currentChannelIndex = -1
    private var currentChannel: LiveChannelItem?

    // MARK: 播放
    private var engine: MacPlaybackEngine?
    private let spinner = NSProgressIndicator()
    /// 用户手动暂停(空白键)时不再判卡顿;换源/换台重置。
    private var manuallyPaused = false
    /// 卡顿 loading(无遮罩):就绪后 armStallWatchdog,onTimeUpdate 推进则重新武装;超时 → 转圈。
    private var stallTimer: Timer?
    private var hasStartedPlayback = false

    // MARK: 左侧面板(分类 + 频道)
    private let leftPanel = NSView()
    private let groupScroll = NSScrollView()
    private let channelScroll = NSScrollView()
    private let groupTable = NSTableView()
    private let channelTable = NSTableView()
    private let groupTitle = NSTextField(labelWithString: "分类")
    private let channelTitle = NSTextField(labelWithString: "频道")
    private var leftVisible = false

    // MARK: 右侧面板(设置:设置组 + 取值 双列表,对齐安卓 tvRightSettingLayout)
    private let rightPanel = NSView()
    private let settingGroupScroll = NSScrollView()
    private let settingGroupTable = NSTableView()
    private let settingItemScroll = NSScrollView()
    private let settingItemTable = NSTableView()
    private var rightVisible = false
    /// 右侧一组设置:name 显示在左列表,items 显示在右列表(选中组)。selectedIndex = 当前值高亮,-1 不高亮。
    private struct SettingGroup {
        let name: String
        let items: [String]
        let selectedIndex: Int
    }
    private var settingGroups: [SettingGroup] = []
    private var selectedSettingGroupIndex = 0

    // MARK: 悬浮信息(对齐安卓:左上角分辨率 / 右上角时间 / 右下角网速;开关在「偏好设置」)
    private let resolutionLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let netSpeedLabel = NSTextField(labelWithString: "")
    private var overlayTimer: Timer?
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "hh:mm a"   // 对齐安卓 mUpdateTimeRun
        return f
    }()

    // MARK: 控件
    private let clickCatcher = NSView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let emptyRefreshButton = NSButton()

    private var keyMonitor: Any?
    private var hideTimer: Timer?
    private var connectTimer: Timer?
    private var suppressSelectionEvents = false
    /// 播放失败后置真:黑屏停留,切 tab 回来自动不再重启;用户手动选台(play)时清零。
    private var gaveUp = false

    // MARK: 常量
    private let leftPanelWidth: CGFloat = 410
    private let rightPanelWidth: CGFloat = 320
    /// 右面板左列(二级取值)宽度;右列(一级设置组)取剩余。对齐安卓 mSettingItemView/mSettingGroupView。
    private let settingItemWidth: CGFloat = 155
    private let hideDelay: TimeInterval = 6
    /// 就绪后连续无进度推进超过该时长判为卡顿(→ 无遮罩 loading)。
    private let stallDelay: TimeInterval = 3

    // MARK: - 生命周期

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        setupPlayerArea()
        setupPanels()
        setupEmptyState()
        setupNotifications()
        reloadData()
    }

    override func viewDidAppear() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidAppear()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event)
        }
        startOverlayTimer()
        // 切回直播页(tab / 重进)时引擎已被 setContent 停掉:重新播放当前频道。
        // gaveUp 时停住,等用户手动选台,避免失败的频道自动重启。
        if engine == nil, let ch = currentChannel, !gaveUp {
            loadURL(ch.currentUrl)
        }
    }

    override func viewWillDisappear() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillDisappear()
        removeKeyMonitor()
        stopOverlayTimer()
        stopPlayback()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        let h = view.bounds.height

        engine?.view.frame = view.bounds
        clickCatcher.frame = view.bounds
        spinner.frame = NSRect(x: w / 2 - 16, y: h / 2 - 16, width: 32, height: 32)

        // 左侧面板(隐藏时滑出屏幕外)
        let lw = leftPanelWidth
        let titleH: CGFloat = 30
        let groupW: CGFloat = 150
        leftPanel.frame = NSRect(x: leftVisible ? 0 : -lw, y: 0, width: lw, height: h)
        groupTitle.frame = NSRect(x: 0, y: h - titleH, width: groupW, height: titleH)
        channelTitle.frame = NSRect(x: groupW + 1, y: h - titleH, width: lw - groupW - 1, height: titleH)
        groupScroll.frame = NSRect(x: 0, y: 0, width: groupW, height: h - titleH)
        channelScroll.frame = NSRect(x: groupW + 1, y: 0, width: lw - groupW - 1, height: h - titleH)
        groupTable.frame.size.width = groupScroll.contentSize.width
        channelTable.frame.size.width = channelScroll.contentSize.width

        // 右侧面板(取值 + 设置组 双列表:二级取值在左、一级设置组在右,对齐安卓)
        let rw = rightPanelWidth
        rightPanel.frame = NSRect(x: rightVisible ? w - rw : w, y: 0, width: rw, height: h)
        let siw = settingItemWidth
        settingItemScroll.frame = NSRect(x: 0, y: 0, width: siw, height: h)
        settingGroupScroll.frame = NSRect(x: siw + 1, y: 0, width: rw - siw - 1, height: h)
        settingItemTable.frame.size.width = settingItemScroll.contentSize.width
        settingGroupTable.frame.size.width = settingGroupScroll.contentSize.width

        emptyLabel.frame = NSRect(x: 40, y: h / 2 - 34, width: w - 80, height: 40)
        emptyRefreshButton.frame = NSRect(x: w / 2 - 40, y: h / 2 + 12, width: 80, height: 28)

        // 悬浮信息:分辨率左上、时间右上、网速右下
        resolutionLabel.frame = NSRect(x: 14, y: h - 30, width: 160, height: 20)
        timeLabel.frame = NSRect(x: w - 174, y: h - 30, width: 160, height: 20)
        netSpeedLabel.frame = NSRect(x: w - 174, y: 12, width: 160, height: 20)
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        hideTimer?.invalidate()
        stopConnectTimer()
        stopStallWatchdog()
        stopOverlayTimer()
        removeKeyMonitor()
        stopPlayback()
    }

    // MARK: - UI 搭建

    private func setupPlayerArea() {
        setupOverlayLabels()
        // 透明点击层:盖在引擎上、面板下;屏幕分左/中/右三区按点击位置开菜单(见 clickCatcherTapped)。
        clickCatcher.wantsLayer = true
        clickCatcher.layer?.backgroundColor = NSColor.clear.cgColor
        view.addSubview(clickCatcher)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clickCatcherTapped(_:)))
        clickCatcher.addGestureRecognizer(click)

        spinner.style = .spinning
        spinner.controlSize = .large
        spinner.isDisplayedWhenStopped = false
        view.addSubview(spinner)
    }

    /// 三个悬浮信息 label:在 clickCatcher 之前 add,落在点击层下面(不挡点击、面板盖上)。
    private func setupOverlayLabels() {
        for label in [resolutionLabel, timeLabel, netSpeedLabel] {
            label.isHidden = true
            label.alignment = .left
            view.addSubview(label)
        }
        timeLabel.alignment = .right
        netSpeedLabel.alignment = .right
    }

    // MARK: 悬浮信息更新(每秒:分辨率 / 时间 / 网速)

    private func startOverlayTimer() {
        stopOverlayTimer()
        overlayTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.updateOverlay() }
        }
        updateOverlay()
    }

    private func stopOverlayTimer() {
        overlayTimer?.invalidate()
        overlayTimer = nil
    }

    private func updateOverlay() {
        let defaults = UserDefaults.standard
        resolutionLabel.attributedStringValue = overlayText(resolutionText(engine))
        resolutionLabel.isHidden = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
        timeLabel.attributedStringValue = overlayText(timeFormatter.string(from: Date()))
        timeLabel.isHidden = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME)
        netSpeedLabel.attributedStringValue = overlayText(speedText(engine))
        netSpeedLabel.isHidden = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED)
    }

    private func resolutionText(_ engine: MacPlaybackEngine?) -> String {
        guard let size = engine?.videoSize, size.width > 0, size.height > 0 else { return "-" }
        return "\(Int(size.width))x\(Int(size.height))"
    }

    private func speedText(_ engine: MacPlaybackEngine?) -> String {
        let bps = engine?.downloadSpeed ?? 0
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }

    private func overlayText(_ text: String) -> NSAttributedString {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 1
        return NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .shadow: shadow,
        ])
    }

    private func setupPanels() {
        configureTable(groupTable, rowHeight: 34)
        configureTable(channelTable, rowHeight: 36)
        configureTable(settingGroupTable, rowHeight: 40)
        configureTable(settingItemTable, rowHeight: 40)

        groupScroll.documentView = groupTable
        channelScroll.documentView = channelTable
        settingGroupScroll.documentView = settingGroupTable
        settingItemScroll.documentView = settingItemTable
        for scroll in [groupScroll, channelScroll, settingGroupScroll, settingItemScroll] {
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.backgroundColor = .clear
        }

        leftPanel.wantsLayer = true
        leftPanel.layer?.backgroundColor = NSColor(hex: "14141f").withAlphaComponent(0.94).cgColor
        leftPanel.layer?.borderWidth = 0.5
        leftPanel.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        groupTitle.textColor = NSColor(hex: "BD0CADE2")
        groupTitle.font = .systemFont(ofSize: 12, weight: .bold)
        groupTitle.alignment = .center
        channelTitle.textColor = NSColor(hex: "BD0CADE2")
        channelTitle.font = .systemFont(ofSize: 12, weight: .bold)
        channelTitle.alignment = .center
        leftPanel.addSubview(groupScroll)
        leftPanel.addSubview(channelScroll)
        leftPanel.addSubview(groupTitle)
        leftPanel.addSubview(channelTitle)
        view.addSubview(leftPanel)

        rightPanel.wantsLayer = true
        rightPanel.layer?.backgroundColor = NSColor(hex: "14141f").withAlphaComponent(0.94).cgColor
        rightPanel.layer?.borderWidth = 0.5
        rightPanel.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        // 取值(左)与设置组(右)之间的竖分隔线
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        divider.frame = NSRect(x: settingItemWidth, y: 0, width: 1, height: 0)
        divider.autoresizingMask = [.height]
        rightPanel.addSubview(divider)
        rightPanel.addSubview(settingGroupScroll)
        rightPanel.addSubview(settingItemScroll)
        view.addSubview(rightPanel)

        // 悬停面板时取消自动隐藏
        leftPanel.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil))
        rightPanel.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    private func configureTable(_ table: NSTableView, rowHeight: CGFloat) {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LiveColumn"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.focusRingType = .none
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
    }

    private func setupEmptyState() {
        emptyLabel.textColor = .gray
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        emptyRefreshButton.title = "刷新"
        emptyRefreshButton.bezelStyle = .texturedRounded
        emptyRefreshButton.target = self
        emptyRefreshButton.action = #selector(reload(_:))
        emptyRefreshButton.isHidden = true
        view.addSubview(emptyRefreshButton)
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadData() }
        }
        // parseLives 在配置加载后异步完成:configDidReload 发出时列表可能还空,
        // 完成后再 broadcast 一次,直播页据此刷新(否则停在「暂无直播源」)。
        NotificationCenter.default.addObserver(forName: .liveChannelsDidLoad, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadData() }
        }
    }

    // MARK: - 键盘 / 鼠标

    override func mouseEntered(with event: NSEvent) {
        hideTimer?.invalidate()
        hideTimer = nil
    }

    override func mouseExited(with event: NSEvent) {
        if leftVisible || rightVisible { resetHideTimer() }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        // local monitor 是全 app 级:只在直播页所在窗口有焦点时接管按键,
        // 否则设置/首启弹窗里打字会误触换台/换源。
        guard event.window === view.window else { return event }
        // 面板聚焦时让表格自己处理方向键/空格
        if tableHasFocus() { return event }
        switch event.keyCode {
        case 126: switchChannel(by: -1); return nil   // ↑ 上一频道
        case 125: switchChannel(by: 1); return nil    // ↓ 下一频道
        case 123: switchSource(by: -1); return nil    // ← 上一线路
        case 124: switchSource(by: 1); return nil     // → 下一线路
        case 49: togglePlayPause(); return nil        // Space
        case 53: hidePanels(); return nil             // Esc
        default: return event
        }
    }

    private func tableHasFocus() -> Bool {
        guard let fr = view.window?.firstResponder else { return false }
        var v = fr as? NSView
        while let cur = v {
            if cur === groupTable || cur === channelTable
                || cur === settingGroupTable || cur === settingItemTable { return true }
            v = cur.superview
        }
        return false
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    // MARK: 面板显示/隐藏(屏幕分左/中/右三区,按点击位置开关面板)

    /// 屏幕三分:
    /// - 左区:右侧开着先收起右侧;左侧开着再点收起;都关着打开左侧频道列表。
    /// - 右区:左侧开着先收起左侧;右侧开着再点收起;都关着打开右侧设置。
    /// - 中区:任一菜单开着就收起,否则无效果。
    @objc private func clickCatcherTapped(_ sender: NSClickGestureRecognizer) {
        let x = sender.location(in: view).x
        let w = view.bounds.width
        if x < w / 3 {
            if rightVisible {
                hidePanels()
            } else if leftVisible {
                hidePanels()
            } else {
                showLeftPanel()
            }
        } else if x > w * 2 / 3 {
            if leftVisible {
                hidePanels()
            } else if rightVisible {
                hidePanels()
            } else {
                showRightPanel()
            }
        } else {
            if leftVisible || rightVisible { hidePanels() }
        }
    }

    private func showLeftPanel() {
        leftVisible = true
        rightVisible = false
        animatePanels()
        resetHideTimer()
    }

    private func showRightPanel() {
        rightVisible = true
        leftVisible = false
        animatePanels()
        resetHideTimer()
    }

    private func hidePanels() {
        guard leftVisible || rightVisible else { return }
        leftVisible = false
        rightVisible = false
        animatePanels()
        hideTimer?.invalidate()
        hideTimer = nil
    }

    private func animatePanels() {
        let w = view.bounds.width
        let h = view.bounds.height
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.allowsImplicitAnimation = true
            leftPanel.animator().frame = NSRect(x: leftVisible ? 0 : -leftPanelWidth,
                                                y: 0, width: leftPanelWidth, height: h)
            rightPanel.animator().frame = NSRect(x: rightVisible ? w - rightPanelWidth : w,
                                                 y: 0, width: rightPanelWidth, height: h)
        }
    }

    private func resetHideTimer() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: hideDelay, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.hidePanels() }
        }
    }

    // MARK: - 数据

    private func reloadData() {
        let oldName = currentChannel?.channelName
        groups = ApiConfig.shared.liveChannelGroupList
        groupTable.reloadData()
        channelTable.reloadData()

        let hasData = !groups.isEmpty
        emptyLabel.isHidden = hasData
        emptyRefreshButton.isHidden = hasData
        emptyLabel.stringValue = hasData ? "" : "暂无直播源\n(请在 设置 中配置 live_api_url)"
        if !hasData {
            stopPlayback()
            return
        }
        if let oldName, let found = findChannel(named: oldName) {
            // 配置刷新后仍在原频道:重载同一频道(频道列表可能已更新)
            play(groupIndex: found.g, channelIndex: found.c)
        } else {
            restoreOrPlayFirst()
        }
    }

    private func restoreOrPlayFirst() {
        guard let first = groups.first, !first.channels.isEmpty else {
            stopPlayback()
            return
        }
        let last = UserDefaults.standard.string(forKey: HawkConfig.LIVE_CHANNEL) ?? ""
        if !last.isEmpty, let found = findChannel(named: last) {
            play(groupIndex: found.g, channelIndex: found.c)
            return
        }
        // 对齐安卓 initLiveState:跳过密码分组,取第一组第一个无密码频道
        for (gi, g) in groups.enumerated() where !g.isPassword {
            if let ci = g.channels.indices.first {
                play(groupIndex: gi, channelIndex: ci)
                return
            }
        }
        play(groupIndex: 0, channelIndex: 0)
    }

    private func findChannel(named name: String) -> (g: Int, c: Int)? {
        for (gi, g) in groups.enumerated() {
            for (ci, ch) in g.channels.enumerated() where ch.channelName == name {
                return (gi, ci)
            }
        }
        return nil
    }

    @objc private func reload(_ sender: Any?) {
        reloadData()
    }

    // MARK: - 播放

    private func play(groupIndex: Int, channelIndex: Int) {
        guard groups.indices.contains(groupIndex) else { return }
        let channels = groups[groupIndex].channels
        guard channels.indices.contains(channelIndex) else { return }
        let channel = channels[channelIndex]
        currentGroupIndex = groupIndex
        currentChannelIndex = channelIndex
        currentChannel = channel
        gaveUp = false

        UserDefaults.standard.set(channel.channelName, forKey: HawkConfig.LIVE_CHANNEL)

        suppressSelectionEvents = true
        groupTable.selectRowIndexes(IndexSet(integer: groupIndex), byExtendingSelection: false)
        channelTable.selectRowIndexes(IndexSet(integer: channelIndex), byExtendingSelection: false)
        suppressSelectionEvents = false

        rebuildSettingGroups()
        loadURL(channel.currentUrl)
    }

    private func loadURL(_ urlString: String?) {
        teardownEngine()
        guard let urlString, let url = URL(string: urlString) else {
            handlePlaybackFailure()
            return
        }
        manuallyPaused = false
        showLoading()
        let engine = MacPlaybackEngineFactory.make(for: true)
        engine.isLive = true
        engine.aspectRatio = currentScale
        engine.onReady = { [weak self] in
            DispatchQueue.main.async {
                self?.stopConnectTimer()
                self?.hasStartedPlayback = true
                self?.hideLoading()
                self?.armStallWatchdog()
            }
        }
        engine.onFailure = { [weak self] in
            DispatchQueue.main.async { self?.handlePlaybackFailure() }
        }
        engine.onTimeUpdate = { [weak self] _ in
            DispatchQueue.main.async { self?.handleTimeUpdate() }
        }
        self.engine = engine
        // 视频层压到悬浮 label 之下(relativeTo 第一个 label):label 在视频上、clickCatcher 下。
        view.addSubview(engine.view, positioned: .below, relativeTo: resolutionLabel)
        engine.view.frame = view.bounds
        engine.load(url: url)
        engine.play()
        startConnectTimer()
    }

    /// 播放失败(连接超时/源失败):不做任何自动切换,直接黑屏。
    /// gaveUp 置真避免切 tab 回来自动重启失败的频道;用户手动选台(play)时清零。
    private func handlePlaybackFailure() {
        gaveUp = true
        teardownEngine()
    }

    private func nextSource(by delta: Int) {
        guard var channel = currentChannel else { return }
        let count = channel.channelUrls.count
        guard count > 1 else { return }
        var newIndex = (channel.sourceIndex + delta) % count
        if newIndex < 0 { newIndex += count }
        channel.sourceIndex = newIndex
        currentChannel = channel
        gaveUp = false
        rebuildSettingGroups()
        loadURL(channel.currentUrl)
    }

    private func switchSource(by delta: Int) {
        LogManager.action(String(describing: Self.self), "切换线路")
        guard let ch = currentChannel, ch.channelUrls.count > 1 else { return }
        nextSource(by: delta)
    }

    private func switchSource(to index: Int) {
        guard var channel = currentChannel else { return }
        guard index >= 0 && index < channel.channelUrls.count else { return }
        channel.sourceIndex = index
        currentChannel = channel
        gaveUp = false
        rebuildSettingGroups()
        loadURL(channel.currentUrl)
    }

    /// 换台:支持换台反转(方向互换)与跨选分类(越过分组边界跳下一/上一分类)。
    private func switchChannel(by delta: Int) {
        LogManager.action(String(describing: Self.self), "切换频道")
        guard groups.indices.contains(currentGroupIndex) else { return }
        let defaults = UserDefaults.standard
        let reversed = defaults.bool(forKey: HawkConfig.LIVE_CHANNEL_REVERSE)
        let crossGroup = defaults.bool(forKey: HawkConfig.LIVE_CROSS_GROUP)
        let dir = reversed ? -delta : delta
        let count = groups[currentGroupIndex].channels.count
        guard count > 0 else { return }
        var ci = currentChannelIndex + dir
        if ci >= 0 && ci < count {
            play(groupIndex: currentGroupIndex, channelIndex: ci)
            return
        }
        if !crossGroup {
            ci = (ci + count) % count
            play(groupIndex: currentGroupIndex, channelIndex: ci)
            return
        }
        // 跨选分类:末尾向下 / 开头向上 → 跳相邻非密码分类,首尾循环。
        let moveDown = dir > 0
        var gi = currentGroupIndex
        var steps = 0
        while steps < groups.count {
            gi = moveDown ? (gi + 1) % groups.count : (gi - 1 + groups.count) % groups.count
            let g = groups[gi]
            if !g.isPassword && !g.channels.isEmpty {
                play(groupIndex: gi, channelIndex: moveDown ? 0 : g.channels.count - 1)
                return
            }
            steps += 1
        }
        // 全部是密码/空分组:原地不动
    }

    private func togglePlayPause() {
        LogManager.action(String(describing: Self.self), "播放/暂停")
        guard let engine else { return }
        if engine.isPlaying {
            engine.pause()
            manuallyPaused = true
            stopStallWatchdog()
            hideLoading()
        } else {
            engine.play()
            manuallyPaused = false
            armStallWatchdog()
        }
    }

    private func teardownEngine() {
        stopConnectTimer()
        stopStallWatchdog()
        hasStartedPlayback = false
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
        hideLoading()
    }

    func stopPlaybackIfNeeded() {
        removeKeyMonitor()
        stopPlayback()
    }

    private func stopPlayback() {
        teardownEngine()
    }

    // MARK: 右侧设置(安卓式双列表:selectSettingGroup / clickSettingItem)

    /// 重建 5 组设置。动态项(线路数/偏好开关)随频道与开关状态变化。
    private func rebuildSettingGroups() {
        let defaults = UserDefaults.standard
        let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
        let timeouts = ["5s", "10s", "15s", "20s", "25s", "30s"]

        // 线路选择(随当前频道源数动态)
        var sourceItems: [String] = []
        var sourceIndex = -1
        if let ch = currentChannel {
            sourceItems = (0..<max(1, ch.channelUrls.count)).map { "线路 \($0 + 1)" }
            sourceIndex = ch.channelUrls.count > 1 ? ch.sourceIndex : 0
        }
        let scaleIndex = min(max(0, defaults.integer(forKey: HawkConfig.LIVE_SCALE)), scales.count - 1)
        let timeoutIndex = connectTimeoutIndex(defaults)
        let engines = availableEngines
        let raw = defaults.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)
        let currentEngine = PlayerEngine(rawValue: raw) ?? .system
        let engineIndex = engines.firstIndex(of: currentEngine) ?? 0
        let prefs: [(String, Bool)] = [
            ("显示时间", defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME)),
            ("显示网速", defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED)),
            ("显示分辨率", defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION)),
            ("换台反转", defaults.bool(forKey: HawkConfig.LIVE_CHANNEL_REVERSE)),
            ("跨选分类", defaults.bool(forKey: HawkConfig.LIVE_CROSS_GROUP)),
        ]

        settingGroups = [
            SettingGroup(name: "线路选择", items: sourceItems, selectedIndex: sourceIndex),
            SettingGroup(name: "画面比例", items: scales, selectedIndex: scaleIndex),
            SettingGroup(name: "播放解码", items: engines.map(engineLabel), selectedIndex: engineIndex),
            SettingGroup(name: "超时换源", items: timeouts, selectedIndex: timeoutIndex),
            SettingGroup(name: "偏好设置",
                         items: prefs.map { $0.0 + ($0.1 ? "  ✓" : "") },
                         selectedIndex: -1),
        ]
        settingGroupTable.reloadData()
        if !settingGroups.indices.contains(selectedSettingGroupIndex) {
            selectedSettingGroupIndex = 0
        }
        selectSettingGroup(selectedSettingGroupIndex)
    }

    private func connectTimeoutIndex(_ defaults: UserDefaults) -> Int {
        let seconds = defaults.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
            ? 10 : defaults.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        return max(0, min(seconds / 5 - 1, 5))
    }

    private var availableEngines: [PlayerEngine] {
        PlayerEngine.available.filter { $0 != .ijk }   // macOS 无 IJK
    }

    private func engineLabel(_ engine: PlayerEngine) -> String {
        switch engine {
        case .system: return "系统"
        case .vlc: return "VLC"
        case .ijk: return "IJK"
        }
    }

    /// 选中左列设置组:右列换成该组的取值列表并高亮当前值(对齐安卓 selectSettingGroup)。
    private func selectSettingGroup(_ position: Int) {
        guard settingGroups.indices.contains(position) else { return }
        selectedSettingGroupIndex = position
        settingItemTable.reloadData()
        suppressSelectionEvents = true
        settingGroupTable.selectRowIndexes(IndexSet(integer: position), byExtendingSelection: false)
        settingItemTable.deselectAll(nil)
        let si = settingGroups[position].selectedIndex
        if si >= 0 {
            settingItemTable.selectRowIndexes(IndexSet(integer: si), byExtendingSelection: false)
        }
        suppressSelectionEvents = false
        resetHideTimer()
    }

    /// 点击右列取值:按所在组执行(对齐安卓 clickSettingItem)。
    private func clickSettingItem(_ position: Int) {
        guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return }
        let group = settingGroups[selectedSettingGroupIndex]
        guard group.items.indices.contains(position) else { return }
        let defaults = UserDefaults.standard
        switch selectedSettingGroupIndex {
        case 0: // 线路选择
            switchSource(to: position)
        case 1: // 画面比例
            defaults.set(position, forKey: HawkConfig.LIVE_SCALE)
            let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
            engine?.aspectRatio = scales.indices.contains(position) ? scales[position] : nil
            rebuildSettingGroups()
        case 2: // 播放解码
            let engines = availableEngines
            guard engines.indices.contains(position) else { return }
            defaults.set(engines[position].rawValue, forKey: HawkConfig.PLAY_TYPE_LIVE)
            rebuildSettingGroups()
            if let ch = currentChannel { loadURL(ch.currentUrl) }
        case 3: // 超时换源
            defaults.set((position + 1) * 5, forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
            rebuildSettingGroups()
        case 4: // 偏好设置(布尔开关,✓ 即选中)
            togglePreference(position)
            rebuildSettingGroups()
            updateOverlay()   // 悬浮信息开关立即生效
            suppressSelectionEvents = true
            settingItemTable.selectRowIndexes(IndexSet(integer: position), byExtendingSelection: false)
            suppressSelectionEvents = false
        default: break
        }
        resetHideTimer()
    }

    private func togglePreference(_ position: Int) {
        let defaults = UserDefaults.standard
        switch position {
        case 0: // 显示时间
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME),
                         forKey: HawkConfig.LIVE_SHOW_TIME)
        case 1: // 显示网速
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED),
                         forKey: HawkConfig.LIVE_SHOW_NET_SPEED)
        case 2: // 显示分辨率
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION),
                         forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
        case 3: // 换台反转
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_CHANNEL_REVERSE),
                         forKey: HawkConfig.LIVE_CHANNEL_REVERSE)
        case 4: // 跨选分类
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_CROSS_GROUP),
                         forKey: HawkConfig.LIVE_CROSS_GROUP)
        default: break
        }
    }

    private var currentScale: String {
        let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
        let idx = UserDefaults.standard.integer(forKey: HawkConfig.LIVE_SCALE)
        return scales.indices.contains(idx) ? scales[idx] : "默认"
    }

    // MARK: 连接超时换源(对齐安卓 LIVE_CONNECT_TIMEOUT)

    private func startConnectTimer() {
        connectTimer?.invalidate()
        let defaults = UserDefaults.standard
        let seconds = defaults.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
            ? 10 : defaults.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        connectTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(1, seconds)),
                                            repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.connectTimedOut() }
        }
    }

    private func stopConnectTimer() {
        connectTimer?.invalidate()
        connectTimer = nil
    }

    private func connectTimedOut() {
        connectTimer = nil
        handlePlaybackFailure()
    }

    // MARK: 卡顿 loading(无遮罩):就绪后持续 stallDelay 无进度推进 → 转圈,恢复推进 → 隐藏。

    private func showLoading() {
        spinner.startAnimation(nil)
        spinner.isHidden = false
    }

    private func hideLoading() {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
    }

    private func armStallWatchdog() {
        stopStallWatchdog()
        stallTimer = Timer.scheduledTimer(withTimeInterval: stallDelay, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.stallTimedOut() }
        }
    }

    private func stopStallWatchdog() {
        stallTimer?.invalidate()
        stallTimer = nil
    }

    private func stallTimedOut() {
        stallTimer = nil
        // 用户手动暂停时不转圈(暂停由空白键触发,无界面按钮)
        guard !manuallyPaused else { return }
        showLoading()
    }

    /// onTimeUpdate 回调:时间推进 = 正在播放,隐藏卡顿 loading 并重新武装看门狗。
    private func handleTimeUpdate() {
        guard hasStartedPlayback else { return }
        hideLoading()
        armStallWatchdog()
    }
}

// MARK: - NSTableView DataSource / Delegate

extension LiveViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === groupTable { return groups.count }
        if tableView === channelTable {
            guard groups.indices.contains(currentGroupIndex) else { return 0 }
            return groups[currentGroupIndex].channels.count
        }
        if tableView === settingGroupTable { return settingGroups.count }
        if tableView === settingItemTable {
            guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return 0 }
            return settingGroups[selectedSettingGroupIndex].items.count
        }
        return 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("LiveCell")
        let label: NSTextField
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField {
            label = reused
        } else {
            label = NSTextField(labelWithString: "")
            label.identifier = id
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        label.textColor = .white
        if tableView === groupTable {
            label.stringValue = groups.indices.contains(row) ? groups[row].groupName : ""
        } else if tableView === channelTable {
            guard groups.indices.contains(currentGroupIndex),
                  groups[currentGroupIndex].channels.indices.contains(row) else { return label }
            let ch = groups[currentGroupIndex].channels[row]
            label.stringValue = ch.sourceNum > 1 ? "\(ch.channelName)   \(ch.sourceNum)线" : ch.channelName
        } else if tableView === settingGroupTable {
            guard settingGroups.indices.contains(row) else { return label }
            label.stringValue = settingGroups[row].name
        } else if tableView === settingItemTable {
            guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return label }
            let items = settingGroups[selectedSettingGroupIndex].items
            label.stringValue = items.indices.contains(row) ? items[row] : ""
        }
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tableView = notification.object as? NSTableView else { return }
        guard !suppressSelectionEvents else { return }
        resetHideTimer()

        if tableView === groupTable {
            let row = groupTable.selectedRow
            guard row >= 0, row < groups.count else { return }
            currentGroupIndex = row
            suppressSelectionEvents = true
            channelTable.deselectAll(nil)
            channelTable.reloadData()
            channelScroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
            suppressSelectionEvents = false
            // 选中分类只换频道列表,不自动换台(对齐安卓 selectChannelGroup)
        } else if tableView === channelTable {
            let row = channelTable.selectedRow
            guard row >= 0, groups.indices.contains(currentGroupIndex),
                  row < groups[currentGroupIndex].channels.count else { return }
            play(groupIndex: currentGroupIndex, channelIndex: row)
        } else if tableView === settingGroupTable {
            let row = settingGroupTable.selectedRow
            guard row >= 0, row < settingGroups.count else { return }
            selectSettingGroup(row)
        } else if tableView === settingItemTable {
            let row = settingItemTable.selectedRow
            guard row >= 0 else { return }
            clickSettingItem(row)
        }
    }
}
