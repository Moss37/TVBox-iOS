import UIKit

/// tvOS 直播页:左(分组 + 频道列表)右(全屏预览播放器)双栏布局。
/// - 焦点在频道列表:上/下换频道、右移进预览、点按播放选中频道。
/// - 焦点在预览:上/下换台(真遥控器语义)、点按呼出/收起设置行、Menu 收起设置行或返回。
/// - 连接超时看门狗(LIVE_CONNECT_TIMEOUT,默认 10s)→ 黑屏;卡顿看门狗 → 自动换下一线路。
/// - 悬浮信息(开关在设置行「偏好设置」):预览区左上分辨率 / 右上时钟 / 右下网速,每秒刷新。
/// - 连接中与卡顿显示无遮罩 loading 转圈(对齐手机端 `LiveViewController`)。
/// - 进入恢复 LIVE_CHANNEL 上次频道,跳过密码分组(对齐安卓 initLiveState)。
/// 设置行用 Phase E 的 TVOptionPickerViewController 弹出取值列表,替代 iOS 的双列表设置。
final class TVLiveViewController: UIViewController {
    private var groups: [LiveChannelGroup] = []
    private var currentGroupIndex = 0
    private var currentChannelIndex = -1
    private var currentChannel: LiveChannelItem?
    private var gaveUp = false
    private var manuallyPaused = false

    private var engine: TVPlaybackEngine?
    private var connectTimer: Timer?
    private var stallTimer: Timer?
    private var lastStallTime: Double = 0
    /// 已连续无进度推进的秒数(每拍累加 `stallPollInterval`):到 `stallSpinnerDelay` 起转圈,
    /// 到 `stallSwitchDelay` 判卡死换下一线路。
    private var stalledSeconds: Double = 0
    private var settingsVisible = false
    /// 选中频道后焦点移到预览(遥控器上/下换台);预览失焦即复位。
    private var preferPreview = false

    private var channelsObserver: NSObjectProtocol?
    /// 悬浮信息 1s 刷新(分辨率 / 时钟 / 网速);开关在设置行的「偏好设置」里。
    private var overlayTimer: Timer?

    private let stallPollInterval: TimeInterval = 0.5
    /// 无进度推进超过该时长 → 无遮罩转圈(先给反馈,不急着换线路)。
    private let stallSpinnerDelay: TimeInterval = 1.5
    /// 无进度推进超过该时长 → 判卡死,自动换下一线路(与改造前「2 拍 × 2s」等价)。
    private let stallSwitchDelay: TimeInterval = 4

    /// 直播悬浮信息 / 换台偏好开关,顺序对齐手机端 `LiveViewController` 的「偏好设置」。
    /// `short` 用于设置行 chip 上的紧凑回显(只列已开启项)。
    private static let livePrefs: [(name: String, short: String, key: String)] = [
        ("显示时间", "时", HawkConfig.LIVE_SHOW_TIME),
        ("显示网速", "速", HawkConfig.LIVE_SHOW_NET_SPEED),
        ("显示分辨率", "分", HawkConfig.LIVE_SHOW_RESOLUTION),
        ("换台反转", "反", HawkConfig.LIVE_CHANNEL_REVERSE),
        ("跨选分类", "跨", HawkConfig.LIVE_CROSS_GROUP),
    ]

    // MARK: - UI

    private let backButton: UIButton = {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        b.setTitle(" 返回", for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.tintColor = .white
        b.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        b.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        b.layer.cornerRadius = 10
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 16)
        b.addTarget(nil, action: #selector(goBack), for: .primaryActionTriggered)
        return b
    }()
    private let titleLabel: UILabel = {
        let l = UILabel(); l.text = "直播"; l.textColor = .white
        l.font = .systemFont(ofSize: 22, weight: .bold)
        return l
    }()

    private let leftPanel = UIView()
    private let groupList: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 0; l.minimumLineSpacing = 2
        l.sectionInset = UIEdgeInsets(top: 8, left: 8, bottom: 40, right: 8)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVGroupCell.self, forCellWithReuseIdentifier: "g")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()
    private let channelList: UICollectionView = {
        let l = UICollectionViewFlowLayout()
        l.minimumInteritemSpacing = 0; l.minimumLineSpacing = 2
        l.sectionInset = UIEdgeInsets(top: 8, left: 8, bottom: 60, right: 8)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear
        cv.register(TVChannelCell.self, forCellWithReuseIdentifier: "c")
        cv.remembersLastFocusedIndexPath = true
        return cv
    }()

    private let previewView = TVLivePreviewView()
    private let channelNameLabel: UILabel = {
        let l = UILabel()
        l.textColor = .white
        l.font = .systemFont(ofSize: 26, weight: .bold)
        l.layer.shadowColor = UIColor.black.cgColor
        l.layer.shadowOpacity = 0.9; l.layer.shadowRadius = 4; l.layer.shadowOffset = CGSize(width: 0, height: 2)
        l.isHidden = true
        return l
    }()
    private let hintLabel: UILabel = {
        let l = UILabel()
        l.text = "上/下 换台 · 点按 设置 · MENU 返回"
        l.textColor = UIColor.white.withAlphaComponent(0.6)
        l.font = .systemFont(ofSize: 14)
        l.textAlignment = .right
        return l
    }()

    // MARK: 悬浮信息(对齐手机端:预览区左上分辨率 / 右上时钟 / 右下网速;开关在「偏好设置」)

    private let resolutionLabel = UILabel()
    private let timeLabel = UILabel()
    private let netSpeedLabel = UILabel()
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "hh:mm a"   // 对齐安卓 mUpdateTimeRun / 手机端
        return f
    }()
    /// 连接中 / 卡顿的无遮罩转圈(预览区居中)。
    private let spinner = UIActivityIndicatorView(style: .large)

    private let settingsRow = UIStackView()
    private let emptyLabel: UILabel = {
        let l = UILabel()
        l.text = "暂无直播源\n请先在 设置 中配置 live_api_url"
        l.textColor = .gray
        l.textAlignment = .center
        l.numberOfLines = 2
        l.font = .systemFont(ofSize: 22)
        return l
    }()

    init() {
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")

        leftPanel.backgroundColor = UIColor(hex: "1a1a2e")
        groupList.delegate = self; groupList.dataSource = self
        channelList.delegate = self; channelList.dataSource = self

        previewView.onUp = { [weak self] in self?.switchChannel(by: 1) }
        previewView.onDown = { [weak self] in self?.switchChannel(by: -1) }
        previewView.onSettings = { [weak self] in self?.toggleSettings() }
        previewView.onMenu = { [weak self] in self?.handlePreviewMenu() }
        previewView.onLoseFocus = { [weak self] in self?.preferPreview = false }

        // 悬浮信息与转圈落在 previewView 之后、settingsRow 之前:压在画面上、被设置行盖住。
        [leftPanel, previewView, channelNameLabel, hintLabel,
         resolutionLabel, timeLabel, netSpeedLabel, spinner,
         settingsRow, emptyLabel].forEach { view.addSubview($0) }
        leftPanel.addSubview(backButton)
        leftPanel.addSubview(titleLabel)
        leftPanel.addSubview(groupList)
        leftPanel.addSubview(channelList)

        setupOverlayLabels()

        settingsRow.axis = .horizontal
        settingsRow.spacing = 14
        settingsRow.alignment = .center
        settingsRow.isHidden = true

        rebuildSettingsRow()

        channelsObserver = NotificationCenter.default.addObserver(forName: .liveChannelsDidLoad, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadData() }
        }
        reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 弹设置取值列表(TVOptionPicker)时本页会 disappear,回来后重新起表
        startOverlayTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopOverlayTimer()
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        stopOverlayTimer()
        stopPlayback()
        if let o = channelsObserver { NotificationCenter.default.removeObserver(o) }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if settingsVisible { return [settingsRow] }
        if preferPreview, !groups.isEmpty { return [previewView] }
        if !groups.isEmpty { return [channelList] }
        return [emptyLabel.isHidden ? previewView : emptyLabel]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let W = view.bounds.width
        let H = view.bounds.height

        let panelW: CGFloat = 720
        leftPanel.frame = CGRect(x: 0, y: 0, width: panelW, height: H)
        backButton.frame = CGRect(x: 20, y: 16, width: 118, height: 46)
        titleLabel.frame = CGRect(x: 150, y: 18, width: 160, height: 42)

        let listTop: CGFloat = 80
        let gap: CGFloat = 12
        let groupW: CGFloat = 260
        let channelX = 20 + groupW + gap
        let channelW = panelW - channelX - 20
        groupList.frame = CGRect(x: 20, y: listTop, width: groupW, height: H - listTop)
        channelList.frame = CGRect(x: channelX, y: listTop, width: channelW, height: H - listTop)

        let previewX = panelW + 14
        previewView.frame = CGRect(x: previewX, y: 0, width: W - previewX - 14, height: H)
        engine?.view.frame = previewView.bounds
        engine?.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        // 悬浮信息:分辨率左上 / 时钟右上 / 网速右下(与频道名同一行,分列左右,互不遮挡)
        let infoW: CGFloat = 220
        let previewRight = W - 14
        resolutionLabel.frame = CGRect(x: previewX + 24, y: 22, width: infoW, height: 24)
        timeLabel.frame = CGRect(x: previewRight - 24 - infoW, y: 22, width: infoW, height: 24)
        netSpeedLabel.frame = CGRect(x: previewRight - 24 - infoW, y: H - 94, width: infoW, height: 24)

        channelNameLabel.frame = CGRect(x: previewX + 24, y: H - 96,
                                        width: max(0, netSpeedLabel.frame.minX - previewX - 40), height: 40)
        hintLabel.frame = CGRect(x: previewX + 24, y: H - 56, width: W - previewX - 48, height: 30)

        spinner.center = CGPoint(x: previewView.frame.midX, y: previewView.frame.midY)

        let settingsW = settingsRow.arrangedSubviews.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width }
                          + CGFloat(max(0, settingsRow.arrangedSubviews.count - 1)) * settingsRow.spacing
        settingsRow.frame = CGRect(x: (W - settingsW) / 2, y: H - 90, width: settingsW, height: 56)

        emptyLabel.frame = CGRect(x: 60, y: H / 2 - 40, width: W - 120, height: 80)
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }

    // MARK: - 悬浮信息(每秒:分辨率 / 时钟 / 网速)

    private func setupOverlayLabels() {
        for label in [resolutionLabel, timeLabel, netSpeedLabel] {
            label.isHidden = true
            // 等宽数字:秒级刷新时数字不会左右跳动
            label.font = .monospacedDigitSystemFont(ofSize: 18, weight: .medium)
            label.textColor = .white
            label.shadowColor = .black
            label.shadowOffset = CGSize(width: 0, height: -1)
        }
        timeLabel.textAlignment = .right
        netSpeedLabel.textAlignment = .right

        spinner.color = .white
        spinner.hidesWhenStopped = true
        // 电视上焦点只在列表/预览/设置行之间走,转圈不参与交互
        spinner.isUserInteractionEnabled = false
    }

    private func startOverlayTimer() {
        stopOverlayTimer()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateOverlay() }
        }
        // .common:列表滚动(遥控器快速换焦点)期间也继续刷新
        RunLoop.main.add(t, forMode: .common)
        overlayTimer = t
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

    private func resolutionText(_ engine: TVPlaybackEngine?) -> String {
        guard let size = engine?.videoSize, size.width > 0, size.height > 0 else { return "-" }
        return "\(Int(size.width))x\(Int(size.height))"
    }

    private func speedText(_ engine: TVPlaybackEngine?) -> String {
        let bps = engine?.downloadSpeed ?? 0
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }

    // MARK: - 无遮罩 loading(连接中 / 卡顿)

    private func showLoading() {
        spinner.startAnimating()
    }

    private func hideLoading() {
        spinner.stopAnimating()
    }

    // MARK: - 数据

    private func reloadData() {
        let oldName = currentChannel?.channelName
        groups = ApiConfig.shared.liveChannelGroupList
        groupList.reloadData()
        channelList.reloadData()

        let hasData = !groups.isEmpty
        emptyLabel.isHidden = hasData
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
        manuallyPaused = false

        UserDefaults.standard.set(channel.channelName, forKey: HawkConfig.LIVE_CHANNEL)

        groupList.reloadData()
        channelList.reloadData()
        channelNameLabel.text = channel.channelName
        channelNameLabel.isHidden = false

        loadURL(channel.currentUrl)
    }

    private func loadURL(_ urlString: String?) {
        stopPlayback()
        guard let urlString, let url = URL(string: urlString) else {
            handlePlaybackFailure()
            return
        }
        manuallyPaused = false
        showLoading()   // 连接中就转圈,onReady(startStallMonitoring)里再停
        // 直播 FLV 强制 VLC(system 引擎在工厂里已兜底);带线路/时移设置不影响引擎选择
        let engine = TVPlaybackEngineFactory.make(for: true)
        engine.aspectRatio = liveAspectRatio()
        engine.onReady = { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopConnectTimer()
                self?.startStallMonitoring()
            }
        }
        engine.onFailure = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure()
            }
        }
        self.engine = engine
        previewView.addVideo(engine.view)
        engine.view.frame = previewView.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        engine.load(url: url)
        engine.play()
        startConnectTimer()
        LogManager.action(String(describing: Self.self), "播放: \(channelNameLabel.text ?? "")")
    }

    /// 连接超时看门狗:LIVE_CONNECT_TIMEOUT 秒内没 onReady → 黑屏(不动手自动切,避免失败频道连环弹)。
    private func startConnectTimer() {
        stopConnectTimer()
        let seconds = UserDefaults.standard.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
            ? 10 : UserDefaults.standard.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        let t = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(2, seconds)), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.engine != nil else { return }
                // onReady 已把 gaveUp 置假;仍超时 = 一直没 onReady
                self.stopPlayback()
                self.gaveUp = true
                LogManager.action(String(describing: Self.self), "连接超时,停止播放")
            }
        }
        RunLoop.main.add(t, forMode: .common)
        connectTimer = t
    }
    private func stopConnectTimer() {
        connectTimer?.invalidate(); connectTimer = nil
    }

    /// 卡顿看门狗:播放中进度不再推进 → 先转圈(`stallSpinnerDelay`),仍不动就判卡死自动换下一线路
    /// (`stallSwitchDelay`)。轮询到 0.5s 一拍是为了让转圈能及时出现,判卡死的总时长与原来一致。
    private func startStallMonitoring() {
        stopStallMonitoring()
        lastStallTime = engine?.currentTime ?? 0
        stalledSeconds = 0
        hideLoading()   // 已就绪 = 连接中的那圈可以收了
        let t = Timer.scheduledTimer(withTimeInterval: stallPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollPlaybackProgress() }
        }
        RunLoop.main.add(t, forMode: .common)
        stallTimer = t
    }
    private func stopStallMonitoring() {
        stallTimer?.invalidate(); stallTimer = nil
        stalledSeconds = 0
    }

    /// 不拿 `engine.isPlaying` 当前置条件:系统引擎卡顿时 timeControlStatus 会变成
    /// `.waitingToPlayAtSpecifiedRate`(isPlaying == false),那样一卡就直接跳出、既不转圈也不换线路。
    /// 这里只排除「用户暂停 / 已放弃」,用进度是否推进作唯一判据。
    private func pollPlaybackProgress() {
        guard let engine, !manuallyPaused, !gaveUp else { return }
        let now = engine.currentTime
        // 一拍 0.5s 正常至少推进 0.5s 媒体时间,0.05s 的容差只用来吃浮点噪声
        guard abs(now - lastStallTime) < 0.05 else {
            lastStallTime = now
            stalledSeconds = 0
            hideLoading()
            return
        }
        stalledSeconds += stallPollInterval
        if stalledSeconds >= stallSpinnerDelay { showLoading() }
        // 只有多线路频道才换源:单线路换不动,那样每 0.5s 都会白跑一次并刷一条日志。
        // 换源会 loadURL → stopStallMonitoring,这拍之后本轮轮询即结束。
        if stalledSeconds >= stallSwitchDelay, (currentChannel?.channelUrls.count ?? 0) > 1 {
            LogManager.action(String(describing: Self.self), "卡顿 \(Int(stalledSeconds))s,自动换线路")
            nextSource(by: 1)
        }
    }

    private func handlePlaybackFailure() {
        gaveUp = true
        stopPlayback()
    }

    private func stopPlayback() {
        stopConnectTimer()
        stopStallMonitoring()
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
        hideLoading()
    }

    private func liveAspectRatio() -> String? {
        let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
        let idx = UserDefaults.standard.integer(forKey: HawkConfig.LIVE_SCALE)
        return scales.indices.contains(idx) ? scales[idx] : nil
    }

    // MARK: - 换台

    /// 换台:支持换台反转(方向互换)与跨选分类(越过分组边界跳下一/上一分类)。
    private func switchChannel(by delta: Int) {
        guard groups.indices.contains(currentGroupIndex), !gaveUp else { return }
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
        LogManager.action(String(describing: Self.self), "切换线路: 线路\(newIndex + 1)")
        loadURL(channel.currentUrl)
    }

    // MARK: - 预览焦点交互

    private func toggleSettings() {
        settingsVisible.toggle()
        settingsRow.isHidden = !settingsVisible
        hintLabel.isHidden = settingsVisible
        if settingsVisible { setNeedsFocusUpdate(); updateFocusIfNeeded() }
    }

    private func handlePreviewMenu() {
        if settingsVisible {
            toggleSettings()
            return
        }
        // 设置行隐藏时 Menu 直接返回(由 super 冒泡到 pop)
        _ = navigationController?.popViewController(animated: true)
    }

    // MARK: - 设置行

    private func rebuildSettingsRow() {
        settingsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let sourceCount = currentChannel?.channelUrls.count ?? 1
        let sourceIndex = (currentChannel?.channelUrls.count ?? 0) > 1 ? (currentChannel?.sourceIndex ?? 0) : 0
        let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
        let scaleIndex = min(max(0, UserDefaults.standard.integer(forKey: HawkConfig.LIVE_SCALE)), scales.count - 1)
        let engines = [PlayerEngine.system, PlayerEngine.vlc]   // tvOS 无 IJK
        let raw = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)
        let currentEngine = PlayerEngine(rawValue: raw) ?? .system
        let engineIndex = engines.firstIndex(of: currentEngine) ?? 0
        let timeoutSeconds = UserDefaults.standard.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
            ? 10 : UserDefaults.standard.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
        let timeoutIndex = max(0, min(timeoutSeconds / 5 - 1, 5))

        let defs: [(String, Int, (Int) -> Void)] = [
            ("线路 \(sourceIndex + 1)/\(sourceCount)", sourceIndex, { [weak self] i in self?.nextSource(to: i) }),
            ("画面比例 \(scales[scaleIndex])", scaleIndex, { [weak self] i in
                UserDefaults.standard.set(i, forKey: HawkConfig.LIVE_SCALE)
                self?.engine?.aspectRatio = scales.indices.contains(i) ? scales[i] : nil
            }),
            ("播放解码 \(engineLabel(currentEngine))", engineIndex, { [weak self] i in
                guard let self, engines.indices.contains(i) else { return }
                UserDefaults.standard.set(engines[i].rawValue, forKey: HawkConfig.PLAY_TYPE_LIVE)
                if let ch = self.currentChannel { self.loadURL(ch.currentUrl) }
            }),
            ("超时 \(timeoutSeconds)s", timeoutIndex, { [weak self] i in
                UserDefaults.standard.set((i + 1) * 5, forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
            }),
        ]
        for (title, _, action) in defs {
            let chip = TVSettingsChip(title: title)
            chip.onTapped = { [weak self] in
                guard let self else { return }
                let picker = TVOptionPickerViewController(
                    title: title, options: self.settingsOptions(for: title),
                    selectedIndex: self.settingsSelectedIndex(for: title)) { [weak self] i in
                        action(i)
                        self?.rebuildSettingsRow()
                    }
                self.navigationController?.pushViewController(picker, animated: true)
            }
            settingsRow.addArrangedSubview(chip)
        }

        // 偏好设置:显示时间/网速/分辨率 + 换台反转/跨选分类(对齐手机端「偏好设置」组)。
        // chip 上只回显已开启项的简称,免得标题被五个开关撑爆。
        let defaults = UserDefaults.standard
        // 元组元素不能用 key path(\.short 不合法),这里用闭包取
        let onShorts = Self.livePrefs.filter { defaults.bool(forKey: $0.key) }.map { $0.short }
        let prefs = TVSettingsChip(title: onShorts.isEmpty ? "偏好设置" : "偏好设置 \(onShorts.joined(separator: "·"))")
        prefs.onTapped = { [weak self] in
            guard let self else { return }
            let store = UserDefaults.standard
            let options = Self.livePrefs.map { "\($0.name)\(store.bool(forKey: $0.key) ? "  ✓" : "")" }
            let picker = TVOptionPickerViewController(
                title: "偏好设置", options: options, selectedIndex: -1) { [weak self] i in
                    guard let self, Self.livePrefs.indices.contains(i) else { return }
                    let key = Self.livePrefs[i].key
                    let store = UserDefaults.standard
                    store.set(!store.bool(forKey: key), forKey: key)
                    LogManager.action(String(describing: Self.self),
                                     "偏好设置: \(Self.livePrefs[i].name) → \(store.bool(forKey: key) ? "开" : "关")")
                    self.updateOverlay()      // 显示类开关立刻生效,不等下一拍
                    self.rebuildSettingsRow()
                }
            self.navigationController?.pushViewController(picker, animated: true)
        }
        settingsRow.addArrangedSubview(prefs)
        // chip 标题长度变了,设置行要重新居中(宽度在 viewDidLayoutSubviews 里按 intrinsic 算)
        view.setNeedsLayout()
    }

    private func settingsOptions(for title: String) -> [String] {
        switch title {
        case _ where title.hasPrefix("线路"):
            return (0..<max(1, currentChannel?.channelUrls.count ?? 1)).map { "线路 \($0 + 1)" }
        case _ where title.hasPrefix("画面比例"):
            return ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
        case _ where title.hasPrefix("播放解码"):
            return ["系统", "VLC"]
        case _ where title.hasPrefix("超时"):
            return ["5s", "10s", "15s", "20s", "25s", "30s"]
        default:
            return []
        }
    }
    private func settingsSelectedIndex(for title: String) -> Int {
        switch title {
        case _ where title.hasPrefix("线路"):
            return (currentChannel?.channelUrls.count ?? 0) > 1 ? (currentChannel?.sourceIndex ?? 0) : 0
        case _ where title.hasPrefix("画面比例"):
            let scales = ["默认", "16:9", "4:3", "填充", "原始", "裁剪"]
            return min(max(0, UserDefaults.standard.integer(forKey: HawkConfig.LIVE_SCALE)), scales.count - 1)
        case _ where title.hasPrefix("播放解码"):
            let engines = [PlayerEngine.system, PlayerEngine.vlc]
            let raw = UserDefaults.standard.integer(forKey: HawkConfig.PLAY_TYPE_LIVE)
            return engines.firstIndex(of: PlayerEngine(rawValue: raw) ?? .system) ?? 0
        case _ where title.hasPrefix("超时"):
            let seconds = UserDefaults.standard.object(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT) == nil
                ? 10 : UserDefaults.standard.integer(forKey: HawkConfig.LIVE_CONNECT_TIMEOUT)
            return max(0, min(seconds / 5 - 1, 5))
        default:
            return -1
        }
    }

    private func nextSource(to index: Int) {
        guard var channel = currentChannel else { return }
        let count = channel.channelUrls.count
        guard count > 0 else { return }
        let clamped = min(max(0, index), count - 1)
        guard clamped != channel.sourceIndex else { return }
        channel.sourceIndex = clamped
        currentChannel = channel
        gaveUp = false
        loadURL(channel.currentUrl)
    }

    private func engineLabel(_ engine: PlayerEngine) -> String {
        switch engine {
        case .system: return "系统"
        case .vlc: return "VLC"
        case .ijk: return "IJK"
        }
    }
}

// MARK: - 列表

extension TVLiveViewController: UICollectionViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func numberOfSections(in cv: UICollectionView) -> Int { 1 }
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        cv == groupList ? groups.count : (groups.indices.contains(currentGroupIndex) ? groups[currentGroupIndex].channels.count : 0)
    }
    func collectionView(_ cv: UICollectionView, cellForItemAt i: IndexPath) -> UICollectionViewCell {
        if cv == groupList {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "g", for: i) as! TVGroupCell
            let g = groups[i.item]
            cell.configure(g.groupName, selected: i.item == currentGroupIndex)
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: i) as! TVChannelCell
        let ch = groups[currentGroupIndex].channels[i.item]
        cell.configure(name: ch.channelName, sourceCount: ch.channelUrls.count, selected: i.item == currentChannelIndex)
        return cell
    }
    func collectionView(_ cv: UICollectionView, didSelectItemAt i: IndexPath) {
        if cv == groupList {
            currentGroupIndex = i.item
            currentChannelIndex = -1
            groupList.reloadData()
            channelList.reloadData()
            if let ci = groups[i.item].channels.indices.first {
                play(groupIndex: i.item, channelIndex: ci)
            }
        } else {
            play(groupIndex: currentGroupIndex, channelIndex: i.item)
            // 选中后焦点进预览,遥控器上/下直接换台
            preferPreview = true
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }
    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if cv == groupList {
            let w = groupList.bounds.width - 16
            return CGSize(width: max(120, w), height: 48)
        }
        let w = channelList.bounds.width - 16
        return CGSize(width: max(120, w), height: 52)
    }
}

// MARK: - 预览可聚焦视图(遥控器上/下换台,点按设置,MENU 收设置/返回)

private final class TVLivePreviewView: UIControl {
    var onUp: (() -> Void)?
    var onDown: (() -> Void)?
    var onSettings: (() -> Void)?
    var onMenu: (() -> Void)?
    var onLoseFocus: (() -> Void)?

    private let container = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.frame = bounds
        addSubview(container)
    }
    required init?(coder: NSCoder) { fatalError() }

    func addVideo(_ view: UIView) {
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.frame = container.bounds
        container.addSubview(view)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        if !focused, let nf = context.nextFocusedView, nf !== self {
            onLoseFocus?()
        }
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.layer.borderColor = focused ? UIColor.orange.cgColor : UIColor.clear.cgColor
            self.layer.borderWidth = focused ? 2 : 0
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let consumed = presses.contains {
            switch $0.type {
            case .upArrow: onUp?(); return true
            case .downArrow: onDown?(); return true
            case .select: onSettings?(); return true
            case .menu: onMenu?(); return true
            default: return false
            }
        }
        if !consumed { super.pressesEnded(presses, with: event) }
    }
}

// MARK: - 分组/频道 Cell

private final class TVGroupCell: UICollectionViewCell {
    private let label = UILabel()
    private var selectedState = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ name: String, selected: Bool) {
        label.text = name
        selectedState = selected
        contentView.backgroundColor = selectedState ? UIColor(hex: "FF8C00").withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.07)
    }
    override var canBecomeFocused: Bool { true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.06, y: 1.06) : .identity
            if focused {
                self.contentView.backgroundColor = UIColor(hex: "FF8C00")
                self.layer.shadowOpacity = 0.5; self.layer.shadowRadius = 8
            } else {
                self.contentView.backgroundColor = self.selectedState ? UIColor(hex: "FF8C00").withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.07)
                self.layer.shadowOpacity = 0
            }
        }
    }
}

private final class TVChannelCell: UICollectionViewCell {
    private let label = UILabel()
    private let countLabel = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        countLabel.textAlignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        contentView.addSubview(countLabel)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            countLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            countLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(name: String, sourceCount: Int, selected: Bool) {
        label.text = name
        countLabel.text = sourceCount > 1 ? "\(sourceCount) 线路" : ""
        label.font = .systemFont(ofSize: 16, weight: selected ? .bold : .semibold)
        label.textColor = selected ? .white : UIColor.white.withAlphaComponent(0.85)
        contentView.backgroundColor = selected ? UIColor(hex: "FF8C00").withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.06)
    }
    override var canBecomeFocused: Bool { true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.transform = focused ? CGAffineTransform(scaleX: 1.06, y: 1.06) : .identity
            if focused {
                self.contentView.backgroundColor = UIColor(hex: "FF8C00")
                self.layer.shadowOpacity = 0.5; self.layer.shadowRadius = 8
            } else {
                self.layer.shadowOpacity = 0
                self.contentView.backgroundColor = self.isSelected ? UIColor(hex: "FF8C00").withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.06)
            }
        }
    }
}

/// 设置行圆角 chip:显示当前值,点按弹 TVOptionPickerViewController。
private final class TVSettingsChip: TVFocusableView {
    var onTapped: (() -> Void)?

    init(title: String) {
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        setTitleColor(.white, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        backgroundColor = UIColor.white.withAlphaComponent(0.14)
        layer.cornerRadius = 18
        clipsToBounds = true
        contentEdgeInsets = UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        focusScale = 1.08
        focusShadowRadius = 10
        addTarget(self, action: #selector(tapped), for: .primaryActionTriggered)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: CGSize {
        var s = super.intrinsicContentSize
        s.height = 48
        return s
    }
    @objc private func tapped() {
        onTapped?()
    }
}
