import AppKit

/// 安卓 TVBoxOS 风分类文字标签(对齐首页截图):纯文字、透明背景、无胶囊、无下划线,
/// 选中 = 白色粗体,未选中 = 半透明白字(0.6)。放入横向滚动 NSStackView,自带左右内边距。
final class CategoryPillButton: NSButton {
    var isSelected: Bool = false {
        didSet { updateStyle() }
    }

    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        font = .systemFont(ofSize: 15, weight: .regular)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateStyle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping   // 宽度再被算窄也只截断,绝不逐字换行竖排
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: isSelected ? .bold : .regular),
                .foregroundColor: isSelected ? NSColor.white : NSColor.white.withAlphaComponent(0.6),
                .paragraphStyle: paragraph,
            ])
        cell?.lineBreakMode = .byClipping
        lineBreakMode = .byClipping
        let size = attributedTitle.size()
        setFrameSize(NSSize(width: size.width + 24, height: 32))
    }
}
