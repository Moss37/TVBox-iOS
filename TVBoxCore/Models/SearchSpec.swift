import Foundation

/// 搜索页三栏布局(左:控件 + 字母键盘 / 中:热门搜索 / 右:历史或结果)四端共用的常量与偏好。
///
/// 放在 TVBoxCore 而不是 TVBoxShared:TVBoxShared 只被两个 iOS target 引用,
/// Mac(TVBoxMac)和 tvOS(TVBoxTV)看不到它,只有 TVBoxCore 是四端都编译的那一层。
enum SearchSpec {

    // MARK: - 屏上键盘

    /// 键位:A–Z 26 个 + 0–9 10 个 = 36,按 6 列排 6 行(对齐安卓 SearchActivity 的字母网格)。
    static let keys: [String] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map { String($0) }
    static let keyColumns = 6

    // MARK: - 指定搜索源(多选,默认全选)

    /// v1 的「单源锁定」偏好,只留着做一次性迁移,迁完即删。
    private static let legacyLockedSourcePref = "search_locked_source"
    /// 已勾选的源 key 列表。**这个键不存在 = 全选**(对齐安卓 `SearchHelper.getSourcesForSearch()`
    /// 没存过就回落 `getSources()` 的行为),这样配置里以后新增的源也会自动被搜到。
    private static let selectedSourcesPref = "search_selected_sources"

    /// 弹窗标题与两个批量按钮的文案(对齐安卓 `dialog_checkbox_search.xml`),四端共用一份。
    static let sourcePickerTitle = "指定搜索源"
    static let selectAllTitle = "全选"
    static let selectNoneTitle = "全不选"
    /// 一个源都没勾时点搜索的提示(安卓那边是 Toast「没有指定搜索源」)。
    static let noSourceSelectedMessage = "还没有勾选任何搜索源。打开「指定搜索源」点「全选」即可恢复搜全部源。"

    /// 存量勾选;`nil` = 没存过 = 全选(默认)。
    static func storedSelection() -> Set<String>? {
        migrateLegacyLockedSourceIfNeeded()
        guard let list = UserDefaults.standard.array(forKey: selectedSourcesPref) as? [String] else { return nil }
        return Set(list)
    }

    /// 写回勾选结果并归一化:勾满全部候选时删掉偏好(回到「全选」语义)。返回归一化后的状态。
    @discardableResult
    static func saveSelection(_ keys: Set<String>, available: [String]) -> Set<String>? {
        let all = Set(available)
        let picked = keys.intersection(all)
        if picked.count == all.count {
            UserDefaults.standard.removeObject(forKey: selectedSourcesPref)
            return nil
        }
        UserDefaults.standard.set(picked.sorted(), forKey: selectedSourcesPref)
        return picked
    }

    /// 拿当前候选校准存量勾选:剔掉配置里已经没有的 key。剔完为空(换了配置/多仓,原来那些 key
    /// 一个都对不上)或勾满全部 → 都归一成「全选」,免得用户一直搜不出东西还看不出原因。
    /// 归一结果会写回偏好;`available` 为空(候选还没加载出来)时原样返回、不动偏好。
    @discardableResult
    static func reconcileSelection(_ keys: Set<String>?, available: [String]) -> Set<String>? {
        guard !available.isEmpty else { return keys }
        guard let keys else { return nil }
        let picked = keys.intersection(available)
        if picked.isEmpty || picked.count == available.count {
            UserDefaults.standard.removeObject(forKey: selectedSourcesPref)
            return nil
        }
        if picked != keys { UserDefaults.standard.set(picked.sorted(), forKey: selectedSourcesPref) }
        return picked
    }

    /// 是否等于「全选」:按钮不高亮、白名单给 nil 的那个状态。
    static func isAllSelected(_ keys: Set<String>?, available: [String]) -> Bool {
        guard let keys else { return true }
        guard !available.isEmpty else { return keys.isEmpty }
        return available.allSatisfy { keys.contains($0) }
    }

    /// 传给 `SourceService.searchAllStream(sourceKeys:)` 的白名单;`nil` = 不过滤(搜全部可搜源)。
    /// 空集合必须在调用前拦下(见 `noSourceSelectedMessage`):searchAllStream 把空数组也当「不过滤」。
    static func whitelist(_ keys: Set<String>?) -> [String]? {
        guard let keys, !keys.isEmpty else { return nil }
        return keys.sorted()
    }

    /// 「指定搜索源」按钮标题:全选 →「指定搜索源」;只勾一个 →「源:名字」;多选 →「源:3/12」。
    static func sourceButtonTitle(_ keys: Set<String>?, available: [String],
                                  name: (String) -> String) -> String {
        guard let keys, !isAllSelected(keys, available: available) else { return sourcePickerTitle }
        let picked = available.filter { keys.contains($0) }
        if picked.isEmpty { return "源:未勾选" }
        if picked.count == 1 { return "源:\(name(picked[0]))" }
        return "源:\(picked.count)/\(available.count)"
    }

    /// 勾选网格列数:安卓是 `floor(n/10)` 夹在 1…3(源少时只剩一列),这里默认多列铺开,
    /// 上限由各端按容器宽度算出的 `maxColumns` 兜住。
    static func sourceColumns(count: Int, maxColumns: Int) -> Int {
        max(1, min(max(1, maxColumns), max(1, count)))
    }

    /// 勾选进度文案,如「已勾选 3 / 12」。
    static func sourceCountText(_ keys: Set<String>?, available: [String]) -> String {
        let picked: Int
        if let keys { picked = available.filter { keys.contains($0) }.count } else { picked = available.count }
        return picked == 0 ? "已勾选 0 / \(available.count)(不会搜索任何源)"
                           : "已勾选 \(picked) / \(available.count)"
    }

    /// v1 只能锁一个源。迁移:锁过的那个源 → 只勾它;然后删掉旧键。
    private static func migrateLegacyLockedSourceIfNeeded() {
        let ud = UserDefaults.standard
        let legacy = (ud.string(forKey: legacyLockedSourcePref) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !legacy.isEmpty else { return }
        if ud.array(forKey: selectedSourcesPref) == nil { ud.set([legacy], forKey: selectedSourcesPref) }
        ud.removeObject(forKey: legacyLockedSourcePref)
    }

    // MARK: - 结果区形态

    /// 结果区是否走「文字列表」(源名 + 片名 + 备注 一行一条)。
    /// 复用安卓的 `HawkConfig.SEARCH_VIEW`:0=文字列表(未设置时的默认值)、1=缩略图海报网格。
    static var isTextResultMode: Bool {
        UserDefaults.standard.integer(forKey: HawkConfig.SEARCH_VIEW) == 0
    }

    /// 文字结果行的三段之间的间隔(安卓那边是两个空格的视觉宽度)。
    static let resultSeparator = "  "

    /// 拼一条文字结果行:源名、片名、备注内联排在同一行、整体左对齐、尾部截断
    /// (对齐安卓 `item_search_lite.xml`,不是按比例分栏)。
    /// 返回整串 + 三段各自的 `NSRange`,各端拿去给不同段落上不同颜色/字重。
    /// 空段不会留下多余空格。
    static func resultLine(source: String, name: String, note: String)
        -> (text: String, sourceRange: NSRange, nameRange: NSRange, noteRange: NSRange) {
        var text = ""
        var ranges: [NSRange] = []
        for part in [source, name, note] {
            let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { ranges.append(NSRange(location: 0, length: 0)); continue }
            if !text.isEmpty { text += resultSeparator }
            // NSRange 按 UTF-16 计,和 NSAttributedString 一致(片名里可能有 emoji)
            ranges.append(NSRange(location: (text as NSString).length, length: (p as NSString).length))
            text += p
        }
        return (text, ranges[0], ranges[1], ranges[2])
    }

    // MARK: - 输入框

    /// 与安卓 `SearchActivity` 的输入框提示语一致。
    static let fieldPlaceholder = "请输入要搜索的内容"

    // MARK: - 搜索历史

    /// 四端同一个 key(Mac 曾用 `mac_search_history`,已在 Mac 侧做过迁移)。
    static let historyKey = "search_history"
    static let historyLimit = 20

    static var history: [String] { UserDefaults.standard.stringArray(forKey: historyKey) ?? [] }

    /// 记一条历史:去重后插到最前,超出上限截断。返回写入后的完整列表,省得调用方再读一次。
    @discardableResult
    static func addHistory(_ keyword: String) -> [String] {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return history }
        var list = history.filter { $0 != kw }
        list.insert(kw, at: 0)
        if list.count > historyLimit { list = Array(list.prefix(historyLimit)) }
        UserDefaults.standard.set(list, forKey: historyKey)
        return list
    }

    static func clearHistory() {
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    // MARK: - 远程搜索

    /// 「远程搜索」在安卓上依赖盒子内置的 HTTP 服务(手机浏览器打开网页遥控电视输入关键词)。
    /// 苹果四端都没有内置 HTTP 服务,按钮保留位置但只给说明,文案四端共用一份。
    static let remoteSearchTitle = "远程搜索"
    static let remoteSearchMessage = """
    电视盒子的「远程搜索」是在设备上开一个局域网网页,\
    手机打开后输入关键词、由设备执行搜索的玩法。本端未内置 HTTP 服务,暂未接入,\
    请直接用左侧输入框或字母键盘搜索。
    """
}
