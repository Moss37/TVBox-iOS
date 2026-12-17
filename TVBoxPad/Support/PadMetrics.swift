import UIKit

/// iPad 专属布局常量与网格计算。
///
/// 手机端那套布局常量(搜索 6 列、收藏 4 列、剧集 4 列、目录行高 58、
/// 直播面板 400 / 320 / 155 / 130)是按 390–932pt 的手机屏调出来的。
/// iPad 全屏横屏是 1194–1366pt,直接沿用会得到过大的海报卡、过宽的剧集按钮和过窄的直播面板。
///
/// 共享文件(`TVBox/`、`TVBoxShared/`)里需要 iPad 尺寸的地方一律写成:
///
/// ```swift
/// #if TVBOX_PAD
///     ... PadMetrics ...
/// #else
///     ... 手机原值 ...
/// #endif
/// ```
///
/// `TVBOX_PAD` 只在 `project.yml` 的 TVBoxPad target 的
/// `SWIFT_ACTIVE_COMPILATION_CONDITIONS` 里定义,所以手机 target 编译时这些分支
/// 根本不参与编译 —— 手机行为零改动,符合「不修改 TVBox target 行为」的范围铁律。
enum PadMetrics {

    // MARK: - 网格

    /// 海报网格(首页 / 搜索)的目标卡片宽度
    static let posterTargetWidth: CGFloat = 180
    /// 收藏网格目标卡片宽度(收藏卡比首页卡矮,可略窄)
    static let favoriteTargetWidth: CGFloat = 168
    /// 剧集按钮目标宽度。
    /// 注:详情页剧集网格已改用 `DetailSpec.episodeColumns(availableWidth:)`(四端同一套分档规则),
    /// 这里保留给其它可能按目标宽算列数的场景。
    static let episodeTargetWidth: CGFloat = 92

    /// 列数 = round((可用宽 + 间距) / (目标宽 + 间距)),夹在 [minColumns, maxColumns] 内。
    static func columns(availableWidth: CGFloat,
                        spacing: CGFloat,
                        targetWidth: CGFloat,
                        minColumns: Int,
                        maxColumns: Int) -> Int {
        guard availableWidth > 0, targetWidth > 0, maxColumns >= minColumns else { return minColumns }
        let raw = ((availableWidth + spacing) / (targetWidth + spacing)).rounded()
        guard raw.isFinite else { return minColumns }
        return min(maxColumns, max(minColumns, Int(raw)))
    }

    /// 先按目标宽定列数,再把余量均分回每列,保证行首行尾贴齐 sectionInset。
    static func grid(availableWidth: CGFloat,
                     spacing: CGFloat,
                     targetWidth: CGFloat,
                     minColumns: Int,
                     maxColumns: Int) -> (columns: Int, itemWidth: CGFloat) {
        let cols = columns(availableWidth: availableWidth, spacing: spacing,
                           targetWidth: targetWidth, minColumns: minColumns, maxColumns: maxColumns)
        let n = CGFloat(cols)
        return (cols, max(1, (availableWidth - (n - 1) * spacing) / n))
    }

    // MARK: - 目录 / 文件列表(CategoryListViewController)

    static let directoryRowHeight: CGFloat = 66
    static let directoryIconSize: CGFloat = 30
    static let directoryTitleFontSize: CGFloat = 17
    static let directoryMetaFontSize: CGFloat = 13

    // MARK: - 直播双面板(LiveViewController)

    /// 左面板(分类 + 频道)。手机是 `min(400, w * 0.88)`,iPad 上按宽度的 42% 取,下限保留 400。
    static func liveLeftPanelWidth(viewWidth w: CGFloat) -> CGFloat {
        min(560, max(400, w * 0.42))
    }
    /// 左面板内「分类」列宽。手机固定 130。
    static func liveGroupWidth(leftPanelWidth lw: CGFloat) -> CGFloat {
        max(130, min(200, lw * 0.34))
    }
    /// 右面板(取值 + 设置组)。手机是 `min(320, w * 0.6)`。
    static func liveRightPanelWidth(viewWidth w: CGFloat) -> CGFloat {
        min(470, max(320, w * 0.34))
    }
    /// 右面板内「取值」列宽(左列)。手机固定 155。
    static func liveSettingItemWidth(rightPanelWidth rw: CGFloat) -> CGFloat {
        max(155, min(235, rw * 0.48))
    }

    static let livePanelTitleHeight: CGFloat = 40
    static let livePanelRowHeight: CGFloat = 46
    static let livePanelTitleFontSize: CGFloat = 14
    static let livePanelCellFontSize: CGFloat = 15
}
