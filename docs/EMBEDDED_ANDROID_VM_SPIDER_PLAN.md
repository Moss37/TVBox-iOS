# TVBox-iOS 嵌入式 Android 虚拟机 Spider 代理方案（基于 Andarium / Kernarium）

> **目标**：在 TVBox-iOS 客户端内直接集成基于 [imxieyi/Kernarium](https://github.com/imxieyi/Kernarium)（Andarium 底层运行时）的轻量级无头 Android 虚拟机，在设备本地直接运行 `worker-android` 执行 `type=3`（Spider JAR）爬虫源，彻底摆脱对外部独立服务器（`tvbox-worker` / `tvbox-proxy`）的依赖。

---

## 1. 背景与现状

TVBox 生态中绝大多数高质量点播源为 Android DEX 格式的 `type=3` Spider JAR。目前项目通过外部代理服务解决非 Android 平台运行问题：
- **一代代理 `tvbox-proxy`**（端口 `8080`）：JVM 打桩模拟 Android API，难以覆盖复杂爬虫和 WebView 依赖。
- **二代代理 `tvbox-worker`**（端口 `8090`）：Spring Boot 网关 + 真实 Android 环境（`redroid` 或 AVD 模拟器）运行 `worker-android` APK，其中 `RemoteServer` 直接在 `0.0.0.0:9090` 暴露完整的 `/api/spider/{method}`、`/proxy`、`/proxyM3u8`、`/health` HTTP 契约。

外部代理需要独立部署服务器或常驻 PC，影响移动端的开箱即用体验。将 Android 虚拟机直接内嵌进 iOS/iPadOS App，可实现**纯本地、零外部服务器依赖**的 Spider 执行能力。

---

## 2. Andarium / Kernarium 技术原理与约束

### 2.1 技术架构
Kernarium 采用 **User-Mode Linux (UML) 混合架构**：
- **原生 ARM64 Linux 内核**：将真实 Linux LTS 内核直接编译为 ARM64 机器码并链接到 iOS Runtime Framework，内核调度、网络协议栈、文件系统（`ext4` / `erofs` / UBD）零指令翻译开销。
- **无 JIT 多线程用户态解释器**：Guest 内 Android 用户态程序（ART/Dalvik、Binder、APK 等）通过类 iSH 的 SMP 线程解释器执行，可在未越狱、无 JIT 权限的普通 iOS 设备运行；可选外部调试器附着 JIT（如 StikDebug）以获得翻倍性能。
- **网络与端口转发**：基于真实 Linux 网络栈 + `libslirp`，支持将 Guest 端口直接映射至宿主机 `127.0.0.1`（无需触发 iOS 本地网络权限弹窗）。
- **图形加速（本方案裁剪）**：原版通过 KosmicKrisp（Vulkan→Metal）与 Zink（OpenGL/GLES）提供 GPU 渲染；Spider 代理属于纯后台 HTTP 服务，**无头模式可彻底关闭图形管线**以节省数百 MB 内存。

### 2.2 合规与工程约束
| 维度 | 约束说明 | 应对策略 |
|---|---|---|
| **App Store 合规** | Apple 审核指南 2.5.2 / 1.1 禁止模拟操作系统与动态代码执行 | 本特性面向**侧载（AltStore / SideStore / TrollStore / 自签）**场景，并通过编译宏与模式开关与远程代理共存 |
| **开源协议** | Kernarium 宿主运行时为 **GPL-2.0-or-later** | 通过协议抽象层 `SpiderVMRuntimeBackend` 与 `#if canImport(KernariumHeadless)` 解耦，未链接运行时框架时可无缝退回纯远程代理构建 |
| **iOS 内存红线 (Jetsam)** | 前台 App 内存上限约 1.5GB～3.5GB，且需与 `MobileVLCKit` / `IJKPlayer` 共存 | 必须使用**无头裁剪版 Android 镜像**，动态限制 VM 内存（512MB～768MB），并监听 `didReceiveMemoryWarningNotification` 自动清缓存/休眠 |
| **包体积限制** | 即使裁剪后的 Android 镜像也有 150MB～300MB | 严禁打进 `.ipa`，采用**按需下载**至 `Library/Application Support/SpiderVM/`（禁用 iCloud 备份）并做 SHA-256 校验 |
| **冷启动耗时** | 无 JIT 解释模式下冷启动需十余秒至数十秒 | 采用**按需懒启动** + 状态进度可视化 + 后台挂起保活 |

---

## 3. 总体架构设计

```
┌──────────────────────────────────────────────────────────────────────┐
│                       TVBox iOS / iPadOS App                         │
│                                                                      │
│  TVBoxCore/Services/SourceService.swift                              │
│    ├─ proxyMode == .remote     ──▶ 用户配置 spider_proxy_url          │
│    └─ proxyMode == .embeddedVM ──▶ LocalSpiderVMManager              │
│                                      │ ensureRunning() + 健康探针     │
│                                      ▼ HTTP → http://127.0.0.1:9090  │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │        SpiderVMRuntimeBackend (抽象运行时接口)                  │  │
│  │  • KernariumVMBackend (#if canImport(KernariumHeadless))       │  │
│  │  • UnavailableVMBackend (未集成二进制时的清晰降级提示)          │  │
│  │  • libslirp 端口转发：host 127.0.0.1:9090 ──▶ guest :9090       │  │
│  ├────────────────────────────────────────────────────────────────┤  │
│  │     Headless Android RootFS (rootfs.erofs + userdata.img)      │  │
│  │  • 裁剪所有 UI/GPU/硬件服务，仅保留 init/binder/zygote64/网络   │  │
│  │  • 开机自启 tvbox-worker-android WorkerService (NanoHTTPD:9090)│  │
│  └────────────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────┘
```

### 3.1 端口同号设计（零 URL 改写）
`worker-android` 的 `RemoteServer` 固定监听 `0.0.0.0:9090`，且会在返回给播放器的 `/proxy?...` 与 `/proxyM3u8` 链接中拼入本地端口。将 Kernarium 的 libslirp 宿主机映射端口同样固定为 **`127.0.0.1:9090`**（支持配置覆盖），使 iOS 端 `AVPlayer` / `MobileVLCKit` / `IJKMediaFramework` 可以直接拉取本地反代流，无需任何中间网关或 M3U8 文本重写。

### 3.2 多平台差异化策略
- **`TVBox` (iPhone) / `TVBoxPad` (iPad)**：集成 `KernariumHeadless.xcframework` 运行无头 Android VM。
- **`TVBoxMac` (macOS 13+)**：保留远程代理，后续可使用 Apple 原生 `Virtualization.framework`（硬件虚拟化，原生速度，无 GPL 依赖）实现 `MacVirtualizationVMBackend` 接入同一套 `SpiderVMRuntimeBackend` 协议。
- **`TVBoxTV` (tvOS)**：受限于存储空间与内存，不内置 VM，继续使用外部代理或局域网发现同网段 iPhone/iPad/Mac 提供的代理。

---

## 4. 模块改造清单

### 4.1 `TVBoxCore` 服务层（全 Apple 端共享）
1. **新增 `TVBoxCore/Services/LocalSpiderVMManager.swift`**：
   - `SpiderProxyMode` 枚举：`remote`（远程代理）、`embeddedVM`（内置 Android 虚拟机）。
   - `SpiderVMState` 状态机：`notInstalled`、`downloading(progress: Double)`、`stopped`、`booting`、`running`、`suspended`、`failed(String)`。
   - `SpiderVMRuntimeConfig` 配置结构：镜像目录、RAM 预算（根据 `ProcessInfo.processInfo.physicalMemory` 自动计算：≤4GB 机型 512MB，>4GB 机型 768MB）、CPU 核心数（默认 2）、宿主机/Guest 端口（默认 9090）、自定义镜像下载 URL。
   - `SpiderVMRuntimeBackend` 协议：抽象 `start(config:)`、`stop()`、`suspend()`、`resume()`、`isAvailable`，并提供 `#if canImport(KernariumHeadless)` 的真实桥接实现与未集成时的明确错误降级。
   - `LocalSpiderVMManager` 单例：
     - 镜像文件管理（`Library/Application Support/SpiderVM/`，设置 `isExcludedFromBackup = true`）、下载进度追踪、校验与清理；
     - `ensureRunning(timeout:)`：按需懒启动 + 轮询 `GET http://127.0.0.1:9090/health` 直至就绪（支持并发请求合并等待与 Task 取消）；
     - 内存告警响应：收到 `didReceiveMemoryWarningNotification` 时主动调用 `/api/spider/clear` 释放 Guest 端 JAR 缓存；
     - 状态变更通过 `Notification.Name.spiderVMStateDidChange` 广播给 UI。
2. **改造 `TVBoxCore/Services/SourceService.swift`**：
   - 统一封装 `effectiveSpiderProxyBaseURL()`：根据 `SpiderProxyMode` 返回远程 URL 或 `http://127.0.0.1:<port>`。
   - 在 `resolveSpider()`、`clearSpiderCache()`、扫码/鉴权等相关代理请求中统一复用该入口；当处于 `.embeddedVM` 模式时先调用 `try await LocalSpiderVMManager.shared.ensureRunning()`。
3. **扩展 `TVBoxCore/Notification+Config.swift` 与 `TVBoxCore/Models/Models.swift`**：
   - 新增 `HawkConfig` 持久化键：`SPIDER_PROXY_MODE`、`SPIDER_VM_IMAGE_URL`、`SPIDER_VM_RAM_MB`、`SPIDER_VM_PORT`。
   - 新增 `Notification.Name.spiderVMStateDidChange`。

### 4.2 UI 层（iOS `TVBox` / iPad `TVBoxPad`）
1. **设置页接入**（`TVBox/ViewControllers/SettingsViewController.swift`、`TVBoxPad/ViewControllers/PadSettingsViewController.swift`）：
   - 在设置项中新增「Spider 代理模式」切换（远程代理 / 内置 Android 虚拟机）；
   - 新增「内置 Android 虚拟机」管理入口，弹窗/面板展示：
     - 当前运行状态与底层运行时就绪情况（是否已链接 `KernariumHeadless`）；
     - 镜像状态与磁盘占用、配置镜像下载地址 / 下载或删除镜像；
     - 手动启动 / 停止 / 清理 JAR 缓存、内存上限调整（512MB / 768MB / 1024MB）。
2. **生命周期与内存告警绑定**（`TVBox/App/AppDelegate.swift`、`TVBoxPad/App/AppDelegate.swift`）：
   - 在 `applicationDidReceiveMemoryWarning` 触发 `LocalSpiderVMManager.shared.handleMemoryWarning()`；
   - 在进入后台时按策略挂起 VM，切回前台按需恢复。

### 4.3 外部运行时与镜像构建（下一阶段二进制集成）
1. 从 `imxieyi/Kernarium` 裁剪无图形依赖的运行时并产出 `KernariumHeadless.xcframework`，放入 `Frameworks/` 并在 `project.yml` 中链接（仅 `TVBox` / `TVBoxPad`）。
2. 构建无头裁剪版 Android RootFS（`rootfs.erofs` + `userdata.img`），预置 `worker-android` APK 并在 `init.rc` 配置开机拉起 `WorkerService`。
3. 在真机（4GB RAM 与 6GB+ RAM 机型）上压测并发播放 1080p/4K 视频 + Spider 解析时的内存峰值与冷启动耗时。

---

## 5. 分阶段实施路线

- [x] **Phase 0**：工程 Git 化（忽略 `tvbox-worker/`、`tvbox-proxy/` 及构建缓存）与方案落盘。
- [x] **Phase 1**：完成 `TVBoxCore` 中 `LocalSpiderVMManager`、`SpiderVMRuntimeBackend` 及 `SourceService` 模式路由与懒启动机制。
- [x] **Phase 2**：完成 iOS / iPad 设置页管理 UI 与 `AppDelegate` 内存告警/前后台生命周期联动（`TVBox`、`TVBoxPad` 编译通过）。
- [x] **Phase 3**：对接真实 `KernariumRuntime.h`（API v65）`dlopen` 动态加载器与 `set_port_forwards` 端口转发，提供 `scripts/setup-kernarium-runtime.sh`（支持从官方 `Andarium-1.3` IPA 一键提取或源码编译）与 `scripts/prepare-android-vm-image.sh` 镜像准备脚本，`TVBox` / `TVBoxPad` 编译通过。
- [x] **Phase 4（工程闭环）**：完成高内存上限 Entitlements（`TVBox/TVBox.entitlements`）、Xcode 自动嵌入构建阶段（`scripts/embed-kernarium-frameworks.sh`）、iOS「文件」App 目录导入 + `Documents/android-release` 自动发现、ADB 调试转发（`127.0.0.1:15555 -> :5555`），`TVBox` / `TVBoxPad` / `TVBoxMac` 三端全部编译通过。
- [ ] **Phase 5（真机联调）**：将官方 `Andarium-1.3` 提取的 `KRuntime_Android_6_18_4K.framework` 与 `lineage24-*.tar.gz` 部署至侧载真机，完成冷启动、ADB 安装 `worker-android` APK、JAR 源解析与高清流并发播放内存压测。
