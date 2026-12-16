import AVKit
import Darwin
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

    // MARK: 悬浮信息(四角无背景大号白字:左上角分辨率 / 左下角FPS / 右上角时间 / 右下角网速;开关在「偏好设置」)
    private let resolutionLabel = UILabel()
    private let fpsLabel = UILabel()
    private let timeLabel = UILabel()
    private let netSpeedLabel = UILabel()
    private var overlayTimer: Timer?
    private var lastInterfaceRxMap: [String: UInt32] = [:]
    private var lastInterfaceSampleTime: TimeInterval = 0
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: 底部悬浮频道信息条（对齐影视仓 `geny_live.png`）
    private let channelBanner = LiveChannelBannerView()
    private var bannerHideWorkItem: DispatchWorkItem?

    // MARK: 左侧面板(分类 + 频道 + 右侧竖排节目信息条，对齐 `geny_live_drawer.png`)
    private let leftPanel = UIView()
    private let leftDivider = UIView()
    private let epgMidDivider = UIView()
    private let epgToggleStrip = UILabel()
    private let groupTitleLabel = UILabel()
    private let channelTitleLabel = UILabel()
    private let groupTable = UITableView(frame: .zero, style: .plain)
    private let channelTable = UITableView(frame: .zero, style: .plain)
    private let epgDateTable = UITableView(frame: .zero, style: .plain)
    private let epgProgramTable = UITableView(frame: .zero, style: .plain)
    private var leftVisible = false
    private var epgMode = false
    private var epgDates: [(display: String, apiDate: String, isToday: Bool)] = []
    private var selectedEpgDateIndex = 0
    fileprivate struct EpgProgram {
        enum Status { case past, live, upcoming }
        let id: String
        let timeRange: String
        let title: String
        let status: Status
    }
    private var epgPrograms: [EpgProgram] = []
    private var reservedProgramIds: Set<String> = []
    private var epgLoadTask: Task<Void, Never>?
    private let toastLabel = UILabel()
    private var toastWorkItem: DispatchWorkItem?
    private var sourceRetryCount = 0

    // MARK: 右侧面板(设置:设置组 + 取值 双列表,对齐安卓 tvRightSettingLayout)
    private let rightPanel = UIView()
    private let settingTitleLabel = UILabel()
    private let settingDivider = UIView()
    private let settingGroupTable = UITableView(frame: .zero, style: .plain)
    private let settingItemTable = UITableView(frame: .zero, style: .plain)
    private var rightVisible = false
    /// 右侧一组设置:name 显示在右列,items 显示在左列(选中组)。activeIndices = 亮蓝高亮的项集合。
    private struct SettingGroup {
        let name: String
        let items: [String]
        let activeIndices: Set<Int>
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
        updateOverlay()
        startOverlayTimer()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        rebuildSettingGroups()
        updateOverlay()
        startOverlayTimer()
    }

    override func viewDidAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidAppear(animated)
        startOverlayTimer()
        if engine == nil {
            // 离开直播页(切 tab / 弹窗)回来后引擎已停:重新播放当前频道。
            // gaveUp 时停住,等用户手动选台,避免失败的频道自动重启。
            guard !gaveUp else { return }
            if let ch = currentChannel { loadURL(ch.currentUrl) }
        } else {
            engine?.play()
        }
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

        // 左侧面板：普通模式（分组 | 频道 | 节目»信息） vs EPG 模式（更多«节目 | 频道 | 日期 | 节目单）
        let safeL = view.safeAreaInsets.left
        let stripW: CGFloat = 26
        groupTitleLabel.frame = .zero
        channelTitleLabel.frame = .zero
        if epgMode {
            let channelW: CGFloat = 172
            let dateW: CGFloat = 80
            let progW: CGFloat = min(260, max(200, w - safeL - stripW - channelW - dateW - 50))
            let lw = safeL + stripW + channelW + dateW + progW
            leftPanel.frame = CGRect(x: leftVisible ? 0 : -lw, y: 0, width: lw, height: h)
            groupTable.isHidden = true
            epgDateTable.isHidden = false
            epgProgramTable.isHidden = false
            epgMidDivider.isHidden = false

            epgToggleStrip.text = "更\n多\n«\n节\n目"
            epgToggleStrip.frame = CGRect(x: safeL, y: 0, width: stripW, height: h)
            leftDivider.frame = CGRect(x: safeL + stripW, y: 0, width: 0.5, height: h)
            channelTable.frame = CGRect(x: safeL + stripW + 1, y: 10, width: channelW - 1, height: h - 20)
            epgMidDivider.frame = CGRect(x: safeL + stripW + channelW, y: 0, width: 0.5, height: h)
            epgDateTable.frame = CGRect(x: safeL + stripW + channelW + 1, y: 10, width: dateW - 1, height: h - 20)
            epgProgramTable.frame = CGRect(x: safeL + stripW + channelW + dateW, y: 10, width: progW, height: h - 20)
        } else {
            let groupW: CGFloat = 112
            let channelW: CGFloat = max(170, leftPanelWidth - groupW - stripW)
            let lw = safeL + groupW + channelW + stripW
            leftPanel.frame = CGRect(x: leftVisible ? 0 : -lw, y: 0, width: lw, height: h)
            groupTable.isHidden = false
            epgDateTable.isHidden = true
            epgProgramTable.isHidden = true
            epgMidDivider.isHidden = true

            epgToggleStrip.text = "节\n目\n»\n信\n息"
            groupTable.frame = CGRect(x: safeL, y: 10, width: groupW, height: h - 20)
            leftDivider.frame = CGRect(x: safeL + groupW, y: 0, width: 0.5, height: h)
            channelTable.frame = CGRect(x: safeL + groupW + 1, y: 10, width: channelW - 1, height: h - 20)
            epgToggleStrip.frame = CGRect(x: lw - stripW, y: 0, width: stripW, height: h)
        }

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

        // 四角悬浮信息(开关在「偏好设置」):左上分辨率 / 左下FPS / 右上时间 / 右下网速（避开横屏安全区）
        let safeB = view.safeAreaInsets.bottom
        let leftX = max(18, safeL + 10)
        let rightMargin = max(18, safeR + 10)
        let topY = max(12, top + 10)
        let bottomY = h - max(14, safeB + 10) - 28
        resolutionLabel.frame = CGRect(x: leftX, y: topY, width: 180, height: 28)
        fpsLabel.frame = CGRect(x: leftX, y: bottomY, width: 140, height: 28)
        timeLabel.frame = CGRect(x: w - rightMargin - 160, y: topY, width: 160, height: 28)
        netSpeedLabel.frame = CGRect(x: w - rightMargin - 160, y: bottomY, width: 160, height: 28)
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
        spinner.isUserInteractionEnabled = false
        view.addSubview(spinner)

        // 悬浮信息 label:在交互层之前 add,落在手势层下面(不挡手势、面板盖上)。
        setupOverlayLabels()

        // 交互层:盖在引擎上、面板下;收手势。必须在按钮之前添加,
        // 这样按钮(后添加)压在它上面能正常响应点击。
        interactionView.isUserInteractionEnabled = true
        view.addSubview(interactionView)

        // 直播页去掉左上角关闭按钮（通过右侧控制菜单「退出直播」或手势返回）
        closeButton.isHidden = true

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

    /// 四个角落悬浮信息 label:纯白色大号文案、无半透明背景（带轻阴影保证亮画面可读），落在手势层下面不挡交互。
    private func setupOverlayLabels() {
        for label in [resolutionLabel, fpsLabel, timeLabel, netSpeedLabel] {
            label.isHidden = true
            label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
            label.textColor = .white
            label.backgroundColor = .clear
            label.shadowColor = UIColor.black.withAlphaComponent(0.75)
            label.shadowOffset = CGSize(width: 0, height: 1)
            label.isUserInteractionEnabled = false
            view.addSubview(label)
        }
        resolutionLabel.textAlignment = .left
        fpsLabel.textAlignment = .left
        timeLabel.textAlignment = .right
        netSpeedLabel.textAlignment = .right
    }

    // MARK: 悬浮信息更新(每秒:分辨率 / FPS / 时间 / 网速)

    private func startOverlayTimer() {
        stopOverlayTimer()
        lastInterfaceRxMap = Self.currentInterfaceRxMap()
        lastInterfaceSampleTime = Date().timeIntervalSinceReferenceDate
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
        let showRes = defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
        let showFPS = defaults.bool(forKey: HawkConfig.LIVE_SHOW_FPS)
        let showTime = defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME)
        let showSpeed = defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED)

        resolutionLabel.isHidden = !showRes
        if showRes { resolutionLabel.text = resolutionText(engine) }

        fpsLabel.isHidden = !showFPS
        if showFPS { fpsLabel.attributedText = fpsAttributedText(engine) }

        timeLabel.isHidden = !showTime
        if showTime { timeLabel.text = timeFormatter.string(from: Date()) }

        netSpeedLabel.isHidden = !showSpeed
        if showSpeed { netSpeedLabel.text = speedText(engine) }
    }

    private func resolutionText(_ engine: PlaybackEngine?) -> String {
        guard let size = engine?.videoSize, size.width > 0, size.height > 0 else { return "" }
        return "\(Int(size.width))x\(Int(size.height))"
    }

    private func fpsAttributedText(_ engine: PlaybackEngine?) -> NSAttributedString {
        let fps = engine?.videoFPS ?? 0
        guard fps > 0 else { return NSAttributedString(string: "") }
        let numColor: UIColor
        if fps >= 48 {
            numColor = UIColor(hex: "00E5FF")   // 高帧率 50/60fps：青蓝
        } else if fps >= 24 {
            numColor = UIColor(hex: "34C759")   // 正常流畅 24~47fps：亮绿
        } else if fps >= 15 {
            numColor = UIColor(hex: "FFD60A")   // 偏低 15~23fps：亮黄
        } else {
            numColor = UIColor(hex: "FF453A")   // 卡顿 <15fps：亮红
        }
        let result = NSMutableAttributedString(
            string: String(format: "%.0f", fps),
            attributes: [.foregroundColor: numColor]
        )
        result.append(NSAttributedString(
            string: " FPS",
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.9)]
        ))
        return result
    }

    private func speedText(_ engine: PlaybackEngine?) -> String {
        // 对齐安卓 TrafficStats.getTotalRxBytes()：统一使用系统非回环物理网卡（Wi-Fi en* / 蜂窝 pdp_ip*）
        // 实时每秒下行字节增量，避免 libVLC inputBitrate 单位偏差导致显示个位数 B/s。
        let now = Date().timeIntervalSinceReferenceDate
        let curMap = Self.currentInterfaceRxMap()
        let dt = now - lastInterfaceSampleTime
        var deltaBytes: UInt64 = 0
        if dt > 0.2, !lastInterfaceRxMap.isEmpty {
            for (iface, curVal) in curMap {
                if let prevVal = lastInterfaceRxMap[iface] {
                    // if_data.ifi_ibytes 为 UInt32，用 wrapping 减法正确处理 4GB 回绕
                    deltaBytes &+= UInt64(curVal &- prevVal)
                }
            }
        }
        lastInterfaceRxMap = curMap
        lastInterfaceSampleTime = now

        let bps = dt > 0.2 ? (Double(deltaBytes) / dt) : 0
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }

    /// 采集当前活跃物理网卡（Wi-Fi `en*` / 蜂窝 `pdp_ip*`）的累计接收字节数（`UInt32`）。
    private static func currentInterfaceRxMap() -> [String: UInt32] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [:] }
        defer { freeifaddrs(ifaddr) }
        var result: [String: UInt32] = [:]
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let addr = cur.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let namePtr = cur.pointee.ifa_name,
               let data = cur.pointee.ifa_data {
                let name = String(cString: namePtr)
                // 仅统计真实物理出口网卡，避免 utun/awdl/llw 与 en0 重复计双倍流量
                if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                    let netData = data.assumingMemoryBound(to: if_data.self).pointee
                    result[name] = netData.ifi_ibytes
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return result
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
        epgMidDivider.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        epgToggleStrip.text = "节\n目\n»\n信\n息"
        epgToggleStrip.numberOfLines = 0
        epgToggleStrip.textAlignment = .center
        epgToggleStrip.textColor = UIColor.white.withAlphaComponent(0.75)
        epgToggleStrip.font = .systemFont(ofSize: 11, weight: .medium)
        epgToggleStrip.backgroundColor = UIColor.white.withAlphaComponent(0.03)
        epgToggleStrip.isUserInteractionEnabled = true
        epgToggleStrip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleEpgMode)))

        configureTable(groupTable)
        configureTable(channelTable)
        configureTable(epgDateTable)
        configureTable(epgProgramTable)
        epgProgramTable.register(LiveEpgCell.self, forCellReuseIdentifier: "epgCell")
        epgProgramTable.rowHeight = 46
        configureTable(settingGroupTable)
        configureTable(settingItemTable)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleChannelLongPress(_:)))
        longPress.minimumPressDuration = 0.5
        channelTable.addGestureRecognizer(longPress)

        leftPanel.addSubview(groupTable)
        leftPanel.addSubview(leftDivider)
        leftPanel.addSubview(channelTable)
        leftPanel.addSubview(epgMidDivider)
        leftPanel.addSubview(epgDateTable)
        leftPanel.addSubview(epgProgramTable)
        leftPanel.addSubview(epgToggleStrip)
        view.addSubview(leftPanel)

        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        toastLabel.textColor = .white
        toastLabel.font = .systemFont(ofSize: 13, weight: .medium)
        toastLabel.textAlignment = .center
        toastLabel.layer.cornerRadius = 14
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        view.addSubview(toastLabel)

        buildEpgDates()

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
        LogManager.action(String(describing: Self.self), "退出直播")
        hidePanels()
        stopPlayback()
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else if presentingViewController != nil {
            dismiss(animated: true)
        } else if let nav = navigationController {
            nav.setViewControllers([HomeViewController()], animated: true)
        }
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
        let oldGroup = groups.indices.contains(currentGroupIndex) ? groups[currentGroupIndex].groupName : nil
        groups = buildGroupsWithFavorites(from: ApiConfig.shared.liveChannelGroupList)
        groupTable.reloadData()
        channelTable.reloadData()
        rebuildSettingGroups()

        let hasData = groups.contains { !$0.channels.isEmpty }
        emptyLabel.isHidden = hasData
        emptyRefreshButton.isHidden = hasData
        emptyLabel.text = hasData ? "" : "暂无直播源\n(请点击右侧「直播地址」添加)"
        if !hasData {
            stopPlayback()
            return
        }
        if let oldName, let found = findChannel(named: oldName, preferredGroup: oldGroup) {
            play(groupIndex: found.g, channelIndex: found.c)
        } else {
            restoreOrPlayFirst()
        }
    }

    // MARK: - 收藏频道与 EPG 节目单

    private static let favChannelDefaultsKey = "tvbox_live_fav_channel_names"

    private var favoriteChannelNames: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.favChannelDefaultsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.favChannelDefaultsKey) }
    }

    private func buildGroupsWithFavorites(from raw: [LiveChannelGroup]) -> [LiveChannelGroup] {
        let favSet = Set(favoriteChannelNames)
        var favChannels: [LiveChannelItem] = []
        var seen: Set<String> = []
        for g in raw where g.groupName != "收藏频道" {
            for ch in g.channels where favSet.contains(ch.channelName) && !seen.contains(ch.channelName) {
                favChannels.append(ch)
                seen.insert(ch.channelName)
            }
        }
        let filtered = raw.filter { $0.groupName != "收藏频道" }
        guard !filtered.isEmpty else { return [] }
        return [LiveChannelGroup(groupName: "收藏频道", channels: favChannels)] + filtered
    }

    @objc private func handleChannelLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let pt = gesture.location(in: channelTable)
        guard let ip = channelTable.indexPathForRow(at: pt),
              groups.indices.contains(currentGroupIndex),
              groups[currentGroupIndex].channels.indices.contains(ip.row) else { return }
        let ch = groups[currentGroupIndex].channels[ip.row]
        var names = favoriteChannelNames
        if let idx = names.firstIndex(of: ch.channelName) {
            names.remove(at: idx)
            favoriteChannelNames = names
            showToast("已取消收藏 \(ch.channelName)")
        } else {
            names.append(ch.channelName)
            favoriteChannelNames = names
            showToast("已收藏 \(ch.channelName)")
        }
        // 同步刷新「收藏频道」分组（index 0）
        if !groups.isEmpty && groups[0].groupName == "收藏频道" {
            let favSet = Set(names)
            var favChannels: [LiveChannelItem] = []
            var seen: Set<String> = []
            for g in groups.dropFirst() {
                for item in g.channels where favSet.contains(item.channelName) && !seen.contains(item.channelName) {
                    favChannels.append(item)
                    seen.insert(item.channelName)
                }
            }
            groups[0] = LiveChannelGroup(groupName: "收藏频道", channels: favChannels)
            if currentGroupIndex == 0 {
                channelTable.reloadData()
            }
        }
        resetHideTimer()
    }

    @objc private func toggleEpgMode() {
        epgMode.toggle()
        if epgMode {
            loadEpgForCurrentChannel()
        }
        animatePanels()
        resetHideTimer()
    }

    private func buildEpgDates() {
        let cal = Calendar.current
        let today = Date()
        let dispFmt = DateFormatter(); dispFmt.dateFormat = "MM-dd"
        let apiFmt = DateFormatter(); apiFmt.dateFormat = "yyyy-MM-dd"
        epgDates = (-3...4).compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: offset, to: today) else { return nil }
            return (dispFmt.string(from: d), apiFmt.string(from: d), offset == 0)
        }
        selectedEpgDateIndex = epgDates.firstIndex(where: \.isToday) ?? 0
    }

    private func loadEpgForCurrentChannel() {
        epgLoadTask?.cancel()
        guard epgDates.indices.contains(selectedEpgDateIndex) else { return }
        let dateEntry = epgDates[selectedEpgDateIndex]
        let channelName = currentChannel?.channelName ?? ""

        // 先展示影视仓标准逐小时占位，再尝试异步拉取真实 EPG 覆盖
        epgPrograms = buildFallbackEpg(dateEntry: dateEntry)
        epgDateTable.reloadData()
        epgProgramTable.reloadData()
        scrollEpgToLiveRow()

        guard !channelName.isEmpty else { return }
        let encodedCh = channelName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? channelName
        let urlStr = "https://epg.112114.xyz/?ch=\(encodedCh)&date=\(dateEntry.apiDate)"
        epgLoadTask = Task { [weak self] in
            guard let url = URL(string: urlStr) else { return }
            var req = URLRequest(url: url, timeoutInterval: 4)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["epg_data"] as? [[String: Any]], !arr.isEmpty else { return }
            let nowMin = Self.currentMinutesOfDay()
            let parsed: [EpgProgram] = arr.enumerated().compactMap { idx, item in
                let start = (item["start"] as? String) ?? ""
                let end = (item["end"] as? String) ?? ""
                let title = (item["title"] as? String) ?? ""
                guard !start.isEmpty && !title.isEmpty else { return nil }
                let range = end.isEmpty ? start : "\(start)-\(end)"
                let status: EpgProgram.Status
                if dateEntry.isToday {
                    let sMin = Self.parseMinutes(start)
                    let eMin = Self.parseMinutes(end)
                    if nowMin >= sMin && nowMin < max(eMin, sMin + 1) {
                        status = .live
                    } else if nowMin < sMin {
                        status = .upcoming
                    } else {
                        status = .past
                    }
                } else {
                    status = selectedEpgDateIndex < (epgDates.firstIndex(where: \.isToday) ?? 0) ? .past : .upcoming
                }
                return EpgProgram(id: "\(channelName)_\(dateEntry.apiDate)_\(idx)", timeRange: range, title: title, status: status)
            }
            guard !Task.isCancelled, !parsed.isEmpty else { return }
            await MainActor.run {
                self?.epgPrograms = parsed
                self?.epgProgramTable.reloadData()
                self?.scrollEpgToLiveRow()
            }
        }
    }

    private func buildFallbackEpg(dateEntry: (display: String, apiDate: String, isToday: Bool)) -> [EpgProgram] {
        let nowHour = Calendar.current.component(.hour, from: Date())
        let todayIdx = epgDates.firstIndex(where: \.isToday) ?? 0
        return (0..<24).map { h in
            let range = String(format: "%02d:00-%02d:59", h, h)
            let status: EpgProgram.Status
            if dateEntry.isToday {
                status = (h == nowHour) ? .live : (h < nowHour ? .past : .upcoming)
            } else {
                status = selectedEpgDateIndex < todayIdx ? .past : .upcoming
            }
            return EpgProgram(id: "fb_\(dateEntry.apiDate)_\(h)", timeRange: range, title: "精彩节目-暂未提供节目预告信息", status: status)
        }
    }

    private func scrollEpgToLiveRow() {
        if let idx = epgPrograms.firstIndex(where: { $0.status == .live }) {
            let ip = IndexPath(row: idx, section: 0)
            DispatchQueue.main.async { [weak self] in
                self?.epgProgramTable.scrollToRow(at: ip, at: .middle, animated: false)
            }
        }
    }

    private static func currentMinutesOfDay() -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private static func parseMinutes(_ hhmm: String) -> Int {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return 0 }
        return parts[0] * 60 + parts[1]
    }

    private func showToast(_ text: String) {
        toastLabel.text = "  \(text)  "
        toastLabel.sizeToFit()
        let w = min(view.bounds.width - 60, toastLabel.bounds.width + 24)
        let h: CGFloat = 32
        toastLabel.frame = CGRect(x: (view.bounds.width - w) / 2, y: view.bounds.height - 64, width: w, height: h)
        toastWorkItem?.cancel()
        UIView.animate(withDuration: 0.15) { self.toastLabel.alpha = 1 }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.toastLabel.alpha = 0 }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private static let lastGroupDefaultsKey = "tvbox_live_last_group_name"

    private func restoreOrPlayFirst() {
        guard groups.contains(where: { !$0.channels.isEmpty }) else {
            stopPlayback()
            return
        }
        let last = UserDefaults.standard.string(forKey: HawkConfig.LIVE_CHANNEL) ?? ""
        let lastGroup = UserDefaults.standard.string(forKey: Self.lastGroupDefaultsKey)
        if !last.isEmpty, let found = findChannel(named: last, preferredGroup: lastGroup) {
            play(groupIndex: found.g, channelIndex: found.c)
            return
        }
        // 对齐安卓 initLiveState:跳过空分组（如未收藏时的「收藏频道」）与密码分组，取第一组第一个可用频道
        for (gi, g) in groups.enumerated() where !g.isPassword && !g.channels.isEmpty {
            play(groupIndex: gi, channelIndex: 0)
            return
        }
        if let firstNonEmpty = groups.firstIndex(where: { !$0.channels.isEmpty }) {
            play(groupIndex: firstNonEmpty, channelIndex: 0)
        }
    }

    private func findChannel(named name: String, preferredGroup: String? = nil) -> (g: Int, c: Int)? {
        // 1. 优先匹配上次播放的分组 + 频道名，避免被前面分组的同名频道抢占
        if let preferredGroup, !preferredGroup.isEmpty {
            for (gi, g) in groups.enumerated() where g.groupName == preferredGroup {
                if let ci = g.channels.firstIndex(where: { $0.channelName == name }) {
                    return (gi, ci)
                }
            }
        }
        // 2. 兜底全分组按频道名查找（优先跳过「收藏频道」分组）
        for (gi, g) in groups.enumerated() where g.groupName != "收藏频道" {
            if let ci = g.channels.firstIndex(where: { $0.channelName == name }) {
                return (gi, ci)
            }
        }
        for (gi, g) in groups.enumerated() {
            if let ci = g.channels.firstIndex(where: { $0.channelName == name }) {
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
        sourceRetryCount = 0

        UserDefaults.standard.set(channel.channelName, forKey: HawkConfig.LIVE_CHANNEL)
        UserDefaults.standard.set(groups[groupIndex].groupName, forKey: Self.lastGroupDefaultsKey)

        if groupTable.indexPathForSelectedRow != IndexPath(row: groupIndex, section: 0) {
            groupTable.selectRow(at: IndexPath(row: groupIndex, section: 0), animated: false, scrollPosition: .none)
        }
        // reload 让「当前频道」的高亮(accent 色)随 currentChannelIndex 更新
        channelTable.reloadData()
        channelTable.selectRow(at: IndexPath(row: channelIndex, section: 0), animated: false, scrollPosition: .none)

        if epgMode { loadEpgForCurrentChannel() }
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
            epgMode = false
            leftVisible = true
            rightVisible = false
            channelBanner.alpha = 0
        } else if mode == "epg" {
            epgMode = true
            leftVisible = true
            rightVisible = false
            channelBanner.alpha = 0
            epgPrograms = buildFallbackEpg(dateEntry: epgDates[selectedEpgDateIndex])
            epgDateTable.reloadData()
            epgProgramTable.reloadData()
            scrollEpgToLiveRow()
        } else if mode == "menu" || mode == "scale" || mode == "decode" || mode == "timeout" || mode == "pref" || mode == "address" {
            epgMode = false
            leftVisible = false
            rightVisible = true
            channelBanner.alpha = 0
            if mode == "address" {
                selectSettingGroup(0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.presentLiveAddressDialog(previewMock: true)
                }
            } else {
                let map: [String: Int] = ["menu": 0, "scale": 1, "decode": 2, "timeout": 3, "pref": 4]
                selectSettingGroup(map[mode] ?? 0)
            }
        } else {
            epgMode = false
            leftVisible = false
            rightVisible = false
            showChannelBanner(index: 4, channel: channels[3], autoHide: false)
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    func triggerRealLiveTest(action: String) {
        reloadData()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            switch action {
            case "drawer":
                self.epgMode = false
                self.leftVisible = true
                self.rightVisible = false
                self.view.setNeedsLayout()
            case "menu":
                self.epgMode = false
                self.leftVisible = false
                self.rightVisible = true
                self.selectSettingGroup(0)
                self.view.setNeedsLayout()
            case "scale":
                self.epgMode = false
                self.leftVisible = false
                self.rightVisible = true
                self.selectSettingGroup(1)
                self.view.setNeedsLayout()
            case "switchChannel":
                // 真实切台到下一频道并显示频道信息条
                if self.currentGroupIndex < self.groups.count, self.groups[self.currentGroupIndex].channels.count > 1 {
                    self.play(groupIndex: self.currentGroupIndex, channelIndex: 1)
                }
            default:
                break
            }
        }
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
        let hwDecode = UserDefaults.standard.object(forKey: "tvbox_live_hw_decode") == nil
            ? true : UserDefaults.standard.bool(forKey: "tvbox_live_hw_decode")
        switch selected {
        case .system: engine = SystemPlaybackEngine()
        case .vlc: engine = VLCPlaybackEngine()
        case .ijk: engine = IJKPlaybackEngine()
        }
        engine.hardwareDecode = hwDecode
        engine.aspectRatio = currentScale
        engine.onReady = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if !self.manuallyPaused { self.engine?.play() }
                self.stopConnectTimer()
                self.startStallMonitoring()
                self.updateOverlay()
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

    // MARK: 右侧设置(像素级对齐影视仓 7 组设置)

    private static let timeoutOptions: [Int] = [5, 10, 15, 20, 25, 30, 60]
    private static let decodeOptions: [(title: String, engine: PlayerEngine, hwDecode: Bool)] = [
        ("系统", .system, true),
        ("VLC硬解", .vlc, true),
        ("VLC软解", .vlc, false),
        ("IJK硬解", .ijk, true),
        ("IJK软解", .ijk, false),
    ]

    private func rebuildSettingGroups() {
        let defaults = UserDefaults.standard
        let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
        let timeouts = Self.timeoutOptions.map { "\($0)s" }

        // 1. 线路选择
        var sourceItems: [String] = []
        var sourceActive: Set<Int> = []
        if let ch = currentChannel {
            sourceItems = (0..<max(1, ch.channelUrls.count)).map { "源\($0 + 1)" }
            sourceActive = [ch.channelUrls.count > 1 ? ch.sourceIndex : 0]
        }

        // 2. 画面比例
        let scaleIndex = min(max(0, defaults.integer(forKey: HawkConfig.LIVE_SCALE)), scales.count - 1)

        // 3. 播放解码（系统 / VLC硬解 / VLC软解 / IJK硬解 / IJK软解）
        let raw = defaults.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)
        let currentEngine = PlayerEngine(rawValue: raw) ?? .system
        let hwDecode = defaults.object(forKey: "tvbox_live_hw_decode") == nil ? true : defaults.bool(forKey: "tvbox_live_hw_decode")
        let decodeIndex = Self.decodeOptions.firstIndex(where: { $0.engine == currentEngine && ($0.engine == .system || $0.hwDecode == hwDecode) }) ?? 0

        // 4. 超时换源（含 60s）
        let timeoutIndex = connectTimeoutIndex(defaults)

        // 5. 偏好设置（6 项：亮蓝字开启 / 白字关闭）
        let prefFlags: [Bool] = [
            defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME),
            defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED),
            defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION),
            defaults.bool(forKey: HawkConfig.LIVE_SHOW_FPS),
            defaults.bool(forKey: HawkConfig.LIVE_CHANNEL_REVERSE),
            defaults.bool(forKey: HawkConfig.LIVE_CROSS_GROUP),
        ]
        let prefActive = Set(prefFlags.enumerated().compactMap { $0.element ? $0.offset : nil })

        settingGroups = [
            SettingGroup(name: "线路选择", items: sourceItems, activeIndices: sourceActive),
            SettingGroup(name: "画面比例", items: scales, activeIndices: [scaleIndex]),
            SettingGroup(name: "播放解码", items: Self.decodeOptions.map(\.title), activeIndices: [decodeIndex]),
            SettingGroup(name: "超时换源", items: timeouts, activeIndices: [timeoutIndex]),
            SettingGroup(name: "偏好设置", items: ["显示时间", "显示网速", "分辨率显示", "FPS显示", "换台反转", "跨选分类"], activeIndices: prefActive),
            SettingGroup(name: "直播地址", items: [], activeIndices: []),
            SettingGroup(name: "退出直播", items: [], activeIndices: []),
        ]
        settingGroupTable.reloadData()
        if !settingGroups.indices.contains(selectedSettingGroupIndex) {
            selectedSettingGroupIndex = 0
        }
        settingItemTable.reloadData()
    }

    private func connectTimeoutIndex(_ defaults: UserDefaults) -> Int {
        let seconds = defaults.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
            ? 10 : defaults.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        return Self.timeoutOptions.firstIndex(of: seconds) ?? 1
    }

    /// 选中右列设置组:左列换成该组的取值列表并高亮当前值。
    private func selectSettingGroup(_ position: Int) {
        guard settingGroups.indices.contains(position) else { return }
        let name = settingGroups[position].name
        if name == "直播地址" {
            presentLiveAddressDialog()
            return
        }
        if name == "退出直播" {
            closeTapped()
            return
        }
        selectedSettingGroupIndex = position
        settingGroupTable.reloadData()
        settingItemTable.reloadData()
        resetHideTimer()
    }

    /// 点击左列取值:按所在组执行。
    private func clickSettingItem(_ position: Int) {
        guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return }
        let group = settingGroups[selectedSettingGroupIndex]
        guard group.items.indices.contains(position) else { return }
        if selectedSettingGroupIndex < 4 && group.activeIndices.contains(position) { return }
        let defaults = UserDefaults.standard
        switch selectedSettingGroupIndex {
        case 0: // 线路选择
            switchSource(to: position)
        case 1: // 画面比例
            defaults.set(position, forKey: HawkConfig.LIVE_SCALE)
            let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
            engine?.aspectRatio = scales.indices.contains(position) ? scales[position] : nil
            rebuildSettingGroups()
            showToast("画面比例：\(scales[position])")
        case 2: // 播放解码
            guard Self.decodeOptions.indices.contains(position) else { return }
            let opt = Self.decodeOptions[position]
            defaults.set(opt.engine.rawValue, forKey: HawkConfig.PLAY_TYPE_LIVE)
            defaults.set(opt.hwDecode, forKey: "tvbox_live_hw_decode")
            defaults.set((opt.hwDecode ? VideoDecodeMode.hardware : VideoDecodeMode.software).rawValue, forKey: HawkConfig.PLAY_DECODE_MODE)
            // 切换内核/解码时复位失败与重试状态；若此前因超时自动飘到了备用死源，回到源 1 重新尝试
            if var ch = currentChannel {
                if gaveUp || sourceRetryCount > 0 {
                    ch.sourceIndex = 0
                    currentChannel = ch
                }
                gaveUp = false
                sourceRetryCount = 0
                rebuildSettingGroups()
                showToast("已切换至 \(opt.title)")
                loadURL(ch.currentUrl)
            } else {
                rebuildSettingGroups()
                showToast("已切换至 \(opt.title)")
            }
        case 3: // 超时换源
            let sec = Self.timeoutOptions[position]
            defaults.set(sec, forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
            if connectWorkItem != nil {
                startConnectTimer()
            }
            rebuildSettingGroups()
            showToast("超时换源：\(sec)秒")
        case 4: // 偏好设置
            togglePreference(position)
            rebuildSettingGroups()
            updateOverlay()
        default: break
        }
        resetHideTimer()
    }

    private func togglePreference(_ position: Int) {
        let defaults = UserDefaults.standard
        switch position {
        case 0:
            let next = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_TIME)
            defaults.set(next, forKey: HawkConfig.LIVE_SHOW_TIME)
            showToast(next ? "已开启显示时间" : "已关闭显示时间")
        case 1:
            let next = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_NET_SPEED)
            defaults.set(next, forKey: HawkConfig.LIVE_SHOW_NET_SPEED)
            showToast(next ? "已开启显示网速" : "已关闭显示网速")
        case 2:
            let next = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
            defaults.set(next, forKey: HawkConfig.LIVE_SHOW_RESOLUTION)
            showToast(next ? "已开启分辨率显示" : "已关闭分辨率显示")
        case 3:
            let next = !defaults.bool(forKey: HawkConfig.LIVE_SHOW_FPS)
            defaults.set(next, forKey: HawkConfig.LIVE_SHOW_FPS)
            showToast(next ? "已开启FPS显示" : "已关闭FPS显示")
        case 4:
            let next = !defaults.bool(forKey: HawkConfig.LIVE_CHANNEL_REVERSE)
            defaults.set(next, forKey: HawkConfig.LIVE_CHANNEL_REVERSE)
            showToast(next ? "已开启换台反转" : "已关闭换台反转")
        case 5:
            let next = !defaults.bool(forKey: HawkConfig.LIVE_CROSS_GROUP)
            defaults.set(next, forKey: HawkConfig.LIVE_CROSS_GROUP)
            showToast(next ? "已开启跨选分类" : "已关闭跨选分类")
        default: break
        }
    }

    private func presentLiveAddressDialog(previewMock: Bool = false) {
        hideWorkItem?.cancel()
        let dialog = LiveAddressDialog(previewMock: previewMock)
        dialog.onSelectLiveSource = { [weak self] name, url in
            guard let self else { return }
            self.hidePanels()
            self.showLoading()
            self.showToast("正在加载直播源：\(name)")
            Task { @MainActor in
                let ok = await ApiConfig.shared.loadSingleLiveSource(url: url)
                if ok {
                    self.reloadData()
                    self.showToast("已切换直播源：\(name)")
                } else {
                    self.hideLoading()
                    self.showToast("直播源加载失败：\(name)")
                }
            }
        }
        present(dialog, animated: false)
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
        if let ch = currentChannel, ch.channelUrls.count > 1, sourceRetryCount + 1 < ch.channelUrls.count {
            sourceRetryCount += 1
            showToast("连接超时，自动切换至源 \(((ch.sourceIndex + 1) % ch.channelUrls.count) + 1)")
            nextSource(by: 1)
            return
        }
        showToast("当前频道连接超时")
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
        if tableView === epgDateTable { return epgDates.count }
        if tableView === epgProgramTable { return epgPrograms.count }
        if tableView === settingGroupTable { return settingGroups.count }
        if tableView === settingItemTable {
            guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return 0 }
            return settingGroups[selectedSettingGroupIndex].items.count
        }
        return 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if tableView === epgProgramTable {
            let cell = tableView.dequeueReusableCell(withIdentifier: "epgCell", for: indexPath) as! LiveEpgCell
            if epgPrograms.indices.contains(indexPath.row) {
                let p = epgPrograms[indexPath.row]
                let isReserved = reservedProgramIds.contains(p.id)
                cell.configure(timeRange: p.timeRange, title: p.title, status: p.status, reserved: isReserved)
                cell.onTapReserve = { [weak self] in
                    guard let self else { return }
                    if self.reservedProgramIds.contains(p.id) {
                        self.reservedProgramIds.remove(p.id)
                        self.showToast("已取消预约 \(p.timeRange)")
                    } else {
                        self.reservedProgramIds.insert(p.id)
                        self.showToast("已预约 \(p.timeRange) 节目")
                    }
                    self.epgProgramTable.reloadRows(at: [indexPath], with: .none)
                    self.resetHideTimer()
                }
            }
            return cell
        }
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
        } else if tableView === epgDateTable {
            let disp = epgDates.indices.contains(indexPath.row) ? epgDates[indexPath.row].display : ""
            cell.configure(text: disp, alignment: .center, style: indexPath.row == selectedEpgDateIndex ? .blueText : .normal)
        } else if tableView === settingGroupTable {
            let name = settingGroups.indices.contains(indexPath.row) ? settingGroups[indexPath.row].name : ""
            cell.configure(text: name, alignment: .center, style: indexPath.row == selectedSettingGroupIndex ? .bluePill : .normal)
        } else if tableView === settingItemTable {
            guard settingGroups.indices.contains(selectedSettingGroupIndex) else { return cell }
            let group = settingGroups[selectedSettingGroupIndex]
            let items = group.items
            let text = items.indices.contains(indexPath.row) ? items[indexPath.row] : ""
            cell.configure(text: text, alignment: .center, style: group.activeIndices.contains(indexPath.row) ? .blueText : .normal)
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
        } else if tableView === epgDateTable {
            guard epgDates.indices.contains(indexPath.row) else { return }
            selectedEpgDateIndex = indexPath.row
            loadEpgForCurrentChannel()
        } else if tableView === epgProgramTable {
            guard epgPrograms.indices.contains(indexPath.row) else { return }
            let p = epgPrograms[indexPath.row]
            if p.status == .upcoming {
                if reservedProgramIds.contains(p.id) {
                    reservedProgramIds.remove(p.id)
                    showToast("已取消预约 \(p.timeRange)")
                } else {
                    reservedProgramIds.insert(p.id)
                    showToast("已预约 \(p.timeRange) 节目")
                }
                epgProgramTable.reloadRows(at: [indexPath], with: .none)
            } else if p.status == .live {
                showToast("正在直播：\(p.title)")
            }
        } else if tableView === settingGroupTable {
            guard indexPath.row < settingGroups.count else { return }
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

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        contentView.alpha = highlighted ? 0.65 : 1.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = contentView.bounds.insetBy(dx: 6, dy: 3)
        label.frame = pill.bounds.insetBy(dx: 6, dy: 0)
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

// MARK: - EPG 节目单行 Cell（像素级对齐影视仓 `02_left_epg.png`）

private final class LiveEpgCell: UITableViewCell {
    var onTapReserve: (() -> Void)?

    private let timeLabel = UILabel()
    private let titleLabel = UILabel()
    private let actionButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        timeLabel.textColor = UIColor.white.withAlphaComponent(0.68)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        contentView.addSubview(timeLabel)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)

        actionButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        actionButton.layer.cornerRadius = 2
        actionButton.clipsToBounds = true
        actionButton.addTarget(self, action: #selector(tapAction), for: .touchUpInside)
        contentView.addSubview(actionButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(timeRange: String, title: String, status: LiveViewController.EpgProgram.Status, reserved: Bool) {
        timeLabel.text = timeRange
        titleLabel.text = title
        switch status {
        case .live:
            actionButton.isHidden = false
            actionButton.setTitle("直播中", for: .normal)
            actionButton.setTitleColor(UIColor(hex: "D32F2F"), for: .normal)
            actionButton.backgroundColor = UIColor(hex: "FFE600")
            actionButton.isUserInteractionEnabled = false
        case .upcoming:
            actionButton.isHidden = false
            if reserved {
                actionButton.setTitle("已预约", for: .normal)
                actionButton.setTitleColor(.white, for: .normal)
                actionButton.backgroundColor = UIColor(hex: "1890FF")
            } else {
                actionButton.setTitle("预约", for: .normal)
                actionButton.setTitleColor(UIColor(hex: "1C1C1E"), for: .normal)
                actionButton.backgroundColor = UIColor(hex: "9E9E9E")
            }
            actionButton.isUserInteractionEnabled = true
        case .past:
            actionButton.isHidden = true
        }
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        contentView.alpha = highlighted ? 0.65 : 1.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let padX: CGFloat = 10
        let btnW: CGFloat = 46
        let btnH: CGFloat = 20
        actionButton.frame = CGRect(x: contentView.bounds.width - padX - btnW,
                                    y: (contentView.bounds.height - btnH) / 2,
                                    width: btnW, height: btnH)
        let textW = max(60, (actionButton.isHidden ? contentView.bounds.width - padX * 2 : actionButton.frame.minX - padX - 8))
        timeLabel.frame = CGRect(x: padX, y: 6, width: textW, height: 14)
        titleLabel.frame = CGRect(x: padX, y: 22, width: textW, height: 17)
    }

    @objc private func tapAction() { onTapReserve?() }
}

// MARK: - 居中白色圆角「添加直播源」浮层弹窗（像素级对齐影视仓 `09_right_group_5.png`）

private final class LiveAddressDialog: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var onSelectLiveSource: ((String, String) -> Void)?

    private struct Entry: Codable, Equatable {
        let name: String
        let url: String
    }

    private static let savedKey = "tvbox_custom_live_sources_v1"
    private let previewMock: Bool
    private var entries: [Entry] = []
    private var pushObservers: [NSObjectProtocol] = []

    private let dimView = UIView()
    private let cardView = UIView()
    private let qrTitleLabel = UILabel()
    private let qrImageView = UIImageView()
    private let listTitleLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let nameField = UITextField()
    private let urlField = UITextField()
    private let confirmButton = UIButton(type: .system)

    init(previewMock: Bool = false) {
        self.previewMock = previewMock
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    private var pushLease: RemotePushServer.Lease?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        loadEntries()
        setupUI()
        pushLease = RemotePushServer.shared.acquire(owner: "LiveAddress")
        refreshQRCode()
        observeRemotePush()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pushLease?.invalidate()
        pushLease = nil
    }

    deinit {
        pushLease?.invalidate()
        pushLease = nil
        pushObservers.forEach(NotificationCenter.default.removeObserver)
    }

    private func observeRemotePush() {
        let handler: (Notification) -> Void = { [weak self] note in
            guard let self, let url = note.userInfo?["url"] as? String, !url.isEmpty else { return }
            let name = (note.userInfo?["name"] as? String) ?? ""
            DispatchQueue.main.async {
                if !name.isEmpty { self.nameField.text = name }
                self.urlField.text = url
                self.confirmTapped()
            }
        }
        pushObservers.append(NotificationCenter.default.addObserver(forName: .remotePushLiveReceived, object: nil, queue: .main, using: handler))
        pushObservers.append(NotificationCenter.default.addObserver(forName: .remotePushVideoReceived, object: nil, queue: .main, using: handler))
    }

    private func loadEntries() {
        if previewMock {
            entries = [
                Entry(name: "综合", url: "https://example.com/live/all.txt"),
                Entry(name: "Kimentanm", url: "https://example.com/live/kimentanm.m3u"),
                Entry(name: "虎牙一起看", url: "https://example.com/live/huya.m3u"),
                Entry(name: "斗鱼一起看", url: "https://example.com/live/douyu.m3u"),
                Entry(name: "YY轮播", url: "https://example.com/live/yy.m3u"),
            ]
            return
        }
        var result: [Entry] = []
        var seen: Set<String> = []
        for opt in ApiConfig.shared.liveSourceOptions {
            if !seen.contains(opt.url) {
                result.append(Entry(name: opt.name.isEmpty ? opt.url : opt.name, url: opt.url))
                seen.insert(opt.url)
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            for e in saved where !seen.contains(e.url) {
                result.append(e)
                seen.insert(e.url)
            }
        }
        entries = result
    }

    private func saveCustomEntry(_ entry: Entry) {
        var saved: [Entry] = []
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            saved = decoded
        }
        saved.removeAll { $0.url == entry.url }
        saved.insert(entry, at: 0)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
    }

    private func deleteEntry(at index: Int) {
        guard entries.indices.contains(index) else { return }
        let removed = entries.remove(at: index)
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           var saved = try? JSONDecoder().decode([Entry].self, from: data) {
            saved.removeAll { $0.url == removed.url }
            if let encoded = try? JSONEncoder().encode(saved) {
                UserDefaults.standard.set(encoded, forKey: Self.savedKey)
            }
        }
        tableView.reloadData()
    }

    private func setupUI() {
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        qrTitleLabel.text = "扫码远程推送"
        qrTitleLabel.textColor = UIColor(hex: "222222")
        qrTitleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        qrTitleLabel.textAlignment = .center
        cardView.addSubview(qrTitleLabel)

        qrImageView.contentMode = .scaleAspectFit
        qrImageView.layer.magnificationFilter = .nearest
        cardView.addSubview(qrImageView)

        listTitleLabel.text = "添加直播源"
        listTitleLabel.textColor = UIColor(hex: "222222")
        listTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        listTitleLabel.textAlignment = .center
        cardView.addSubview(listTitleLabel)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.insetsContentViewsToSafeArea = false
        tableView.rowHeight = 42
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(LiveAddressRowCell.self, forCellReuseIdentifier: "addrRow")
        cardView.addSubview(tableView)

        for (tf, placeholder) in [(nameField, "输入直播源名字"), (urlField, "输入直播源地址明文")] {
            tf.placeholder = placeholder
            tf.textColor = UIColor(hex: "222222")
            tf.font = .systemFont(ofSize: 13)
            tf.textAlignment = .center
            tf.clearButtonMode = .whileEditing
            tf.attributedPlaceholder = NSAttributedString(
                string: placeholder,
                attributes: [.foregroundColor: UIColor(hex: "8E8E93")]
            )
            let line = UIView()
            line.backgroundColor = UIColor(hex: "DCDCE0")
            line.tag = 99
            tf.addSubview(line)
            cardView.addSubview(tf)
        }

        confirmButton.setTitle("确定", for: .normal)
        confirmButton.setTitleColor(.white, for: .normal)
        confirmButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        confirmButton.backgroundColor = UIColor(hex: "666A70")
        confirmButton.layer.cornerRadius = 5
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        cardView.addSubview(confirmButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(510, view.bounds.width - 140)
        let cardH = min(310, view.bounds.height - 60)
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)

        let pad: CGFloat = 14
        let bottomH: CGFloat = 34
        let bottomY = cardH - pad - bottomH

        let qrSide = min(168, cardW * 0.36)
        qrTitleLabel.frame = CGRect(x: pad, y: 26, width: qrSide, height: 20)
        qrImageView.frame = CGRect(x: pad, y: qrTitleLabel.frame.maxY + 8, width: qrSide, height: qrSide)

        let listX = pad + qrSide + 14
        let listW = cardW - listX - pad
        listTitleLabel.frame = CGRect(x: pad, y: 12, width: cardW - pad * 2, height: 24)
        tableView.frame = CGRect(x: listX, y: 44, width: listW, height: max(80, bottomY - 52))

        let btnW: CGFloat = 56
        let fieldGap: CGFloat = 10
        let totalFieldW = cardW - pad * 2 - btnW - fieldGap * 2
        let nameW = totalFieldW * 0.42
        let urlW = totalFieldW - nameW
        nameField.frame = CGRect(x: pad, y: bottomY, width: nameW, height: bottomH)
        urlField.frame = CGRect(x: nameField.frame.maxX + fieldGap, y: bottomY, width: urlW, height: bottomH)
        confirmButton.frame = CGRect(x: cardW - pad - btnW, y: bottomY, width: btnW, height: bottomH)
        for tf in [nameField, urlField] {
            tf.viewWithTag(99)?.frame = CGRect(x: 0, y: bottomH - 1, width: tf.bounds.width, height: 1)
        }
    }

    private func refreshQRCode() {
        let url = RemotePushServer.shared.baseURLString + "?tab=live"
        if let filter = CIFilter(name: "CIQRCodeGenerator") {
            filter.setValue(url.data(using: .utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            if let ciImage = filter.outputImage {
                let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
                qrImageView.image = UIImage(ciImage: scaled)
            }
        }
    }

    @objc private func confirmTapped() {
        let url = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        let rawName = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawName.isEmpty ? (URL(string: url)?.host ?? "自定义直播源") : rawName
        let entry = Entry(name: name, url: url)
        saveCustomEntry(entry)
        dismiss(animated: false) { [weak self] in
            self?.onSelectLiveSource?(name, url)
        }
    }

    @objc private func dismissSelf() { dismiss(animated: false) }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "addrRow", for: indexPath) as! LiveAddressRowCell
        let entry = entries[indexPath.row]
        let activeUrl = UserDefaults.standard.string(forKey: HawkConfig.LIVE_API_URL) ?? ""
        cell.configure(name: entry.name, isActive: !previewMock && !activeUrl.isEmpty && activeUrl == entry.url)
        cell.onDelete = { [weak self] in self?.deleteEntry(at: indexPath.row) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let entry = entries[indexPath.row]
        dismiss(animated: false) { [weak self] in
            self?.onSelectLiveSource?(entry.name, entry.url)
        }
    }
}

private final class LiveAddressRowCell: UITableViewCell {
    var onDelete: (() -> Void)?

    private let nameBox = UIView()
    private let nameLabel = UILabel()
    private let deleteButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        nameBox.layer.cornerRadius = 4
        nameBox.clipsToBounds = true
        contentView.addSubview(nameBox)

        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        nameLabel.textAlignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        nameBox.addSubview(nameLabel)

        deleteButton.setImage(UIImage(systemName: "trash"), for: .normal)
        deleteButton.tintColor = .white
        deleteButton.backgroundColor = UIColor(hex: "666A70")
        deleteButton.layer.cornerRadius = 4
        deleteButton.addTarget(self, action: #selector(tapDel), for: .touchUpInside)
        contentView.addSubview(deleteButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(name: String, isActive: Bool) {
        nameLabel.text = name
        nameBox.backgroundColor = isActive ? UIColor(hex: "1890FF") : UIColor(hex: "666A70")
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        contentView.alpha = highlighted ? 0.65 : 1.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = contentView.bounds.height - 6
        let delW: CGFloat = 38
        deleteButton.frame = CGRect(x: contentView.bounds.width - delW, y: 3, width: delW, height: h)
        nameBox.frame = CGRect(x: 0, y: 3, width: deleteButton.frame.minX - 6, height: h)
        nameLabel.frame = nameBox.bounds.insetBy(dx: 8, dy: 0)
    }

    @objc private func tapDel() { onDelete?() }
}
