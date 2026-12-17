import AppKit

/// 播放悬浮控制层:播放/暂停、seek 进度条(mouseUp 才发 action,拖动不连续跳)、
/// 音量、时间标签、全屏。对 system / VLC 两个引擎统一;直播流隐藏进度条、时间显示"直播"。
final class MacPlayerControlsView: NSView {
    var engine: MacPlaybackEngine?

    var onPlayPause: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onToggleFullscreen: (() -> Void)?
    /// 是否显示全屏按钮(详情页内嵌时不显示,直播/全屏播放时才显示)
    var showsFullscreenButton = true

    private let playButton = NSButton()
    private let seekSlider = NSSlider()
    private let timeLabel = NSTextField(labelWithString: "")
    private let volumeSlider = NSSlider()
    private let fullscreenButton = NSButton()
    private var isScrubbing = false
    private var lastSeekSent = Date.distantPast

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = 8

        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "播放/暂停")
        playButton.isBordered = false
        playButton.target = self
        playButton.action = #selector(togglePlay(_:))
        addSubview(playButton)

        seekSlider.minValue = 0
        seekSlider.maxValue = 100
        seekSlider.isContinuous = true
        seekSlider.target = self
        seekSlider.action = #selector(sliderChanged(_:))
        seekSlider.controlSize = .small
        addSubview(seekSlider)

        timeLabel.textColor = .white
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        addSubview(timeLabel)

        volumeSlider.minValue = 0
        volumeSlider.maxValue = 1
        volumeSlider.doubleValue = 1
        volumeSlider.isContinuous = true
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged(_:))
        volumeSlider.controlSize = .small
        addSubview(volumeSlider)

        fullscreenButton.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "全屏")
        fullscreenButton.isBordered = false
        fullscreenButton.target = self
        fullscreenButton.action = #selector(toggleFullscreen(_:))
        addSubview(fullscreenButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        playButton.frame = NSRect(x: 10, y: (h - 22) / 2, width: 24, height: 22)
        let isLive = engine?.isLive ?? false
        let seekW: CGFloat = isLive ? 0 : 120
        seekSlider.frame = NSRect(x: 44, y: (h - 16) / 2, width: seekW, height: 16)
        seekSlider.isHidden = isLive
        timeLabel.frame = NSRect(x: 44 + seekW + 8, y: (h - 14) / 2, width: 150, height: 14)
        volumeSlider.frame = NSRect(x: bounds.width - (showsFullscreenButton ? 170 : 120), y: (h - 16) / 2, width: 70, height: 16)
        fullscreenButton.frame = NSRect(x: bounds.width - 40, y: (h - 22) / 2, width: 30, height: 22)
        fullscreenButton.isHidden = !showsFullscreenButton
    }

    /// 每 500ms 刷新一次进度(拖动时跳过)
    func refreshTime() {
        guard let engine, !isScrubbing else { return }
        let t = engine.currentTime
        let d = engine.duration
        timeLabel.stringValue = engine.isLive ? "● 直播" : "\(format(t)) / \(format(d))"
        if d > 0 {
            seekSlider.doubleValue = min(100, t / d * 100)
        }
    }

    func setPlaying(_ playing: Bool) {
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: nil)
    }

    private func format(_ s: TimeInterval) -> String {
        guard s.isFinite && !s.isNaN else { return "00:00" }
        let i = Int(s)
        return String(format: "%02d:%02d", i / 60, i % 60)
    }

    // MARK: Actions

    @objc private func togglePlay(_ sender: Any?) {
        onPlayPause?()
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        isScrubbing = true
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(endScrub), object: nil)
        perform(#selector(endScrub), with: nil, afterDelay: 0.3)
        let now = Date()
        guard now.timeIntervalSince(lastSeekSent) > 0.4 else { return }
        lastSeekSent = now
        sendSeek()
    }

    @objc private func endScrub() {
        isScrubbing = false
        sendSeek()
    }

    private func sendSeek() {
        guard let engine else { return }
        let d = engine.duration
        guard d > 0 else { return }
        onSeek?(seekSlider.doubleValue / 100 * d)
    }

    @objc private func volumeChanged(_ sender: NSSlider) {
        engine?.isMuted = volumeSlider.doubleValue == 0
        engine?.volume = Float(volumeSlider.doubleValue)
    }

    @objc private func toggleFullscreen(_ sender: Any?) {
        onToggleFullscreen?()
    }
}
