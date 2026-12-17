import AppKit

/// 首启配置 sheet:点播/直播 URL 两个文本框 + 保存/取消。
/// 保存时写 UserDefaults(api_url/live_api_url)后调 AppDelegate 加载配置(同 iOS 键)。
final class InitialConfigViewController: NSViewController {
    var onSave: ((_ vod: String, _ live: String) -> Void)?

    private let vodField = NSTextField()
    private let liveField = NSTextField()
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton()
    private let cancelButton = NSButton()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 230))
        view = root
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()

        let title = NSTextField(labelWithString: "TVBox 配置")
        title.font = .systemFont(ofSize: 17, weight: .bold)
        title.frame = NSRect(x: 20, y: 190, width: 440, height: 24)
        view.addSubview(title)

        let vodLabel = NSTextField(labelWithString: "点播接口地址")
        vodLabel.frame = NSRect(x: 20, y: 150, width: 120, height: 20)
        view.addSubview(vodLabel)

        vodField.frame = NSRect(x: 20, y: 122, width: 440, height: 26)
        vodField.placeholderString = "https://… (JSON 配置地址)"
        view.addSubview(vodField)

        let liveLabel = NSTextField(labelWithString: "直播接口地址(可留空跟随点播)")
        liveLabel.frame = NSRect(x: 20, y: 92, width: 200, height: 20)
        view.addSubview(liveLabel)

        liveField.frame = NSRect(x: 20, y: 64, width: 440, height: 26)
        liveField.placeholderString = "https://… 或 m3u/txt 直播源地址"
        view.addSubview(liveField)

        hintLabel.textColor = .gray
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.frame = NSRect(x: 20, y: 34, width: 440, height: 18)
        hintLabel.stringValue = "填写后点保存,首页会自动加载视频源与直播列表。"
        view.addSubview(hintLabel)

        saveButton.title = "保存"
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(save(_:))
        saveButton.frame = NSRect(x: 370, y: 0, width: 90, height: 28)
        view.addSubview(saveButton)

        cancelButton.title = "取消"
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.frame = NSRect(x: 270, y: 0, width: 90, height: 28)
        view.addSubview(cancelButton)

        let defaults = UserDefaults.standard
        vodField.stringValue = defaults.string(forKey: "api_url") ?? ""
        liveField.stringValue = defaults.string(forKey: "live_api_url") ?? ""
    }

    @objc private func save(_ sender: Any?) {
        LogManager.action(String(describing: Self.self), "保存配置")
        let vod = vodField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let live = liveField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vod.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "点播接口地址不能为空"
            alert.runModal()
            return
        }
        UserDefaults.standard.set(vod, forKey: "api_url")
        UserDefaults.standard.set(live, forKey: "live_api_url")
        onSave?(vod, live)
    }

    @objc private func cancel(_ sender: Any?) {
        LogManager.action(String(describing: Self.self), "取消配置")
        view.window?.sheetParent?.endSheet(view.window!)
    }
}
