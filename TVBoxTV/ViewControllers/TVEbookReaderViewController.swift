import UIKit
import PDFKit

/// tvOS 电子书/源码/办公文档阅读器 —— 对齐 iOS `EbookReaderViewController`:
/// txt(GBK/UTF-8 解码)/ epub(内部 zip + OPF 解析,图文排版)/ pdf(PDFKit)。
/// 源码/网页/配置走等宽 + 语法高亮;iWork 预览图与 docx/pptx/xlsx 文本抽取同样支持。
/// tvOS 适配:无 DTCoreText pod,epub 的 HTML 片段降级为「去标签 + 实体解码」的纯文本
/// (保留图片内嵌),目录/锚点跳转逻辑不变;字号 A-/A+ 按钮可聚焦。
final class TVEbookReaderViewController: TVFileBaseViewController {
    /// 阅读器是白底黑字主题,头部返回键/标题也用黑
    override var headerForeground: UIColor { .black }
    override var backButtonFill: UIColor { UIColor.black.withAlphaComponent(0.12) }

    private let textView = UITextView()
    private let pdfView = PDFView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorLabel = UILabel()
    private var fontSize: CGFloat = 19

    /// epub 章节解析出的顺序内容
    enum EpubSegment {
        case html(String)          // 含样式的 HTML 片段(已剔除 <img>,tvOS 降级为纯文本)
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

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [textView] }

    private func setupUI() {
        view.backgroundColor = .white
        textView.backgroundColor = .white
        textView.textColor = .black
        textView.tintColor = .black
        textView.font = .systemFont(ofSize: fontSize)
        // tvOS 无 isEditable(文本视图恒为只读);isSelectable 保持可聚焦/可滚
        textView.isSelectable = true
        textView.delegate = self
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 24, bottom: 24, right: 24)
        view.addSubview(textView)

        pdfView.backgroundColor = .white
        pdfView.autoScales = true
        pdfView.isHidden = true
        view.addSubview(pdfView)

        spinner.tintColor = .orange
        view.addSubview(spinner)

        errorLabel.textColor = .gray
        errorLabel.font = .systemFont(ofSize: 15)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        view.addSubview(errorLabel)

        // 头部右侧:字号 A- / A+(可聚焦,白底黑字)
        let minus = UIButton(type: .system)
        minus.setImage(UIImage(systemName: "textformat.size.smaller"), for: .normal)
        minus.tintColor = .black
        minus.addTarget(self, action: #selector(fontSmaller), for: .primaryActionTriggered)
        let plus = UIButton(type: .system)
        plus.setImage(UIImage(systemName: "textformat.size.larger"), for: .normal)
        plus.tintColor = .black
        plus.addTarget(self, action: #selector(fontLarger), for: .primaryActionTriggered)
        view.addSubview(minus)
        view.addSubview(plus)
        minus.translatesAutoresizingMaskIntoConstraints = false
        plus.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            plus.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            plus.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
            plus.widthAnchor.constraint(equalToConstant: 52),
            plus.heightAnchor.constraint(equalToConstant: 52),
            minus.trailingAnchor.constraint(equalTo: plus.leadingAnchor, constant: -8),
            minus.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
            minus.widthAnchor.constraint(equalToConstant: 52),
            minus.heightAnchor.constraint(equalToConstant: 52),
        ])
    }

    @objc private func fontLarger() { applyFontSize(fontSize + 2) }
    @objc private func fontSmaller() { applyFontSize(fontSize - 2) }
    private func applyFontSize(_ size: CGFloat) {
        LogManager.action(String(describing: Self.self), "调整字号: \(Int(size))")
        fontSize = min(max(size, 14), 30)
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
        let width = max(200, textView.bounds.width - 48)   // 减去 textContainerInset 左右 24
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
        let width = max(200, textView.bounds.width - 48)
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

    static func decodeText(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        if let s = String(data: data, encoding: enc) { return s }
        if let s = String(data: data, encoding: .unicode) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    static func parseEpub(_ data: Data) throws -> EpubBook {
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
    static func anchorMap(in html: String) -> [String: String] {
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

    /// 按顺序切分一章 HTML 的「HTML 片段 / <img>」段:图片单独取出(走 zip 内嵌)。
    static func chapterSegments(_ html: String) -> [EpubSegment] {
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

    static func percentDecode(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }

    /// 把 epub 段落拼成富文本;HTML 片段降级为去标签纯文本(tvOS 无 DTCoreText),
    /// 图片走 zip 内嵌 NSTextAttachment(解码结果按 key 缓存)。
    /// 返回 (富文本, 章节href→字符区间, href#锚点id→字符偏移)。
    static func attributedBook(_ segments: [EpubSegment], chapters: [EpubChapter], fontSize: CGFloat,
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
                    if let s = Self.htmlChunkToAttributed(chunk, fontSize: fontSize, defaultColor: defaultColor) {
                        result.append(s)
                        // 片段间补一个空行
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

    /// 去标签 + 实体解码的 HTML → 富文本(tvOS 替代 DTCoreText;块级元素换行,图片已单独取出)
    static func htmlChunkToAttributed(_ chunk: String, fontSize: CGFloat, defaultColor: UIColor) -> NSAttributedString? {
        let text = Self.htmlToPlainText(chunk).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 5
        return NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize),
            .foregroundColor: defaultColor,
            .paragraphStyle: para,
        ])
    }

    /// HTML → 纯文本:块级元素 → 换行,剥标签,解码常见实体,压缩连续空行。
    static func htmlToPlainText(_ html: String) -> String {
        var s = html
        // 块级元素(含自闭合/带属性)先替换为换行,保留段落结构
        s = s.replacingOccurrences(
            of: "<\\s*/?\\s*(?:p|div|h[1-6]|li|tr|br|table|blockquote)[^>]*>",
            with: "\n", options: .regularExpression)
        // 剥掉剩余标签
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        // 常见实体解码
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&amp;": "&",
                        "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&ndash;": "–", "&mdash;": "—"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        // 压缩连续换行
        while s.contains("\n\n\n") { s = s.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return s
    }

    /// 等比缩放到指定宽度(小于宽度的原图保持原样)
    static func scaleImage(_ image: UIImage, toWidth width: CGFloat) -> UIImage {
        guard image.size.width > width, image.size.width > 0 else { return image }
        let h = width * image.size.height / image.size.width
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: h), format: format)
        return renderer.image { _ in image.draw(in: CGRect(x: 0, y: 0, width: width, height: h)) }
    }

    /// 取 XML 里第一个匹配标签的完整字符串
    static func firstTag(_ xml: String, tag: String) -> String? {
        let pattern = "<\(tag)\\b[^>]*>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = xml as NSString
        guard let m = re.firstMatch(in: xml, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range)
    }

    /// 从一段标签字符串里取属性值(支持双/单引号)
    static func attrValue(_ tag: String, name: String) -> String? {
        let pattern = "(?i)\(name)\\s*=\\s*[\"']([^\"']+)[\"']"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = tag as NSString
        guard let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// OPF <manifest> 的 id → href 映射
    static func manifest(in opf: String) -> [String: String] {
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
    static func spine(in opf: String) -> [String] {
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

extension TVEbookReaderViewController: UITextViewDelegate {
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
