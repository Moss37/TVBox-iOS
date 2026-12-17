import UIKit
import AVFoundation
import MobileVLCKit
import PDFKit
import DTCoreText

// MARK: - 文件查看器公共基类(自定义头部:返回 + 标题)

class FileBaseViewController: UIViewController {
    let source: SourceBean
    let video: Movie.Video

    init(source: SourceBean, video: Movie.Video) {
        self.source = source
        self.video = video
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        navigationController?.setNavigationBarHidden(true, animated: false)
        setupHeader()
    }

    /// 内容区起始 Y(头部返回栏之下)
    var contentTop: CGFloat { view.safeAreaInsets.top + 48 }

    /// 头部返回键/标题颜色,子类按自身明暗主题覆盖(默认深色背景下的白色)
    var headerTintColor: UIColor { .white }
    var headerTitleColor: UIColor { .white }

    /// 头部标题,子类可读;需要随内容切换(图片翻页等)时调用 setHeaderTitle(_:)
    private(set) var headerTitleLabel: UILabel!

    private func setupHeader() {
        let backBtn = UIButton(type: .system)
        backBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backBtn.tintColor = headerTintColor
        backBtn.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        view.addSubview(backBtn)
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            backBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            backBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            backBtn.widthAnchor.constraint(equalToConstant: 40),
            backBtn.heightAnchor.constraint(equalToConstant: 40),
        ])
        let tl = UILabel()
        tl.text = video.name
        tl.textColor = headerTitleColor
        tl.font = .systemFont(ofSize: 17, weight: .bold)
        tl.textAlignment = .center
        tl.lineBreakMode = .byTruncatingMiddle
        view.addSubview(tl)
        tl.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tl.centerYAnchor.constraint(equalTo: backBtn.centerYAnchor),
            tl.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 8),
            tl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -56),
        ])
        headerTitleLabel = tl
    }

    /// 更新头部标题(图片浏览翻页显示当前文件名等)
    func setHeaderTitle(_ text: String) {
        headerTitleLabel?.text = text
    }

    @objc private func goBack() { navigationController?.popViewController(animated: true) }
}

// MARK: - 音频播放器

final class AudioPlayerViewController: FileBaseViewController, VLCMediaPlayerDelegate {
    private let playlist: [Movie.Video]
    private var index: Int
    private let player = VLCMediaPlayer()
    /// 是否已真正开始播放。WMA/ASF 等流在播放中可能再次收到 .buffering/.esAdded
    /// (非真实卡顿),一旦播放过就不再回退到 loading 状态,避免「在播却显示加载中」。
    private var hasStartedPlaying = false

    private let artworkView = UIImageView()
    private let titleLabel = UILabel()
    private let indexLabel = UILabel()
    private let slider = UISlider()
    private let currentTimeLabel = UILabel()
    private let totalTimeLabel = UILabel()
    private let prevButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private let loadingLabel = UILabel()
    private let errorLabel = UILabel()

    /// 播放音频用的浏览器 UA(VLC 默认 LibVLC UA 部分 CDN 会拒流)
    private static let browserUA = "Mozilla/5.0 (Linux; Android 10; SM-G960F) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.120 Mobile Safari/537.36"

    init(source: SourceBean, video: Movie.Video, playlist: [Movie.Video], index: Int) {
        self.playlist = playlist.isEmpty ? [video] : playlist
        self.index = index >= 0 && index < self.playlist.count ? index : 0
        super.init(source: source, video: video)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        LogManager.lifecycle(String(describing: Self.self), #function)
        player.stop()
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        player.delegate = self
        // 静音开关/锁屏下音频也要出声
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        setupUI()
        loadCurrent()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        let w = view.bounds.width
        let artSize = min(w - 100, 240)
        artworkView.frame = CGRect(x: (w - artSize) / 2, y: top + 20, width: artSize, height: artSize)
        titleLabel.frame = CGRect(x: 24, y: artworkView.frame.maxY + 20, width: w - 48, height: 26)
        indexLabel.frame = CGRect(x: 24, y: titleLabel.frame.maxY + 4, width: w - 48, height: 18)
        spinner.center = artworkView.center
        loadingLabel.frame = CGRect(x: 24, y: artworkView.frame.midY + 60, width: w - 48, height: 20)
        errorLabel.frame = CGRect(x: 40, y: artworkView.frame.midY - 40, width: w - 80, height: 80)

        let sliderY = indexLabel.frame.maxY + 22
        slider.frame = CGRect(x: 24, y: sliderY, width: w - 48, height: 28)
        currentTimeLabel.frame = CGRect(x: 24, y: slider.frame.maxY - 2, width: 60, height: 16)
        totalTimeLabel.frame = CGRect(x: w - 84, y: slider.frame.maxY - 2, width: 60, height: 16)

        let controlsY = slider.frame.maxY + 28
        let btn: CGFloat = 48
        let spacing: CGFloat = 64
        let total = btn * 3 + spacing * 2
        let x0 = (w - total) / 2
        prevButton.frame = CGRect(x: x0, y: controlsY, width: btn, height: btn)
        playButton.frame = CGRect(x: x0 + btn + spacing, y: controlsY - 4, width: btn + 8, height: btn + 8)
        nextButton.frame = CGRect(x: x0 + (btn + spacing) * 2, y: controlsY, width: btn, height: btn)
    }

    private func setupUI() {
        artworkView.layer.cornerRadius = 16
        artworkView.clipsToBounds = true
        artworkView.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        artworkView.tintColor = .white
        artworkView.image = UIImage(systemName: "music.note")
        artworkView.contentMode = .scaleAspectFit
        view.addSubview(artworkView)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        view.addSubview(titleLabel)

        indexLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        indexLabel.font = .systemFont(ofSize: 13)
        indexLabel.textAlignment = .center
        view.addSubview(indexLabel)

        slider.minimumTrackTintColor = .systemOrange
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.2)
        slider.maximumValue = 1   // 进度按 VLC position(0~1)驱动
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        view.addSubview(slider)

        currentTimeLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        currentTimeLabel.font = .systemFont(ofSize: 11)
        currentTimeLabel.textAlignment = .left
        totalTimeLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        totalTimeLabel.font = .systemFont(ofSize: 11)
        totalTimeLabel.textAlignment = .right
        view.addSubview(currentTimeLabel)
        view.addSubview(totalTimeLabel)

        for (btn, icon) in [(prevButton, "backward.fill"), (nextButton, "forward.fill")] {
            btn.setImage(UIImage(systemName: icon), for: .normal)
            btn.tintColor = .white
        }
        playButton.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        playButton.tintColor = .white
        playButton.isEnabled = false
        prevButton.addTarget(self, action: #selector(prevTrack), for: .touchUpInside)
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        nextButton.addTarget(self, action: #selector(nextTrack), for: .touchUpInside)
        view.addSubview(prevButton)
        view.addSubview(playButton)
        view.addSubview(nextButton)

        spinner.tintColor = .orange
        view.addSubview(spinner)

        loadingLabel.text = "加载中…"
        loadingLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        loadingLabel.font = .systemFont(ofSize: 14)
        loadingLabel.textAlignment = .center
        loadingLabel.isHidden = true
        view.addSubview(loadingLabel)

        errorLabel.textColor = .gray
        errorLabel.font = .systemFont(ofSize: 14)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        view.addSubview(errorLabel)
    }

    // MARK: VLCMediaPlayerDelegate(状态/时间通知)

    /// VLC 状态即播放状态:opening/buffering → 加载中,playing/paused → 就绪,
    /// error → 报错,ended → 下一曲。切曲时的 stop() 会短暂触发 .stopped,保持当前 loading 不动。
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch self.player.state {
            case .playing:
                tvboxLog("VLC 状态 → playing")
                self.hasStartedPlaying = true
                self.setLoading(false)
                self.playButton.setImage(UIImage(systemName: "pause.fill"), for: .normal)
            case .paused:
                self.setLoading(false)
                self.playButton.setImage(UIImage(systemName: "play.fill"), for: .normal)
            case .error:
                self.hasStartedPlaying = false
                self.failLoading("无法播放该音频格式")
            case .ended:
                self.nextTrack()
            case .opening:
                tvboxLog("VLC 状态 → opening")
                self.setLoading(true)
            case .buffering:
                tvboxLog("VLC 状态 → buffering (hasStartedPlaying=\(self.hasStartedPlaying))")
                // 真实缓冲发生在首次起播前;播放中再来的 buffering 多为流抖动,不回退 loading
                if !self.hasStartedPlaying { self.setLoading(true) }
            case .esAdded:
                break   // 附加音轨等事件,不代表加载状态
            case .stopped:
                break
            @unknown default:
                break
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let cur = (self.player.time.value?.doubleValue ?? 0) / 1000
            // 部分流(VLC 状态停在 buffering/esAdded 而不报 .playing)实际已在播放:
            // 播放时间一旦前进即视为已起播,清除 loading,避免「在播却一直加载中」。
            if cur > 0.3, !self.hasStartedPlaying {
                tvboxLog("音频时间前进,判定已起播 cur=\(Int(cur))s")
                self.hasStartedPlaying = true
                self.setLoading(false)
            }
            self.updateProgress()
        }
    }

    // MARK: 播放

    /// 加载中:禁用全部播放按钮与进度条,并显示 loading 提示;单曲列表时 prev/next 恒禁用
    private func setLoading(_ loading: Bool) {
        loading ? spinner.startAnimating() : spinner.stopAnimating()
        loadingLabel.isHidden = !loading
        playButton.isEnabled = !loading
        prevButton.isEnabled = !loading && playlist.count > 1
        nextButton.isEnabled = !loading && playlist.count > 1
        slider.isEnabled = !loading
    }

    /// 加载失败:禁用播放/进度条,但保留 prev/next 让用户能跳过坏曲目
    private func failLoading(_ msg: String) {
        spinner.stopAnimating()
        loadingLabel.isHidden = true
        errorLabel.isHidden = false
        errorLabel.text = msg
        playButton.isEnabled = false
        slider.isEnabled = false
        prevButton.isEnabled = playlist.count > 1
        nextButton.isEnabled = playlist.count > 1
    }

    private func loadCurrent() {
        guard playlist.indices.contains(index) else { return }
        let item = playlist[index]
        titleLabel.text = item.name
        indexLabel.text = "\(index + 1) / \(playlist.count)"
        slider.value = 0
        currentTimeLabel.text = "00:00"
        totalTimeLabel.text = "00:00"
        errorLabel.isHidden = true
        hasStartedPlaying = false
        setLoading(true)
        playButton.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        player.stop()

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await SourceService.shared.resolveFileURL(self.source, video: item)
                guard let u = URL(string: resolved.url) else { throw SourceError.parse("无效的音频地址") }
                // VLC 通吃 wma/ogg/opus 等 AVPlayer 不支持的格式;UA 用浏览器 UA 避免 CDN 拒流
                let media = VLCMedia(url: u)
                media.addOption(":network-caching=1500")
                media.addOption(":http-user-agent=\(Self.browserUA)")
                if let ref = resolved.headers["Referer"] ?? resolved.headers["referer"] {
                    media.addOption(":http-referrer=\(ref)")
                }
                await MainActor.run {
                    self.player.media = media
                    self.player.play()
                }
            } catch {
                await MainActor.run {
                    self.failLoading("加载失败:\n\(error.localizedDescription)")
                }
            }
        }
    }

    private func updateProgress() {
        let total = (player.media?.length.value?.doubleValue ?? 0) / 1000
        let cur = (player.time.value?.doubleValue ?? 0) / 1000
        if !slider.isTracking {
            slider.value = total > 0 ? Float(cur / total) : 0
        }
        currentTimeLabel.text = Self.formatTime(cur)
        totalTimeLabel.text = Self.formatTime(total)
    }

    @objc private func togglePlay() {
        LogManager.action(String(describing: Self.self), "播放/暂停: \(player.isPlaying ? "暂停" : "播放")")
        if player.isPlaying {
            player.pause()
            playButton.setImage(UIImage(systemName: "play.fill"), for: .normal)
        } else {
            player.play()
            playButton.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        }
    }

    @objc private func sliderChanged() {
        player.position = slider.value
    }

    @objc private func prevTrack() {
        guard playlist.count > 0 else { return }
        index = (index - 1 + playlist.count) % playlist.count
        loadCurrent()
    }

    @objc private func nextTrack() {
        guard playlist.count > 0 else { return }
        LogManager.action(String(describing: Self.self), "下一曲: \(playlist[(index + 1) % playlist.count].name)")
        index = (index + 1) % playlist.count
        loadCurrent()
    }

    static func formatTime(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let total = Int(s)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - 办公文档预览(iWork 内嵌预览图 / OOXML 文本抽取)

/// pages/numbers/key 是 zip 包,内含 Apple QuickLook 生成的 preview.pdf(新)或 preview.jpg(旧),
/// 直接取出来给阅读器显示,不解析 IWA 私有格式。
/// docx/pptx/xlsx 是 Office Open XML(zip + XML),用 XMLParser 抽取可读文本(段落/单元格/幻灯片)。
/// 老二进制 doc/ppt/xls(OLE2)无通用解析法,返回 nil,由调用方提示。
enum OfficeDocumentPreview {
    /// 取 iWork 内嵌预览图,优先 PDF
    static func iWorkPreview(data: Data) -> (data: Data, isPDF: Bool)? {
        guard let entries = try? ZipUnarchiver.entries(in: data) else { return nil }
        let lower = entries.map { $0.name.lowercased() }
        if let pdf = entries.enumerated().first(where: { lower[$0.offset].hasSuffix("preview.pdf") })?.element,
           let d = try? ZipUnarchiver.extract(data, entry: pdf) {
            return (d, true)
        }
        if let jpg = entries.enumerated().first(where: { lower[$0.offset].hasSuffix("preview.jpg") })?.element,
           let d = try? ZipUnarchiver.extract(data, entry: jpg) {
            return (d, false)
        }
        return nil
    }

    /// OOXML 文本抽取;ext 为小写扩展名(docx/pptx/xlsx)。无法解析返回 nil。
    static func ooxmlText(data: Data, ext: String) -> String? {
        guard let entries = try? ZipUnarchiver.entries(in: data) else { return nil }
        switch ext {
        case "docx":
            guard let e = entries.first(where: { $0.name == "word/document.xml" }),
                  let d = try? ZipUnarchiver.extract(data, entry: e) else { return nil }
            return extractXMLText(d, textTags: ["t"], blockTags: ["p"],
                                  inline: ["tab": "\t", "br": "\n", "cr": "\n"])
        case "pptx":
            let slides = entries.filter { $0.name.hasPrefix("ppt/slides/slide") && $0.name.hasSuffix(".xml") }
                .sorted { $0.name < $1.name }
            var all = ""
            for (i, e) in slides.enumerated() {
                guard let d = try? ZipUnarchiver.extract(data, entry: e) else { continue }
                let text = extractXMLText(d, textTags: ["t"], blockTags: ["p"],
                                          inline: ["tab": "\t", "br": "\n", "cr": "\n"])
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !all.isEmpty { all += "\n" }
                    all += "—— 幻灯片 \(i + 1) ——\n" + text
                }
            }
            return all.isEmpty ? nil : all
        case "xlsx":
            return xlsxText(data: data, entries: entries)
        default:
            return nil
        }
    }

    // MARK: 通用 XML → 文本(textTags 的内容 + blockTags 结尾换行 + inline 标记替换)

    private static func extractXMLText(_ data: Data, textTags: Set<String>, blockTags: Set<String>,
                                       inline: [String: String] = [:]) -> String {
        let parser = XMLParser(data: data)
        let delegate = XMLTextDelegate(textTags: textTags, blockTags: blockTags, inline: inline)
        parser.delegate = delegate
        parser.parse()
        return delegate.out
    }

    private final class XMLTextDelegate: NSObject, XMLParserDelegate {
        let textTags: Set<String>
        let blockTags: Set<String>
        let inline: [String: String]
        var out = ""
        private var inText = false
        private var pending = ""

        init(textTags: Set<String>, blockTags: Set<String>, inline: [String: String]) {
            self.textTags = textTags
            self.blockTags = blockTags
            self.inline = inline
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            if textTags.contains(local) { inText = true; pending = "" }
            if let s = inline[local] { out += s }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { pending += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let local = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            if textTags.contains(local) { out += pending; inText = false }
            if blockTags.contains(local) { out += "\n" }
        }
    }

    // MARK: xlsx(共享字符串表 + 逐工作表网格)

    private static func xlsxText(data: Data, entries: [ZipUnarchiver.Entry]) -> String? {
        var shared: [String] = []
        if let e = entries.first(where: { $0.name == "xl/sharedStrings.xml" }),
           let d = try? ZipUnarchiver.extract(data, entry: e) {
            let parser = XMLParser(data: d)
            let delegate = SharedStringsDelegate()
            parser.delegate = delegate
            parser.parse()
            shared = delegate.strings
        }
        let sheets = entries.filter { $0.name.hasPrefix("xl/worksheets/") && $0.name.hasSuffix(".xml") }
            .sorted { $0.name < $1.name }
        var all = ""
        for e in sheets {
            guard let d = try? ZipUnarchiver.extract(data, entry: e) else { continue }
            let parser = XMLParser(data: d)
            let delegate = SheetDelegate(shared: shared)
            parser.delegate = delegate
            parser.parse()
            let grid = delegate.lines.joined(separator: "\n")
            if !grid.isEmpty {
                if !all.isEmpty { all += "\n" }
                all += grid
            }
        }
        return all.isEmpty ? nil : all
    }

    /// 收集 sharedStrings.xml 里每个 <si> 的完整文本(富文本 run 拼接)
    private final class SharedStringsDelegate: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var inSI = false
        private var inT = false
        private var pending = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            if local == "si" { inSI = true; pending = "" }
            else if inSI, local == "t" { inT = true }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inT { pending += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let local = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            if inSI, local == "t" { inT = false }
            else if local == "si" { inSI = false; strings.append(pending) }
        }
    }

    /// 工作表 → 网格文本:每个 <row> 一行,单元格按列号补空串对齐,共享字符串按索引查表
    private final class SheetDelegate: NSObject, XMLParserDelegate {
        let shared: [String]
        var lines: [String] = []
        private var rowValues: [String] = []
        private var rowCols: [Int] = []
        private var inCell = false
        private var cellType = ""
        private var cellCol = 0
        private var cellRaw = ""

        init(shared: [String]) { self.shared = shared }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            if local == "row" {
                rowValues = []
                rowCols = []
            } else if local == "c" {
                inCell = true
                cellRaw = ""
                cellType = attributeDict["t"] ?? ""
                cellCol = Self.columnIndex(of: attributeDict["r"] ?? "")
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inCell { cellRaw += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let local = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            if local == "c" {
                var value = cellRaw
                if cellType == "s" {
                    let idx = Int(cellRaw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
                    if idx >= 0, idx < shared.count { value = shared[idx] }
                }
                // 空列用空串补齐,保证表格大致对齐
                while rowCols.count < cellCol { rowCols.append(rowCols.count); rowValues.append("") }
                rowCols.append(cellCol)
                rowValues.append(value)
                inCell = false
            } else if local == "row" {
                while rowValues.last == "" { rowValues.removeLast() }
                if !rowValues.isEmpty { lines.append(rowValues.joined(separator: "  ")) }
            }
        }

        /// "AB12" → 27(0 基:A=0、Z=25、AA=26)
        private static func columnIndex(of ref: String) -> Int {
            var n = 0
            for ch in ref.unicodeScalars where (65...90).contains(ch.value) {
                n = n * 26 + Int(ch.value) - 64
            }
            return max(0, n - 1)
        }
    }
}

// MARK: - 源码语法高亮(通用正则,不依赖第三方库)

/// 把 .html/.swift/.c/.cpp/.java 等源码按语言特征上色(注释/字符串/关键词/数字/类型/函数/标签)。
/// 全部按扩展名选规则、整词匹配,不特判源;未识别的扩展名原样黑色等宽显示。
enum SourceHighlighter {
    /// 语言特征
    private struct Lang {
        var lineComment: String?
        var blockComments: [String] = []
        var keywords: [String] = []
        var keywordCI = false       // 关键词大小写不敏感(sql)
        var tripleStrings = false   // """ / ''' 三引号字符串(python/swift)
        var backtickStrings = false // ` 反引号字符串(go)
        var preprocessor = false    // C 家族 #include/#define 等
        var htmlTags = false        // HTML/XML 标签名
        var atWords = false         // @State/@property/@Override 等标注词
    }

    // 配色(白底可读,接近 GitHub 亮色主题)
    private static let commentColor = UIColor(hex: "6A737D")
    private static let stringColor = UIColor(hex: "032F62")
    private static let keywordColor = UIColor(hex: "D73A49")
    private static let numberColor = UIColor(hex: "005CC5")
    private static let typeColor = UIColor(hex: "6F42C1")
    private static let functionColor = UIColor(hex: "005CC5")
    private static let tagColor = UIColor(hex: "22863A")
    private static let directiveColor = UIColor(hex: "B31D28")

    /// 按扩展名选规则;识别不了 → nil(纯黑文本)
    private static func lang(forExt ext: String) -> Lang? {
        let e = ext.lowercased().replacingOccurrences(of: ".", with: "")
        let cLine = "//[^\\n]*"
        let cBlock = "/\\*[\\s\\S]*?\\*/"
        let htmlBlock = "<!--[\\s\\S]*?-->"
        switch e {
        case "c", "h":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kC; l.preprocessor = true
            return l
        case "cpp", "cc", "cxx", "hpp", "hxx":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kCpp; l.preprocessor = true
            return l
        case "java":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kJava; l.atWords = true
            return l
        case "swift":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kSwift; l.tripleStrings = true; l.atWords = true
            return l
        case "m", "mm":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kObjC; l.atWords = true
            return l
        case "js", "mjs", "cjs", "ts", "jsx", "tsx":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kJsTs
            return l
        case "css":
            var l = Lang(); l.blockComments = [cBlock]
            return l
        case "json":
            var l = Lang(); l.keywords = ["true", "false", "null"]
            return l
        case "py":
            var l = Lang(); l.lineComment = "#[^\\n]*"; l.keywords = kPython; l.tripleStrings = true; l.atWords = true
            return l
        case "sh", "bash", "zsh":
            var l = Lang(); l.lineComment = "#[^\\n]*"; l.keywords = kShell
            return l
        case "rb":
            var l = Lang(); l.lineComment = "#[^\\n]*"; l.keywords = kRuby
            return l
        case "go":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kGo; l.backtickStrings = true
            return l
        case "rs":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kRust
            return l
        case "kt", "kts":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kKotlin
            return l
        case "html", "htm", "xhtml", "xml", "plist", "svg", "nfo":
            var l = Lang(); l.blockComments = [htmlBlock]; l.htmlTags = true
            return l
        case "yml", "yaml":
            var l = Lang(); l.lineComment = "#[^\\n]*"; l.keywords = kYaml
            return l
        case "sql":
            var l = Lang(); l.lineComment = "--[^\\n]*"; l.blockComments = [cBlock]; l.keywords = kSql; l.keywordCI = true
            return l
        case "lua":
            var l = Lang(); l.lineComment = "--[^\\n]*"; l.blockComments = [cBlock]; l.keywords = kLua
            return l
        case "r":
            var l = Lang(); l.lineComment = "#[^\\n]*"; l.keywords = kR
            return l
        case "dart":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kDart
            return l
        case "scala":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kScala
            return l
        case "groovy", "gradle":
            var l = Lang(); l.lineComment = cLine; l.blockComments = [cBlock]; l.keywords = kGroovy
            return l
        case "php":
            var l = Lang(); l.lineComment = "(?://|#)[^\\n]*"; l.blockComments = [cBlock]; l.keywords = kPhp
            return l
        case "pl":
            var l = Lang(); l.lineComment = "#[^\\n]*"; l.keywords = kPerl
            return l
        default: return nil
        }
    }

    /// 生成高亮富文本(默认黑字白底,按 token 上色)。超大文件(>30 万字符)只等宽不加亮,避免卡顿。
    static func highlight(_ code: String, ext: String, fontSize: CGFloat) -> NSAttributedString {
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let attr = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: UIColor.black])
        let ns = code as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0, code.count <= 300_000, let lang = lang(forExt: ext) else { return attr }

        // 1) 收集注释与字符串区间,再互相过滤:
        //    - 起点在字符串里的注释作废(如 "http://x" 里的 //,否则会把行尾代码当注释)
        //    - 起点在注释里的字符串作废(如 // 注释 "引号")
        //    - 起点在其它字符串里的片段作废(三引号内部的双引号)
        var commentRanges: [NSRange] = []
        var stringRanges: [NSRange] = []
        if let lc = lang.lineComment { commentRanges += match(lc, in: ns, full: full) }
        for b in lang.blockComments { commentRanges += match(b, in: ns, full: full) }
        var stringPatterns = ["\"(?:[^\"\\\\\\n]|\\\\.)*\"", "'(?:[^'\\\\\\n]|\\\\.)*'"]
        if lang.tripleStrings {
            stringPatterns.insert("\"\"\"[\\s\\S]*?\"\"\"", at: 0)
            stringPatterns.insert("'''[\\s\\S]*?'''", at: 0)
        }
        if lang.backtickStrings { stringPatterns.insert("`[^`\\n]*`", at: 0) }
        for p in stringPatterns { stringRanges += match(p, in: ns, full: full) }

        commentRanges = commentRanges.filter { c in !stringRanges.contains { NSLocationInRange(c.location, $0) } }
        stringRanges = stringRanges.filter { s in !commentRanges.contains { NSLocationInRange(s.location, $0) } }
        stringRanges = pruneContained(stringRanges)
        commentRanges = pruneContained(commentRanges)

        apply(commentRanges, commentColor, to: attr)
        apply(stringRanges, stringColor, to: attr)

        // 2) 指令/标签/数字/类型/函数/标注词/关键词:跳过注释与字符串区间。
        //    函数名先上色、关键词最后上色 → `if (x)` 之类的 `if` 仍是关键词色。
        let excluded = commentRanges + stringRanges
        if lang.preprocessor { colorMatch("(?m)^\\s*#\\s*\\w+", directiveColor, in: attr, ns: ns, excluded: excluded) }
        if lang.htmlTags { colorMatch("</?[a-zA-Z][\\w-]*", tagColor, in: attr, ns: ns, excluded: excluded) }
        colorMatch("\\b(?:0[xX][0-9a-fA-F]+|0[bB][01]+|\\d[\\d_]*(?:\\.\\d[\\d_]*)?(?:[eE][+-]?\\d+)?)\\b", numberColor, in: attr, ns: ns, excluded: excluded)
        colorMatch("\\b[A-Z][A-Za-z0-9_]*\\b", typeColor, in: attr, ns: ns, excluded: excluded)
        colorMatch("\\b[a-zA-Z_][A-Za-z0-9_]*\\s*(?=\\()", functionColor, in: attr, ns: ns, excluded: excluded)
        if lang.atWords { colorMatch("@[a-zA-Z_]\\w*", keywordColor, in: attr, ns: ns, excluded: excluded) }
        if !lang.keywords.isEmpty {
            let ci = lang.keywordCI ? "(?i)" : ""
            let kw = lang.keywords.sorted().joined(separator: "|")
            colorMatch(ci + "\\b(?:" + kw + ")\\b", keywordColor, in: attr, ns: ns, excluded: excluded)
        }
        return attr
    }

    // MARK: 匹配与上色工具
    private static func match(_ pattern: String, in ns: NSString, full: NSRange) -> [NSRange] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: ns as String, range: full).map { $0.range }
    }

    /// 去掉起点落在其它已存在区间内的重叠片段(按起点排序,落在已有区间内就跳过)
    private static func pruneContained(_ ranges: [NSRange]) -> [NSRange] {
        var out: [NSRange] = []
        for r in ranges.sorted(by: { $0.location < $1.location })
        where out.allSatisfy({ !NSLocationInRange(r.location, $0) }) {
            out.append(r)
        }
        return out
    }

    private static func apply(_ ranges: [NSRange], _ color: UIColor, to attr: NSMutableAttributedString) {
        for r in ranges where r.location != NSNotFound {
            attr.addAttribute(.foregroundColor, value: color, range: r)
        }
    }

    private static func colorMatch(_ pattern: String, _ color: UIColor, in attr: NSMutableAttributedString, ns: NSString, excluded: [NSRange]) {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return }
        for m in re.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range
            if r.location == NSNotFound { continue }
            if excluded.contains(where: { NSIntersectionRange(r, $0).length > 0 }) { continue }
            attr.addAttribute(.foregroundColor, value: color, range: r)
        }
    }

    // MARK: 各语言关键词
    private static let kC = ["auto","break","case","char","const","continue","default","do","double","else","enum","extern","float","for","goto","if","inline","int","long","register","restrict","return","short","signed","sizeof","static","struct","switch","typedef","union","unsigned","void","volatile","while"]
    private static let kCpp = kC + ["class","namespace","template","typename","public","private","protected","virtual","operator","new","delete","this","friend","using","throw","try","catch","constexpr","const_cast","static_cast","dynamic_cast","reinterpret_cast","explicit","noexcept","override","final","mutable","nullptr","bool","true","false","decltype","alignas","alignof","and","or","not"]
    private static let kJava = ["abstract","assert","boolean","break","byte","case","catch","char","class","const","continue","default","do","double","else","enum","extends","final","finally","float","for","goto","if","implements","import","instanceof","int","interface","long","native","new","package","private","protected","public","return","short","static","strictfp","super","switch","synchronized","this","throw","throws","transient","try","void","volatile","while","true","false","null","var","record","sealed","permits","yield"]
    private static let kSwift = ["import","let","var","func","class","struct","enum","protocol","extension","public","private","internal","fileprivate","open","final","override","static","mutating","init","deinit","if","else","guard","switch","case","default","for","while","repeat","do","in","is","as","return","break","continue","fallthrough","defer","where","typealias","associatedtype","subscript","operator","precedencegroup","some","any","self","super","nil","true","false","throws","try","catch","rethrows","async","await","actor","weak","unowned","lazy","inout","nonisolated","main","required","convenience"]
    private static let kObjC = ["import","include","interface","implementation","protocol","end","class","property","synthesize","dynamic","selector","self","super","nil","YES","NO","BOOL","int","float","double","long","short","char","void","signed","unsigned","const","static","extern","volatile","typedef","return","if","else","switch","case","default","for","while","do","break","continue","goto","sizeof","in","out","inout","bycopy","byref","oneway","readonly","readwrite","assign","retain","copy","atomic","nonatomic","strong","weak","nullable","nonnull","null_resettable","instancetype","id","isa"]
    private static let kJsTs = ["var","let","const","function","class","interface","type","enum","extends","implements","import","export","default","return","if","else","switch","case","break","continue","for","while","do","in","of","new","delete","typeof","instanceof","void","null","undefined","true","false","this","super","static","get","set","async","await","yield","try","catch","finally","throw","public","private","protected","readonly","abstract","as","is","keyof","namespace","module","declare","from","global","debugger","with","using"]
    private static let kPython = ["False","None","True","and","as","assert","async","await","break","class","continue","def","del","elif","else","except","finally","for","from","global","if","import","in","is","lambda","nonlocal","not","or","pass","raise","return","try","while","with","yield","match","case"]
    private static let kShell = ["if","then","else","elif","fi","for","while","until","do","done","case","esac","in","function","return","exit","export","local","readonly","set","unset","shift","trap","source","echo","printf","true","false","test","declare","typeset","select"]
    private static let kRuby = ["alias","and","begin","break","case","class","def","defined","do","else","elsif","end","ensure","false","for","if","in","module","next","nil","not","or","redo","rescue","retry","return","self","super","then","true","undef","unless","until","when","while","yield","require","require_relative","include","extend","prepend","private","public","protected","lambda","proc","raise","throw","catch","attr_accessor","attr_reader","attr_writer"]
    private static let kGo = ["break","default","func","interface","select","case","defer","go","map","struct","chan","else","goto","package","switch","const","fallthrough","if","range","type","continue","for","import","return","var","nil","true","false","int","string","bool","error","iota","append","make","len","cap","new","panic","recover"]
    private static let kRust = ["as","break","const","continue","crate","else","enum","extern","false","fn","for","if","impl","in","let","loop","match","mod","move","mut","pub","ref","return","self","Self","static","struct","super","trait","true","type","unsafe","use","where","while","async","await","dyn","macro_rules"]
    private static let kKotlin = ["as","break","class","continue","do","else","false","for","fun","if","in","interface","is","null","object","package","return","super","this","throw","true","try","typealias","typeof","val","var","when","while","by","catch","constructor","field","file","finally","get","import","init","set","where","internal","public","private","protected","abstract","final","open","override","vararg","companion","const","crossinline","data","enum","expect","actual","external","infix","inline","inner","lateinit","noinline","operator","out","reified","sealed","suspend","tailrec"]
    private static let kYaml = ["true","false","null","yes","no","on","off","True","False","None","NULL"]
    private static let kSql = ["SELECT","INSERT","UPDATE","DELETE","FROM","WHERE","AND","OR","NOT","NULL","JOIN","INNER","LEFT","RIGHT","FULL","OUTER","CROSS","ON","GROUP","BY","ORDER","HAVING","LIMIT","OFFSET","AS","DISTINCT","CREATE","TABLE","DATABASE","INDEX","VIEW","PROCEDURE","FUNCTION","TRIGGER","ALTER","DROP","ADD","COLUMN","PRIMARY","KEY","FOREIGN","REFERENCES","CONSTRAINT","UNIQUE","DEFAULT","CHECK","INTO","VALUES","SET","UNION","ALL","IN","EXISTS","BETWEEN","LIKE","IS","ASC","DESC","BEGIN","COMMIT","ROLLBACK","TRANSACTION","CAST","CASE","WHEN","THEN","ELSE","END","INT","INTEGER","VARCHAR","TEXT","BOOLEAN","FLOAT","DOUBLE","DATE","TIME","TIMESTAMP","WITH","RECURSIVE"]
    private static let kLua = ["and","break","do","else","elseif","end","false","for","function","goto","if","in","local","nil","not","or","repeat","return","then","true","until","while"]
    private static let kR = ["if","else","for","while","repeat","function","return","break","next","in","TRUE","FALSE","NULL","Inf","NaN","NA","NA_integer_","NA_real_","NA_character_","NA_complex_","library","require","source","setwd","install.packages"]
    private static let kDart = ["abstract","as","assert","async","await","break","case","catch","class","const","continue","covariant","default","deferred","do","dynamic","else","enum","export","extends","extension","external","factory","false","final","finally","for","get","hide","if","implements","import","in","interface","is","late","library","mixin","new","null","on","operator","part","required","rethrow","return","set","show","static","super","switch","sync","this","throw","true","try","typedef","var","void","while","with","yield"]
    private static let kScala = ["abstract","case","catch","class","def","do","else","extends","false","final","finally","for","forSome","if","implicit","import","lazy","match","new","null","object","override","package","private","protected","return","sealed","super","this","throw","trait","true","try","type","val","var","while","with","yield"]
    private static let kGroovy = ["as","assert","break","case","catch","class","const","continue","def","default","do","else","enum","extends","false","finally","for","goto","if","implements","import","in","instanceof","interface","new","null","package","return","super","switch","this","throw","throws","trait","true","try","while"]
    private static let kPhp = ["echo","if","else","elseif","endif","for","foreach","while","do","switch","case","default","break","continue","return","function","class","interface","trait","extends","implements","public","private","protected","static","final","abstract","const","var","new","this","self","parent","namespace","use","require","require_once","include","include_once","global","isset","unset","empty","true","false","null","array","list","as","try","catch","finally","throw","instanceof","insteadof","clone","and","or","xor","yield","match","fn"]
    private static let kPerl = ["my","our","local","use","require","sub","return","if","elsif","else","unless","for","foreach","while","until","do","last","next","redo","goto","continue","package","print","say","warn","die","eval","push","pop","shift","unshift","splice","grep","map","sort","split","join","defined","undef","scalar","ref","bless","tie","untie","state","given","when","default"]
}

// MARK: - 电子书阅读器(txt / epub / pdf / 源码)

final class EbookReaderViewController: FileBaseViewController {
    /// 阅读器是白底黑字主题,头部返回键/标题也用黑
    override var headerTintColor: UIColor { .black }
    override var headerTitleColor: UIColor { .black }

    private let textView = UITextView()
    private let pdfView = PDFView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorLabel = UILabel()
    private var fontSize: CGFloat = 17

    /// epub 章节解析出的顺序内容
    enum EpubSegment {
        case html(String)          // 含样式的 HTML 片段(已剔除 <img>,交给 DTCoreText 渲染)
        case imageRef(String)      // 章节内出现的图片 src(尚未解析为 zip 条目)
        case image(Data, String)   // 解析后的内嵌图片(数据 + zip 条目名作缓存 key)
    }

    /// epub 一章:文件名 + 对应 bookSegments 的索引区间 + 锚点(id → 锚点后紧跟的可见文本)
    struct EpubChapter {
        let href: String                 // 如 text00004.html(相对 OEBPS/)
        let segmentRange: Range<Int>
        let anchors: [String: String]
    }

    struct EpubBook {
        let segments: [EpubSegment]
        let chapters: [EpubChapter]
    }

    private var bookSegments: [EpubSegment] = []
    private var bookChapters: [EpubChapter] = []
    /// 每章 href(及短名)→ 最终富文本中的字符区间;href#id → 锚点字符偏移
    private var chapterRanges: [String: NSRange] = [:]
    private var anchorOffsets: [String: Int] = [:]
    private var imageCache: [String: UIImage] = [:]
    private var lastBuiltWidth: CGFloat = 0
    /// 源码预览:原文 + 扩展名(供 A+/A- 换字号后重上色)
    private var codeText: String?
    private var codeExt: String?

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        setupUI()
        loadBook()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        let f = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
        textView.frame = f
        pdfView.frame = f
        spinner.center = view.center
        errorLabel.frame = CGRect(x: 40, y: view.bounds.midY - 40, width: view.bounds.width - 80, height: 100)
        // 横竖屏切换后宽度变化 → 用新宽度重建图文排版
        if !bookSegments.isEmpty, abs(textView.bounds.width - lastBuiltWidth) > 1 {
            showBook()
        }
    }

    private func setupUI() {
        view.backgroundColor = .white
        textView.backgroundColor = .white
        textView.textColor = .black
        // 链接用黑+下划线,与 attributedBook 里 sanitizeColors 强制链接前景色一致 → 目录不会黑/白闪
        textView.tintColor = .black
        textView.linkTextAttributes = [
            .foregroundColor: UIColor.black,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        textView.font = .systemFont(ofSize: fontSize)
        textView.isEditable = false
        textView.isSelectable = true
        textView.delegate = self
        textView.keyboardDismissMode = .onDrag
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 24, right: 16)
        view.addSubview(textView)

        pdfView.backgroundColor = .white
        pdfView.autoScales = true
        pdfView.isHidden = true
        view.addSubview(pdfView)

        spinner.tintColor = .orange
        view.addSubview(spinner)

        errorLabel.textColor = .gray
        errorLabel.font = .systemFont(ofSize: 14)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        view.addSubview(errorLabel)

        // 头部右侧:字号 A- / A+
        let minus = UIButton(type: .system)
        minus.setImage(UIImage(systemName: "textformat.size.smaller"), for: .normal)
        minus.tintColor = .black
        minus.addTarget(self, action: #selector(fontSmaller), for: .touchUpInside)
        let plus = UIButton(type: .system)
        plus.setImage(UIImage(systemName: "textformat.size.larger"), for: .normal)
        plus.tintColor = .black
        plus.addTarget(self, action: #selector(fontLarger), for: .touchUpInside)
        view.addSubview(minus)
        view.addSubview(plus)
        minus.translatesAutoresizingMaskIntoConstraints = false
        plus.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            plus.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            plus.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            plus.widthAnchor.constraint(equalToConstant: 36),
            plus.heightAnchor.constraint(equalToConstant: 36),
            minus.trailingAnchor.constraint(equalTo: plus.leadingAnchor, constant: -4),
            minus.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
            minus.widthAnchor.constraint(equalToConstant: 36),
            minus.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    @objc private func fontLarger() { applyFontSize(fontSize + 2) }
    @objc private func fontSmaller() { applyFontSize(fontSize - 2) }
    private func applyFontSize(_ size: CGFloat) {
        LogManager.action(String(describing: Self.self), "调整字号: \(Int(size))")
        fontSize = min(max(size, 12), 28)
        if !bookSegments.isEmpty {
            showBook()   // 图文排版:重建富文本
        } else if let codeText, let codeExt {
            textView.attributedText = SourceHighlighter.highlight(codeText, ext: codeExt, fontSize: fontSize)
        } else {
            textView.font = .systemFont(ofSize: fontSize)
        }
    }

    private func loadBook() {
        spinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await SourceService.shared.resolveFileURL(self.source, video: self.video)
                let lower = self.video.name.lowercased()
                if lower.hasSuffix(".pdf") {
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(self.video.name)
                    try data.write(to: tmp)
                    await MainActor.run { self.showPDF(tmp) }
                } else if lower.hasSuffix(".epub") {
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let book = try await Task.detached(priority: .userInitiated) { try Self.parseEpub(data) }.value
                    await MainActor.run {
                        self.bookSegments = book.segments
                        self.bookChapters = book.chapters
                        self.imageCache.removeAll()
                        self.showBook()
                    }
                } else if lower.hasSuffix(".pages") || lower.hasSuffix(".numbers") || lower.hasSuffix(".key") {
                    // iWork 工作文档(pages/numbers/key):zip 包内嵌 Apple 生成的预览图(preview.pdf/jpg)。
                    // 不解析 IWA 私有格式,直接显示预览图。
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let preview = await Task.detached(priority: .userInitiated) {
                        OfficeDocumentPreview.iWorkPreview(data: data)
                    }.value
                    await MainActor.run {
                        if let p = preview {
                            if p.isPDF { self.showOfficePDF(p.data, name: self.video.name) }
                            else { self.showOfficeImage(p.data) }
                        } else {
                            self.showOfficeUnsupported("无法预览此文档(未找到内嵌预览图)")
                        }
                    }
                } else if lower.hasSuffix(".docx") || lower.hasSuffix(".pptx") || lower.hasSuffix(".xlsx") {
                    // Office Open XML(docx/pptx/xlsx 是 zip+XML):后台抽取可读文本
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let ext = (self.video.name as NSString).pathExtension.lowercased()
                    let text = await Task.detached(priority: .userInitiated) {
                        OfficeDocumentPreview.ooxmlText(data: data, ext: ext)
                    }.value
                    await MainActor.run {
                        if let t = text, !t.isEmpty { self.showOfficeText(t) }
                        else { self.showOfficeUnsupported("无法解析此文档内容") }
                    }
                } else if lower.hasSuffix(".rtf") {
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let attr = await Task.detached(priority: .userInitiated) {
                        try? NSAttributedString(data: data,
                                                options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                documentAttributes: nil)
                    }.value
                    await MainActor.run {
                        if let a = attr { self.showOfficeAttributed(a) }
                        else { self.showOfficeUnsupported("无法解析 RTF 文档") }
                    }
                } else if self.video.isCodeFile {
                    // 源码/网页/配置:等宽字体 + 语法高亮(后台线程渲染,避免大文件卡主线程)
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let text = Self.decodeText(data)
                    let ext = (self.video.name as NSString).pathExtension
                    let size = self.fontSize
                    let highlighted = await Task.detached(priority: .userInitiated) {
                        SourceHighlighter.highlight(text, ext: ext, fontSize: size)
                    }.value
                    await MainActor.run { self.showCode(highlighted, raw: text, ext: ext) }
                } else {
                    let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                    let text = Self.decodeText(data)
                    await MainActor.run { self.showText(text) }
                }
            } catch {
                await MainActor.run {
                    self.spinner.stopAnimating()
                    self.errorLabel.isHidden = false
                    self.errorLabel.text = "加载失败:\n\(error.localizedDescription)"
                }
            }
        }
    }

    private func showText(_ text: String) {
        spinner.stopAnimating()
        textView.isHidden = false
        pdfView.isHidden = true
        textView.text = text
    }

    private func showCode(_ highlighted: NSAttributedString, raw: String, ext: String) {
        spinner.stopAnimating()
        textView.isHidden = false
        pdfView.isHidden = true
        codeText = raw
        codeExt = ext
        textView.attributedText = highlighted
    }

    /// epub 图文排版:把「文本/图片」顺序段落拼成富文本,图片按当前宽度缩放内嵌,
    /// 同时重建「章节/锚点 → 字符偏移」表供目录跳转。
    private func showBook() {
        spinner.stopAnimating()
        textView.isHidden = false
        pdfView.isHidden = true
        let width = max(200, textView.bounds.width - 32)   // 减去 textContainerInset 左右 16
        let book = Self.attributedBook(bookSegments, chapters: bookChapters, fontSize: fontSize,
                                       maxWidth: width, cache: &imageCache)
        textView.attributedText = book.0
        chapterRanges = book.1
        anchorOffsets = book.2
        lastBuiltWidth = textView.bounds.width
    }

    private func showPDF(_ url: URL) {
        spinner.stopAnimating()
        textView.isHidden = true
        pdfView.isHidden = false
        if let doc = PDFDocument(url: url) {
            pdfView.document = doc
        } else {
            errorLabel.isHidden = false
            errorLabel.text = "无法打开 PDF"
        }
    }

    // MARK: 办公文档预览显示

    /// iWork 预览图是 PDF → 走 PDFKit
    private func showOfficePDF(_ data: Data, name: String) {
        do {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(name)")
            try data.write(to: tmp)
            showPDF(tmp)
        } catch {
            showOfficeUnsupported("无法写入预览文件")
        }
    }

    /// iWork 预览图是 JPG → 内嵌进 textView 居中显示
    private func showOfficeImage(_ data: Data) {
        guard let img = UIImage(data: data) else { showOfficeUnsupported("无法解析预览图"); return }
        spinner.stopAnimating()
        textView.isHidden = false
        pdfView.isHidden = true
        let width = max(200, textView.bounds.width - 32)   // 减去 textContainerInset 左右 16
        let ratio = img.size.width > 0 ? img.size.height / img.size.width : 1
        let target = min(img.size.width, width)
        let attachment = NSTextAttachment()
        attachment.image = img
        attachment.bounds = CGRect(x: 0, y: 0, width: target, height: target * ratio)
        let attr = NSMutableAttributedString(attachment: attachment)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        attr.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: attr.length))
        codeText = nil
        codeExt = nil
        textView.attributedText = attr
    }

    /// OOXML 抽取的纯文本
    private func showOfficeText(_ text: String) {
        codeText = nil
        codeExt = nil
        showText(text)
    }

    /// RTF 富文本
    private func showOfficeAttributed(_ attr: NSAttributedString) {
        codeText = nil
        codeExt = nil
        spinner.stopAnimating()
        textView.isHidden = false
        pdfView.isHidden = true
        textView.attributedText = attr
    }

    private func showOfficeUnsupported(_ msg: String) {
        spinner.stopAnimating()
        textView.isHidden = true
        pdfView.isHidden = true
        errorLabel.isHidden = false
        errorLabel.text = msg
    }

    // MARK: 解码与 epub 解析

    nonisolated static func decodeText(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        if let s = String(data: data, encoding: enc) { return s }
        if let s = String(data: data, encoding: .unicode) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func parseEpub(_ data: Data) throws -> EpubBook {
        let entries = try ZipUnarchiver.entries(in: data)
        guard let containerEntry = entries.first(where: { $0.name.lowercased().hasSuffix("container.xml") }),
              let containerData = try? ZipUnarchiver.extract(data, entry: containerEntry),
              let containerXML = String(data: containerData, encoding: .utf8) else {
            throw ZipUnarchiver.ZipError.entryNotFound
        }
        guard let containerTag = Self.firstTag(containerXML, tag: "rootfile"),
              let opfPath = Self.attrValue(containerTag, name: "full-path") else {
            throw ZipUnarchiver.ZipError.entryNotFound
        }
        let baseDir = (opfPath as NSString).deletingLastPathComponent
        guard let opfEntry = entries.first(where: { $0.name == opfPath }),
              let opfData = try? ZipUnarchiver.extract(data, entry: opfEntry),
              let opfXML = String(data: opfData, encoding: .utf8) else {
            throw ZipUnarchiver.ZipError.entryNotFound
        }
        let manifest = Self.manifest(in: opfXML)
        let spine = Self.spine(in: opfXML)
        var segments: [EpubSegment] = []
        var chapters: [EpubChapter] = []
        for idref in spine {
            guard let href = manifest[idref] else { continue }
            let full = baseDir.isEmpty ? href : (baseDir + "/" + href)
            guard let entry = entries.first(where: { $0.name == full }),
                  let d = try? ZipUnarchiver.extract(data, entry: entry) else { continue }
            let html = String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
            let dir = (full as NSString).deletingLastPathComponent
            let start = segments.count
            for seg in Self.chapterSegments(html) {
                switch seg {
                case .html(let h):
                    if !h.isEmpty { segments.append(.html(h)) }
                case .imageRef(let src):
                    // 图片路径相对本章所在目录;src 可能是 URL 编码,匹配时解码兜底
                    let raw = dir.isEmpty ? src : (dir + "/" + src)
                    let imagePath = entries.first(where: { $0.name == raw })?.name
                        ?? entries.first(where: { $0.name == Self.percentDecode(raw) })?.name
                        ?? raw
                    if let imgEntry = entries.first(where: { $0.name == imagePath }),
                       let imgData = try? ZipUnarchiver.extract(data, entry: imgEntry) {
                        segments.append(.image(imgData, imagePath))
                    }
                case .image:
                    break
                }
            }
            // 仅记录有内容的章(内容为空说明是纯图/空页,无锚点可跳)
            if segments.count > start {
                chapters.append(EpubChapter(href: href,
                                            segmentRange: start..<segments.count,
                                            anchors: Self.anchorMap(in: html)))
            }
        }
        guard !segments.isEmpty else { throw ZipUnarchiver.ZipError.entryNotFound }
        return EpubBook(segments: segments, chapters: chapters)
    }

    /// 扫描一章 HTML 里的 id 锚点:返回 [锚点id → 锚点标签后紧跟的可见文本]。
    /// DTCoreText 不保留 id 属性,只能靠「锚点后的文本」在渲染结果里定位。
    nonisolated static func anchorMap(in html: String) -> [String: String] {
        let ns = html as NSString
        // 匹配 <a id="xxx"></a> 这类空锚点(epub 目录跳转最常见形式),取其后的文本
        guard let re = try? NSRegularExpression(pattern: "<a[^>]*id=\"([^\"]+)\"[^>]*>\\s*</a>\\s*", options: []) else {
            return [:]
        }
        var map: [String: String] = [:]
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let id = ns.substring(with: m.range(at: 1))
            if map[id] != nil { continue }
            let after = m.range.location + m.range.length
            var rest = ns.substring(from: after)
            // 取到下一个标签前的一小段文本(通常是标题)
            if let lt = rest.firstIndex(of: "<") {
                rest = String(rest[..<lt])
            }
            let text = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { map[id] = String(text.prefix(30)) }
        }
        return map
    }

    /// 按顺序切分一章 HTML 的「HTML 片段 / <img>」段:保留片段原有样式(交给 DTCoreText),
    /// 图片单独取出(走 zip 内嵌)。图片前的片段、图片、图片后的片段…
    nonisolated static func chapterSegments(_ html: String) -> [EpubSegment] {
        let ns = html as NSString
        guard let re = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: .caseInsensitive) else {
            return [.html(html)]
        }
        var out: [EpubSegment] = []
        var pos = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > pos {
                let chunk = ns.substring(with: NSRange(location: pos, length: m.range.location - pos))
                if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    out.append(.html(chunk))
                }
            }
            if let src = Self.attrValue(ns.substring(with: m.range), name: "src") {
                out.append(.imageRef(src))
            }
            pos = m.range.location + m.range.length
        }
        if pos < ns.length {
            let chunk = ns.substring(with: NSRange(location: pos, length: ns.length - pos))
            if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(.html(chunk))
            }
        }
        return out
    }

    nonisolated static func percentDecode(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }

    /// 把 epub 段落拼成富文本;HTML 片段交给 DTCoreText(标题/加粗/对齐/列表/颜色等样式全兼容),
    /// 图片走 zip 内嵌 NSTextAttachment(解码结果按 key 缓存,解码昂贵缩放廉价)。
    /// 返回 (富文本, 章节href→字符区间, href#锚点id→字符偏移)。
    nonisolated static func attributedBook(_ segments: [EpubSegment], chapters: [EpubChapter], fontSize: CGFloat,
                                           maxWidth: CGFloat, cache: inout [String: UIImage])
        -> (NSAttributedString, [String: NSRange], [String: Int]) {
        let result = NSMutableAttributedString()
        let defaultColor = UIColor.black
        var ranges: [String: NSRange] = [:]
        var anchors: [String: Int] = [:]
        for ch in chapters {
            let chapterStart = result.length
            for i in ch.segmentRange {
                switch segments[i] {
                case .html(let chunk):
                    if let s = Self.attributedHTML(chunk, fontSize: fontSize, defaultColor: defaultColor) {
                        result.append(s)
                        // 片段间补一个空行(标题/段落等由 DTCoreText 自带间距,这里仅分隔片段)
                        result.append(NSAttributedString(string: "\n", attributes: [.foregroundColor: defaultColor]))
                    }
                case .image(let data, let key):
                    if cache[key] == nil, let ui = UIImage(data: data) { cache[key] = ui }
                    if let ui = cache[key] {
                        let scaled = Self.scaleImage(ui, toWidth: maxWidth)
                        let attach = NSTextAttachment()
                        attach.image = scaled
                        attach.bounds = CGRect(x: 0, y: 0, width: scaled.size.width, height: scaled.size.height)
                        result.append(NSAttributedString(attachment: attach))
                        result.append(NSAttributedString(string: "\n", attributes: [.foregroundColor: defaultColor]))
                    }
                case .imageRef:
                    break   // parseEpub 已展开为 .image,不应出现
                }
            }
            let chapterEnd = result.length
            let range = NSRange(location: chapterStart, length: chapterEnd - chapterStart)
            ranges[ch.href] = range
            ranges[(ch.href as NSString).lastPathComponent] = range   // 目录常只写短文件名
            // 锚点:在该章字符区间内找锚点标签后的可见文本
            let full = result.string as NSString
            for (anchorID, needle) in ch.anchors {
                guard anchors[ch.href + "#" + anchorID] == nil else { continue }
                let searchRange = NSRange(location: chapterStart, length: chapterEnd - chapterStart)
                let hit = full.range(of: needle, options: [.caseInsensitive], range: searchRange)
                if hit.location != NSNotFound {
                    anchors[ch.href + "#" + anchorID] = hit.location
                    anchors[(ch.href as NSString).lastPathComponent + "#" + anchorID] = hit.location
                }
            }
        }
        return (result, ranges, anchors)
    }

    /// 用 DTCoreText 把一段 HTML(含内嵌 <style> 类)渲染成富文本。字号用当前默认字号灌入,
    /// 因此 A+/A- 重建时标题等相对字号(em/%)随默认字号等比缩放。
    nonisolated static func attributedHTML(_ chunk: String, fontSize: CGFloat, defaultColor: UIColor) -> NSAttributedString? {
        let doc = "<html><head><meta charset='utf-8'/></head><body>\(chunk)</body></html>"
        guard let data = doc.data(using: .utf8) else { return nil }
        let options: [AnyHashable: Any] = [
            DTUseiOS6Attributes: NSNumber(value: true),   // 用 iOS 6+ 属性键(.font/.foregroundColor/.paragraphStyle)
            DTDefaultFontSize: NSNumber(value: Double(fontSize)),
            DTDefaultTextColor: defaultColor,
        ]
        guard let builder = DTHTMLAttributedStringBuilder(html: data, options: options, documentAttributes: nil) else { return nil }
        guard let built = builder.generatedAttributedString() else { return nil }
        // 白底阅读:把近黑正文与 DTCoreText 默认给链接的深蓝 #0000EE(亮度≈黑)统一替换为默认黑,
        // 与 linkTextAttributes 的黑一致 → 目录链接不再黑/白闪;保留强调色(红/蓝等)
        let sanitized = Self.sanitizeColors(built, defaultColor: defaultColor)
        return Self.trimmingTrailingWhitespace(sanitized)
    }

    /// 把近黑(亮度 < 0.35)的前景色替换为默认色,保证白底主题下黑字统一可读(对所有 epub 通用)
    nonisolated static func sanitizeColors(_ str: NSAttributedString, defaultColor: UIColor) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: str)
        out.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: out.length), options: []) { val, range, _ in
            guard let c = val as? UIColor, Self.isNearBlack(c) else { return }
            out.addAttribute(.foregroundColor, value: defaultColor, range: range)
        }
        // 链接:DTCoreText 默认给链接深蓝 #0000EE(亮度 0.106≈黑),且 UITextView 渲染链接走
        // linkTextAttributes;显式 foregroundColor 会盖过它 → 这里强制与 linkTextAttributes 同色,
        // 目录等链接才不会在两种渲染路径间闪色
        out.enumerateAttribute(.link, in: NSRange(location: 0, length: out.length), options: []) { val, range, _ in
            guard val != nil else { return }
            out.addAttribute(.foregroundColor, value: defaultColor, range: range)
        }
        return out
    }

    nonisolated static func isNearBlack(_ c: UIColor) -> Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if c.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return 0.299 * r + 0.587 * g + 0.114 * b < 0.35
        }
        var w: CGFloat = 0, wa: CGFloat = 0
        if c.getWhite(&w, alpha: &wa) { return w < 0.35 }
        return false
    }

    /// 去掉富文本尾部的空白/换行(片段拼接用)
    nonisolated static func trimmingTrailingWhitespace(_ str: NSAttributedString) -> NSAttributedString {
        let s = str.string as NSString
        let length = s.length
        var end = length
        while end > 0 {
            let c = s.character(at: end - 1)
            if c == 10 || c == 13 || c == 32 || c == 9 { end -= 1 } else { break }
        }
        guard end < length else { return str }
        return str.attributedSubstring(from: NSRange(location: 0, length: end))
    }

    /// 等比缩放到指定宽度(小于宽度的原图保持原样)
    nonisolated static func scaleImage(_ image: UIImage, toWidth width: CGFloat) -> UIImage {
        guard image.size.width > width, image.size.width > 0 else { return image }
        let h = width * image.size.height / image.size.width
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: h), format: format)
        return renderer.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: width, height: h)) }
    }

    /// 取 XML 里第一个匹配标签的完整字符串
    nonisolated static func firstTag(_ xml: String, tag: String) -> String? {
        let pattern = "<\(tag)\\b[^>]*>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = xml as NSString
        guard let m = re.firstMatch(in: xml, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range)
    }

    /// 从一段标签字符串里取属性值(支持双/单引号)
    nonisolated static func attrValue(_ tag: String, name: String) -> String? {
        let pattern = "(?i)\(name)\\s*=\\s*[\"']([^\"']+)[\"']"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = tag as NSString
        guard let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// OPF <manifest> 的 id → href 映射
    nonisolated static func manifest(in opf: String) -> [String: String] {
        var map: [String: String] = [:]
        guard let re = try? NSRegularExpression(pattern: "<item\\b[^>]*>", options: .caseInsensitive) else { return map }
        let ns = opf as NSString
        for m in re.matches(in: opf, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            if let id = attrValue(tag, name: "id"), let href = attrValue(tag, name: "href") {
                map[id] = href
            }
        }
        return map
    }

    /// OPF <spine> 的 idref 顺序
    nonisolated static func spine(in opf: String) -> [String] {
        var order: [String] = []
        guard let re = try? NSRegularExpression(pattern: "<itemref\\b[^>]*>", options: .caseInsensitive) else { return order }
        let ns = opf as NSString
        for m in re.matches(in: opf, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            if let idref = attrValue(tag, name: "idref") { order.append(idref) }
        }
        return order
    }

}

// MARK: - epub 链接:不交给系统打开(内部相对锚点 #xxx 无法作为 URL 打开,会弹错误)
extension EbookReaderViewController: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldInteractWith url: URL,
                  in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        // 拦截目录/脚注链接:在书内跳转,不交给系统打开(避免 -50 错误)
        navigate(to: url)
        return false
    }
    func textView(_ textView: UITextView, shouldInteractWith textAttachment: NSTextAttachment,
                  in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        false
    }

    /// 解析 epub 内部链接 text00004.html[#sec006] → 滚动到对应章节/锚点
    private func navigate(to url: URL) {
        let raw = url.absoluteString
        // 形如 text00004.html#sec006 或 text00004.html
        let href: String
        let anchor: String?
        if let hash = raw.firstIndex(of: "#") {
            href = String(raw[..<hash])
            anchor = String(raw[raw.index(after: hash)...])
        } else {
            href = raw
            anchor = nil
        }
        // 归一化:相对路径 / ./ 前缀剥掉
        let clean = href.replacingOccurrences(of: "./", with: "").removingPercentEncoding ?? href
        if clean.hasPrefix("http://") || clean.hasPrefix("https://") {
            return   // 外部链接不处理
        }
        let short = (clean as NSString).lastPathComponent

        var offset: Int?
        if let a = anchor {
            offset = anchorOffsets[clean + "#" + a] ?? anchorOffsets[short + "#" + a]
        }
        if offset == nil {
            offset = chapterRanges[clean]?.location ?? chapterRanges[short]?.location
        }
        guard let target = offset, target >= 0, target < textView.attributedText.length else { return }
        textView.selectedRange = NSRange(location: target, length: 0)
        // 滚动到锚点行,并留一点上边距(比滚动到顶部更像「跳到段落」)
        let glyph = textView.layoutManager.glyphIndexForCharacter(at: target)
        let rect = textView.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                                       in: textView.textContainer)
        let y = max(0, rect.minY - textView.textContainerInset.top - 8)
        textView.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }
}

// MARK: - 图片浏览器(横向翻页 + 双击缩放)

final class ImageBrowserViewController: FileBaseViewController {
    private let images: [Movie.Video]
    private let startIndex: Int
    private var didScrollToStart = false

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .black
        cv.isPagingEnabled = true
        cv.showsHorizontalScrollIndicator = false
        cv.register(ImagePageCell.self, forCellWithReuseIdentifier: "p")
        return cv
    }()
    private let captionLabel = UILabel()

    init(source: SourceBean, video: Movie.Video, images: [Movie.Video], index: Int) {
        self.images = images.isEmpty ? [video] : images
        self.startIndex = min(max(index, 0), self.images.count - 1)
        super.init(source: source, video: video)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        collectionView.delegate = self
        collectionView.dataSource = self
        view.addSubview(collectionView)

        captionLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        captionLabel.font = .systemFont(ofSize: 13)
        captionLabel.textAlignment = .center
        captionLabel.lineBreakMode = .byTruncatingMiddle
        view.addSubview(captionLabel)
        updateCaption()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        collectionView.frame = CGRect(x: 0, y: top, width: view.bounds.width,
                                      height: view.bounds.height - top - 44)
        captionLabel.frame = CGRect(x: 0, y: collectionView.frame.maxY + 10,
                                    width: view.bounds.width, height: 24)
        if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            layout.itemSize = collectionView.frame.size
        }
        if !didScrollToStart, collectionView.bounds.width > 0 {
            didScrollToStart = true
            collectionView.scrollToItem(at: IndexPath(item: startIndex, section: 0),
                                        at: .centeredHorizontally, animated: false)
            lastPageIndex = startIndex
            updateCaption()
        }
    }

    /// 当前页索引:按 contentOffset 取整,翻页过程中稳定、与停靠页一致。
    /// 不用 indexPathsForVisibleItems(无序集合,滑动中可能返回多页导致标题错位)。
    private var currentPage: Int {
        let w = collectionView.bounds.width
        guard w > 0 else { return startIndex }
        let i = Int((collectionView.contentOffset.x + w * 0.5) / w)
        return min(max(i, 0), images.count - 1)
    }

    private var lastPageIndex = -1

    private func updateCaption() {
        let i = currentPage
        lastPageIndex = i
        let name = images.indices.contains(i) ? images[i].name : ""
        captionLabel.text = "\(i + 1) / \(images.count)  \(name)"
        // 顶部标题跟随当前文件
        setHeaderTitle(name)
    }
}

extension ImageBrowserViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { images.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "p", for: indexPath) as! ImagePageCell
        cell.loadImage(source: source, video: images[indexPath.item])
        return cell
    }

    // 拖动/回弹中按取整页更新标题与页码;越过相邻页中点即切换,与停靠行为一致
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let i = currentPage
        guard i != lastPageIndex else { return }
        updateCaption()
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { updateCaption() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { updateCaption() }
}

/// 单页图片:内部 UIScrollView 缩放 + 懒加载
final class ImagePageCell: UICollectionViewCell {
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorLabel = UILabel()
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .black
        contentView.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        tap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(tap)

        spinner.tintColor = .orange
        contentView.addSubview(spinner)

        errorLabel.textColor = .gray
        errorLabel.font = .systemFont(ofSize: 14)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        contentView.addSubview(errorLabel)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        scrollView.setZoomScale(1, animated: false)
        imageView.image = nil
        spinner.stopAnimating()
        errorLabel.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        errorLabel.frame = CGRect(x: 24, y: bounds.midY - 40, width: bounds.width - 48, height: 80)
        relayoutImage()
    }

    /// 图片就位时按视口适配尺寸铺底(缩放=1 的内容大小),再居中。
    /// 用 bounds/center 而非 frame:避免与非单位 transform 冲突。
    /// 只在图片加载完成或布局尺寸变化时调用,缩放过程中不重算尺寸。
    private func relayoutImage() {
        guard let img = imageView.image, scrollView.bounds.width > 0 else { return }
        let iv = scrollView.bounds.size
        let scale = min(iv.width / img.size.width, iv.height / img.size.height)
        imageView.bounds = CGRect(x: 0, y: 0, width: img.size.width * scale, height: img.size.height * scale)
        imageView.center = CGPoint(x: iv.width / 2, y: iv.height / 2)
    }

    /// 缩放时把图片在视口内居中:内容小于视口 → 居中;大于视口 → 贴边(可滚动查看)。
    /// 只改 origin,绝不重算尺寸——缩放中重设 frame 尺寸正是"双击后图跳到左上角"的根因。
    private func centerImage() {
        let iv = scrollView.bounds.size
        var f = imageView.frame
        f.origin.x = f.width < iv.width ? (iv.width - f.width) / 2 : 0
        f.origin.y = f.height < iv.height ? (iv.height - f.height) / 2 : 0
        imageView.frame = f
    }

    func loadImage(source: SourceBean, video: Movie.Video) {
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            do {
                let resolved = try await SourceService.shared.resolveFileURL(source, video: video)
                let data = try await NetworkManager.shared.getData(resolved.url, headers: resolved.headers)
                guard let img = UIImage(data: data) else {
                    await MainActor.run { self?.showError("无法解码图片") }
                    return
                }
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self?.spinner.stopAnimating()
                    self?.imageView.image = img
                    self?.relayoutImage()
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self?.spinner.stopAnimating()
                    self?.showError("加载失败:\n\(error.localizedDescription)")
                }
            }
        }
    }

    private func showError(_ msg: String) {
        errorLabel.text = msg
        errorLabel.isHidden = false
    }

    @objc private func doubleTapped() {
        if scrollView.zoomScale > 1 { scrollView.setZoomScale(1, animated: true) }
        else { scrollView.setZoomScale(2.5, animated: true) }
    }
}

extension ImagePageCell: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
}

// MARK: - 下载(进度 + 完成后可解压)

final class DownloadViewController: FileBaseViewController {
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let percentLabel = UILabel()
    private let sizeLabel = UILabel()
    private let speedLabel = UILabel()
    private let statusLabel = UILabel()
    private let pauseButton = UIButton(type: .system)      // 暂停 / 继续
    private let cancelButton = UIButton(type: .system)     // 取消(失败后变「返回」)
    private let actionButton = UIButton(type: .system)     // 解压(完成后主操作)
    private let shareButton = UIButton(type: .system)      // 分享
    private let redownloadButton = UIButton(type: .system) // 重新下载
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var downloadTask: URLSessionDownloadTask?
    private var downloadedURL: URL?
    private var resolvedURL: URL?
    private var resolvedHeaders: [String: String] = [:]
    private var resumeData: Data?
    private var totalBytes: Int64 = 0
    private var isFinished = false
    private var isPaused = false

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        setupUI()
        startDownload()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = contentTop
        let w = view.bounds.width
        spinner.center = CGPoint(x: w / 2, y: top + 30)
        progressView.frame = CGRect(x: 32, y: top + 84, width: w - 64, height: 6)
        percentLabel.frame = CGRect(x: 0, y: progressView.frame.maxY + 14, width: w, height: 22)
        sizeLabel.frame = CGRect(x: 32, y: percentLabel.frame.maxY + 6, width: w - 64, height: 18)
        speedLabel.frame = CGRect(x: 32, y: sizeLabel.frame.maxY + 6, width: w - 64, height: 18)
        statusLabel.frame = CGRect(x: 32, y: speedLabel.frame.maxY + 12, width: w - 64, height: 44)
        layoutButtons(rowY: statusLabel.frame.maxY + 20, width: w)
    }

    private func setupUI() {
        progressView.progressTintColor = .systemOrange
        progressView.trackTintColor = UIColor.white.withAlphaComponent(0.2)
        view.addSubview(progressView)

        percentLabel.textColor = .white
        percentLabel.font = .systemFont(ofSize: 15, weight: .medium)
        percentLabel.text = "0%"
        percentLabel.textAlignment = .center
        view.addSubview(percentLabel)

        sizeLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        sizeLabel.font = .systemFont(ofSize: 13)
        sizeLabel.textAlignment = .center
        sizeLabel.text = "已下载 0 B"
        view.addSubview(sizeLabel)

        speedLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        speedLabel.font = .systemFont(ofSize: 13)
        speedLabel.textAlignment = .center
        speedLabel.text = "速度 --"
        view.addSubview(speedLabel)

        statusLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.text = "正在准备下载…"
        view.addSubview(statusLabel)

        configureGhost(pauseButton)
        pauseButton.setTitle("暂停", for: .normal)
        pauseButton.addTarget(self, action: #selector(togglePause), for: .touchUpInside)
        view.addSubview(pauseButton)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.tintColor = .white
        cancelButton.addTarget(self, action: #selector(cancelDownload), for: .touchUpInside)
        view.addSubview(cancelButton)

        actionButton.isHidden = true
        actionButton.setTitleColor(.white, for: .normal)
        actionButton.backgroundColor = .systemOrange
        actionButton.layer.cornerRadius = 10
        actionButton.addTarget(self, action: #selector(primaryAction), for: .touchUpInside)
        view.addSubview(actionButton)

        configureGhost(shareButton)
        shareButton.setTitle("分享", for: .normal)
        shareButton.addTarget(self, action: #selector(shareDownload), for: .touchUpInside)
        shareButton.isHidden = true
        view.addSubview(shareButton)

        configureGhost(redownloadButton)
        redownloadButton.setTitle("重新下载", for: .normal)
        redownloadButton.addTarget(self, action: #selector(redownload), for: .touchUpInside)
        redownloadButton.isHidden = true
        view.addSubview(redownloadButton)

        spinner.tintColor = .orange
        view.addSubview(spinner)
    }

    private func configureGhost(_ b: UIButton) {
        b.tintColor = .white
        b.setTitleColor(.white, for: .normal)
        b.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        b.layer.borderWidth = 1
        b.layer.cornerRadius = 10
    }

    private func startDownload() {
        spinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await SourceService.shared.resolveFileURL(self.source, video: self.video)
                guard let u = URL(string: resolved.url) else { throw SourceError.parse("无效的下载地址") }
                await MainActor.run {
                    self.resolvedURL = u
                    self.resolvedHeaders = resolved.headers
                    self.spinner.stopAnimating()
                    self.beginDownload(resumeData: nil)
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run { self.failDownload(msg) }
            }
        }
    }

    private func beginDownload(resumeData: Data?) {
        guard let url = resolvedURL else { return }
        let name = video.name
        let progressCb: @Sendable (DownloadProgress) -> Void = { [weak self] p in
            Task { @MainActor in self?.updateProgress(p) }
        }
        let completionCb: @Sendable (Result<URL, NSError>) -> Void = { [weak self] r in
            Task { @MainActor in self?.handleCompletion(r) }
        }
        if let rd = resumeData {
            downloadTask = DownloadManager.shared.resume(name: name, from: url, headers: resolvedHeaders,
                                                         resumeData: rd, progress: progressCb, completion: completionCb)
        } else {
            downloadTask = DownloadManager.shared.download(name: name, from: url, headers: resolvedHeaders,
                                                           progress: progressCb, completion: completionCb)
        }
    }

    private func updateProgress(_ p: DownloadProgress) {
        guard !isFinished else { return }
        totalBytes = p.totalBytes
        progressView.setProgress(Float(p.fraction), animated: true)
        percentLabel.text = "\(Int(p.fraction * 100))%"
        sizeLabel.text = "已下载 \(Self.formatBytes(Double(p.downloadedBytes)))"
            + (p.totalBytes > 0 ? " / 共 \(Self.formatBytes(Double(p.totalBytes)))" : "")
        speedLabel.text = "速度 \(Self.formatBytes(p.bytesPerSecond))/s"
        statusLabel.text = "正在下载 \(video.name)"
    }

    private func handleCompletion(_ result: Result<URL, NSError>) {
        switch result {
        case .success(let url):
            isFinished = true
            downloadedURL = url
            resumeData = nil
            progressView.setProgress(1, animated: true)
            percentLabel.text = "100%"
            sizeLabel.text = "已下载 \(Self.formatBytes(Double(totalBytes)))"
            speedLabel.text = ""
            pauseButton.isHidden = true
            cancelButton.isHidden = true
            let lower = url.lastPathComponent.lowercased()
            if lower.hasSuffix(".zip") || lower.hasSuffix(".gz") || lower.hasSuffix(".gzip") {
                statusLabel.text = "下载完成,已保存到「下载」"
                actionButton.setTitle("解压", for: .normal)
                actionButton.isHidden = false
            } else {
                statusLabel.text = "下载完成,已保存到「下载」\n可在「文件」App 中查看"
            }
            shareButton.isHidden = false
            redownloadButton.isHidden = false
            view.setNeedsLayout()
        case .failure(let e):
            failDownload(e.localizedDescription)
        }
    }

    private func failDownload(_ message: String) {
        spinner.stopAnimating()
        statusLabel.text = "下载失败:\n\(message)"
        pauseButton.isHidden = true
        cancelButton.setTitle("返回", for: .normal)
    }

    @objc private func togglePause() {
        guard let task = downloadTask else { return }
        LogManager.action(String(describing: Self.self), "下载\(isPaused ? "继续" : "暂停")")
        if isPaused {
            // 继续:用断点数据恢复
            isPaused = false
            pauseButton.setTitle("暂停", for: .normal)
            statusLabel.text = "正在下载 \(video.name)"
            beginDownload(resumeData: resumeData)
        } else {
            isPaused = true
            pauseButton.setTitle("继续", for: .normal)
            statusLabel.text = "已暂停"
            speedLabel.text = "速度 --"
            downloadTask = nil
            DownloadManager.shared.pause(task) { [weak self] data in
                Task { @MainActor in self?.resumeData = data }
            }
        }
    }

    @objc private func cancelDownload() {
        if !isFinished { DownloadManager.shared.cancel(downloadTask) }
        navigationController?.popViewController(animated: true)
    }

    @objc private func shareDownload() {
        guard let url = downloadedURL else { return }
        LogManager.action(String(describing: Self.self), "分享下载文件: \(url.lastPathComponent)")
        let avc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        avc.popoverPresentationController?.sourceView = shareButton
        avc.popoverPresentationController?.sourceRect = shareButton.bounds
        present(avc, animated: true)
    }

    @objc private func redownload() {
        // 重新下载:复位到下载中状态,重新解析直链再下载(覆盖旧文件)
        isFinished = false
        isPaused = false
        downloadedURL = nil
        resumeData = nil
        totalBytes = 0
        actionButton.isHidden = true
        shareButton.isHidden = true
        redownloadButton.isHidden = true
        pauseButton.isHidden = false
        cancelButton.isHidden = false
        cancelButton.setTitle("取消", for: .normal)
        pauseButton.setTitle("暂停", for: .normal)
        progressView.setProgress(0, animated: false)
        percentLabel.text = "0%"
        sizeLabel.text = "已下载 0 B"
        speedLabel.text = "速度 --"
        statusLabel.text = "正在准备下载…"
        resolvedURL = nil
        startDownload()
    }

    @objc private func primaryAction() {
        guard isFinished, let downloadedURL else { return }
        let name = downloadedURL.lastPathComponent
        let lower = name.lowercased()
        actionButton.isHidden = true
        actionButton.setTitle("解压中…", for: .normal)
        let folderName = (name as NSString).deletingPathExtension
        let destDir = DownloadManager.downloadsDirectory.appendingPathComponent(folderName, isDirectory: true)
        // 解压是重 IO,放后台执行,避免卡主线程
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let data = try Data(contentsOf: downloadedURL)
                try? FileManager.default.removeItem(at: destDir)
                try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                if lower.hasSuffix(".zip") {
                    try ZipUnarchiver.unzip(data, to: destDir)
                } else {
                    let out = try ZipUnarchiver.decompressGzip(data)
                    try out.write(to: destDir)
                }
                await MainActor.run {
                    self.actionButton.isHidden = false
                    self.actionButton.setTitle("解压完成", for: .normal)
                    self.statusLabel.text = "已解压到「下载/\(folderName)/」\n可在「文件」App 中查看"
                    self.presentAlert("解压完成", "已解压到:\n下载/\(folderName)/")
                }
            } catch {
                let msg = error.localizedDescription
                await MainActor.run {
                    self.actionButton.isHidden = false
                    self.actionButton.setTitle("重试解压", for: .normal)
                    self.statusLabel.text = "解压失败:\n\(msg)"
                }
            }
        }
    }

    private func layoutButtons(rowY: CGFloat, width: CGFloat) {
        let gap: CGFloat = 20
        let visible = [pauseButton, cancelButton].filter { !$0.isHidden }
        if !visible.isEmpty {
            let bw: CGFloat = 130
            let total = CGFloat(visible.count) * bw + CGFloat(visible.count - 1) * gap
            var x = (width - total) / 2
            for b in visible {
                b.frame = CGRect(x: x, y: rowY, width: bw, height: 46)
                x += bw + gap
            }
        }
        let visible2 = [actionButton, shareButton, redownloadButton].filter { !$0.isHidden }
        guard !visible2.isEmpty else { return }
        let bw2: CGFloat = 112
        let gap2: CGFloat = 14
        let total2 = CGFloat(visible2.count) * bw2 + CGFloat(visible2.count - 1) * gap2
        var x = (width - total2) / 2
        let y = rowY + 56
        for b in visible2 {
            b.frame = CGRect(x: x, y: y, width: bw2, height: 46)
            x += bw2 + gap2
        }
    }

    private func presentAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    nonisolated static func formatBytes(_ n: Double) -> String {
        if n < 1024 { return String(format: "%.0f B", n) }
        if n < 1024 * 1024 { return String(format: "%.1f KB", n / 1024) }
        if n < 1024 * 1024 * 1024 { return String(format: "%.1f MB", n / (1024 * 1024)) }
        return String(format: "%.2f GB", n / (1024 * 1024 * 1024))
    }
}
