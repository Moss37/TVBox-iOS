import CryptoKit
import Foundation
import zlib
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
    case extracting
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
        case .extracting:
            return "正在解压 Android 镜像..."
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
    let adbPublicKeyBase64: String?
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
    var isRunLoopActive: Bool { get }
    var recentConsoleSummary: String { get }
    var onExit: ((Int32) -> Void)? { get set }
    func start(config: SpiderVMRuntimeConfig) throws
    func stop()
    func suspend()
    func resume() throws
    func trimPageCache()
    func connectVsock(port: UInt32, timeoutMs: UInt32) -> Int32
    func checkPortForwardsSummary() -> String
}

#if os(iOS)
private func kernariumConsoleCallback(_ context: UnsafeMutableRawPointer?, _ buffer: UnsafeRawPointer?, _ length: Int) {
    guard let buffer, length > 0 else { return }
    let data = Data(bytes: buffer, count: length)
    if let text = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
       !text.isEmpty {
        tvboxLog("Kernarium", text)
        if let context {
            let backend = Unmanaged<KernariumDynamicVMBackend>.fromOpaque(context).takeUnretainedValue()
            backend.appendConsoleLog(text)
        }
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
    private var consoleRing: [String] = []
    private var stderrCaptureInstalled = false
    var onExit: ((Int32) -> Void)?

    var isRunLoopActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return runThread != nil
    }

    var recentConsoleSummary: String {
        lock.lock()
        defer { lock.unlock() }
        return consoleRing.suffix(4).joined(separator: " | ")
    }

    func appendConsoleLog(_ text: String) {
        lock.lock()
        consoleRing.append(String(text.prefix(160)))
        if consoleRing.count > 20 {
            consoleRing.removeFirst(consoleRing.count - 20)
        }
        lock.unlock()
    }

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
        guard let handle = dlopen(binaryURL.path, RTLD_NOW | RTLD_GLOBAL) else {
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
        installStderrCaptureIfNeeded()
        let api = try loadAPIIfNeeded()
        stop()

        // 1. 内存规划与页缓存回收（传 0 使用系统真实 4096 MiB 上限；关闭后台降频防止无头 Guest 休眠导致 /health 超时）
        api.pointee.set_memory_planning_limit?(0)
        _ = api.pointee.set_page_cache_trimming?(1)
        _ = api.pointee.set_gpu_hold?(0)
        _ = api.pointee.set_background_throttle?(0)
        let selfCtx = Unmanaged.passUnretained(self).toOpaque()
        api.pointee.set_console_output_callback?(kernariumConsoleCallback, selfCtx)

        // 2. 配置 libslirp TCP 端口转发：仅保留 15555 -> 5555 给外部 ADB 调试；
        //    worker-android HTTP (127.0.0.1:<hostPort> -> guest:127.0.0.1:<guestPort>) 由 SpiderVMVsockTCPTunnel
        //    直连 vsock:5555 转发，彻底绕开 libslirp / buried_eth0 / wlan0 路由超时问题。
        _ = api.pointee.enable_port_forwarding?(1)
        let desiredForwards: [kernarium_runtime_port_forward] = [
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
            let adbKeyCStr = config.adbPublicKeyBase64.flatMap { strdup($0) }
            defer {
                free(releaseCStr)
                free(dataCStr)
                free(sessionCStr)
                free(tzCStr)
                if let adbKeyCStr { free(adbKeyCStr) }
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
            if let adbKeyCStr {
                boot.android_adb_public_key = UnsafePointer(adbKeyCStr)
            }
            // JIT 可用时自动启用，否则无感回退到无 JIT gadget 解释器
            boot.use_jit = UInt32(KERNARIUM_RUNTIME_ENGINE_JIT)
            boot.android_host_features = 0
            boot.android_camera_mode = UInt32(KERNARIUM_RUNTIME_ANDROID_CAMERA_BLOCKED)
            boot.android_aot_disabled = 0
            boot.android_root = 0
            boot.android_safe_mode = 0

            let rc = runFn(metalView, &boot)
            tvboxLog("SpiderVM: Kernarium run() 退出, rc=\(rc)")
            self?.clearRunThread()
            self?.onExit?(rc)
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

    func connectVsock(port: UInt32, timeoutMs: UInt32) -> Int32 {
        lock.lock()
        let api = apiPtr
        lock.unlock()
        return api?.pointee.connect_vsock?(port, timeoutMs) ?? -1
    }

    func checkPortForwardsSummary() -> String {
        lock.lock()
        let api = apiPtr
        lock.unlock()
        _ = api?.pointee.check_port_forwards?()
        var states = [kernarium_runtime_port_forward_state](repeating: kernarium_runtime_port_forward_state(), count: 16)
        let count = states.withUnsafeMutableBufferPointer { buf -> Int32 in
            api?.pointee.port_forward_states?(buf.baseAddress, buf.count) ?? -1
        }
        guard count > 0 else { return "count=\(count)" }
        return states.prefix(Int(count)).map { st in
            "\(st.forward.host_port)->\(st.forward.guest_port)(listening=\(st.listening),err=\(st.error),wait=\(st.waiting_for_resume))"
        }.joined(separator: ", ")
    }

    private func clearRunThread() {
        lock.lock()
        runThread = nil
        lock.unlock()
    }

    /// 捕获 Kernarium / UML ELF 输出到 stderr 的诊断行并写入 tvboxLog 与 consoleRing。
    private func installStderrCaptureIfNeeded() {
        lock.lock()
        if stderrCaptureInstalled {
            lock.unlock()
            return
        }
        stderrCaptureInstalled = true
        lock.unlock()

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return }
        let readFD = fds[0]
        let writeFD = fds[1]
        let origStderr = dup(STDERR_FILENO)
        dup2(writeFD, STDERR_FILENO)
        close(writeFD)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(readFD, &buf, buf.count)
                if n <= 0 { break }
                if origStderr >= 0 {
                    _ = write(origStderr, &buf, n)
                }
                let text = String(decoding: buf[0..<n], as: UTF8.self)
                for line in text.split(separator: "\n") {
                    let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !s.isEmpty else { continue }
                    if s.contains("Kernarium") || s.contains("UML") || s.contains("ELF") || s.contains("error") || s.contains("fail") {
                        tvboxLog("Kernarium[stderr]", s)
                        self?.appendConsoleLog(s)
                    }
                }
            }
            close(readFD)
            if origStderr >= 0 { close(origStderr) }
        }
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
    var isRunLoopActive: Bool { false }
    var recentConsoleSummary: String { "" }
    var onExit: ((Int32) -> Void)?

    func start(config: SpiderVMRuntimeConfig) throws {
        throw SpiderVMError.runtimeUnavailable("当前平台请使用「远程代理服务器」模式")
    }

    func stop() {}
    func suspend() {}
    func resume() throws {
        throw SpiderVMError.runtimeUnavailable("当前平台不支持内置 Android 虚拟机")
    }
    func trimPageCache() {}
    func connectVsock(port: UInt32, timeoutMs: UInt32) -> Int32 { -1 }
    func checkPortForwardsSummary() -> String { "unavailable" }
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
    private var lastHealthError: String = ""
    private var lastHealthyTime: CFAbsoluteTime = 0
    private var lastMemoryTrimTime: CFAbsoluteTime = 0
    private var _bootStageText: String = "内置虚拟机启动中…"
    private var vsockTunnel: SpiderVMVsockTCPTunnel?
    private var hostHTTPProxyRelay: SpiderVMHostHTTPProxyRelay?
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
            let raw = UserDefaults.standard.string(forKey: HawkConfig.SPIDER_PROXY_MODE) ?? SpiderProxyMode.embeddedVM.rawValue
            return SpiderProxyMode(rawValue: raw) ?? .embeddedVM
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: HawkConfig.SPIDER_PROXY_MODE)
            if newValue == .remote {
                shared.stop()
            } else {
                shared.autoStartIfReady()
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

    /// 对外展示的当前细粒度状态文案（供首页全屏 loading 遮罩实时分阶段显示）。
    var currentStageMessage: String {
        lock.lock()
        let st = _state
        let stage = _bootStageText
        lock.unlock()
        switch st {
        case .booting:
            return stage.isEmpty ? "内置虚拟机启动中…" : stage
        case .downloading, .extracting:
            return st.displayText
        case .running:
            return "首页分类加载中…"
        default:
            return st.displayText
        }
    }

    private func updateBootStage(_ text: String) {
        lock.lock()
        let changed = (_bootStageText != text)
        _bootStageText = text
        lock.unlock()
        if changed {
            postStateChanged()
        }
    }

    /// 按设备物理内存自动分档的差异化资源画像（低内存旧机型自动启用方案 1 无头省内存裁剪）。
    struct DeviceProfile {
        let tierName: String
        let ramMB: Int
        let cpuCores: Int
        let dataDiskGiB: Int
        let lowMemoryTrimEnabled: Bool
    }

    static var deviceProfile: DeviceProfile {
        let totalGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        if totalGB <= 3.5 {
            return DeviceProfile(tierName: "纯ART极省", ramMB: 256, cpuCores: 2, dataDiskGiB: 4, lowMemoryTrimEnabled: true)
        } else if totalGB <= 5.5 {
            // 4GB 内存机型（iPhone XS Max / 11 / 12 / 13 / 14）：纯 ART 无头仅需 320MB + 4 vCPU，兼顾无 AOT 机型启动速度与零 Jetsam
            return DeviceProfile(tierName: "纯ART-4GB", ramMB: 320, cpuCores: 4, dataDiskGiB: 4, lowMemoryTrimEnabled: true)
        } else if totalGB <= 7.5 {
            // 6GB 内存机型（iPhone 13 Pro Max 等）：纯 ART 无头仅需 384MB + 4 vCPU
            return DeviceProfile(tierName: "纯ART均衡", ramMB: 384, cpuCores: 4, dataDiskGiB: 4, lowMemoryTrimEnabled: true)
        } else {
            return DeviceProfile(tierName: "纯ART高性能", ramMB: 512, cpuCores: 4, dataDiskGiB: 0, lowMemoryTrimEnabled: false)
        }
    }

    /// 按设备物理内存自动计算安全的 RAM 预算（满足 Kernarium 64 MiB 步长对齐规则）。
    private static func currentHostMemorySummary() -> String {
        #if os(iOS)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let fpMiB = info.phys_footprint / (1024 * 1024)
            let remMiB = info.limit_bytes_remaining / (1024 * 1024)
            return "footprint=\(fpMiB)MiB, remaining=\(remMiB)MiB"
        }
        #endif
        return "unavailable"
    }

    static var recommendedRAMMB: Int {
        deviceProfile.ramMB
    }

    /// 当设备处于低内存分档或用户手动将内存上限调至 ≤ 1024MB 时，启用方案 1 无头精简优化。
    static var shouldApplyLowMemoryTrim: Bool {
        deviceProfile.lowMemoryTrimEnabled || configuredRAMMB <= 1024
    }

    static var configuredRAMMB: Int {
        get {
            let saved = UserDefaults.standard.integer(forKey: HawkConfig.SPIDER_VM_RAM_MB)
            let raw = saved >= 256 ? min(saved, 3072) : recommendedRAMMB
            // Kernarium 严格校验 (mib - 512) % 64 == 0
            return 512 + ((raw - 512) / 64) * 64
        }
        set {
            UserDefaults.standard.set(max(0, min(newValue, 3072)), forKey: HawkConfig.SPIDER_VM_RAM_MB)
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

    /// 必须使用无空格路径：Kernarium UBD 内核参数校验 (usable_ubd_path) 禁止路径包含空格，
    /// 因此不能放在 `Library/Application Support/`，改为 `Library/SpiderVM/`（并自动原子迁移旧目录）。
    var storageDirectory: URL {
        let libDir = fm.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = libDir.appendingPathComponent("SpiderVM", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
        }
        // 自动迁移旧版 `Library/Application Support/SpiderVM/android-release`（同盘原子重命名，零耗时）
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let legacyRelease = appSupport.appendingPathComponent("SpiderVM/android-release", isDirectory: true)
            let newRelease = dir.appendingPathComponent("android-release", isDirectory: true)
            if fm.fileExists(atPath: legacyRelease.path), !fm.fileExists(atPath: newRelease.path) {
                try? fm.moveItem(at: legacyRelease, to: newRelease)
            }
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
        let layout = dir.appendingPathComponent("guest/partition-layout.json")
        let cmdline = dir.appendingPathComponent("boot/kernel-command-line.txt")
        guard fm.fileExists(atPath: sysImg.path),
              fm.fileExists(atPath: layout.path),
              fm.fileExists(atPath: cmdline.path),
              let attrs = try? fm.attributesOfItem(atPath: sysImg.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 1024 * 1024 else {
            return false
        }
        // 拒绝误将未解压的 .tar.gz（gzip 魔数 0x1f 0x8b）当作 system.img
        if let fh = try? FileHandle(forReadingFrom: sysImg) {
            defer { try? fh.close() }
            if let head = try? fh.read(upToCount: 2), head.count == 2, head[0] == 0x1F, head[1] == 0x8B {
                return false
            }
        }
        return true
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

    /// App 启动时自动准备内置虚拟机：
    /// - 镜像已就位：直接后台拉起；
    /// - 镜像尚未下载：自动开始下载镜像，下载解压完成后立即启动虚拟机。
    func autoStartIfReady() {
        guard Self.currentMode == .embeddedVM, isRuntimeAvailable else { return }
        switch state {
        case .running, .booting, .downloading:
            return
        default:
            break
        }
        if isImageInstalled {
            tvboxLog("SpiderVM: 已启用内置虚拟机且环境就绪，App 启动时自动拉起")
            Task.detached(priority: .utility) { [weak self] in
                do {
                    try await self?.ensureRunning()
                } catch {
                    tvboxLog("SpiderVM: 自动启动失败: \(error.localizedDescription)")
                }
            }
            return
        }
        tvboxLog("SpiderVM: 内置虚拟机镜像未安装，App 启动后自动开始下载")
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try await self.downloadImage()
                guard Self.currentMode == .embeddedVM, self.isImageInstalled else { return }
                tvboxLog("SpiderVM: 镜像自动下载完成，立即启动内置虚拟机")
                try await self.ensureRunning()
            } catch {
                tvboxLog("SpiderVM: 自动下载或启动失败: \(error.localizedDescription)")
            }
        }
    }

    /// 确保内置 Android 虚拟机处于运行就绪状态（支持 15s 健康缓存、单飞合并与按需热拉活，防止全源并发搜索雪崩）。
    /// 在正常业务请求成功返回后刷新健康时间戳，避免连续切分类/进详情前重复发 /health 探活阻塞 1~2 秒。
    func markHealthy() {
        lock.lock()
        if _state == .running {
            lastHealthyTime = CFAbsoluteTimeGetCurrent()
        }
        lock.unlock()
    }

    /// 当业务请求遭遇连接中断 (-1005) 或连接被拒 (-1004) 时立即失效健康缓存，迫使下一次 ensureRunning() 立刻探活并热拉活 WorkerService。
    func invalidateHealthCache() {
        lock.lock()
        lastHealthyTime = 0
        lock.unlock()
    }

    func ensureRunning(timeout: TimeInterval = 60) async throws {
        // 快速路径：运行中且 120 秒内刚确认健康，直接放行，避免切分类与全源搜索反复发 /health 探针
        lock.lock()
        let fastRunning = (_state == .running)
        let recentHealthy = (CFAbsoluteTimeGetCurrent() - lastHealthyTime) < 120.0
        let tunnelAlive = (vsockTunnel?.isListening == true)
        let existingTask = activeBootTask
        lock.unlock()

        if fastRunning && recentHealthy && tunnelAlive && existingTask == nil {
            return
        }

        // 所有需要探测、热拉活、恢复或冷启动的路径统一走单飞任务合并，绝不允许多个并发请求同时重启 VM
        let task: Task<Void, Error>
        lock.lock()
        if let existing = activeBootTask {
            task = existing
        } else {
            let newTask = Task<Void, Error> { [weak self] in
                guard let self else { throw SpiderVMError.cancelled }
                try await self.performEnsureRunningLocked(timeout: timeout)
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

    private func performEnsureRunningLocked(timeout: TimeInterval) async throws {
        if case .running = state {
            if await probeHealth(timeout: 3.0) {
                return
            }
            if backend.isRunLoopActive {
                tvboxLog("SpiderVM: /health 未响应但 Android 仍在运行，尝试通过 ADB 热拉活 WorkerService")
                if await reviveWorkerServiceIfPossible() {
                    return
                }
                // 虚拟机主循环仍在运行，再给一次宽松探针机会，避免高并发负载下误杀整个虚拟机
                if await probeHealth(timeout: 5.0) {
                    return
                }
            }
            tvboxLog("SpiderVM: 健康检查失败，尝试重启虚拟机")
            stopWithoutCancellingBootTask()
        }

        if case .suspended = state {
            do {
                try backend.resume()
                updateState(.running)
                // iOS 后台挂起会回收本地监听 socket，唤醒后必须立刻重建 127.0.0.1:9090 隧道与反向 HTTP 中继
                restartHostTunnels(hostPort: Self.localPort, guestPort: 9090)
                if await probeHealth(timeout: 4.0) {
                    return
                }
                if backend.isRunLoopActive {
                    tvboxLog("SpiderVM: 唤醒后 /health 暂未响应，尝试热拉活 WorkerService")
                    if await reviveWorkerServiceIfPossible() {
                        return
                    }
                    if await probeHealth(timeout: 4.0) {
                        return
                    }
                }
                tvboxLog("SpiderVM: 唤醒后健康检查仍失败，清理后执行冷启动")
                stopWithoutCancellingBootTask()
            } catch {
                tvboxLog("SpiderVM: 恢复挂起失败(\(error.localizedDescription))，执行冷启动")
                stopWithoutCancellingBootTask()
            }
        }

        try await performBoot(timeout: timeout)
    }

    private func stopWithoutCancellingBootTask() {
        lock.lock()
        lastHealthyTime = 0
        let tunnel = vsockTunnel
        vsockTunnel = nil
        let relay = hostHTTPProxyRelay
        hostHTTPProxyRelay = nil
        lock.unlock()
        tunnel?.stop()
        relay?.stop()
        backend.stop()
        updateState(isImageInstalled ? .stopped : .notInstalled)
    }

    func stop() {
        lock.lock()
        lastHealthyTime = 0
        let bootTask = activeBootTask
        activeBootTask = nil
        let tunnel = vsockTunnel
        vsockTunnel = nil
        let relay = hostHTTPProxyRelay
        hostHTTPProxyRelay = nil
        lock.unlock()
        bootTask?.cancel()
        tunnel?.stop()
        relay?.stop()
        backend.stop()
        updateState(isImageInstalled ? .stopped : .notInstalled)
    }

    func suspendIfRunning() {
        guard case .running = state else { return }
        lock.lock()
        lastHealthyTime = 0
        lock.unlock()
        backend.suspend()
        updateState(.suspended)
        tvboxLog("SpiderVM: 已挂起虚拟机以降低后台功耗")
    }

    /// 回到前台时若虚拟机处于挂起态则立即恢复运行。
    func resumeIfSuspended() {
        guard case .suspended = state else { return }
        do {
            try backend.resume()
            updateState(.running)
            tvboxLog("SpiderVM: 回到前台，已恢复虚拟机运行")
        } catch {
            tvboxLog("SpiderVM: 恢复挂起虚拟机失败: \(error.localizedDescription)")
        }
    }

    /// 响应系统内存警告：节流触发 Guest 页缓存裁剪；绝不清空已加载的 Spider/DexClassLoader 缓存（避免反复重跑 40s 的 Init.init）。
    func handleMemoryWarning() {
        guard Self.currentMode == .embeddedVM else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let shouldTrim = (now - lastMemoryTrimTime) >= 20.0
        if shouldTrim {
            lastMemoryTrimTime = now
        }
        lock.unlock()
        guard shouldTrim else { return }
        tvboxLog("SpiderVM: 收到系统内存告警，触发 Guest 页缓存裁剪 (保留 Spider 缓存)")
        backend.trimPageCache()
    }

    /// 运行一键自检，输出可直接用于真机排障的诊断报告。
    func runDiagnostics() async -> String {
        var lines: [String] = []
        let totalRAMGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        lines.append("• 当前模式: \(Self.currentMode.displayName)")
        lines.append("• 设备内存档位: \(Self.deviceProfile.tierName) (推荐 \(Self.recommendedRAMMB)MB / 当前 \(Self.configuredRAMMB)MB / 无头省内存裁剪: \(Self.shouldApplyLowMemoryTrim ? "开启" : "关闭"))")
        lines.append("• 运行时后端: \(backendName)")
        lines.append("• 运行时就绪: \(isRuntimeAvailable ? "是" : "否（缺少 KRuntime_Android_*.framework）")")
        lines.append("• 镜像目录: \(androidReleaseDirectory.path)")
        lines.append("• 镜像状态: \(isImageInstalled ? "已就绪 (\(formattedImageSize))" : "无效（需完整的 guest/system.img + partition-layout.json + boot/kernel-command-line.txt）")")
        lines.append(String(format: "• 设备内存 / VM 预算: %.1f GB / %d MB (推荐 %d MB)", totalRAMGB, Self.configuredRAMMB, Self.recommendedRAMMB))
        lines.append("• 端口映射: 127.0.0.1:\(Self.localPort) -> :9090, 127.0.0.1:15555 -> :5555")
        lines.append("• 当前状态: \(state.displayText)")
        let healthy = await probeHealth(timeout: 2.0)
        if healthy {
            lines.append("• /health 探针: 200 OK (worker-android 在线)")
        } else {
            let reason = lastHealthError.isEmpty ? "未响应" : lastHealthError
            lines.append("• /health 探针: 未响应 (\(reason))")
        }
        if backend.isRunLoopActive {
            let tunnelStatus = (vsockTunnel?.isListening == true) ? "运行中 (127.0.0.1:\(Self.localPort) -> vsock:5555 -> guest:9090)" : "未启动"
            lines.append("• Vsock TCP 隧道: \(tunnelStatus)")
            lines.append("• 端口转发状态: \(backend.checkPortForwardsSummary())")
            if let guestInfo = await probeGuestWorkerViaADB() {
                lines.append("• Guest 实时状态: \(guestInfo)")
            }
        }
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

        let adbKeyPair = try? SpiderVMAdbKeyPair.loadOrCreate(in: storageDirectory)
        let profile = Self.deviceProfile
        let cores = min(profile.cpuCores, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
        let config = SpiderVMRuntimeConfig(
            storageDirectory: storageDirectory,
            androidReleaseDirectory: androidReleaseDirectory,
            userdataImageURL: userdataImageURL,
            sessionRecordURL: sessionRecordURL,
            adbPublicKeyBase64: adbKeyPair?.androidPublicKeyBase64,
            ramMB: Self.configuredRAMMB,
            cpuCores: cores,
            dataDiskGiB: profile.dataDiskGiB,
            hostPort: Self.localPort,
            guestPort: HawkConfig.SPIDER_VM_DEFAULT_PORT,
            headless: true
        )

        updateBootStage("内置虚拟机启动中…")
        updateState(.booting)
        tvboxLog("SpiderVM: 启动无头 Android 虚拟机 (档位=\(profile.tierName), RAM=\(config.ramMB)MB, CPU=\(config.cpuCores), disk=\(config.dataDiskGiB)GiB, trim=\(Self.shouldApplyLowMemoryTrim), port=\(config.hostPort)->\(config.guestPort))")

        let exitLock = NSLock()
        var exitedCode: Int32?
        backend.onExit = { [weak self] rc in
            exitLock.lock()
            exitedCode = rc
            exitLock.unlock()
            if let self, self.state.isRunning {
                self.updateState(.failed("虚拟机进程已退出 (rc=\(rc))"))
            }
        }

        do {
            try backend.start(config: config)
        } catch {
            let vmErr = (error as? SpiderVMError) ?? .backendFailure(error.localizedDescription)
            updateState(.failed(vmErr.localizedDescription))
            throw vmErr
        }

        // 启动本地 127.0.0.1:<hostPort> -> vsock:5555 (ADB tcp:<guestPort>) 直通隧道与反向 HTTP 中继
        if let keyPair = adbKeyPair {
            restartHostTunnels(hostPort: config.hostPort, guestPort: config.guestPort, keyPair: keyPair)
        }

        let startTime = Date()
        let deadline = startTime.addingTimeInterval(max(timeout, 300))
        var workerProvisioningStarted = false
        var tickCount = 0

        while Date() < deadline {
            tickCount += 1
            if Task.isCancelled {
                backend.stop()
                updateState(isImageInstalled ? .stopped : .notInstalled)
                throw SpiderVMError.cancelled
            }
            exitLock.lock()
            let earlyExit = exitedCode
            exitLock.unlock()
            if let rc = earlyExit {
                let consoleTail = backend.recentConsoleSummary
                let detail = consoleTail.isEmpty ? "Kernarium run() 提前退出 (rc=\(rc))" : "Kernarium run() 提前退出 (rc=\(rc)): \(consoleTail)"
                let err = SpiderVMError.backendFailure(detail)
                updateState(.failed(detail))
                throw err
            }
            if tickCount % 10 == 0 {
                _ = backend.checkPortForwardsSummary()
            }
            if tickCount % 6 == 0 {
                tvboxLog("SpiderVM[Mem]: \(Self.currentHostMemorySummary())")
            }
            if await probeHealth(timeout: 1.5) {
                updateBootStage("虚拟机已就绪")
                updateState(.running)
                tvboxLog("SpiderVM: worker-android 已就绪 (\(Self.localBaseURL)/health)")
                return
            }

            // 当 Android adbd (vsock 5555) 可连通时，自动静默安装内嵌的 tvbox-worker.apk 并拉起 WorkerService
            if !workerProvisioningStarted,
               let keyPair = adbKeyPair,
               Date().timeIntervalSince(startTime) >= 2 {
                let probeFD = backend.connectVsock(port: 5555, timeoutMs: 200)
                if probeFD >= 0 {
                    workerProvisioningStarted = true
                    updateBootStage("虚拟机系统启动中…")
                    tvboxLog("SpiderVM: Android adbd (vsock:5555) 已连通，开始自动部署/拉起 worker-android")
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        self?.provisionAndStartWorker(initialFD: probeFD, keyPair: keyPair)
                    }
                }
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }

        if backend.isRunLoopActive {
            updateState(.running)
            tvboxLog("SpiderVM: 虚拟机主循环运行中，worker-android 仍在初始化")
            return
        }

        backend.stop()
        let timeoutErr = SpiderVMError.bootTimeout(timeout)
        updateState(.failed(timeoutErr.localizedDescription))
        throw timeoutErr
    }

    /// 纯 ART 无头启动保障：若精简 init.tvbox.rc 已自启 tvbox_worker 且版本一致则零等待放行，否则兜底拉起 ArtHeadlessMain。
    private func provisionAndStartWorker(initialFD: Int32, keyPair: SpiderVMAdbKeyPair) {
        let client = SpiderVMAdbClient(fd: initialFD, keyPair: keyPair)
        defer { client.closeConnection() }
        do {
            try client.connect()
            let expectedVersionCode = "versionCode=29-art"
            let verStampPath = "/data/local/tmp/.tvbox_art_ver"
            let remoteAPK = "/data/local/tmp/tvbox-worker.apk"
            let dataDir = "/data/local/tmp/tvbox-worker-data"
            let logPath = "/data/local/tmp/art_headless.log"

            // 检查是否运行在精简无头镜像（init.tvbox.rc 已内置 tvbox_worker + dnsproxyd_shim）
            let probeCmd = "echo WORKER=$(pidof com.tvbox.worker 2>/dev/null); echo DNS=$(pidof dnsproxyd_shim 2>/dev/null); echo ZYGOTE=$(pidof zygote64 2>/dev/null); echo SF=$(pidof surfaceflinger 2>/dev/null); echo BUILTIN=$([ -f /system/etc/tvbox/tvbox-worker.apk ] && echo YES || echo NO)"
            let probeOut = ((try? client.shell(probeCmd)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            tvboxLog("SpiderVM[ART]: 状态探针 -> \(probeOut.replacingOccurrences(of: "\n", with: " | "))")

            let hasBuiltin = probeOut.contains("BUILTIN=YES")
            let workerAlreadyRunning = !probeOut.contains("WORKER=\n") && !probeOut.hasPrefix("WORKER= ") && probeOut.contains("WORKER=") && {
                for line in probeOut.split(separator: "\n") where line.hasPrefix("WORKER=") {
                    return line.dropFirst("WORKER=".count).trimmingCharacters(in: .whitespaces).isEmpty == false
                }
                return false
            }()

            if hasBuiltin && workerAlreadyRunning {
                tvboxLog("SpiderVM[ART]: init.tvbox.rc 已原生拉起 tvbox_worker 与 dnsproxyd_shim，无需 ADB 干预")
                return
            }

            if hasBuiltin {
                // 精简无头镜像中 tvbox_worker 由 init.tvbox.rc 在 apexd.status=ready 后原生拉起；
                // 给 init/apexd 留 5s 独占窗口，避免无 AOT 机型提前抢占 CPU 拖垮 apexd，超时后立即 ADB 兜底拉起。
                tvboxLog("SpiderVM[ART]: 等待 init.tvbox.rc 原生就绪 (最多 5s)...")
                var lastCheckOut = ""
                let waitDeadline = Date().addingTimeInterval(5)
                while Date() < waitDeadline {
                    Thread.sleep(forTimeInterval: 0.5)
                    let checkOut = ((try? client.shell("echo APEX=$(getprop apexd.status 2>/dev/null); echo WORKER=$(pidof com.tvbox.worker 2>/dev/null); echo DNS=$(pidof dnsproxyd_shim 2>/dev/null)")) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    lastCheckOut = checkOut
                    var hasWorker = false
                    for line in checkOut.split(separator: "\n") where line.hasPrefix("WORKER=") {
                        hasWorker = !line.dropFirst("WORKER=".count).trimmingCharacters(in: .whitespaces).isEmpty
                    }
                    if hasWorker {
                        tvboxLog("SpiderVM[ART]: init.tvbox.rc 已原生拉起 tvbox_worker -> \(checkOut.replacingOccurrences(of: "\n", with: " | "))")
                        return
                    }
                }
                tvboxLog("SpiderVM[ART]: 5s 等待结束 (\(lastCheckOut.replacingOccurrences(of: "\n", with: " | ")))，走 ADB 兜底拉起")
            }

            // 兜底（旧镜像或 init 尚未拉起）：推送最新 APK 并直接用 app_process64 启动 ArtHeadlessMain
            let stampOut = ((try? client.shell("cat \(verStampPath) 2>/dev/null || true")) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let apkExists = ((try? client.shell("[ -f \(remoteAPK) ] && echo OK || echo NO")) ?? "").contains("OK")
            if !hasBuiltin && (stampOut != expectedVersionCode || !apkExists) {
                if let extracted = extractBundledWorkerAPK() {
                    defer {
                        if extracted.isTemporary {
                            try? fm.removeItem(at: extracted.url)
                        }
                    }
                    updateBootStage("正在部署爬虫引擎…")
                    tvboxLog("SpiderVM[ART]: 推送 \(expectedVersionCode) -> \(remoteAPK)")
                    try client.push(localURL: extracted.url, remotePath: remoteAPK)
                    _ = try? client.shell("chmod 644 \(remoteAPK) && echo '\(expectedVersionCode)' > \(verStampPath)")
                }
            }

            let targetAPK = hasBuiltin ? "/system/etc/tvbox/tvbox-worker.apk" : remoteAPK
            updateBootStage("正在启动纯 ART 爬虫引擎…")
            let launchCmd = """
            rm -f \(logPath); mkdir -p \(dataDir)/lib; \
            [ -f \(dataDir)/lib/libquickjs-android-wrapper.so ] || unzip -o -j \(targetAPK) 'lib/arm64-v8a/*.so' -d \(dataDir)/lib >/dev/null 2>&1 || true; \
            p=$(pidof com.tvbox.worker 2>/dev/null); [ -n "$p" ] && kill -9 $p 2>/dev/null || true; \
            nohup setsid /system/bin/app_process64 \
              -Djava.class.path=\(targetAPK) \
              -Djava.library.path=\(dataDir)/lib \
              -Xmx192m \
              /system/bin \
              com.github.tvbox.osc.headless.ArtHeadlessMain \
              \(targetAPK) \(dataDir) \
              >\(logPath) 2>&1 </dev/null & \
            pid=$!; sleep 0.3; echo LAUNCHED_PID=$pid
            """
            let launchOut = ((try? client.shell(launchCmd)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            tvboxLog("SpiderVM[ART]: \(launchOut)")
        } catch {
            tvboxLog("SpiderVM[ART]: 自动部署 ArtHeadlessMain 失败: \(error.localizedDescription)")
        }
    }

    /// 从加密压缩的 `spider-engine.dat`（AES-256-GCM + LZMA）解包还原 worker APK 至临时文件；
    /// 推送完成后由调用方立即清理临时文件。若未找到 `.dat` 则兼容回退明文 `tvbox-worker.apk`。
    private func extractBundledWorkerAPK() -> (url: URL, isTemporary: Bool)? {
        if let encURL = Bundle.main.url(forResource: "spider-engine", withExtension: "dat") {
            do {
                let raw = try Data(contentsOf: encURL)
                guard raw.count > 8 + 28,
                      raw[0] == 0x54, raw[1] == 0x42, raw[2] == 0x57, raw[3] == 0x45 else {
                    tvboxLog("SpiderVM[ART]: spider-engine.dat 魔数校验失败")
                    return nil
                }
                let keyBytes: [UInt8] = [
                    0x74, 0x76, 0x62, 0x78, 0x2d, 0x61, 0x72, 0x74,
                    0x2d, 0x77, 0x6f, 0x72, 0x6b, 0x65, 0x72, 0x2d,
                    0x6b, 0x65, 0x79, 0x2d, 0x32, 0x30, 0x32, 0x36,
                    0x2d, 0x61, 0x65, 0x73, 0x32, 0x35, 0x36, 0x21,
                ]
                let key = SymmetricKey(data: Data(keyBytes))
                let sealedBox = try AES.GCM.SealedBox(combined: raw.subdata(in: 8..<raw.count))
                let compressed = try AES.GCM.open(sealedBox, using: key)
                let plain = try (compressed as NSData).decompressed(using: .lzma) as Data
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("spider-worker-\(UUID().uuidString).tmp")
                try plain.write(to: tmpURL, options: .atomic)
                return (tmpURL, true)
            } catch {
                tvboxLog("SpiderVM[ART]: 解密 spider-engine.dat 失败: \(error.localizedDescription)")
                return nil
            }
        }
        if let legacy = Bundle.main.url(forResource: "tvbox-worker", withExtension: "apk") {
            return (legacy, false)
        }
        return nil
    }

    private func probeTCPPort(host: String, port: UInt16) -> Bool {
        #if os(iOS) || os(macOS) || os(tvOS)
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return rc == 0
        #else
        return false
        #endif
    }

    /// 当 Android 虚拟机主循环存活但 WorkerService 被系统回收时，通过 vsock ADB 秒级热拉活。
    /// 重建宿主机侧 127.0.0.1:<hostPort> -> vsock:5555 TCP 隧道及反向 HTTP 代理中继。
    /// iOS App 退到后台挂起后内核会回收监听 socket，唤醒或热拉活前必须先释放旧实例再重新绑定。
    private func restartHostTunnels(hostPort: Int, guestPort: Int, keyPair: SpiderVMAdbKeyPair? = nil) {
        guard let kp = keyPair ?? (try? SpiderVMAdbKeyPair.loadOrCreate(in: storageDirectory)) else { return }
        lock.lock()
        let oldTunnel = vsockTunnel
        vsockTunnel = nil
        let oldRelay = hostHTTPProxyRelay
        hostHTTPProxyRelay = nil
        lock.unlock()
        oldTunnel?.stop()
        oldRelay?.stop()

        let tunnel = SpiderVMVsockTCPTunnel(
            localPort: UInt16(hostPort),
            guestPort: UInt16(guestPort),
            keyPair: kp,
            connectVsock: { [weak self] port, timeoutMs in
                self?.backend.connectVsock(port: port, timeoutMs: UInt32(max(100, timeoutMs))) ?? -1
            }
        )
        do {
            try tunnel.start()
            lock.lock()
            vsockTunnel = tunnel
            lock.unlock()
        } catch {
            tvboxLog("SpiderVM[Tunnel]: 启动本地 vsock TCP 隧道失败: \(error.localizedDescription)")
        }

        let relay = SpiderVMHostHTTPProxyRelay(
            guestPort: 9099,
            keyPair: kp,
            connectVsock: { [weak self] port, timeoutMs in
                self?.backend.connectVsock(port: port, timeoutMs: UInt32(timeoutMs)) ?? -1
            }
        )
        lock.lock()
        hostHTTPProxyRelay = relay
        lock.unlock()
        relay.start()
    }

    private func reviveWorkerServiceIfPossible() async -> Bool {
        guard let keyPair = try? SpiderVMAdbKeyPair.loadOrCreate(in: storageDirectory) else { return false }
        lock.lock()
        let tunnelAlive = (vsockTunnel?.isListening == true)
        lock.unlock()
        if !tunnelAlive {
            restartHostTunnels(hostPort: Self.localPort, guestPort: 9090, keyPair: keyPair)
        }
        let fd = backend.connectVsock(port: 5555, timeoutMs: 800)
        guard fd >= 0 else { return false }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let client = SpiderVMAdbClient(fd: fd, keyPair: keyPair)
                defer { client.closeConnection(); cont.resume() }
                do {
                    try client.connect()
                    let remoteAPK = "/data/local/tmp/tvbox-worker.apk"
                    let dataDir = "/data/local/tmp/tvbox-worker-data"
                    let logPath = "/data/local/tmp/art_headless.log"
                    let reviveCmd = """
                    APK=/system/etc/tvbox/tvbox-worker.apk; [ -f \(remoteAPK) ] && APK=\(remoteAPK); \
                    mkdir -p \(dataDir)/lib; \
                    [ -f \(dataDir)/lib/libquickjs-android-wrapper.so ] || unzip -o -j "$APK" 'lib/arm64-v8a/*.so' -d \(dataDir)/lib >/dev/null 2>&1 || true; \
                    p=$(pidof com.tvbox.worker 2>/dev/null); [ -n "$p" ] && kill -9 $p 2>/dev/null || true; \
                    setsid /system/bin/app_process64 -Djava.class.path="$APK" -Djava.library.path=\(dataDir)/lib -Xmx192m /system/bin com.github.tvbox.osc.headless.ArtHeadlessMain "$APK" \(dataDir) >\(logPath) 2>&1 </dev/null & \
                    echo REVIVED_PID=$!
                    """
                    let startRes = ((try? client.shell(reviveCmd)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    tvboxLog("SpiderVM[Revive]: 拉起 ArtHeadlessMain=\(startRes)")
                } catch {
                    tvboxLog("SpiderVM[Revive]: ADB 热拉活失败: \(error.localizedDescription)")
                }
            }
        }
        for _ in 0..<20 {
            if await probeHealth(timeout: 1.0) {
                tvboxLog("SpiderVM: WorkerService 热拉活成功 (http://127.0.0.1:\(Self.localPort)/health)")
                return true
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    /// 通过 vsock:5555 ADB 实时查询 Guest 内 worker 进程、9090 端口监听与网卡 IP，区分 Guest 故障与 libslirp 转发故障。
    /// 抓取 Guest 内 worker-android 最近日志与外网状态，写入 TVBox 宿主机日志便于真机排障。
    func dumpGuestWorkerLogs(reason: String) async {
        guard backend.isRunLoopActive,
              let keyPair = try? SpiderVMAdbKeyPair.loadOrCreate(in: storageDirectory) else { return }
        let fd = backend.connectVsock(port: 5555, timeoutMs: 800)
        guard fd >= 0 else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                let client = SpiderVMAdbClient(fd: fd, keyPair: keyPair)
                defer { client.closeConnection(); cont.resume() }
                do {
                    try client.connect()
                    let cmd = "echo \"ART_PID=$(pidof com.tvbox.worker 2>/dev/null)\"; tail -n 60 /data/local/tmp/art_headless.log 2>&1 || true"
                    let out = try client.shell(cmd).trimmingCharacters(in: .whitespacesAndNewlines)
                    if out.isEmpty {
                        tvboxLog("SpiderVM[GuestLog:\(reason)]: (无匹配异常行)")
                    } else {
                        for line in out.split(separator: "\n") {
                            tvboxLog("SpiderVM[GuestErr]: \(line)")
                        }
                    }
                } catch {
                    tvboxLog("SpiderVM[GuestLog:\(reason)] 抓取失败: \(error.localizedDescription)")
                }
            }
        }
    }

    private func probeGuestWorkerViaADB() async -> String? {
        guard let keyPair = try? SpiderVMAdbKeyPair.loadOrCreate(in: storageDirectory) else { return nil }
        let fd = backend.connectVsock(port: 5555, timeoutMs: 500)
        guard fd >= 0 else { return "vsock:5555 未连通" }
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let client = SpiderVMAdbClient(fd: fd, keyPair: keyPair)
                defer { client.closeConnection() }
                do {
                    try client.connect()
                    let cmd = "p=$(pidof com.tvbox.worker); t=$(grep -i 2382 /proc/net/tcp /proc/net/tcp6 2>/dev/null | wc -l); i=$(ip -4 addr show eth0 2>/dev/null | grep -oE 'inet [0-9.]+' | head -1); echo \"pid=${p:-none} listen9090=$t $i\""
                    let out = try client.shell(cmd).trimmingCharacters(in: .whitespacesAndNewlines)
                    tvboxLog("SpiderVM[Diag]: \(out)")
                    cont.resume(returning: out)
                } catch {
                    cont.resume(returning: "ADB 失败: \(error.localizedDescription)")
                }
            }
        }
    }

    private func probeHealth(timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: "\(Self.localBaseURL)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("close", forHTTPHeaderField: "Connection")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if (200...299).contains(http.statusCode) {
                    lock.lock()
                    lastHealthError = ""
                    lastHealthyTime = CFAbsoluteTimeGetCurrent()
                    lock.unlock()
                    return true
                }
                lastHealthError = "HTTP \(http.statusCode)"
                return false
            }
            lastHealthError = "非 HTTP 响应"
            return false
        } catch {
            lastHealthError = error.localizedDescription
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
            let archiveURL = storageDirectory.appendingPathComponent("android-release-download.tmp")
            if fm.fileExists(atPath: archiveURL.path) {
                try fm.removeItem(at: archiveURL)
            }
            try fm.moveItem(at: location, to: archiveURL)
            defer { try? fm.removeItem(at: archiveURL) }

            let isGzip: Bool = {
                guard let fh = try? FileHandle(forReadingFrom: archiveURL) else { return false }
                defer { try? fh.close() }
                guard let head = try? fh.read(upToCount: 2), head.count == 2 else { return false }
                return head[0] == 0x1F && head[1] == 0x8B
            }()

            let destRoot = storageDirectory.appendingPathComponent("android-release", isDirectory: true)
            if fm.fileExists(atPath: destRoot.path) {
                try fm.removeItem(at: destRoot)
            }
            try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

            if isGzip {
                updateState(.extracting)
                tvboxLog("SpiderVM: 检测到 .tar.gz 压缩包，开始流式解压至 \(destRoot.path)")
                try TarGzExtractor.extract(archiveURL: archiveURL, to: destRoot)
                // 若解包后多了一层顶目录（例如 lineage24-.../guest/system.img），自动扁平化
                if !isValidAndroidReleaseDir(destRoot),
                   let children = try? fm.contentsOfDirectory(at: destRoot, includingPropertiesForKeys: nil) {
                    if let nested = children.first(where: { isValidAndroidReleaseDir($0) }) {
                        let tmpSwap = storageDirectory.appendingPathComponent("android-release-swap", isDirectory: true)
                        try? fm.removeItem(at: tmpSwap)
                        try fm.moveItem(at: nested, to: tmpSwap)
                        try fm.removeItem(at: destRoot)
                        try fm.moveItem(at: tmpSwap, to: destRoot)
                    }
                }
                guard isValidAndroidReleaseDir(destRoot) else {
                    throw SpiderVMError.downloadFailed("压缩包解压后缺少 guest/system.img、partition-layout.json 或 boot/kernel-command-line.txt")
                }
            } else {
                // 非压缩包：直接视为裸 system.img
                let guestDir = destRoot.appendingPathComponent("guest", isDirectory: true)
                let bootDir = destRoot.appendingPathComponent("boot", isDirectory: true)
                try fm.createDirectory(at: guestDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: bootDir, withIntermediateDirectories: true)
                try fm.moveItem(at: archiveURL, to: guestDir.appendingPathComponent("system.img"))
                let defaultCmdline = "androidboot.hardware=kernarium androidboot.selinux=permissive console=hvc0"
                try defaultCmdline.write(to: bootDir.appendingPathComponent("kernel-command-line.txt"), atomically: true, encoding: .utf8)
            }

            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDest = destRoot
            try? mutableDest.setResourceValues(values)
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

// MARK: - Low-Memory Streaming .tar.gz Extractor (zlib)

private enum TarGzExtractor {
    static func extract(archiveURL: URL, to destinationDir: URL) throws {
        guard let gz = gzopen(archiveURL.path, "rb") else {
            throw SpiderVMError.downloadFailed("无法打开 gzip 压缩包")
        }
        defer { gzclose(gz) }
        gzbuffer(gz, 256 * 1024)

        let fm = FileManager.default
        var header = [UInt8](repeating: 0, count: 512)
        var copyBuf = [UInt8](repeating: 0, count: 256 * 1024)
        var pendingLongName: String?

        while true {
            let n = readFully(gz: gz, into: &header, count: 512)
            if n == 0 { break }
            guard n == 512 else {
                throw SpiderVMError.downloadFailed("tar 头不完整（文件可能已损坏）")
            }
            if header.allSatisfy({ $0 == 0 }) {
                break
            }

            let size = parseOctal(header[124..<136])
            let typeFlag = header[156]
            let rawName = parseCString(header[0..<100])
            let prefix = parseCString(header[345..<500])
            let entryName = pendingLongName ?? (prefix.isEmpty ? rawName : "\(prefix)/\(rawName)")
            pendingLongName = nil

            let pad = (512 - (size % 512)) % 512

            // GNU LongName ('L')
            if typeFlag == UInt8(ascii: "L") {
                var nameBytes = [UInt8](repeating: 0, count: Int(size))
                if size > 0 {
                    _ = readFully(gz: gz, into: &nameBytes, count: Int(size))
                }
                skipBytes(gz: gz, count: pad, scratch: &copyBuf)
                pendingLongName = parseCString(nameBytes[...])
                continue
            }

            // 规范化路径并防止目录穿越
            let cleanComponents = entryName
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }

            // 忽略 PAX 扩展头 ('x'/'g') 等非普通文件/目录项
            let isRegularFile = (typeFlag == 0 || typeFlag == UInt8(ascii: "0"))
            let isDirectory = (typeFlag == UInt8(ascii: "5"))

            if cleanComponents.isEmpty || (!isRegularFile && !isDirectory) {
                skipBytes(gz: gz, count: size + pad, scratch: &copyBuf)
                continue
            }

            let outURL = cleanComponents.reduce(destinationDir) { $0.appendingPathComponent($1) }
            if isDirectory {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
                skipBytes(gz: gz, count: size + pad, scratch: &copyBuf)
                continue
            }

            try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: outURL.path) {
                try fm.removeItem(at: outURL)
            }
            fm.createFile(atPath: outURL.path, contents: nil)
            let fh = try FileHandle(forWritingTo: outURL)
            defer { try? fh.close() }

            var remaining = size
            while remaining > 0 {
                let chunk = Int(min(Int64(copyBuf.count), remaining))
                let got = readFully(gz: gz, into: &copyBuf, count: chunk)
                guard got == chunk else {
                    throw SpiderVMError.downloadFailed("解压 \(entryName) 时数据提前截断")
                }
                try fh.write(contentsOf: copyBuf[0..<got])
                remaining -= Int64(got)
            }
            skipBytes(gz: gz, count: pad, scratch: &copyBuf)
        }
    }

    private static func readFully(gz: gzFile, into buffer: inout [UInt8], count: Int) -> Int {
        var offset = 0
        while offset < count {
            let r = buffer.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return gzread(gz, base.advanced(by: offset), UInt32(count - offset))
            }
            if r <= 0 { break }
            offset += Int(r)
        }
        return offset
    }

    private static func skipBytes(gz: gzFile, count: Int64, scratch: inout [UInt8]) {
        var remaining = count
        while remaining > 0 {
            let chunk = Int(min(Int64(scratch.count), remaining))
            let got = readFully(gz: gz, into: &scratch, count: chunk)
            if got <= 0 { break }
            remaining -= Int64(got)
        }
    }

    private static func parseCString(_ slice: ArraySlice<UInt8>) -> String {
        let trimmed = slice.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self)
    }

    private static func parseOctal(_ slice: ArraySlice<UInt8>) -> Int64 {
        let s = parseCString(slice).trimmingCharacters(in: CharacterSet(charactersIn: " \0\t\n\r"))
        return Int64(s, radix: 8) ?? 0
    }
}
