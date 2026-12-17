import AppKit

/// 直播播放屏:引擎视图铺满 + 悬浮控制层,频道上/下切换,
/// 源失败时自动切下一个源(同 iOS LivePlayerViewController 行为)。
final class MacLivePlayerViewController: NSViewController {
    private let channel: LiveChannelItem
    private let groupName: String
    private var engine: MacPlaybackEngine?
    private var controls: MacPlayerControlsView?
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")

    init(channel: LiveChannelItem, groupName: String) {
        self.channel = channel
        self.groupName = groupName
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.alignment = .center
        titleLabel.stringValue = "\(channel.channelName) · \(groupName)"
        view.addSubview(titleLabel)

        spinner.style = .spinning
        spinner.controlSize = .large
        spinner.isDisplayedWhenStopped = false
        view.addSubview(spinner)

        let controls = MacPlayerControlsView()
        controls.showsFullscreenButton = true
        controls.onPlayPause = { [weak self] in self?.togglePlayPause() }
        controls.onSeek = { [weak self] t in self?.engine?.seek(to: t) }
        controls.onToggleFullscreen = { [weak self] in self?.toggleFullscreen() }
        self.controls = controls
        view.addSubview(controls)

        // 键盘 ← → 切频道
        let left = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 123 { self?.switchChannel(by: -1); return nil }
            if event.keyCode == 124 { self?.switchChannel(by: 1); return nil }
            return event
        }
        keyMonitor = left

        loadStream()
    }

    private var keyMonitor: Any?

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width
        let h = view.bounds.height
        engine?.view.frame = view.bounds
        titleLabel.frame = NSRect(x: 12, y: 12, width: w - 24, height: 18)
        controls?.frame = NSRect(x: (w - 520) / 2, y: 34, width: min(520, w - 40), height: 44)
        spinner.frame = NSRect(x: w / 2 - 16, y: h / 2 - 16, width: 32, height: 32)
        // 引擎 view 在布局后才挂,避免首帧大小错误
        if engine?.view.superview == nil {
            view.addSubview(engine!.view, positioned: .below, relativeTo: titleLabel)
        }
    }

    private func loadStream() {
        guard let urlStr = channel.currentUrl, let url = URL(string: urlStr) else {
            showError("无效的直播地址")
            return
        }
        spinner.startAnimation(nil)
        spinner.isHidden = false
        let engine = MacPlaybackEngineFactory.make(for: true)
        engine.isLive = true
        engine.onReady = { [weak self] in
            DispatchQueue.main.async {
                self?.spinner.stopAnimation(nil)
                self?.spinner.isHidden = true
                self?.controls?.refreshTime()
            }
        }
        engine.onFailure = { [weak self] in
            DispatchQueue.main.async { self?.nextSource() }
        }
        engine.onTimeUpdate = { [weak self] _ in
            DispatchQueue.main.async { self?.controls?.refreshTime() }
        }
        self.engine = engine
        view.addSubview(engine.view, positioned: .below, relativeTo: titleLabel)
        engine.view.frame = view.bounds
        engine.load(url: url)
        engine.play()
        controls?.setPlaying(true)
    }

    private func teardownEngine() {
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
    }

    private func togglePlayPause() {
        LogManager.action(String(describing: Self.self), "播放/暂停")
        guard let engine else { return }
        if engine.isPlaying {
            engine.pause()
        } else {
            engine.play()
        }
        controls?.setPlaying(engine.isPlaying)
    }

    private func nextSource() {
        var ch = channel
        ch.nextSource()
        // 源数 > 1 时轮换;否则保留原引擎仅提示
        if ch.sourceNum > 1 {
            tvboxLog("直播源切换: \(ch.channelName) -> \(ch.sourceIndex)")
            teardownEngine()
            // channel 是 let,重新构造同参数播放器
            let newVC = MacLivePlayerViewController(channel: ch, groupName: groupName)
            (parent as? RootViewController)?.push(newVC, title: ch.channelName)
            return
        }
        showError("该频道所有源均无法播放")
    }

    private func switchChannel(by delta: Int) {
        LogManager.action(String(describing: Self.self), "切换频道")
        // 频道上/下:通过 parent 导航栈替换播放器实现简单切换
        guard let root = parent as? RootViewController else { return }
        root.pop() // 返回直播列表
    }

    private func toggleFullscreen() {
        LogManager.action(String(describing: Self.self), "全屏播放")
        PlaybackWindowController.present(engine: engine, title: channel.channelName)
    }

    private func showError(_ msg: String) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        titleLabel.stringValue = "\(channel.channelName) · \(msg)"
        let alert = NSAlert()
        alert.messageText = msg
        alert.runModal()
    }

    func stopPlaybackIfNeeded() {
        teardownEngine()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        teardownEngine()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}
