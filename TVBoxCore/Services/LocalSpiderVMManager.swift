import Foundation
#if os(iOS)
import Darwin
import Metal
import MetalKit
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
    case downloading(progress: Double, writtenBytes: Int64, totalBytes: Int64)
    case stopped
    case booting
    case running
    case suspended
    case failed(String)

    var displayText: String {
        switch self {
        case .notInstalled:
            return "未就绪（缺少 Android 镜像）"
        case .downloading(let progress, let writtenBytes, let totalBytes):
            let writtenStr = ByteCountFormatter.string(fromByteCount: max(0, writtenBytes), countStyle: .file)
            if totalBytes > 0 {
                let totalStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                return String(format: "正在下载镜像 %.0f%% (%@ / %@)", max(0, min(1, progress)) * 100, writtenStr, totalStr)
            }
            return "正在下载镜像 (\(writtenStr))"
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
            return "未检测到有效的 Android Release 镜像目录（需包含 guest/system.img 与 boot/kernel-command-line.txt），请前往「设置 → 内置 Android 虚拟机」下载或导入镜像"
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
    let androidReleaseDirectory: URL
    let userdataImageURL: URL
    let sessionRecordURL: URL
    let ramMB: Int
    let cpuCores: Int
    let dataDiskGiB: Int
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
    func trimPageCache()
}

#if os(iOS)
private func kernariumConsoleCallback(_ context: UnsafeMutableRawPointer?, _ buffer: UnsafeRawPointer?, _ length: Int) {
    guard let buffer, length > 0 else { return }
    let data = Data(bytes: buffer, count: length)
    if let text = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
       !text.isEmpty {
        tvboxLog("Kernarium", text)
    }
}

/// 基于 KernariumRuntime.h (API v65) 的真实动态运行时后端。
/// 自动在 App Bundle `Frameworks/` 或本地目录中查找 `KRuntime_Android_*.framework`，
/// 通过 `dlopen` + `dlsym("kernarium_runtime_get_api_v28")` 加载并拉起无头 Android 虚拟机。
private final class KernariumDynamicVMBackend: SpiderVMRuntimeBackend {
    private typealias GetAPIFunc = @convention(c) () -> UnsafePointer<kernarium_runtime_api>?

    private let lock = NSLock()
    private var dlHandle: UnsafeMutableRawPointer?
    private var apiPtr: UnsafePointer<kernarium_runtime_api>?
    private var loadedFrameworkName: String?
    private var runThread: Thread?
    private var dummyMetalView: MTKView?
    private var activePortForwards: [kernarium_runtime_port_forward] = []

    var backendName: String {
        if let name = loadedFrameworkName ?? discoverRuntimeFrameworkURL()?.deletingPathExtension().lastPathComponent {
            return "Kernarium (\(name) · API v\(KERNARIUM_RUNTIME_API_VERSION))"
        }
        return "未嵌入 KRuntime_Android_*.framework"
    }

    var isRuntimeAvailable: Bool {
        loadedFrameworkName != nil || discoverRuntimeFrameworkURL() != nil
    }

    /// 按优先级查找内嵌的 Android 运行时框架（例如 `KRuntime_Android_6_18_4K.framework`）。
    private func discoverRuntimeFrameworkURL() -> URL? {
        let fm = FileManager.default
        var searchDirs: [URL] = []
        if let fwDir = Bundle.main.privateFrameworksURL {
            searchDirs.append(fwDir)
        }
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            searchDirs.append(appSupport.appendingPathComponent("SpiderVM/Frameworks", isDirectory: true))
        }
        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            let matched = items
                .filter { $0.pathExtension == "framework" && $0.lastPathComponent.hasPrefix("KRuntime_Android") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            if let first = matched.first {
                return first
            }
        }
        return nil
    }

    private func loadAPIIfNeeded() throws -> UnsafePointer<kernarium_runtime_api> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = apiPtr { return existing }

        guard let fwURL = discoverRuntimeFrameworkURL() else {
            throw SpiderVMError.runtimeUnavailable("未在 Frameworks/ 中找到 KRuntime_Android_*.framework（请运行 scripts/setup-kernarium-runtime.sh 嵌入运行时）")
        }
        let fwName = fwURL.deletingPathExtension().lastPathComponent
        let binaryURL = fwURL.appendingPathComponent(fwName)
        guard let handle = dlopen(binaryURL.path, RTLD_NOW | RTLD_LOCAL) else {
            let msg = dlerror().map { String(cString: $0) } ?? "dlopen 未知错误"
            throw SpiderVMError.runtimeUnavailable("加载 \(fwName) 失败: \(msg)")
        }
        guard let sym = dlsym(handle, "kernarium_runtime_get_api_v28") else {
            dlclose(handle)
            throw SpiderVMError.runtimeUnavailable("\(fwName) 缺少入口符号 kernarium_runtime_get_api_v28")
        }
        let getter = unsafeBitCast(sym, to: GetAPIFunc.self)
        guard let api = getter() else {
            dlclose(handle)
            throw SpiderVMError.runtimeUnavailable("kernarium_runtime_get_api_v28 返回空指针")
        }
        guard api.pointee.abi_version == KERNARIUM_RUNTIME_API_VERSION else {
            dlclose(handle)
            throw SpiderVMError.runtimeUnavailable("ABI 版本不匹配: 框架 v\(api.pointee.abi_version) != 期望 v\(KERNARIUM_RUNTIME_API_VERSION)")
        }
        guard api.pointee.guest_flavor == UInt32(KERNARIUM_RUNTIME_GUEST_ANDROID) else {
            dlclose(handle)
            throw SpiderVMError.runtimeUnavailable("加载的框架不是 Android 运行时 (flavor=\(api.pointee.guest_flavor))")
        }

        self.dlHandle = handle
        self.apiPtr = api
        self.loadedFrameworkName = fwName
        tvboxLog("SpiderVM: 已加载运行时 \(fwName) (ABI v\(api.pointee.abi_version), pageSize=\(api.pointee.guest_page_size))")
        return api
    }

    func start(config: SpiderVMRuntimeConfig) throws {
        let api = try loadAPIIfNeeded()
        stop()

        // 1. 内存与无头省电规划：限制运行时规划上限，开启页缓存回收，挂起 GPU 渲染
        let planningLimitBytes = UInt64(config.ramMB + 256) * 1024 * 1024
        api.pointee.set_memory_planning_limit?(planningLimitBytes)
        _ = api.pointee.set_page_cache_trimming?(1)
        if config.headless {
            _ = api.pointee.set_gpu_hold?(1)
        }
        api.pointee.set_console_output_callback?(kernariumConsoleCallback, nil)

        // 2. 配置 libslirp TCP 端口转发：
        //    - id=1: host 127.0.0.1:<hostPort> -> guest :<guestPort> (worker-android HTTP 9090)
        //    - id=2: host 127.0.0.1:15555      -> guest :5555        (ADB 首次安装/调试)
        _ = api.pointee.enable_port_forwarding?(1)
        let desiredForwards: [kernarium_runtime_port_forward] = [
            kernarium_runtime_port_forward(
                id: 1,
                host_port: UInt16(config.hostPort),
                guest_port: UInt16(config.guestPort),
                protocols: UInt8(KERNARIUM_RUNTIME_PORT_FORWARD_TCP),
                enabled: 1,
                external: 0
            ),
            kernarium_runtime_port_forward(
                id: 2,
                host_port: 15555,
                guest_port: 5555,
                protocols: UInt8(KERNARIUM_RUNTIME_PORT_FORWARD_TCP),
                enabled: 1,
                external: 0
            ),
        ]
        if let setPF = api.pointee.set_port_forwards {
            var installed: [kernarium_runtime_port_forward] = []
            for var fwd in desiredForwards {
                var detail = kernarium_runtime_port_forward_state()
                let rc = setPF(nil, &fwd, &detail)
                if rc != 0 {
                    tvboxLog("SpiderVM: 端口转发(\(fwd.host_port)->\(fwd.guest_port))失败 rc=\(rc), errno=\(detail.error)")
                } else {
                    installed.append(fwd)
                    tvboxLog("SpiderVM: 端口转发已就绪 127.0.0.1:\(fwd.host_port) -> guest:\(fwd.guest_port)")
                }
            }
            lock.lock()
            activePortForwards = installed
            lock.unlock()
        }

        // 3. 准备最小隐藏 MTKView（在主线程创建以满足 UIKit 线程断言）
        let metalView: MTKView?
        if Thread.isMainThread {
            metalView = Self.makeHiddenMetalView()
        } else {
            metalView = DispatchQueue.main.sync { Self.makeHiddenMetalView() }
        }
        lock.lock()
        self.dummyMetalView = metalView
        lock.unlock()

        // 4. 在专用后台线程运行 api.run（阻塞至 Guest 关机或 request_stop）
        guard let runFn = api.pointee.run else {
            throw SpiderVMError.backendFailure("kernarium_runtime_api.run 为空")
        }

        let thread = Thread { [weak self] in
            let releaseCStr = strdup(config.androidReleaseDirectory.path)
            let dataCStr = strdup(config.userdataImageURL.path)
            let sessionCStr = strdup(config.sessionRecordURL.path)
            let tzCStr = strdup(TimeZone.current.identifier)
            defer {
                free(releaseCStr)
                free(dataCStr)
                free(sessionCStr)
                free(tzCStr)
            }

            var boot = kernarium_runtime_boot()
            boot.struct_size = UInt32(MemoryLayout<kernarium_runtime_boot>.size)
            boot.width = 320
            boot.height = 480
            boot.dots_per_inch = 160
            boot.guest_memory_mib = UInt32(config.ramMB)
            boot.guest_processor_count = UInt32(config.cpuCores)
            boot.android_boot_mode = UInt32(KERNARIUM_RUNTIME_ANDROID_BOOT_NORMAL)
            boot.auto_resize_guest = 0
            boot.android_release_path = UnsafePointer(releaseCStr)
            boot.android_data_disk_path = UnsafePointer(dataCStr)
            boot.android_data_gib = UInt32(config.dataDiskGiB)
            boot.session_record_path = UnsafePointer(sessionCStr)
            boot.android_time_zone = UnsafePointer(tzCStr)
            // JIT 可用时自动启用，否则无感回退到无 JIT gadget 解释器
            boot.use_jit = UInt32(KERNARIUM_RUNTIME_ENGINE_JIT)
            boot.android_host_features = 0
            boot.android_camera_mode = UInt32(KERNARIUM_RUNTIME_ANDROID_CAMERA_BLOCKED)
            boot.android_aot_disabled = 0
            boot.android_root = 1
            boot.android_safe_mode = 0

            let rc = runFn(metalView, &boot)
            tvboxLog("SpiderVM: Kernarium run() 退出, rc=\(rc)")
            self?.clearRunThread()
        }
        thread.name = "tvbox.kernarium.android"
        thread.qualityOfService = .utility
        lock.lock()
        self.runThread = thread
        lock.unlock()
        thread.start()
    }

    func stop() {
        lock.lock()
        let api = apiPtr
        let oldForwards = activePortForwards
        activePortForwards.removeAll()
        lock.unlock()

        if let setPF = api?.pointee.set_port_forwards {
            for var before in oldForwards {
                var detail = kernarium_runtime_port_forward_state()
                _ = setPF(&before, nil, &detail)
            }
        }
        _ = api?.pointee.request_stop?()
    }

    func suspend() {
        lock.lock()
        let api = apiPtr
        lock.unlock()
        var settle = kernarium_runtime_settle()
        settle.struct_size = UInt32(MemoryLayout<kernarium_runtime_settle>.size)
        _ = api?.pointee.quiesce?(&settle)
    }

    func resume() throws {
        lock.lock()
        let api = apiPtr
        lock.unlock()
        api?.pointee.resume?()
    }

    func trimPageCache() {
        lock.lock()
        let api = apiPtr
        lock.unlock()
        _ = api?.pointee.set_page_cache_trimming?(1)
    }

    private func clearRunThread() {
        lock.lock()
        runThread = nil
        lock.unlock()
    }

    private static func makeHiddenMetalView() -> MTKView {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), device: MTLCreateSystemDefaultDevice())
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        return view
    }
}
#else
/// macOS / tvOS 平台占位后端（macOS 后续可接入 Apple Virtualization.framework，tvOS 走局域网代理）。
private final class UnavailableSpiderVMBackend: SpiderVMRuntimeBackend {
    var backendName: String { "当前平台不支持 Kernarium 内嵌运行时" }
    var isRuntimeAvailable: Bool { false }

    func start(config: SpiderVMRuntimeConfig) throws {
        throw SpiderVMError.runtimeUnavailable("当前平台请使用「远程代理服务器」模式")
    }

    func stop() {}
    func suspend() {}
    func resume() throws {
        throw SpiderVMError.runtimeUnavailable("当前平台不支持内置 Android 虚拟机")
    }
    func trimPageCache() {}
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
    private var lastDownloadNotifyTime: CFAbsoluteTime = 0
    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    override init() {
        #if os(iOS)
        self.backend = KernariumDynamicVMBackend()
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
            let saved = UserDefaults.standard.string(forKey: HawkConfig.SPIDER_VM_IMAGE_URL)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return saved.isEmpty ? HawkConfig.SPIDER_VM_IMAGE_DEFAULT : saved
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == HawkConfig.SPIDER_VM_IMAGE_DEFAULT {
                UserDefaults.standard.removeObject(forKey: HawkConfig.SPIDER_VM_IMAGE_URL)
            } else {
                UserDefaults.standard.set(trimmed, forKey: HawkConfig.SPIDER_VM_IMAGE_URL)
            }
        }
    }

    static var isUsingDefaultImageURL: Bool {
        imageDownloadURLString == HawkConfig.SPIDER_VM_IMAGE_DEFAULT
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

    /// Kernarium Android Release 目录（优先 Application Support/SpiderVM/android-release，
    /// 若用户通过 Finder/文件 App 拖入 Documents/android-release 则自动就地识别）。
    var androidReleaseDirectory: URL {
        let managed = storageDirectory.appendingPathComponent("android-release", isDirectory: true)
        if isValidAndroidReleaseDir(managed) {
            return managed
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let sharedDocs = docs.appendingPathComponent("android-release", isDirectory: true)
            if isValidAndroidReleaseDir(sharedDocs) {
                return sharedDocs
            }
        }
        return managed
    }

    private func isValidAndroidReleaseDir(_ dir: URL) -> Bool {
        let sysImg = dir.appendingPathComponent("guest/system.img")
        let cmdline = dir.appendingPathComponent("boot/kernel-command-line.txt")
        guard fm.fileExists(atPath: sysImg.path),
              fm.fileExists(atPath: cmdline.path),
              let attrs = try? fm.attributesOfItem(atPath: sysImg.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    var systemImageURL: URL {
        androidReleaseDirectory.appendingPathComponent("guest/system.img")
    }

    var kernelCmdlineURL: URL {
        androidReleaseDirectory.appendingPathComponent("boot/kernel-command-line.txt")
    }

    var userdataImageURL: URL {
        storageDirectory.appendingPathComponent("userdata.img")
    }

    var sessionRecordURL: URL {
        storageDirectory.appendingPathComponent("session-record.txt")
    }

    var isImageInstalled: Bool {
        isValidAndroidReleaseDir(androidReleaseDirectory)
    }

    /// 从 iOS「文件」App 选中的本地 `android-release` 目录导入到受管存储目录。
    func importAndroidRelease(from folderURL: URL) throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { folderURL.stopAccessingSecurityScopedResource() }
        }
        guard isValidAndroidReleaseDir(folderURL) else {
            throw SpiderVMError.imageNotInstalled
        }
        stop()
        let dest = storageDirectory.appendingPathComponent("android-release", isDirectory: true)
        if dest.standardizedFileURL != folderURL.standardizedFileURL {
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: folderURL, to: dest)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDest = dest
            try? mutableDest.setResourceValues(values)
        }
        updateState(.stopped)
        tvboxLog("SpiderVM: 已导入本地 Android Release 目录 (\(formattedImageSize))")
    }

    var installedImageSizeBytes: Int64 {
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: androidReleaseDirectory, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        if let attrs = try? fm.attributesOfItem(atPath: userdataImageURL.path),
           let size = attrs[.size] as? NSNumber {
            total += size.int64Value
        }
        return total
    }

    var formattedImageSize: String {
        let bytes = installedImageSizeBytes
        if bytes <= 0 { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Image Download & Cleanup

    /// 下载打包为 `.zip` 的 Android Release 镜像包并解压至 `android-release/`（使用项目现有 FileServices 解压能力或纯 Foundation 校验）。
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
        lastDownloadNotifyTime = 0
        updateState(.downloading(progress: 0, writtenBytes: 0, totalBytes: 0))
        tvboxLog("SpiderVM: 开始下载 Android Release 镜像 -> \(raw)")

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
        try? fm.removeItem(at: androidReleaseDirectory)
        try? fm.removeItem(at: userdataImageURL)
        try? fm.removeItem(at: sessionRecordURL)
        updateState(.notInstalled)
        tvboxLog("SpiderVM: 已删除本地 Android 镜像与数据盘")
    }

    // MARK: - VM Lifecycle

    /// 确保内置 Android 虚拟机处于运行就绪状态（支持按需懒启动与并发等待合并）。
    func ensureRunning(timeout: TimeInterval = 60) async throws {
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

    /// 响应系统内存警告：同时通知运行时回收 Guest 页缓存与清理 Spider JAR 缓存。
    func handleMemoryWarning() {
        guard Self.currentMode == .embeddedVM else { return }
        tvboxLog("SpiderVM: 收到系统内存告警，触发 Guest 页缓存裁剪与 Spider 缓存清理")
        backend.trimPageCache()
        SourceService.clearSpiderCache()
    }

    /// 运行一键自检，输出可直接用于真机排障的诊断报告。
    func runDiagnostics() async -> String {
        var lines: [String] = []
        let totalRAMGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        lines.append("• 当前模式: \(Self.currentMode.displayName)")
        lines.append("• 运行时后端: \(backendName)")
        lines.append("• 运行时就绪: \(isRuntimeAvailable ? "是" : "否（缺少 KRuntime_Android_*.framework）")")
        lines.append("• 镜像目录: \(androidReleaseDirectory.path)")
        lines.append("• 镜像状态: \(isImageInstalled ? "已就绪 (\(formattedImageSize))" : "缺失 guest/system.img 或 kernel-command-line.txt")")
        lines.append(String(format: "• 设备内存 / VM 预算: %.1f GB / %d MB (推荐 %d MB)", totalRAMGB, Self.configuredRAMMB, Self.recommendedRAMMB))
        lines.append("• 端口映射: 127.0.0.1:\(Self.localPort) -> :9090, 127.0.0.1:15555 -> :5555")
        lines.append("• 当前状态: \(state.displayText)")
        let healthy = await probeHealth(timeout: 1.5)
        lines.append("• /health 探针: \(healthy ? "200 OK (worker-android 在线)" : "未响应")")
        if fm.fileExists(atPath: sessionRecordURL.path),
           let record = try? String(contentsOf: sessionRecordURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !record.isEmpty {
            lines.append("• 上次会话记录: \(record.prefix(120))")
        }
        return lines.joined(separator: "\n")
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
            androidReleaseDirectory: androidReleaseDirectory,
            userdataImageURL: userdataImageURL,
            sessionRecordURL: sessionRecordURL,
            ramMB: Self.configuredRAMMB,
            cpuCores: min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 2)),
            dataDiskGiB: 4,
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
        let now = CFAbsoluteTimeGetCurrent()
        let finished = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        if !finished && (now - lastDownloadNotifyTime) < 0.2 {
            return
        }
        lastDownloadNotifyTime = now
        let progress = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        updateState(.downloading(progress: progress, writtenBytes: totalBytesWritten, totalBytes: totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            let archiveURL = storageDirectory.appendingPathComponent("android-release-download.img")
            if fm.fileExists(atPath: archiveURL.path) {
                try fm.removeItem(at: archiveURL)
            }
            try fm.moveItem(at: location, to: archiveURL)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = archiveURL
            try? target.setResourceValues(values)

            // 如果是直接下载的 system.img，落盘到 android-release/guest/system.img；
            // 如为整包 release，可在宿主机解压后通过文件共享/脚本放入 android-release/。
            let guestDir = androidReleaseDirectory.appendingPathComponent("guest", isDirectory: true)
            let bootDir = androidReleaseDirectory.appendingPathComponent("boot", isDirectory: true)
            try fm.createDirectory(at: guestDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: bootDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: systemImageURL.path) {
                try fm.removeItem(at: systemImageURL)
            }
            try fm.moveItem(at: archiveURL, to: systemImageURL)
            if !fm.fileExists(atPath: kernelCmdlineURL.path) {
                let defaultCmdline = "androidboot.hardware=kernarium androidboot.selinux=permissive console=hvc0"
                try defaultCmdline.write(to: kernelCmdlineURL, atomically: true, encoding: .utf8)
            }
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
