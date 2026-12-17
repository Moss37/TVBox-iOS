import AppKit

// MARK: - NSColor Hex

extension NSColor {
    /// 对齐 iOS `UIColor(hex:)`:支持 6 位 RRGGBB 与 8 位 AARRGGBB。
    /// 8 位格式前两位是 alpha(与 Android `0x99000000` 一致,用于半透明黑条)。
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        guard Scanner(string: s).scanHexInt64(&value) else {
            self.init(red: 1, green: 0, blue: 0, alpha: 1) // 解析失败亮红便于发现
            return
        }
        let r, g, b, a: CGFloat
        switch s.count {
        case 8: // AARRGGBB
            a = CGFloat((value >> 24) & 0xFF) / 255
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
        default: // 6 位 RRGGBB
            a = 1
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }
}
