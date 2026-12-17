import Foundation

// MARK: - HawkConfig

struct HawkConfig {
    static let API_URL = "api_url"
    static let LIVE_API_URL = "live_api_url"
    /// 直播源选择所绑定的点播配置(normalizeUrl 后):切配置后原记住的直播源失效,回落当前配置 lives 第一条。
    static let LIVE_API_URL_FOR = "live_api_url_for"
    static let HOME_API = "home_api"
    static let PLAY_TYPE = "play_type"
    static let PLAY_TYPE_VOD = "play_type_vod"
    static let PLAY_TYPE_LIVE = "play_type_live"
    /// 直播页记住的上次频道名(进入直播页恢复播放,对齐安卓 Hawk LIVE_CHANNEL)。
    static let LIVE_CHANNEL = "live_channel"
    /// 直播画面比例索引(0 默认/1 16:9/2 4:3/3 填充/4 原始/5 裁剪;对齐安卓 LivePlayerManager sc)。
    static let LIVE_SCALE = "live_scale"
    /// 直播连接超时秒数(对齐安卓 LIVE_CONNECT_TIMEOUT;默认 10)。
    static let LIVE_CONNECT_TIMEOUT = "live_connect_timeout"
    /// 换台反转:↑/↓ 方向互换。
    static let LIVE_CHANNEL_REVERSE = "live_channel_reverse"
    /// 跨选分类:换台越过分组边界时跳下一/上一分类(对齐安卓 LIVE_CROSS_GROUP)。
    static let LIVE_CROSS_GROUP = "live_cross_group"
    /// 直播悬浮信息开关:左上角分辨率 / 左下角FPS / 右上角时间 / 右下角网速(对齐安卓 LIVE_SHOW_TIME / LIVE_SHOW_NET_SPEED)。
    static let LIVE_SHOW_RESOLUTION = "live_show_resolution"
    static let LIVE_SHOW_FPS = "live_show_fps"
    static let LIVE_SHOW_TIME = "live_show_time"
    static let LIVE_SHOW_NET_SPEED = "live_show_net_speed"
    static let PLAY_DECODE_MODE = "play_decode_mode"
    static let PLAY_VLC_BUFFER_MODE = "play_vlc_buffer_mode"
    static let PLAY_TIME_STEP = "play_time_step"
    static let DOH_URL = "doh_url"
    static let SEARCH_VIEW = "search_view"
    /// 全源搜索最大并发数（0 表示自动：内置虚拟机默认 10、远程代理默认 16；自定义支持 1...32）
    static let SEARCH_CONCURRENCY = "search_concurrency"
    static let HOME_REC = "home_rec"
    static let SPIDER_PROXY_URL = "spider_proxy_url"
    /// 默认 Spider 代理地址(Route A:Mac 上网关 8090,LAN IP)。
    /// 改部署时只需改这一处;模拟器与局域网内真机共用。
    static let SPIDER_PROXY_DEFAULT = "http://192.168.1.19:8090"
    /// Spider 代理模式: "remote" (外部代理) / "embedded_vm" (内置 Android 虚拟机)
    static let SPIDER_PROXY_MODE = "spider_proxy_mode"
    /// 内置 Android 虚拟机无头镜像下载地址（官方 lineage24 Release 或自定义 system.img）
    static let SPIDER_VM_IMAGE_URL = "spider_vm_image_url"
    static let SPIDER_VM_IMAGE_DEFAULT = "https://github.com/imxieyi/Kernarium/releases/download/andarium-1.3/lineage24-mainline6.18-4k-20261214-los24-r39.tar.gz"
    /// 内置 Android 虚拟机内存预算（MB，0 表示按设备物理内存自动决策）
    static let SPIDER_VM_RAM_MB = "spider_vm_ram_mb"
    /// 内置 Android 虚拟机宿主机映射端口（默认 9090，与 worker-android 同号避免 URL 改写）
    static let SPIDER_VM_PORT = "spider_vm_port"
    static let SPIDER_VM_DEFAULT_PORT = 9090
    static let ALI_TOKEN = "ali_token"
    /// 自定网盘排序的当前选择(网盘配置卡选中后本地记录,对齐安卓 jar 持久化选择)。
    static let PAN_SORT_ORDER = "pan_sort_order"
    /// 多仓线路列表(当前配置展开后的 name+url 列表,线路弹窗切换用;JSON 字符串)。
    static let MULTI_REPOS = "multi_repos"
    /// 配置历史条目的名称覆盖:url → 自定义名称(留空 = 用自动名:站点名/域名)。
    static let API_HISTORY_NAMES = "api_history_names"
}

// MARK: - 灵活类型解码

/// 兼容 ext / jar 字段有时是 String 有时是 JSON 对象的情况
struct FlexibleStringOrDict: Codable, Hashable {
    let value: String?
    init(_ v: String?) { value = v }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let dict = try? c.decode([String: AnyCodableValue].self) {
            if let d = try? JSONEncoder().encode(dict) { value = String(data: d, encoding: .utf8) }
            else { value = "{}" }
        }
        else { value = nil }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value ?? "")
    }
}

/// 通用 JSON 值（用于 FlexibleStringOrDict 的子类型解码）
enum AnyCodableValue: Codable, Hashable {
    case string(String), int(Int), double(Double), bool(Bool), null, dict([String: AnyCodableValue]), array([AnyCodableValue])
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .string(s) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let dict = try? c.decode([String: AnyCodableValue].self) { self = .dict(dict) }
        else if let arr = try? c.decode([AnyCodableValue].self) { self = .array(arr) }
        else { self = .null }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .dict(let d): try c.encode(d)
        case .array(let a): try c.encode(a)
        }
    }
}

struct FlexibleInt: Codable, Hashable {
    let value: Int
    init(_ v: Int) { value = v }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = i }
        else if let s = try? c.decode(String.self), let i = Int(s) { value = i }
        else { value = 0 }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(value)
    }
}

// MARK: - Movie

struct Movie: Codable {
    var videoList: [Video] = []
    var pagecount: Int = 0; var page: Int = 0; var total: Int = 0; var limit: Int = 0

    struct Video: Codable {
        var id: String; var name: String = ""; var pic: String = ""
        var note: String = ""; var year: String = ""; var area: String = ""
        var type: String = ""; var director: String = ""; var actor: String = ""
        var des: String = ""; var sourceKey: String = ""; var tid: String = ""
        var last: String = ""; var dt: String = ""
        /// 目录型源(网盘/Alist)的条目标记:folder=文件夹(下钻子目录)、cover=封面、file=文件。
        /// 空串表示普通视频条目,走详情/播放。
        var tag: String = ""
        /// 目录型源条目的文件大小(字节);0 表示文件夹或未知。
        var size: Int = 0
        /// Spider 动作卡片标记（如「我的云盘┃配置」中的 quarkClean / ucClean / LoginShow 等）。
        var action: String = ""

        enum CodingKeys: String, CodingKey {
            case id="vod_id", name="vod_name", pic="vod_pic", note="vod_remarks"
            case year="vod_year", area="vod_area", type="type_name"
            case director="vod_director", actor="vod_actor", des="vod_content"
            case tid="type_id", last="vod_time", dt="vod_play_from", sourceKey
            case tag="vod_tag"
            case size="vod_size"
            case action="action"
        }
        init(id: String = UUID().uuidString, name: String = "", pic: String = "", sourceKey: String = "") { self.id = id; self.name = name; self.pic = pic; self.sourceKey = sourceKey }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let i = try? c.decode(Int.self, forKey: .id) { id = String(i) }
            else { id = (try? c.decode(String.self, forKey: .id)) ?? "" }
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            pic = (try? c.decode(String.self, forKey: .pic)) ?? ""
            note = (try? c.decode(String.self, forKey: .note)) ?? ""
            year = (try? c.decode(String.self, forKey: .year)) ?? ""
            area = (try? c.decode(String.self, forKey: .area)) ?? ""
            type = (try? c.decode(String.self, forKey: .type)) ?? ""
            director = (try? c.decode(String.self, forKey: .director)) ?? ""
            actor = (try? c.decode(String.self, forKey: .actor)) ?? ""
            des = (try? c.decode(String.self, forKey: .des)) ?? ""
            tid = { if let i = try? c.decode(Int.self, forKey: .tid) { return String(i) }; return (try? c.decode(String.self, forKey: .tid)) ?? "" }()
            last = (try? c.decode(String.self, forKey: .last)) ?? ""
            dt = (try? c.decode(String.self, forKey: .dt)) ?? ""
            sourceKey = (try? c.decode(String.self, forKey: .sourceKey)) ?? ""
            tag = (try? c.decode(String.self, forKey: .tag)) ?? ""
            // vod_size 在 JSON 里是 number(目录源),个别源可能是字符串,两种都兜底
            if let i = try? c.decode(Int.self, forKey: .size) { size = i }
            else if let s = try? c.decode(String.self, forKey: .size) { size = Int(s) ?? 0 }
            else { size = 0 }
            action = (try? c.decode(String.self, forKey: .action)) ?? ""
        }
    }
}

extension Movie.Video: Identifiable, Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(sourceKey) }
    static func == (lhs: Movie.Video, rhs: Movie.Video) -> Bool { lhs.id == rhs.id && lhs.sourceKey == rhs.sourceKey }
}

extension Movie.Video {
    /// 目录型条目(网盘/Alist 等):folder/cover/file 表示该列表是目录列表,应一行一条展示,
    /// 而不是普通视频源的 9 宫格。空 tag 是普通视频条目。
    var isDirectoryItem: Bool { tag == "folder" || tag == "cover" || tag == "file" }
    /// 文件条目是否媒体文件(按扩展名判断,用于选图标)。文件夹恒为 false。
    var isMediaFile: Bool {
        guard tag != "folder", tag != "cover" else { return false }
        return fileCategory == .video
    }
    private static let mediaExtensions = [".mp4",".mkv",".ts",".flv",".avi",".mov",".webm",
                                          ".wmv",".rmvb",".rm",".mpg",".mpeg",".m3u8",".3gp",".asf"]

    /// 文件类型分类:决定目录列表里的图标,以及点按后的去向
    /// (视频→播放器、音频→音频播放器、图片→图片浏览器、电子书→阅读器、
    ///  源代码/网页/配置→阅读器高亮预览、办公文档→阅读器预览、压缩包/其他→下载)。
    /// 按扩展名判定,不特判源。
    enum FileCategory { case folder, video, audio, ebook, image, archive, code, office, other }

    var fileCategory: FileCategory {
        if tag == "folder" || tag == "cover" { return .folder }
        let lower = name.lowercased()
        if Self.mediaExtensions.contains(where: { lower.hasSuffix($0) }) { return .video }
        if Self.audioExtensions.contains(where: { lower.hasSuffix($0) }) { return .audio }
        if Self.ebookExtensions.contains(where: { lower.hasSuffix($0) }) { return .ebook }
        if Self.imageExtensions.contains(where: { lower.hasSuffix($0) }) { return .image }
        if Self.archiveExtensions.contains(where: { lower.hasSuffix($0) }) { return .archive }
        if isOfficeFile { return .office }
        if isCodeFile { return .code }
        return .other
    }

    static let audioExtensions = [".mp3",".m4a",".aac",".flac",".wav",".ogg",".opus",".ape",
                                  ".aiff",".amr",".mid",".midi",".wma",".mka"]
    static let ebookExtensions = [".txt",".epub",".mobi",".azw3",".azw",".pdf"]
    static let imageExtensions = [".jpg",".jpeg",".png",".gif",".webp",".heic",".heif",
                                  ".bmp",".tif",".tiff",".svg",".ico"]
    static let archiveExtensions = [".zip",".rar",".7z",".tar",".gz",".gzip",".bz2",".xz",
                                    ".zst",".tgz"]
    /// 源代码/网页/配置/文档类:可文本预览 + 语法高亮
    static let codeExtensions = [
        // 网页/前端
        ".html", ".htm", ".xhtml", ".css", ".js", ".mjs", ".cjs", ".ts", ".jsx", ".tsx",
        ".json", ".xml", ".svg", ".yml", ".yaml", ".plist",
        // 常见语言
        ".swift", ".m", ".mm", ".c", ".h", ".cpp", ".cc", ".cxx", ".hpp", ".hxx",
        ".java", ".kt", ".kts", ".py", ".rb", ".go", ".rs", ".sh", ".bash", ".zsh",
        ".php", ".pl", ".lua", ".r", ".dart", ".scala", ".groovy", ".gradle",
        // 配置/数据/文档
        ".sql", ".properties", ".ini", ".cfg", ".conf", ".url", ".md", ".markdown",
        ".log", ".csv", ".gitignore", ".dockerfile", ".makefile",
        // 媒体元数据(Kodi/Emby 的 nfo 是 XML 文本,描述剧集/影片信息;不是字幕)
        ".nfo",
    ]
    /// 无扩展名但属于源码/配置的常见文件名(小写比较)
    static let codeFileNames = [
        "dockerfile", "makefile", "cmakelists.txt", "podfile", "cartfile", "gemfile",
        ".gitignore", ".gitconfig", ".bashrc", ".zshrc", ".profile", ".bash_profile",
        ".vimrc", ".editorconfig",
    ]

    /// 是否可当源代码/文本预览(按扩展名或文件名,不特判源)
    var isCodeFile: Bool {
        let lower = name.lowercased()
        if Self.codeExtensions.contains(where: { lower.hasSuffix($0) }) { return true }
        return Self.codeFileNames.contains(lower)
    }

    /// 办公文档(pages/numbers/key 是 zip 包,取内嵌预览图;docx/pptx/xlsx/rtf 可文本/富文本渲染)。
    /// 老二进制 doc/ppt/xls(OLE2)无法解析,不在此列,保持走下载。
    static let officeExtensions = [".pages", ".numbers", ".key", ".docx", ".pptx", ".xlsx", ".rtf"]
    var isOfficeFile: Bool {
        let lower = name.lowercased()
        return Self.officeExtensions.contains(where: { lower.hasSuffix($0) })
    }

    /// 阅读器能否直接解析:txt(GBK/UTF-8)、epub(内部 zip+OPF)、pdf(PDFKit)。
    /// mobi/azw3/azw 等未实现解析,点按时走下载。
    var isReadableEbook: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".txt") || lower.hasSuffix(".epub") || lower.hasSuffix(".pdf")
    }
}

// MARK: - VodInfo

struct VodInfo {
    var id: String; var name: String = ""; var pic: String = ""; var note: String = ""
    var year: String = ""; var area: String = ""; var typeName: String = ""
    var director: String = ""; var actor: String = ""; var des: String = ""
    var sourceKey: String = ""
    /// detailContent 响应顶层 msg 字段(jar 用它在安卓端走 Toast+空详情,如"已清除xxx")。
    /// iOS 对齐安卓 showEmpty 语义:非空且≠"数据列表"时按功能卡处理(弹 msg + 退出详情)。
    var msg: String = ""
    var playFlags: [String] = []
    var playUrlMap: [String: [Episode]] = [:]
    var playFlag: String = ""; var playIndex: Int = 0
    /// 剧集是否已反排(详情页「倒序」按钮)。对齐安卓 `VodInfo.reverseSort`:
    /// 只是个状态位,真正的反排由 `reverse()` 就地做掉,所以取剧集的地方都不用特殊处理。
    var reverseSort = false

    struct Episode { let name: String; let url: String }

    /// 反排**所有** flag 的剧集列表(安卓 `VodInfo.reverse()` 也是遍历整个 seriesMap),
    /// 这样切线路后仍然保持当前的排序方向。调用方自己负责把 playIndex 翻过来。
    mutating func reverse() {
        // 显式包一层 Array:`reversed()` 在 BidirectionalCollection 上返回 ReversedCollection,
        // 靠上下文推断成 [Episode] 容易踩重载歧义,这里写死不让编译器猜。
        for (flag, eps) in playUrlMap { playUrlMap[flag] = Array(eps.reversed()) }
    }

    var currentEpisodes: [Episode] { playUrlMap[playFlag] ?? [] }
    var currentEpisode: Episode? {
        let eps = currentEpisodes; guard playIndex >= 0, playIndex < eps.count else { return nil }
        return eps[playIndex]
    }

    static func from(video: Movie.Video, playFrom: String, playUrl: String) -> VodInfo {
        var info = VodInfo(id: video.id, name: video.name, pic: video.pic, note: video.note,
                           year: video.year, area: video.area, typeName: video.type,
                           director: video.director, actor: video.actor,
                           des: video.des.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression),
                           sourceKey: video.sourceKey)
        let flags = playFrom.components(separatedBy: "$$$").filter { !$0.isEmpty }
        let urls = playUrl.components(separatedBy: "$$$")
        info.playFlags = flags
        for (i, flag) in flags.enumerated() where i < urls.count {
            let eps = urls[i].components(separatedBy: "#").compactMap { item -> Episode? in
                let parts = item.components(separatedBy: "$")
                guard parts.count >= 2 else { return nil }
                return Episode(name: parts[0], url: parts[1])
            }
            info.playUrlMap[flag] = eps
        }
        // 默认选集数 URL 全是直链媒体的分组。采集源(如 火狐)可能返回多个播放源,
        // 第一个是 DPlayer 播放页(HTML)而非直链,直接送播放器会 FFP_MSG_ERROR 播放失败;
        // 直链分组(hhm3u8 等)才是可播地址。无直链分组则退回第一个,不改变其他源行为。
        info.playFlag = flags.first(where: { flag in
            let eps = info.playUrlMap[flag] ?? []
            return !eps.isEmpty && eps.allSatisfy { Self.isDirectMediaURL($0.url) }
        }) ?? flags.first ?? ""
        return info
    }

    /// 判断播放 URL 是否直接指向可播放的媒体文件(带媒体扩展名)。
    /// 播放页 URL(如 DPlayer HTML 页)无媒体扩展名,交给播放器只会失败。
    static func isDirectMediaURL(_ urlString: String) -> Bool {
        let stripped = urlString.split(separator: "?", maxSplits: 1)[0]
            .split(separator: "#", maxSplits: 1)[0]
        let ext = (stripped as NSString).pathExtension.lowercased()
        let mediaExts: Set<String> = ["m3u8", "m3u", "m4s", "mp4", "flv", "ts",
                                      "mkv", "mov", "avi", "webm", "mp3", "m4a",
                                      "aac", "wav", "flac", "ogg", "rmvb", "mpeg"]
        return mediaExts.contains(ext)
    }
}

// MARK: - MovieSort

struct MovieSort: Codable {
    var sortList: [SortData] = []
    struct SortData: Codable {
        var id: String; var name: String = ""; var flag: String = ""
        var filters: [SortFilter] = []
        static func home() -> SortData { SortData(id: "home", name: "推荐", flag: "1") }
    }
    struct SortFilter: Codable {
        var key: String = ""; var name: String = ""
        var values: [FilterValue] = []
        struct FilterValue: Codable { var n: String = ""; var v: String = "" }
    }
}

extension MovieSort.SortData: Identifiable, Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: MovieSort.SortData, rhs: MovieSort.SortData) -> Bool { lhs.id == rhs.id }
}

// MARK: - SourceBean

struct SourceBean: Codable {
    var key: String; var name: String; var api: String
    var searchable: Int = 1; var filterable: Int = 1; var quickSearch: Int = 0
    var playerType: Int = 0; var type: Int = 1; var ext: String?; var jar: String?

    var isSearchable: Bool { searchable == 1 }
    var isFilterable: Bool { filterable == 1 }
    var isSupported: Bool { type == 0 || type == 1 || type == 3 || type == 4 }
    var typeDesc: String { [0:"XML", 1:"JSON", 3:"JAR", 4:"Remote"][type] ?? "未知" }
    var isHttpApi: Bool { api.hasPrefix("http://") || api.hasPrefix("https://") }

    init(key: String = "", name: String = "", api: String = "",
         searchable: Int = 1, filterable: Int = 1, quickSearch: Int = 0,
         playerType: Int = 0, type: Int = 1, ext: String? = nil, jar: String? = nil) {
        self.key = key; self.name = name; self.api = api
        self.searchable = searchable; self.filterable = filterable
        self.quickSearch = quickSearch; self.playerType = playerType
        self.type = type; self.ext = ext; self.jar = jar
    }
}

extension SourceBean: Identifiable, Hashable {
    var id: String { key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
    static func == (lhs: SourceBean, rhs: SourceBean) -> Bool { lhs.key == rhs.key }
}

// MARK: - LiveModels

struct LiveChannelGroup {
    var groupName: String = ""; var groupIndex: Int = 0
    var channels: [LiveChannelItem] = []; var isPassword: Bool = false
}
struct LiveChannelItem {
    var channelName: String = ""; var channelIndex: Int = 0
    var channelUrls: [String] = []; var sourceIndex: Int = 0; var logo: String = ""
    var sourceNum: Int { channelUrls.count }
    var currentUrl: String? {
        guard sourceIndex >= 0, sourceIndex < channelUrls.count else { return channelUrls.first }
        return channelUrls[sourceIndex]
    }
    mutating func nextSource() {
        guard channelUrls.count > 0 else { return }
        sourceIndex = (sourceIndex + 1) % channelUrls.count
    }
}
struct EpgInfo {
    var title: String = ""; var startTime: String = ""; var endTime: String = ""
}

// MARK: - Player Config

enum PlayerEngine: Int, CaseIterable {
    case system = 0, vlc = 10, ijk = 20
    var title: String {
        switch self {
        case .system: return "系统播放器"
        case .vlc: return "VLC播放器"
        case .ijk: return "IJK播放器"
        }
    }
    static var available: [PlayerEngine] { allCases }
}
enum VideoDecodeMode: Int, CaseIterable {
    case auto = 0, hardware = 1, software = 2
    var title: String { ["自动","硬解码","软解码"][rawValue] }
}
enum VLCBufferMode: Int, CaseIterable {
    case lowLatency = 0, balanced = 1, smooth = 2
    var title: String { ["低延迟","均衡","流畅优先"][rawValue] }
}

// MARK: - App Config Models

struct AppConfigData: Codable {
    var spider: String?; var wallpaper: String?
    var sites: [SiteConfig]?; var parses: [ParseConfig]?; var lives: [LiveConfig]?
    var doh: [DoHConfig]?; var flags: [String]?; var ads: [String]?
    var hasUsableContent: Bool {
        !(sites?.isEmpty ?? true) || !(lives?.isEmpty ?? true) || !(parses?.isEmpty ?? true)
    }
    struct SiteConfig: Codable {
        var key: String?; var name: String?; var api: String?
        var searchable: FlexibleInt?; var filterable: FlexibleInt?; var quickSearch: FlexibleInt?
        var playerType: FlexibleInt?; var type: FlexibleInt?; var ext: FlexibleStringOrDict?
        var jar: String?; var playUrl: String?; var categories: [String]?
        var changeable: FlexibleInt? // 部分源有此字段
    }
    struct ParseConfig: Codable { var name: String?; var url: String?; var type: FlexibleInt?; var ext: FlexibleStringOrDict? }
    struct LiveConfig: Codable {
        var name: String?; var url: String?; var type: FlexibleInt?
        var ua: String?; var epg: String?; var logo: String?
        var playerType: FlexibleInt?
        var channels: [LiveChannelConfig]?
        struct LiveChannelConfig: Codable { var name: String?; var urls: [String]?; var group: String?; var logo: String? }
    }
    struct DoHConfig: Codable { var name: String?; var url: String? }
}

struct MultiRepoConfigData: Codable {
    var urls: [Entry]?
    struct Entry: Codable { var name: String?; var url: String? }
    var candidateUrls: [String] {
        (urls ?? []).compactMap { $0.url?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

/// 多仓线路条目:name 是线路弹窗显示名,url 是切过去要加载的配置地址。
struct MultiRepoEntry: Codable, Equatable {
    var name: String = ""
    var url: String = ""
}

struct ParseBean { var name: String = ""; var url: String = ""; var type: Int = 0 }
