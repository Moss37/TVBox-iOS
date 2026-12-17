import Foundation
import CoreGraphics

/// 详情页「横版」规格 —— iOS / iPad / tvOS / macOS 四端共用的配色、文案与排版规则。
///
/// 版式对齐安卓 TVBox 的 `res/layout/activity_detail.xml` + `DetailActivity`:
/// 上半部分左边是 16:9 内嵌播放器、右边是信息栏(标题 / 来源年份地区类型 / 演员 / 导演 /
/// 播放地址 / 内容简介)+ 一行四个彩色胶囊按钮;下半部分依次是 flag 标签条、
/// 剧集分组胶囊条、剧集网格。
///
/// 放在 TVBoxCore 而不是 TVBoxShared:TVBoxShared 只被两个 iOS target 引用,
/// Mac(TVBoxMac)和 tvOS(TVBoxTV)看不到它,只有 TVBoxCore 是四端都编译的那一层。
enum DetailSpec {

    // MARK: - 一行四个彩色按钮

    /// 色值直接取安卓 `res/drawable/button_detail_*.xml`,四端统一,**不跟各端主题色走**
    /// (用户明确要「照图上的四色」)。
    static let playColorHex = "FF5F00"        // 全屏 / 立即播放
    static let quickSearchColorHex = "1890FF" // 快速搜索
    static let sortColorHex = "90CA09"        // 倒序 / 正序
    static let collectColorHex = "FF0057"     // 加入收藏 / 取消收藏

    static let fullscreenTitle = "全屏"
    static let playTitle = "立即播放"
    static let quickSearchTitle = "快速搜索"
    static let collectAddTitle = "加入收藏"
    static let collectRemoveTitle = "取消收藏"

    /// 主按钮:有内嵌播放器的端(iOS/iPad/macOS)显示「全屏」——安卓 `tvPlay` 在预览播放器
    /// 显示时也是改成「全屏」;tvOS 没有内嵌播放器,那里显示「立即播放」。
    static func primaryTitle(hasInlinePlayer: Bool) -> String {
        hasInlinePlayer ? fullscreenTitle : playTitle
    }
    /// 排序按钮的标题跟着当前状态翻:正序时显示「倒序」(点了才变倒序)。
    static func sortTitle(reversed: Bool) -> String { reversed ? "正序" : "倒序" }
    static func collectTitle(collected: Bool) -> String {
        collected ? collectRemoveTitle : collectAddTitle
    }

    // MARK: - 信息字段

    static let sourceLabel = "来源"
    static let yearLabel = "年份"
    static let areaLabel = "地区"
    static let typeLabel = "类型"
    static let actorLabel = "演员"
    static let directorLabel = "导演"
    static let playUrlLabel = "播放地址"
    static let desLabel = "内容简介"

    /// 组一行「来源： 玩偶哥哥」。安卓 `setTextShow` 用全角冒号,值为空时整行不显示 —— 这里返回 nil。
    static func field(_ label: String, _ value: String?) -> (label: String, value: String)? {
        let v = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return nil }
        return (label + "：", v)
    }

    /// 标题下面那一行拼在一起的字段(来源 / 年份 / 地区 / 类型),
    /// 对齐安卓把 tvSite/tvYear/tvArea/tvType 塞进同一个横向 LinearLayout 的做法。
    static func headline(source: String?, year: String?,
                        area: String?, type: String?) -> [(label: String, value: String)] {
        [field(sourceLabel, source), field(yearLabel, year),
         field(areaLabel, area), field(typeLabel, type)].compactMap { $0 }
    }

    // MARK: - 选中态配色

    /// flag 标签选中时下面那条横线(安卓 `shape_source_flag_line`)。
    static let flagUnderlineHex = "1890FF"
    /// 剧集选中**只变文字颜色、不换底色**(安卓 `SeriesAdapter` 用 color_02F8E1)。
    static let episodeSelectedHex = "02F8E1"
    /// 胶囊与剧集格子的底色:安卓 `color_6C3D3D3D` = #3D3D3D 叠 42% 透明度。
    static let chipHex = "3D3D3D"
    static let chipAlpha: CGFloat = 0.42

    // MARK: - 横版阈值

    /// 容器宽度到这个数才走「左播放器 + 右信息栏」;更窄(手机竖屏)回退成竖版堆叠。
    static let wideMinWidth: CGFloat = 700
    static func isWide(_ width: CGFloat) -> Bool { width >= wideMinWidth }

    /// 横版时播放器占的宽度比例(安卓是 470/1280 ≈ 0.37,这里留点余量给右边信息栏)。
    static let playerWidthRatio: CGFloat = 0.4
    static let playerMinWidth: CGFloat = 300
    static let playerMaxWidth: CGFloat = 720
    static func playerWidth(containerWidth: CGFloat) -> CGFloat {
        let w = containerWidth * playerWidthRatio
        return min(max(w, min(playerMinWidth, containerWidth)), playerMaxWidth)
    }

    // MARK: - 剧集网格

    /// 剧集网格列数。剧集名常常是「[5.04GB] 01.mp4」这种长文件名,格子要够宽,
    /// 所以按容器宽度分档而不是按固定格子宽度硬算(老实现在 iPad 上算出十几列,名字全被截断)。
    static func episodeColumns(availableWidth: CGFloat) -> Int {
        if availableWidth >= 1400 { return 8 }
        if availableWidth >= 860 { return 6 }
        if availableWidth >= 560 { return 5 }
        if availableWidth >= 300 { return 4 }
        return 3
    }

    // MARK: - 剧集分组

    /// 分组容量对齐安卓 `setSeriesGroupOptions()`:列数正好 3 或 6 时一组 30、其它 20;
    /// 100 < 总数 ≤ 400 → 60;> 400 → 120。**不是固定 50**(iOS 老实现写死 50,这里改过来)。
    static func groupSize(count: Int, columns: Int) -> Int {
        var g = (columns == 3 || columns == 6) ? 30 : 20
        if count > 100 && count <= 400 { g = 60 }
        if count > 400 { g = 120 }
        return g
    }

    /// 总数没超过一组容量就不显示分组条(安卓是 `listSize > GroupCount` 才 VISIBLE)。
    static func shouldShowGroups(count: Int, groupSize: Int) -> Bool {
        count > groupSize
    }

    /// 分组标签,如 `1 - 30`。倒序时标号从大到小(`48 - 19`、`18 - 1`),
    /// 和安卓把区间两端换算成倒序后序号的写法一致。
    static func groupTitles(count: Int, groupSize: Int, reversed: Bool) -> [String] {
        guard count > 0, groupSize > 0 else { return [] }
        var out: [String] = []
        var start = 0
        while start < count {
            let end = min(start + groupSize, count)
            out.append(reversed ? "\(count - start) - \(count - end + 1)"
                                : "\(start + 1) - \(end)")
            start = end
        }
        return out
    }

    // MARK: - 快速搜索

    static let quickSearchSearching = "正在跨源搜索…"
    static let quickSearchEmpty = "其它源没有找到同名影片"
    /// 结果行右边那段说明,如「玩偶哥哥 · 2019」。
    static func quickSearchNote(source: String, note: String) -> String {
        [source, note].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    static func quickSearchCountText(keyword: String, count: Int, finished: Bool) -> String {
        if count == 0 { return finished ? quickSearchEmpty : quickSearchSearching }
        return "「\(keyword)」 · \(count) 个结果" + (finished ? "" : " · 搜索中…")
    }
}
