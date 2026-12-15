import AVKit
import UIKit

/// 直播页:直接是全屏直播播放器 + 左右侧可唤出面板(对齐安卓 TVBoxOS LivePlayActivity)。
/// - 左侧面板 = 分类列表 + 频道列表 两列(tvLeftChannelListLayout)。
/// - 右侧面板 = 取值 + 设置组 两列(对齐安卓:二级取值在左、一级设置组在右)。
/// - 屏幕分左/中/右三区:左区开左侧列表、右区开右侧设置、中区收起;闲置 6 秒自动隐藏。
/// - 上/下滑 → 换频道;左/右滑 → 换线路;iPad 硬键盘 ↑↓←→ 同遥控器。
/// - 画面无控制条/频道名/按钮;加载/卡顿显示无遮罩 loading。
/// - 悬浮信息(偏好设置开关):左上角分辨率 / 右上角时间 / 右下角网速。
/// - 播放失败不自动切换,直接黑屏;进入自动恢复上次频道。
final class LiveViewController: UIViewController {
    // MARK: 数据
    private var groups: [LiveChannelGroup] = []
    private var currentGroupIndex = 0
    private var currentChannelIndex = -1
    private var currentChannel: LiveChannelItem?

    // MARK: 播放
    private var engine: PlaybackEngine?

    // MARK: 覆盖层
    private let interactionView = UIView()
    private let closeButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private let emptyLabel = UILabel()
    private let emptyRefreshButton = UIButton(type: .system)

    // MARK: 悬浮信息(对齐安卓:左上角分辨率 / 右上角时间 / 右下角网速;开关在「偏好设置」)
    private let resolutionLabel = UILabel()
    private let timeLabel = UILabel()
    private let netSpeedLabel = UILabel()
    private var overlayTimer: Timer?
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "hh:mm a"   // 对齐安卓 mUpdateTimeRun
        return f
    }()

    // MARK: 底部悬浮频道信息条（对齐影视仓 `geny_live.png`）
    private let channelBanner = LiveChannelBannerView()
    private var bannerHideWorkItem: DispatchWorkItem?

    // MARK: 左侧面板(分类 + 频道 + 右侧竖排节目信息条，对齐 `geny_live_drawer.png`)
    private let leftPanel = UIView()
    private let leftDivider = UIView()
    private let epgToggleStrip = UILabel()
    private let groupTitleLabel = UILabel()
    private let channelTitleLabel = UILabel()
    private let groupTable = UITableView(frame: .zero, style: .plain)
    private let channelTable = UITableView(frame: .zero, style: .plain)
    private var leftVisible = false

    // MARK: 右侧面板(设置:设置组 + 取值 双列表,对齐安卓 tvRightSettingLayout)
    private let rightPanel = UIView()
    private let settingTitleLabel = UILabel()
    private let settingDivider = UIView()
    private let settingGroupTable = UITableView(frame: .zero, style: .plain)
    private let settingItemTable = UITableView(frame: .zero, style: .plain)
    private var rightVisible = false
    /// 右侧一组设置:name 显示在左列表,items 显示在右列表(选中组)。selectedIndex = 当前值高亮,-1 不高亮。
    private struct SettingGroup {
        let name: String
        let items: [String]
        let selectedIndex: Int
    }
    private var settingGroups: [SettingGroup] = []
    private var selectedSettingGroupIndex = 0

    private var hideWorkItem: DispatchWorkItem?
    private var connectWorkItem: DispatchWorkItem?
    private var configObserver: NSObjectProtocol?
    private var liveObserver: NSObjectProtocol?
    /// 播放失败后置真:黑屏停留,切 tab 回来自动不再重启;用户手动选台(play)时清零。
    private var gaveUp = false
    /// 用户手动暂停(Space)时不再判卡顿;换源/换台重置。
    private var manuallyPaused = false
    /// 卡顿 loading(无遮罩):就绪后每 0.5s 轮询进度,连续 stallDelay 无推进 → 转圈,恢复 → 隐藏。
    private var stallPollTimer: Timer?
    private var lastPlaybackTime: Double = 0
    private var silentTicks = 0
    private var hasStartedPlayback = false

    // MARK: 常量
    private let hideDelay: TimeInterval = 6
    /// 就绪后连续无进度推进超过该时长判为卡顿(→ 无遮罩 loading)。
    private let stallDelay: TimeInterval = 3
    #if TVBOX_PAD
    // iPad 全屏横屏 1194–1366pt:手机那套 400 / 320 / 155 / 130 在这里明显偏窄
    // (频道名普遍被截断),改成按视图宽度按比例取,见 PadMetrics。
    private var leftPanelWidth: CGFloat { PadMetrics.liveLeftPanelWidth(viewWidth: view.bounds.width) }
    private var rightPanelWidth: CGFloat { PadMetrics.liveRightPanelWidth(viewWidth: view.bounds.width) }
    /// 右面板左列(二级取值)宽度;右列(一级设置组)取剩余。对齐安卓 mSettingItemView/mSettingGroupView。
    private var settingItemWidth: CGFloat { PadMetrics.liveSettingItemWidth(rightPanelWidth: rightPanelWidth) }
    private var panelTitleFont: UIFont { .systemFont(ofSize: PadMetrics.livePanelTitleFontSize, weight: .bold) }
    private var panelCellFont: UIFont { .systemFont(ofSize: PadMetrics.livePanelCellFontSize) }
    #else
    private var leftPanelWidth: CGFloat { min(340, view.bounds.width * 0.44) }
    private var rightPanelWidth: CGFloat { min(260, view.bounds.width * 0.34) }
    /// 右面板左列(二级取值)宽度;右列(一级设置组)取剩余。对齐影视仓 `geny_live_menu.png`。
    private var settingItemWidth: CGFloat { floor(rightPanelWidth * 0.48) }
    private var panelTitleFont: UIFont { .systemFont(ofSize: 13, weight: .bold) }
    private var panelCellFont: UIFont { .systemFont(ofSize: 14, weight: .medium) }
    #endif

    // MARK: - 生命周期

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        navigationController?.setNavigationBarHidden(true, animated: false)
        setupEngineArea()
        setupPanels()
        setupGestures()
        setupNotifications()
        reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidAppear(animated)
        if engine == nil {
            // 离开直播页(切 tab / 弹窗)回来后引擎已停:重新播放当前频道。
            // gaveUp 时停住,等用户手动选台,避免失败的频道自动重启。
            guard !gaveUp else { return }
            if let ch = currentChannel { loadURL(ch.currentUrl) }
        } else {
            engine?.play()
        }
        startOverlayTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillDisappear(animated)
        stopOverlayTimer()
        // iPhone 直播 tab 切走 / 弹窗覆盖时 view 仍保留:停掉引擎避免后台继续拉流
        stopPlayback()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let h = view.bounds.height
        let top = view.safeAreaInsets.top

        engine?.view.frame = view.bounds
        interactionView.frame = view.bounds
        closeButton.frame = CGRect(x: 10, y: top + 4, width: 44, height: 40)
        spinner.center = view.center
        emptyLabel.frame = CGRect(x: 40, y: h / 2 - 34, width: w - 80, height: 40)
        emptyRefreshButton.frame = CGRect(x: (w - 100) / 2, y: h / 2 + 12, width: 100, height: 34)

        // 左侧面板（对齐影视仓 `geny_live_drawer.png`：无顶部标题条，分组 | 频道 | 竖排节目信息）
        let safeL = view.safeAreaInsets.left
        let stripW: CGFloat = 24
        let groupW: CGFloat = 112
        let channelW: CGFloat = max(170, leftPanelWidth - groupW - stripW)
        let lw = safeL + groupW + channelW + stripW
        leftPanel.frame = CGRect(x: leftVisible ? 0 : -lw, y: 0, width: lw, height: h)
        groupTitleLabel.frame = .zero
        channelTitleLabel.frame = .zero
        groupTable.frame = CGRect(x: safeL, y: 10, width: groupW, height: h - 20)
        leftDivider.frame = CGRect(x: safeL + groupW, y: 0, width: 0.5, height: h)
        channelTable.frame = CGRect(x: safeL + groupW + 1, y: 10, width: channelW - 1, height: h - 20)
        epgToggleStrip.frame = CGRect(x: lw - stripW, y: 0, width: stripW, height: h)

        // 右侧面板（对齐影视仓 `geny_live_menu.png`：左列二级取值 | 右列一级设置组）
        let safeR = view.safeAreaInsets.right
        let siw = max(116, settingItemWidth)
        let sgw = max(116, rightPanelWidth - settingItemWidth)
        let rw = siw + sgw + safeR
        rightPanel.frame = CGRect(x: rightVisible ? w - rw : w, y: 0, width: rw, height: h)
        settingTitleLabel.frame = .zero
        settingDivider.frame = CGRect(x: siw, y: 0, width: 0.5, height: h)
        settingItemTable.frame = CGRect(x: 0, y: 10, width: siw, height: h - 20)
        settingGroupTable.frame = CGRect(x: siw + 1, y: 10, width: sgw - 1, height: h - 20)

        // 底部悬浮频道信息条（对齐 `geny_live.png`）
        let bannerW = min(max(420, w * 0.68), w - 40)
        let bannerH: CGFloat = 78
        channelBanner.frame = CGRect(x: (w - bannerW) / 2, y: h - bannerH - max(14, view.safeAreaInsets.bottom + 8), width: bannerW, height: bannerH)

        // 悬浮信息(开关在「偏好设置」):分辨率左上 / 时间右上 / 网速右下
        resolutionLabel.frame = CGRect(x: 14, y: top + 8, width: 160, height: 20)
        timeLabel.frame = CGRect(x: w - 174, y: top + 8, width: 160, height: 20)
        netSpeedLabel.frame = CGRect(x: w - 174, y: h - 32, width: 160, height: 20)
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        stopOverlayTimer()
        stopConnectTimer()
        stopStallMonitoring()
        stopPlayback()
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        if let o = liveObserver { NotificationCenter.default.removeObserver(o) }
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }

    // iPad 硬键盘(遥控器式导航)
    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(keyUp)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(keyDown)),
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(keyLeft)),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(keyRight)),
            UIKeyCommand(input: " ", modifierFlags: [], action: #selector(keyPlayPause)),
            UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(keyEnter)),
        ]
    }

    // MARK: - UI 搭建

    private func setupEngineArea() {
        spinner.color = .white
        view.addSubview(spinner)

        // 悬浮信息 label:在交互层之前 add,落在手势层下面(不挡手势、面板盖上)。
        setupOverlayLabels()

        // 交互层:盖在引擎上、面板下;收手势。必须在按钮之前添加,
        // 这样按钮(后添加)压在它上面能正常响应点击。
        interactionView.isUserInteractionEnabled = true
        view.addSubview(interactionView)

        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.tintColor = UIColor.white.withAlphaComponent(0.9)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        // iPhone 上直播是 tab 根控制器(没有可 pop 的上级),关掉按钮用 tab 栏切走
        closeButton.isHidden = (navigationController?.viewControllers.count ?? 0) <= 1
        view.addSubview(closeButton)

        emptyLabel.textColor = .gray
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 2
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        emptyRefreshButton.setTitle("刷新", for: .normal)
        emptyRefreshButton.tintColor = UIColor(hex: "BD0CADE2")
        emptyRefreshButton.addTarget(self, action: #selector(reloadTapped), for: .touchUpInside)
        emptyRefreshButton.isHidden = true
        view.addSubview(emptyRefreshButton)
    }

    /// 三个悬浮信息 label:在 interactionView 之前 add,落在手势层下面(不挡手势、面板盖上)。
    private func setupOverlayLabels() {
        for label in [resolutionLabel, timeLabel, netSpeedLabel] {
            label.isHidden = true
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.textColor = .white
            label.shadowColor = .black
            label.shadowOffset = CGSize(width: 0, height: -1)
            view.addSubview(label)
        }
        timeLabel.textAlignment = .right
        netSpeedLabel.textAlignment = .right
    }

    // MARK: 悬浮信息更新(每秒:分辨率 / 时间 / 网速)

    private func startOverlayTimer() {
        stopOverlayTimer()
        overlayTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateOverlay()
        }
        RunLoop.main.add(overlayTimer!, forMode: .common)
        updateOverlay()
    }

    private func stopOverlayTimer() {
        overlayTimer?.invalidate()
        overlayTimer = nil
    }

    private func updateOverlay() {
        let defaults = UserDefaults.standard
        resolutionLabel.text = resolutionText(engine)
        resolutionLabel.isHidden = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
        timeLabel.text = timeFormatter.string(from: Date())
        timeLabel.isHidden = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME)
        netSpeedLabel.text = speedText(engine)
        netSpeedLabel.isHidden = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED)
    }

    private func resolutionText(_ engine: PlaybackEngine?) -> String {
        guard let size = engine?.videoSize, size.width > 0, size.height > 0 else { return "-" }
        return "\(Int(size.width))x\(Int(size.height))"
    }

    private func speedText(_ engine: PlaybackEngine?) -> String {
        let bps = engine?.downloadSpeed ?? 0
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }

    private func setupPanels() {
        let panelColor = UIColor(hex: "141820").withAlphaComponent(0.95)

        // 底部悬浮频道信息条
        channelBanner.alpha = 0
        channelBanner.onSwitchSource = { [weak self] in self?.switchSource(by: 1) }
        view.addSubview(channelBanner)

        leftPanel.backgroundColor = panelColor
        leftPanel.layer.cornerRadius = 12
        leftPanel.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        leftPanel.clipsToBounds = true

        leftDivider.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        epgToggleStrip.text = "节\n目\n»\n信\n息"
        epgToggleStrip.numberOfLines = 0
        epgToggleStrip.textAlignment = .center
        epgToggleStrip.textColor = UIColor.white.withAlphaComponent(0.7)
        epgToggleStrip.font = .systemFont(ofSize: 11, weight: .regular)
        epgToggleStrip.backgroundColor = UIColor.white.withAlphaComponent(0.03)

        configureTable(groupTable)
        configureTable(channelTable)
        configureTable(settingGroupTable)
        configureTable(settingItemTable)
        leftPanel.addSubview(groupTable)
        leftPanel.addSubview(leftDivider)
        leftPanel.addSubview(channelTable)
        leftPanel.addSubview(epgToggleStrip)
        view.addSubview(leftPanel)

        rightPanel.backgroundColor = panelColor
        rightPanel.layer.cornerRadius = 12
        rightPanel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        rightPanel.clipsToBounds = true
        settingDivider.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        rightPanel.addSubview(settingDivider)
        rightPanel.addSubview(settingGroupTable)
        rightPanel.addSubview(settingItemTable)
        view.addSubview(rightPanel)
    }

    private func configureTable(_ table: UITableView) {
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.showsVerticalScrollIndicator = false
        table.insetsContentViewsToSafeArea = false
        table.contentInsetAdjustmentBehavior = .never
        table.register(LivePillCell.self, forCellReuseIdentifier: "cell")
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 40
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        interactionView.addGestureRecognizer(tap)

        let up = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        up.direction = .up
        let down = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        down.direction = .down
        let left = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        left.direction = .left
        let right = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        right.direction = .right
        for g in [up, down, left, right] { interactionView.addGestureRecognizer(g) }
    }

    private func setupNotifications() {
        configObserver = NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] _ in
            self?.reloadData()
        }
        // parseLives 在配置加载后异步完成:configDidReload 发出时列表可能还空,
        // 完成后再 broadcast 一次,直播页据此刷新(否则停在「暂无直播源」)。
        liveObserver = NotificationCenter.default.addObserver(forName: .liveChannelsDidLoad, object: nil, queue: .main) { [weak self] _ in
            self?.reloadData()
        }
    }

    // MARK: - 手势 / 键盘

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        // 屏幕分左/中/右三区,按点击位置开关面板(与 Mac 一致)
        let x = gesture.location(in: view).x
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

    @objc private func handleSwipe(_ gesture: UISwipeGestureRecognizer) {
        switch gesture.direction {
        case .up: switchChannel(by: -1)
        case .down: switchChannel(by: 1)
        case .left: switchSource(by: 1)
        case .right: switchSource(by: -1)
        default: break
        }
    }

    @objc private func keyUp() { switchChannel(by: -1) }
    @objc private func keyDown() { switchChannel(by: 1) }
    @objc private func keyLeft() { switchSource(by: -1) }
    @objc private func keyRight() { switchSource(by: 1) }
    @objc private func keyPlayPause() { togglePlayPause() }
    @objc private func keyEnter() {
        if leftVisible || rightVisible { hidePanels() } else { showLeftPanel() }
    }

    @objc private func closeTapped() {
        stopPlayback()
        navigationController?.popViewController(animated: true)
    }

    @objc private func reloadTapped() { reloadData() }

    // MARK: - 面板显示/隐藏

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
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    private func animatePanels() {
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.2) {
            self.view.layoutIfNeeded()
        }
    }

    private func resetHideTimer() {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.hidePanels() }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: item)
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
        emptyLabel.text = hasData ? "" : "暂无直播源\n(请在 设置 中配置 live_api_url)"
        if !hasData {
            stopPlayback()
            return
        }
        if let oldName, let found = findChannel(named: oldName) {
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

        if groupTable.indexPathForSelectedRow != IndexPath(row: groupIndex, section: 0) {
            groupTable.selectRow(at: IndexPath(row: groupIndex, section: 0), animated: false, scrollPosition: .none)
        }
        // reload 让「当前频道」的高亮(accent 色)随 currentChannelIndex 更新
        channelTable.reloadData()
        channelTable.selectRow(at: IndexPath(row: channelIndex, section: 0), animated: false, scrollPosition: .none)

        rebuildSettingGroups()
        showChannelBanner(index: channelIndex + 1, channel: channel)
        loadURL(channel.currentUrl)
    }

    private func showChannelBanner(index: Int, channel: LiveChannelItem, autoHide: Bool = true) {
        channelBanner.configure(index: index, channel: channel)
        bannerHideWorkItem?.cancel()
        UIView.animate(withDuration: 0.2) { self.channelBanner.alpha = 1 }
        if autoHide {
            let work = DispatchWorkItem { [weak self] in
                UIView.animate(withDuration: 0.3) { self?.channelBanner.alpha = 0 }
            }
            bannerHideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
        }
    }

    #if DEBUG
    func applyPreviewLiveState(mode: String) {
        let cctvNames = ["CCTV1", "CCTV2", "CCTV3", "CCTV4", "CCTV4亚洲", "CCTV5", "CCTV5+", "CCTV6", "CCTV7", "CCTV8"]
        let channels = cctvNames.enumerated().map { idx, n in
            LiveChannelItem(channelName: n, channelUrls: ["https://example.com/\(idx)_1.m3u8", "https://example.com/\(idx)_2.m3u8"])
        }
        groups = [
            LiveChannelGroup(groupName: "收藏频道", channels: []),
            LiveChannelGroup(groupName: "央视频道", channels: channels),
            LiveChannelGroup(groupName: "卫视频道", channels: channels),
            LiveChannelGroup(groupName: "睛彩频道", channels: []),
            LiveChannelGroup(groupName: "咪视界", channels: []),
            LiveChannelGroup(groupName: "历年春晚", channels: []),
            LiveChannelGroup(groupName: "轮播", channels: []),
        ]
        currentGroupIndex = 1
        currentChannelIndex = 3
        currentChannel = channels[3]
        emptyLabel.isHidden = true
        emptyRefreshButton.isHidden = true
        showLoading()
        groupTable.reloadData()
        channelTable.reloadData()
        rebuildSettingGroups()
        if mode == "drawer" {
            leftVisible = true
            rightVisible = false
            channelBanner.alpha = 0
        } else if mode == "menu" {
            leftVisible = false
            rightVisible = true
            channelBanner.alpha = 0
        } else {
            leftVisible = false
            rightVisible = false
            showChannelBanner(index: 4, channel: channels[3], autoHide: false)
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }
    #endif

    private func loadURL(_ urlString: String?) {
        stopPlayback()
        guard let urlString, let url = URL(string: urlString) else {
            handlePlaybackFailure()
            return
        }
        manuallyPaused = false
        showLoading()

        let engine: PlaybackEngine
        let selected = PlayerEngine(rawValue: UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)) ?? .system
        switch selected {
        case .system: engine = SystemPlaybackEngine()
        case .vlc: engine = VLCPlaybackEngine()
        case .ijk: engine = IJKPlaybackEngine()
        }
        engine.aspectRatio = currentScale
        engine.onReady = { [weak self] in
            DispatchQueue.main.async {
                self?.stopConnectTimer()
                self?.startStallMonitoring()
            }
        }
        engine.onFailure = { [weak self] in
            DispatchQueue.main.async { self?.handlePlaybackFailure() }
        }
        self.engine = engine
        view.insertSubview(engine.view, at: 0)
        engine.view.frame = view.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        engine.load(url: url)
        engine.play()
        startConnectTimer()
    }

    /// 播放失败(连接超时/源失败):不做任何自动切换,直接黑屏。
    /// gaveUp 置真避免切 tab 回来自动重启失败的频道;用户手动选台(play)时清零。
    private func handlePlaybackFailure() {
        gaveUp = true
        stopPlayback()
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
        showChannelBanner(index: currentChannelIndex + 1, channel: channel)
        loadURL(channel.currentUrl)
    }

    private func switchSource(by delta: Int) {
        guard let ch = currentChannel, ch.channelUrls.count > 1 else { return }
        nextSource(by: delta)
    }

    private func switchSource(to index: Int) {
        guard var channel = currentChannel else { return }
        guard index >= 0 && index < channel.channelUrls.count else { return }
        LogManager.action(String(describing: Self.self), "切换线路: \(index + 1)")
        channel.sourceIndex = index
        currentChannel = channel
        gaveUp = false
        rebuildSettingGroups()
        showChannelBanner(index: currentChannelIndex + 1, channel: channel)
        loadURL(channel.currentUrl)
    }

    /// 换台:支持换台反转(方向互换)与跨选分类(越过分组边界跳下一/上一分类)。
    private func switchChannel(by delta: Int) {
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
        guard let engine else { return }
        LogManager.action(String(describing: Self.self), "播放/暂停: \(engine.isPlaying ? "暂停" : "播放")")
        if engine.isPlaying {
            engine.pause()
            manuallyPaused = true
            stopStallMonitoring()
            hideLoading()
        } else {
            engine.play()
            manuallyPaused = false
            startStallMonitoring()
        }
    }

    private func stopPlayback() {
        stopConnectTimer()
        stopStallMonitoring()
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
        hideLoading()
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
            sourceItems = (0..<max(1, ch.channelUrls.count)).map { "源\($0 + 1)" }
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
        let liveSources = ApiConfig.shared.liveSourceOptions
        let liveSourceItems = liveSources.isEmpty ? ["默认直播源"] : liveSources.map(\.name)

        settingGroups = [
            SettingGroup(name: "线路选择", items: sourceItems, selectedIndex: sourceIndex),
            SettingGroup(name: "画面比例", items: scales, selectedIndex: scaleIndex),
            SettingGroup(name: "播放解码", items: engines.map(engineLabel), selectedIndex: engineIndex),
            SettingGroup(name: "超时换源", items: timeouts, selectedIndex: timeoutIndex),
            SettingGroup(name: "偏好设置",
                         items: prefs.map { $0.0 + ($0.1 ? "  ✓" : "") },
                         selectedIndex: -1),
            SettingGroup(name: "直播地址", items: liveSourceItems, selectedIndex: 0),
            SettingGroup(name: "退出直播", items: ["确认退出直播"], selectedIndex: -1),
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
        PlayerEngine.available   // iOS 三引擎全可用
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
        // iOS 用文字颜色标当前值/当前组:reload 让 accent 高亮随选中组与当前值刷新
        settingGroupTable.reloadData()
        settingItemTable.reloadData()
        settingGroupTable.selectRow(at: IndexPath(row: position, section: 0),
                                    animated: false, scrollPosition: .none)
        let si = settingGroups[position].selectedIndex
        if si >= 0 {
            settingItemTable.selectRow(at: IndexPath(row: si, section: 0),
                                       animated: false, scrollPosition: .none)
        }
        resetHideTimer()
    }

    /// 点击右列取值:按所在组执行(对齐安卓 clickSettingItem)。
    private func clickSettingItem(_ position: Int) {
        guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return }
        let group = settingGroups[selectedSettingGroupIndex]
        guard group.items.indices.contains(position) else { return }
        // 已选中当前值再点同一项 = 无操作(偏好设置是开关,例外)
        if selectedSettingGroupIndex < 4 && group.selectedIndex == position { return }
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
            updateOverlay()
            settingItemTable.selectRow(at: IndexPath(row: position, section: 0),
                                       animated: false, scrollPosition: .none)
        case 5: // 直播地址
            let opts = ApiConfig.shared.liveSourceOptions
            if opts.indices.contains(position) {
                let liveURL = opts[position].url
                UserDefaults.standard.set(liveURL, forKey: HawkConfig.LIVE_API_URL)
                Task { @MainActor in
                    let vod = UserDefaults.standard.string(forKey: HawkConfig.API_URL) ?? ""
                    try? await ApiConfig.shared.loadConfigs(vodApiUrl: vod, liveApiUrl: liveURL)
                    self.reloadData()
                }
            }
        case 6: // 退出直播
            closeTapped()
            return
        default: break
        }
        resetHideTimer()
    }

    private func togglePreference(_ position: Int) {
        let defaults = UserDefaults.standard
        switch position {
        case 0:
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME),
                         forKey: HawkConfig.LIVE_SHOW_TIME)
        case 1:
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED),
                         forKey: HawkConfig.LIVE_SHOW_NET_SPEED)
        case 2:
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION),
                         forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
        case 3:
            defaults.set(!defaults.bool(forKey: HawkConfig.LIVE_CHANNEL_REVERSE),
                         forKey: HawkConfig.LIVE_CHANNEL_REVERSE)
        case 4:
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
        connectWorkItem?.cancel()
        let defaults = UserDefaults.standard
        let seconds = defaults.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
            ? 10 : defaults.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        let item = DispatchWorkItem { [weak self] in self?.connectTimedOut() }
        connectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(max(1, seconds)), execute: item)
    }

    private func stopConnectTimer() {
        connectWorkItem?.cancel()
        connectWorkItem = nil
    }

    private func connectTimedOut() {
        connectWorkItem = nil
        handlePlaybackFailure()
    }

    // MARK: 卡顿 loading(无遮罩):就绪后每 0.5s 轮询进度,连续 stallDelay 无推进 → 转圈,恢复 → 隐藏。

    private func showLoading() {
        spinner.startAnimating()
        spinner.isHidden = false
    }

    private func hideLoading() {
        spinner.stopAnimating()
        spinner.isHidden = true
    }

    private func startStallMonitoring() {
        stopStallMonitoring()
        hasStartedPlayback = true
        lastPlaybackTime = 0
        silentTicks = 0
        hideLoading()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollPlaybackProgress()
        }
        stallPollTimer = timer
        // .common:面板滚动(拖拽)期间轮询不暂停
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopStallMonitoring() {
        stallPollTimer?.invalidate()
        stallPollTimer = nil
    }

    private func pollPlaybackProgress() {
        guard hasStartedPlayback, let engine else { return }
        // 用户手动暂停(Space)时不判卡顿;播放中进度停走才算
        if manuallyPaused { return }
        let t = engine.currentTime
        if t == lastPlaybackTime {
            silentTicks += 1
            if TimeInterval(silentTicks) * 0.5 >= stallDelay {
                showLoading()
            }
        } else {
            lastPlaybackTime = t
            silentTicks = 0
            hideLoading()
        }
    }
}

// MARK: - UITableView DataSource / Delegate

extension LiveViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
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

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath) as! LivePillCell
        if tableView === groupTable {
            let name = groups.indices.contains(indexPath.row) ? groups[indexPath.row].groupName : ""
            cell.configure(text: name, alignment: .center, style: indexPath.row == currentGroupIndex ? .blueText : .normal)
        } else if tableView === channelTable {
            guard groups.indices.contains(currentGroupIndex),
                  groups[currentGroupIndex].channels.indices.contains(indexPath.row) else { return cell }
            let ch = groups[currentGroupIndex].channels[indexPath.row]
            let text = "\(indexPath.row + 1)   \(ch.channelName)"
            cell.configure(text: text, alignment: .left, style: indexPath.row == currentChannelIndex ? .bluePill : .normal)
        } else if tableView === settingGroupTable {
            let name = settingGroups.indices.contains(indexPath.row) ? settingGroups[indexPath.row].name : ""
            cell.configure(text: name, alignment: .center, style: indexPath.row == selectedSettingGroupIndex ? .bluePill : .normal)
        } else if tableView === settingItemTable {
            guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return cell }
            let group = settingGroups[selectedSettingGroupIndex]
            let items = group.items
            let text = items.indices.contains(indexPath.row) ? items[indexPath.row] : ""
            cell.configure(text: text, alignment: .center, style: group.selectedIndex == indexPath.row ? .blueText : .normal)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        resetHideTimer()
        if tableView === groupTable {
            guard indexPath.row < groups.count else { return }
            currentGroupIndex = indexPath.row
            LogManager.action(String(describing: Self.self), "切换分类: \(groups[indexPath.row].groupName)")
            groupTable.reloadData()
            channelTable.reloadData()
            if !groups[currentGroupIndex].channels.isEmpty {
                channelTable.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
            }
        } else if tableView === channelTable {
            guard groups.indices.contains(currentGroupIndex),
                  indexPath.row < groups[currentGroupIndex].channels.count else { return }
            LogManager.action(String(describing: Self.self), "选台: \(groups[currentGroupIndex].channels[indexPath.row].channelName)")
            play(groupIndex: currentGroupIndex, channelIndex: indexPath.row)
        } else if tableView === settingGroupTable {
            guard indexPath.row < settingGroups.count else { return }
            if indexPath.row == 6 {
                closeTapped()
                return
            }
            selectSettingGroup(indexPath.row)
        } else if tableView === settingItemTable {
            clickSettingItem(indexPath.row)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if leftVisible || rightVisible { resetHideTimer() }
    }
}

// MARK: - 直播面板胶囊 Cell（对齐 `geny_live_drawer.png` 与 `geny_live_menu.png`）

private final class LivePillCell: UITableViewCell {
    enum Style { case normal, blueText, bluePill }
    private let pill = UIView()
    private let label = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        pill.layer.cornerRadius = 10
        pill.clipsToBounds = true
        contentView.addSubview(pill)
        label.lineBreakMode = .byTruncatingTail
        pill.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, alignment: NSTextAlignment, style: Style) {
        label.text = text
        label.textAlignment = alignment
        switch style {
        case .normal:
            pill.backgroundColor = .clear
            label.textColor = .white
            label.font = .systemFont(ofSize: 14, weight: .regular)
        case .blueText:
            pill.backgroundColor = .clear
            label.textColor = UIColor(hex: "1890FF")
            label.font = .systemFont(ofSize: 14, weight: .semibold)
        case .bluePill:
            pill.backgroundColor = UIColor(hex: "1890FF")
            label.textColor = .white
            label.font = .systemFont(ofSize: 14, weight: .semibold)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = contentView.bounds.insetBy(dx: 8, dy: 3)
        label.frame = pill.bounds.insetBy(dx: 10, dy: 0)
    }
}

// MARK: - 直播底部悬浮频道信息卡片（像素级对齐 `geny_live.png`）

private final class LiveChannelBannerView: UIView {
    var onSwitchSource: (() -> Void)?

    private let logoBox = UIView()
    private let logoLabel = UILabel()
    private let titleLabel = UILabel()
    private let epgNowLabel = UILabel()
    private let epgNextLabel = UILabel()
    private let sourceBadge = UIButton(type: .system)
    private let hintBadge = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.84)
        layer.cornerRadius = 8
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        clipsToBounds = true

        logoBox.backgroundColor = UIColor(hex: "1A1C20")
        logoBox.layer.cornerRadius = 6
        addSubview(logoBox)

        logoLabel.textColor = .white
        logoLabel.font = .systemFont(ofSize: 12, weight: .bold)
        logoLabel.textAlignment = .center
        logoLabel.numberOfLines = 2
        logoBox.addSubview(logoLabel)

        addSubview(titleLabel)

        epgNowLabel.textColor = .white
        epgNowLabel.font = .systemFont(ofSize: 12)
        epgNowLabel.lineBreakMode = .byTruncatingTail
        addSubview(epgNowLabel)

        epgNextLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        epgNextLabel.font = .systemFont(ofSize: 11.5)
        epgNextLabel.lineBreakMode = .byTruncatingTail
        addSubview(epgNextLabel)

        sourceBadge.setTitleColor(.white, for: .normal)
        sourceBadge.titleLabel?.font = .systemFont(ofSize: 11)
        sourceBadge.layer.cornerRadius = 4
        sourceBadge.layer.borderWidth = 0.8
        sourceBadge.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        sourceBadge.addTarget(self, action: #selector(tapSource), for: .touchUpInside)
        addSubview(sourceBadge)

        hintBadge.text = "上下换台 · 左右换源"
        hintBadge.textColor = UIColor.white.withAlphaComponent(0.85)
        hintBadge.font = .systemFont(ofSize: 11)
        hintBadge.textAlignment = .center
        hintBadge.layer.cornerRadius = 4
        hintBadge.layer.borderWidth = 0.8
        hintBadge.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        addSubview(hintBadge)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(index: Int, channel: LiveChannelItem) {
        logoLabel.text = String(channel.channelName.prefix(6))
        let att = NSMutableAttributedString(string: "\(index)", attributes: [
            .foregroundColor: UIColor(hex: "F5A623"),
            .font: UIFont.systemFont(ofSize: 18, weight: .bold),
        ])
        att.append(NSAttributedString(string: " | ", attributes: [
            .foregroundColor: UIColor.white.withAlphaComponent(0.45),
            .font: UIFont.systemFont(ofSize: 16, weight: .regular),
        ]))
        att.append(NSAttributedString(string: channel.channelName, attributes: [
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 18, weight: .bold),
        ]))
        titleLabel.attributedText = att

        let cal = Calendar.current
        let hour = cal.component(.hour, from: Date())
        let nextHour = (hour + 1) % 24
        epgNowLabel.text = String(format: "%02d:00 - %02d:59  精彩节目-暂未提供节目预告信息", hour, hour)
        epgNextLabel.text = String(format: "%02d:00 - %02d:59  精彩节目-暂未提供节目预告信息", nextHour, nextHour)

        let total = max(1, channel.channelUrls.count)
        let cur = min(total, channel.sourceIndex + 1)
        sourceBadge.setTitle("线路 \(cur)/\(total)", for: .normal)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad: CGFloat = 12
        let logoSide = bounds.height - pad * 2
        logoBox.frame = CGRect(x: pad, y: pad, width: logoSide, height: logoSide)
        logoLabel.frame = logoBox.bounds.insetBy(dx: 4, dy: 4)

        let hintW: CGFloat = 112
        let srcW: CGFloat = 58
        let rightGap: CGFloat = 6
        hintBadge.frame = CGRect(x: bounds.width - pad - hintW, y: pad + 2, width: hintW, height: 20)
        sourceBadge.frame = CGRect(x: hintBadge.frame.minX - rightGap - srcW, y: pad + 2, width: srcW, height: 20)

        let tx = logoBox.frame.maxX + 12
        titleLabel.frame = CGRect(x: tx, y: pad, width: max(80, sourceBadge.frame.minX - tx - 8), height: 22)
        let epgW = max(100, bounds.width - tx - pad)
        epgNowLabel.frame = CGRect(x: tx, y: titleLabel.frame.maxY + 4, width: epgW, height: 16)
        epgNextLabel.frame = CGRect(x: tx, y: epgNowLabel.frame.maxY + 2, width: epgW, height: 16)
    }

    @objc private func tapSource() { onSwitchSource?() }
}
