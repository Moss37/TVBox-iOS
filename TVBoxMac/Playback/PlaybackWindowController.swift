import AppKit

/// 全屏播放窗口(AppKit 版 VodPlayerFullscreenHost):borderless 窗口 + 引擎视图铺满 +
/// 悬浮控制层 + toggleFullScreen。把引擎 view 从详情容器摘下挂进来,退出全屏后还回去。
final class PlaybackWindowController: NSWindowController, NSWindowDelegate {
    private weak var engine: MacPlaybackEngine?
    private weak var originSuperview: NSView?
    private var originFrame = NSRect.zero
    private var controls: MacPlayerControlsView?
    private var monitor: Any?

    static func present(engine: MacPlaybackEngine?, title: String) {
        guard let engine else { return }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.collectionBehavior = [.fullScreenPrimary, .canJoinAllSpaces]
        window.backgroundColor = .black
        window.title = title
        let wc = PlaybackWindowController(window: window)
        wc.engine = engine
        wc.originSuperview = engine.view.superview
        wc.originFrame = engine.view.frame
        engine.view.removeFromSuperview()
        wc.showWindow(nil)
        wc.window?.toggleFullScreen(nil)
    }

    override func showWindow(_ sender: Any?) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        guard let window, let engine else { return }
        let container = NSView(frame: window.contentLayoutRect)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView = container

        engine.view.frame = container.bounds
        engine.view.autoresizingMask = [.width, .height]
        container.addSubview(engine.view)

        let controls = MacPlayerControlsView()
        controls.showsFullscreenButton = false
        controls.engine = engine
        controls.onPlayPause = { [weak self] in
            LogManager.action(String(describing: Self.self), "播放/暂停")
            guard let engine = self?.engine else { return }
            if engine.isPlaying { engine.pause() } else { engine.play() }
            self?.controls?.setPlaying(engine.isPlaying)
        }
        controls.onSeek = { [weak self] t in self?.engine?.seek(to: t) }
        controls.onToggleFullscreen = { [weak self] in
            LogManager.action(String(describing: Self.self), "切换全屏")
            self?.window?.toggleFullScreen(nil)
        }
        self.controls = controls
        container.addSubview(controls)

        window.delegate = self
        super.showWindow(sender)

        // 刷新控制层
        controlsTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.controls?.refreshTime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        controlsTimer = timer
    }

    private var controlsTimer: Timer?

    func windowWillExitFullScreen(_ notification: Notification) {
        restoreToOrigin()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        // 全屏退出后窗口已关闭,完成归还引擎视图
        closeWindowAndRestore()
    }

    private func restoreToOrigin() {
        guard let engine, let originSuperview else { return }
        engine.view.removeFromSuperview()
        engine.view.frame = originFrame
        engine.view.autoresizingMask = []
        originSuperview.addSubview(engine.view)
    }

    private func closeWindowAndRestore() {
        controlsTimer?.invalidate()
        controlsTimer = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        window?.close()
        window?.contentView = nil
    }
}
