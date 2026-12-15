import Foundation
#if canImport(KernariumHeadless)
import KernariumHeadless
#endif

// MARK: - Spider Proxy Mode

enum SpiderProxyMode: String, CaseIterable {
    case remote = "remote"
    case embeddedVM = "embedded_vm"

    var displayName: String {
        switch self {
        case .remote: return "远程代理服务器"
        case .embeddedVM: return "内置 Android 虚拟机 (Kernarium)"
        }
    }
}

// MARK: - Spider VM State & Errors

enum SpiderVMState: Equatable {
    case notInstalled
    case downloading(progress: Double)
    case stopped
    case booting
    case running
    case suspended
    case failed(String)

    var displayText: String {
        switch self {
        case .notInstalled:
            return "未下载镜像"
        case .downloading(let progress):
            return String(format: "正在下载镜像 %.0f%%", max(0, min(1, progress)) * 100)
        case .stopped:
            return "已停止"
        case .booting:
            return "正在启动虚拟机..."
        case .running:
            return "运行中"
        case .suspended:
            return "已挂起（省电）"
        case .failed(let message):
            return "异常: \(message)"
        }
    }

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

enum SpiderVMError: LocalizedError {
    case runtimeUnavailable(String)
    case imageNotInstalled
    case invalidImageURL(String)
    case downloadFailed(String)
    case bootTimeout(TimeInterval)
    case backendFailure(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .runtimeUnavailable(let detail):
            return "内置 Android 虚拟机运行时未就绪：\(detail)"
        case .imageNotInstalled:
            return "尚未下载无头 Android 镜像，请前往「设置 → 内置 Android 虚拟机」下载镜像后再使用"
        case .invalidImageURL(let url):
            return "无效的镜像下载地址：\(url)"
        case .downloadFailed(let reason):
            return "镜像下载失败：\(reason)"
        case .bootTimeout(let seconds):
            return "内置 Android 虚拟机启动超时（\(Int(seconds))s），请检查设备内存或切回远程代理"
        case .backendFailure(let reason):
            return "虚拟机运行时异常：\(reason)"
        case .cancelled:
            return "已取消虚拟机启动"
        }
    }
}

// MARK: - Runtime Config & Backend Abstraction

struct SpiderVMRuntimeConfig {
    let storageDirectory: URL
    let rootfsImageURL: URL
    let userdataImageURL: URL
    let ramMB: Int
    let cpuCores: Int
    let hostPort: Int
    let guestPort: Int
    let headless: Bool
}

protocol SpiderVMRuntimeBackend: AnyObject {
    var backendName: String { get }
    var isRuntimeAvailable: Bool { get }
    func start(config: SpiderVMRuntimeConfig) throws
    func stop()
    func suspend()
    func resume() throws
}

#if canImport(KernariumHeadless)
/// 接入 KernariumHeadless.xcframework 后的真实无头虚拟机后端。
private final class KernariumVMBackend: SpiderVMRuntimeBackend {
    var backendName: String { "Kernarium Headless (UML + libslirp)" }
    var isRuntimeAvailable: Bool { true }
    private var instance: KernariumInstance?

    func start(config: SpiderVMRuntimeConfig) throws {
        stop()
        let opts = KernariumOptions()
        opts.rootfsPath = config.rootfsImageURL.path
        opts.userdataPath = config.userdataImageURL.path
        opts.memoryMB = UInt32(config.ramMB)
        opts.cpuCount = UInt32(config.cpuCores)
        opts.headless = config.headless
        opts.addTCPPortForward(hostPort: UInt16(config.hostPort), guestPort: UInt16(config.guestPort))
        let vm = try KernariumInstance(options: opts)
        try vm.start()
        self.instance = vm
    }

    func stop() {
        instance?.stop()
        instance = nil
    }

    func suspend() {
        instance?.suspend()
    }

    func resume() throws {
        try instance?.resume()
    }
}
#else
/// 未链接 KernariumHeadless.xcframework 时的降级占位后端，确保工程在无二进制依赖时仍可正常编译与切换回远程代理。
private final class UnavailableSpiderVMBackend: SpiderVMRuntimeBackend {
    var backendName: String { "未链接 KernariumHeadless.xcframework" }
    var isRuntimeAvailable: Bool { false }

    func start(config: SpiderVMRuntimeConfig) throws {
        throw SpiderVMError.runtimeUnavailable("当前构建未链接 KernariumHeadless.xcframework（请参考 docs/EMBEDDED_ANDROID_VM_SPIDER_PLAN.md 集成运行时，或切回「远程代理服务器」模式）")
    }

    func stop() {}
    func suspend() {}

    func resume() throws {
        throw SpiderVMError.runtimeUnavailable("当前构建未链接 KernariumHeadless.xcframework")
    }
}
#endif

// MARK: - LocalSpiderVMManager

final class LocalSpiderVMManager: NSObject {
    static let shared = LocalSpiderVMManager()

    private let lock = NSLock()
    private let fm = FileManager.default
    private let backend: SpiderVMRuntimeBackend
    private var _state: SpiderVMState = .notInstalled
    private var activeBootTask: Task<Void, Error>?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var downloadContinuation: CheckedContinuation<Void, Error>?
    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    override init() {
        #if canImport(KernariumHeadless)
        self.backend = KernariumVMBackend()
        #else
        self.backend = UnavailableSpiderVMBackend()
        #endif
        super.init()
        self._state = isImageInstalled ? .stopped : .notInstalled
    }

    // MARK: - Mode & Effective Proxy URL

    static var currentMode: SpiderProxyMode {
        get {
            let raw = UserDefaults.standard.string(forKey: HawkConfig.SPIDER_PROXY_MODE) ?? SpiderProxyMode.remote.rawValue
            return SpiderProxyMode(rawValue: raw) ?? .remote
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: HawkConfig.SPIDER_PROXY_MODE)
            if newValue == .remote {
                shared.stop()
            }
            shared.postStateChanged()
        }
    }

    static var localPort: Int {
        get {
            let saved = UserDefaults.standard.integer(forKey: HawkConfig.SPIDER_VM_PORT)
            return (1024...65535).contains(saved) ? saved : HawkConfig.SPIDER_VM_DEFAULT_PORT
        }
        set {
            let clamped = (1024...65535).contains(newValue) ? newValue : HawkConfig.SPIDER_VM_DEFAULT_PORT
            UserDefaults.standard.set(clamped, forKey: HawkConfig.SPIDER_VM_PORT)
        }
    }

    static var localBaseURL: String {
        "http://127.0.0.1:\(localPort)"
    }

    /// 全项目统一使用的 Spider 代理地址：
    /// - `.embeddedVM` 返回本地回环地址 `http://127.0.0.1:<port>`
    /// - `.remote` 返回用户配置的 `spider_proxy_url`
    static var effectiveSpiderProxyURL: String {
        switch currentMode {
        case .embeddedVM:
            return localBaseURL
        case .remote:
            return UserDefaults.standard.string(forKey: HawkConfig.SPIDER_PROXY_URL) ?? HawkConfig.SPIDER_PROXY_DEFAULT
        }
    }

    /// 当前是否具备可用的 Spider 代理配置（供 ApiConfig 决定是否允许优先选 type=3 源）。
    static var hasAvailableProxy: Bool {
        switch currentMode {
        case .embeddedVM:
            return shared.isRuntimeAvailable && shared.isImageInstalled
        case .remote:
            return !effectiveSpiderProxyURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // MARK: - Runtime & Hardware Budget

    var backendName: String { backend.backendName }
    var isRuntimeAvailable: Bool { backend.isRuntimeAvailable }

    var state: SpiderVMState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    /// 按设备物理内存自动计算安全的 RAM 预算，避免挤压 VLC/IJK 播放器触发 Jetsam。
    static var recommendedRAMMB: Int {
        let totalGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        if totalGB <= 4.5 { return 512 }
        if totalGB <= 6.5 { return 640 }
        return 768
    }

    static var configuredRAMMB: Int {
        get {
            let saved = UserDefaults.standard.integer(forKey: HawkConfig.SPIDER_VM_RAM_MB)
            return saved >= 384 ? min(saved, 1536) : recommendedRAMMB
        }
        set {
            UserDefaults.standard.set(max(0, min(newValue, 1536)), forKey: HawkConfig.SPIDER_VM_RAM_MB)
        }
    }

    static var imageDownloadURLString: String {
        get {
            UserDefaults.standard.string(forKey: HawkConfig.SPIDER_VM_IMAGE_URL) ?? ""
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: HawkConfig.SPIDER_VM_IMAGE_URL)
        }
    }

    // MARK: - Storage Paths

    var storageDirectory: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SpiderVM", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
        }
        return dir
    }

    var rootfsImageURL: URL {
        storageDirectory.appendingPathComponent("rootfs.erofs")
    }

    var userdataImageURL: URL {
        storageDirectory.appendingPathComponent("userdata.img")
    }

    var isImageInstalled: Bool {
        guard fm.fileExists(atPath: rootfsImageURL.path),
              let attrs = try? fm.attributesOfItem(atPath: rootfsImageURL.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    var installedImageSizeBytes: Int64 {
        var total: Int64 = 0
        for url in [rootfsImageURL, userdataImageURL] {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    var formattedImageSize: String {
        let bytes = installedImageSizeBytes
        if bytes <= 0 { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Image Download & Cleanup

    func downloadImage(from urlString: String? = nil) async throws {
        let raw = (urlString ?? Self.imageDownloadURLString).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw SpiderVMError.invalidImageURL(raw.isEmpty ? "（未配置）" : raw)
        }

        if let custom = urlString {
            Self.imageDownloadURLString = custom
        }

        stop()
        updateState(.downloading(progress: 0))
        tvboxLog("SpiderVM: 开始下载无头 Android 镜像 -> \(raw)")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.downloadContinuation = continuation
            let task = downloadSession.downloadTask(with: url)
            self.activeDownloadTask = task
            lock.unlock()
            task.resume()
        }

        updateState(isImageInstalled ? .stopped : .notInstalled)
        tvboxLog("SpiderVM: 镜像下载完成，占用 \(formattedImageSize)")
    }

    func cancelDownload() {
        lock.lock()
        let task = activeDownloadTask
        activeDownloadTask = nil
        lock.unlock()
        task?.cancel()
    }

    func deleteImage() {
        cancelDownload()
        stop()
        try? fm.removeItem(at: rootfsImageURL)
        try? fm.removeItem(at: userdataImageURL)
        updateState(.notInstalled)
        tvboxLog("SpiderVM: 已删除本地镜像与数据盘")
    }

    // MARK: - VM Lifecycle

    /// 确保内置 Android 虚拟机处于运行就绪状态（支持按需懒启动与并发等待合并）。
    func ensureRunning(timeout: TimeInterval = 45) async throws {
        if case .running = state {
            if await probeHealth(timeout: 2.0) {
                return
            }
            tvboxLog("SpiderVM: 健康检查失败，尝试重启虚拟机")
            stop()
        }

        if case .suspended = state {
            do {
                try backend.resume()
                updateState(.running)
                if await probeHealth(timeout: 3.0) {
                    return
                }
            } catch {
                tvboxLog("SpiderVM: 恢复挂起失败(\(error.localizedDescription))，执行冷启动")
                stop()
            }
        }

        let task: Task<Void, Error>
        lock.lock()
        if let existing = activeBootTask {
            task = existing
        } else {
            let newTask = Task<Void, Error> { [weak self] in
                guard let self else { throw SpiderVMError.cancelled }
                try await self.performBoot(timeout: timeout)
            }
            activeBootTask = newTask
            task = newTask
        }
        lock.unlock()

        do {
            try await task.value
        } catch {
            clearBootTaskIfMatches(task)
            throw error
        }
        clearBootTaskIfMatches(task)
    }

    func stop() {
        lock.lock()
        let bootTask = activeBootTask
        activeBootTask = nil
        lock.unlock()
        bootTask?.cancel()
        backend.stop()
        updateState(isImageInstalled ? .stopped : .notInstalled)
    }

    func suspendIfRunning() {
        guard case .running = state else { return }
        backend.suspend()
        updateState(.suspended)
        tvboxLog("SpiderVM: 已挂起虚拟机以降低后台功耗")
    }

    /// 响应系统内存警告：优先通知 Guest 释放 JAR 缓存，保护视频播放器不触发 Jetsam。
    func handleMemoryWarning() {
        guard Self.currentMode == .embeddedVM else { return }
        tvboxLog("SpiderVM: 收到系统内存告警，主动清理 Guest 端 Spider 缓存")
        SourceService.clearSpiderCache()
    }

    // MARK: - Private Helpers

    private func performBoot(timeout: TimeInterval) async throws {
        guard isRuntimeAvailable else {
            let err = SpiderVMError.runtimeUnavailable(backendName)
            updateState(.failed(err.localizedDescription))
            throw err
        }
        guard isImageInstalled else {
            updateState(.notInstalled)
            throw SpiderVMError.imageNotInstalled
        }

        let config = SpiderVMRuntimeConfig(
            storageDirectory: storageDirectory,
            rootfsImageURL: rootfsImageURL,
            userdataImageURL: userdataImageURL,
            ramMB: Self.configuredRAMMB,
            cpuCores: min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 2)),
            hostPort: Self.localPort,
            guestPort: HawkConfig.SPIDER_VM_DEFAULT_PORT,
            headless: true
        )

        updateState(.booting)
        tvboxLog("SpiderVM: 启动无头 Android 虚拟机 (RAM=\(config.ramMB)MB, CPU=\(config.cpuCores), port=\(config.hostPort)->\(config.guestPort))")

        do {
            try backend.start(config: config)
        } catch {
            let vmErr = (error as? SpiderVMError) ?? .backendFailure(error.localizedDescription)
            updateState(.failed(vmErr.localizedDescription))
            throw vmErr
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled {
                backend.stop()
                updateState(isImageInstalled ? .stopped : .notInstalled)
                throw SpiderVMError.cancelled
            }
            if await probeHealth(timeout: 1.5) {
                updateState(.running)
                tvboxLog("SpiderVM: worker-android 已就绪 (\(Self.localBaseURL)/health)")
                return
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        backend.stop()
        let timeoutErr = SpiderVMError.bootTimeout(timeout)
        updateState(.failed(timeoutErr.localizedDescription))
        throw timeoutErr
    }

    private func probeHealth(timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: "\(Self.localBaseURL)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return (200...299).contains(http.statusCode)
            }
            return false
        } catch {
            return false
        }
    }

    private func clearBootTaskIfMatches(_ task: Task<Void, Error>) {
        lock.lock()
        if activeBootTask == task {
            activeBootTask = nil
        }
        lock.unlock()
    }

    private func updateState(_ newState: SpiderVMState) {
        lock.lock()
        let changed = _state != newState
        _state = newState
        lock.unlock()
        if changed {
            postStateChanged()
        }
    }

    private func postStateChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .spiderVMStateDidChange, object: self)
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension LocalSpiderVMManager: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        updateState(.downloading(progress: progress))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if fm.fileExists(atPath: rootfsImageURL.path) {
                try fm.removeItem(at: rootfsImageURL)
            }
            try fm.moveItem(at: location, to: rootfsImageURL)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = rootfsImageURL
            try? target.setResourceValues(values)
            finishDownload(result: .success(()))
        } catch {
            finishDownload(result: .failure(SpiderVMError.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finishDownload(result: .failure(SpiderVMError.cancelled))
        } else {
            finishDownload(result: .failure(SpiderVMError.downloadFailed(error.localizedDescription)))
        }
    }

    private func finishDownload(result: Result<Void, Error>) {
        lock.lock()
        let cont = downloadContinuation
        downloadContinuation = nil
        activeDownloadTask = nil
        lock.unlock()

        switch result {
        case .success:
            cont?.resume(returning: ())
        case .failure(let err):
            updateState(isImageInstalled ? .stopped : .notInstalled)
            cont?.resume(throwing: err)
        }
    }
}
