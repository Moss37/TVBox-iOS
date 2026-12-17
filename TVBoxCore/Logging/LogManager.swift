import Foundation
import CocoaLumberjack

// MARK: - 统一日志门面(CocoaLumberjack)

/// 全仓统一日志入口:控制台 + 滚动文件 + 内存环缓冲(应用内查看器)。
/// 唯一 import CocoaLumberjack 的文件,其余各处只调本类全局函数。
///
/// 存储:
/// - macOS: `~/Library/Logs/TVBox/tvbox.log`(滚动 1MB × 7 个)
/// - iOS:   `Documents/Logs/tvbox.log`(滚动 1MB × 7 个)
///
/// 级别策略:文件 / 内存环固定 `verbose`(完整落盘,排查卡死/失败必须全量);
/// 控制台 DEBUG 构建 `verbose`、Release `info`(避免 stdout 刷屏)。
enum LogManager {
    static let logFileName = "tvbox.log"
    static let maxFileSize: UInt64 = 1 * 1024 * 1024   // 单个日志文件 1MB 滚动
    static let maxFiles: UInt = 7                      // 保留最近 7 个文件
    static let maxBufferLines = 1000                   // 内存环缓冲行数

    private static var didSetup = false
    private static var fileLogger: DDFileLogger?

    // MARK: - 初始化

    static func setup() {
        guard !didSetup else { return }
        didSetup = true

        let console = DDOSLogger.sharedInstance
        console.logFormatter = LogFormatter()
        DDLog.add(console, with: isDebugBuild ? .verbose : .info)

        let fileManager = DDLogFileManagerDefault(logsDirectory: logsDirectory.path)
        let file = DDFileLogger(logFileManager: fileManager)
        file.maximumFileSize = maxFileSize
        file.logFileManager.maximumNumberOfLogFiles = maxFiles
        file.logFormatter = LogFormatter()
        DDLog.add(file, with: .verbose)   // 文件永远全量
        fileLogger = file

        DDLog.add(BufferLogger(), with: .verbose)   // 内存环永远全量(查看器要看全)
        logInfo("══════ TVBox 日志系统启动 ══════")
        logInfo("日志目录: \(logsDirectory.path)")
        logInfo("构建模式: \(isDebugBuild ? "DEBUG" : "Release")")
    }

    private static var isDebugBuild: Bool { _isDebugAssertConfiguration() }

    /// 日志落盘目录:macOS `~/Library/Logs/TVBox`,iOS `Documents/Logs`。
    static var logsDirectory: URL {
        #if os(macOS)
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Logs/TVBox", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Logs", isDirectory: true)
        #endif
    }

    // MARK: - 全局日志 API

    static func logInfo(_ msg: String)   { DDLogInfo(msg) }
    static func logError(_ msg: String)  { DDLogError(msg) }
    static func logDebug(_ msg: String)  { DDLogDebug(msg) }
    static func logVerbose(_ msg: String) { DDLogVerbose(msg) }

    /// 页面生命周期统一格式:`lifecycle("DetailViewController", "viewDidLoad")`。
    static func lifecycle(_ screen: String, _ event: String) {
        logInfo("▸ 生命周期 \(screen) \(event)")
    }

    /// 用户/操作节点统一格式:`action("DetailViewController", "点击播放 第3集")`。
    static func action(_ screen: String, _ action: String) {
        logInfo("▶ 操作 \(screen) \(action)")
    }

    /// 网络请求统一格式(URL 中敏感参数打码)。status/bytes 传 nil/-1 表示该阶段未产生。
    static func request(method: String, url: String, status: Int?, bytes: Int, duration: TimeInterval, attempt: Int, total: Int) {
        let statusStr = status.map { "\($0)" } ?? "-"
        logDebug("请求 \(method) \(redact(url)) → \(statusStr) \(bytes)B \(Self.fmtDuration(duration))s (attempt \(attempt)/\(total))")
    }

    /// 网络请求失败统一格式。
    static func requestFailed(method: String, url: String, error: String, duration: TimeInterval, attempt: Int, total: Int) {
        logDebug("请求失败 \(method) \(redact(url)) → \(error) \(Self.fmtDuration(duration))s (attempt \(attempt)/\(total))")
    }

    // MARK: - 查看器支撑

    /// 内存环缓冲当前内容(查看器即时读,仅主线程 UI 调用)。
    @MainActor static func currentLogs() -> [String] { LogStore.current }

    /// 最新滚动日志文件路径(复制/分享用)。
    static func latestLogFileURL() -> URL? {
        guard let paths = fileLogger?.logFileManager.sortedLogFilePaths, !paths.isEmpty else { return nil }
        return URL(fileURLWithPath: paths[0])
    }

    // MARK: - 私有

    /// 秒 → "1.23" 字符串(时长日志统一格式)。
    static func fmtDuration(_ t: TimeInterval) -> String {
        String(format: "%.2f", t)
    }

    /// URL 中 query/header 等敏感参数值打码(token/auth/key/cookie/password/sign…)。
    static func redact(_ urlString: String) -> String {
        guard var comps = URLComponents(string: urlString),
              let items = comps.queryItems, !items.isEmpty else { return urlString }
        let sensitive = ["token", "auth", "authorization", "key", "secret", "cookie",
                         "password", "passwd", "apikey", "sign", "client_secret"]
        comps.queryItems = items.map { item in
            guard sensitive.contains(item.name.lowercased()) else { return item }
            return URLQueryItem(name: item.name, value: "***")
        }
        return comps.url?.absoluteString ?? urlString
    }
}

// MARK: - 兼容旧调用(tvboxLog)

/// 旧全局 `tvboxLog(_:)` 保留同签名,转发到 LogManager → 现有 ~40 处调用自动获得
/// 文件持久化 + 分级,零改动。(原实现是 print + 内存缓冲,只写不读。)
func tvboxLog(_ msg: String) {
    LogManager.logInfo(msg)
}

func tvboxLog(_ msg: String, _ detail: String) {
    let preview = detail.count > 500 ? String(detail.prefix(500)) + "…(\(detail.count) chars)" : detail
    LogManager.logInfo("\(msg)\n  └ \(preview)")
}

// MARK: - 行格式器

/// 统一行格式:`[2026-08-24 10:00:00.123][信息] 消息`。
/// 每个 logger 各持一份实例(各跑在独立串行队列,避免 DateFormatter 跨线程)。
final class LogFormatter: NSObject, DDLogFormatter {
    private let dateFormatter: DateFormatter
    override init() {
        dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        super.init()
    }
    func format(message logMessage: DDLogMessage) -> String? {
        let ts = dateFormatter.string(from: logMessage.timestamp)
        return "[\(ts)][\(Self.levelString(for: logMessage.flag))] \(logMessage.message)"
    }
    private static func levelString(for flag: DDLogFlag) -> String {
        if flag.contains(.error) { return "错误" }
        if flag.contains(.warning) { return "警告" }
        if flag.contains(.info) { return "信息" }
        if flag.contains(.debug) { return "调试" }
        if flag.contains(.verbose) { return "详细" }
        return "?"
    }
}

// MARK: - 内存环缓冲(应用内查看器数据源)

@MainActor
enum LogStore {
    private static var lines: [String] = []
    private static var counter = 0
    static var current: [String] { lines }

    static func append(_ line: String) {
        counter += 1
        lines.append(line)
        if lines.count > LogManager.maxBufferLines {
            lines.removeFirst(lines.count - LogManager.maxBufferLines)
        }
    }
}

/// 自定义 DDAbstractLogger:把每条日志喂入 LogStore(在各自后台串行队列回调,
/// 经 Task @MainActor 跳回主线程写缓冲)。
final class BufferLogger: DDAbstractLogger {
    private let formatter = LogFormatter()
    override func log(message logMessage: DDLogMessage) {
        guard let line = formatter.format(message: logMessage) else { return }
        Task { @MainActor in
            LogStore.append(line)
        }
    }
}
