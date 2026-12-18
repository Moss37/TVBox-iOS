# HarmonyOS NEXT 本地 ART Spider 运行时移植方案

本文定义将 TVBox iOS 已有的 Kernarium Android 虚拟机 + ART Spider 能力移植到 HarmonyOS NEXT 的目标架构、代码边界、接口、实施顺序和验收标准。本文以当前仓库代码为移植基准，不把 ART 当作要单独移植到 ArkTS 的 DEX 引擎。

## 1. 目标与结论

### 1.1 目标

在 HarmonyOS NEXT TVBox 应用内启动本地 Android Guest，在 Guest 中运行现有 `tvbox-worker` 的 ART headless 入口，并让 ArkTS `SourceService` 像使用现有 Spider HTTP 代理一样调用它。应用保留远程代理作为配置选项和故障回退。

目标链路：

```text
TVBox ArkTS UI / SourceService
        │ N-API：启动、状态、停止、配置、HTTP 代理请求
        ▼
OHOS Native addon（Node-API）
        │ C ABI / dlopen / 原生运行时 API
        ▼
Kernarium OHOS 宿主运行时（.so）
        │ 原生 arm64 UML 内核 + Guest 设备、磁盘、网络、vsock
        ▼
Android 17 Guest（LineageOS 24 镜像）
        │ Guest 内的 init 启动或 ADB shell 启动
        ▼
ART /system/bin/app_process64 → ArtHeadlessMain → tvbox-worker
```

### 1.2 确定的技术判断

- iOS 当前方案已证明本项目的 Android 镜像、UML Guest、ART headless Worker 与 Spider HTTP 契约可以组合工作。移植对象是这条运行时链路及其宿主控制层。
- Guest 中的 ART 和 `app_process64` 不由 HarmonyOS 宿主进程直接 `exec`。它们由 Guest Linux/Android 的 init 或 Android shell 启动。因此，宿主应用不能执行任意 ELF 不是这条架构的直接阻断条件。
- HarmonyOS 侧不能直接复用 iOS 的 `.framework`、Swift 代码、Mach API 或 Metal 宿主实现。需要将 Kernarium 的必要 C/C++/汇编运行时移植并构建为 OHOS ABI 原生库，再由 N-API 暴露给 ArkTS。
- N-API 只承担应用层桥接，不负责 VM、ELF 执行、ART、JIT 权限或 Android API 兼容。
- 第一阶段目标应是 **arm64 HarmonyOS phone/tablet 上的无头 Android Guest + ART Spider**。不把 GPU、图形界面、Android 桌面、音视频硬件透传列入首期范围。
- 手机/平板应用的基线交付形式为 HAP 内的 OHOS `.so` 动态库。API 24 对 PC/2in1 HAP 的 ELF `bin` 集成能力是另一种平台能力，不是手机移植的前置条件，也不应成为首期依赖。

## 2. 仓库内现状与移植基线

### 2.1 iOS 控制面

`TVBoxCore/Services/LocalSpiderVMManager.swift` 是现有应用级控制器和行为基准。它包含：

- `SpiderVMRuntimeConfig`：运行时目录、Android release、数据盘、会话记录、ADB 公钥、RAM、CPU、端口、无头模式等启动参数。
- `SpiderVMRuntimeBackend`：运行时后端抽象，含 `start/stop/suspend/resume/trimPageCache/connectVsock` 生命周期接口。
- `KernariumDynamicVMBackend`：查找并加载 `KRuntime_Android_*.framework`，解析 C API 表，配置 Android Guest、网络转发与启动线程。
- VM 状态机：未安装、下载、解压、停止、启动、运行、挂起、失败；包含启动超时、健康检查、Guest 退出处理、内存档位和重试。
- ADB/vsock Worker 部署：探测 Guest `adbd`、安装/更新 Worker、拉起或复用 `ArtHeadlessMain`、探测 Worker 健康状态。
- 本机代理入口：应用通过 `http://127.0.0.1:<port>` 到 Guest `worker-android`，并维护必要的 host tunnel/relay。

主要参考：

- [`LocalSpiderVMManager.swift`](../TVBoxCore/Services/LocalSpiderVMManager.swift)
- [`KernariumRuntime.h`](../TVBoxCore/Runtime/KernariumRuntime.h)
- [`SpiderVMAdbClient.swift`](../TVBoxCore/Services/SpiderVMAdbClient.swift)
- [`SourceService.swift`](../TVBoxCore/Services/SourceService.swift)
- [`EMBEDDED_ANDROID_VM_SPIDER_PLAN.md`](../docs/EMBEDDED_ANDROID_VM_SPIDER_PLAN.md)

Swift 控制器不作为跨端源文件复制。移植时按职责拆成 ArkTS 管理层、OHOS 原生桥接层和 C/C++ Runtime backend，并使用 iOS 的状态转换、协议行为、启动流程和日志事件作为对照。

### 2.2 Kernarium 运行时

Kernarium 是 Darwin 宿主上的 UML 运行时。其 Android 产品组合包括 UML 内核、CPU 执行引擎、Guest 内存/MMU、磁盘/console/vsock/network 等设备以及 Apple 平台适配。iOS 端嵌入的是 Kernarium Android runtime framework，不是独立 Android 可执行程序。

在 Kernarium 子树中，主要审阅入口为：

- `ThirdParty/Kernarium/darwin/README.md`：Darwin 宿主各模块职责和运行约束。
- `ThirdParty/Kernarium/docs/architecture.md`：运行时边界、内存布局、代码执行策略和线程/信号语义。
- `ThirdParty/Kernarium/darwin/platform/README.md`：宿主平台能力接口与 Apple 实现。
- `ThirdParty/Kernarium/darwin/device/vsock/README.md`、`device/block/README.md`、`device/network/`：Guest 通信、存储与网络设备。
- `ThirdParty/Kernarium/tools/aot/README.md`：Android Guest ARM64 库的 AOT 重写工具和产物边界。
- `ThirdParty/Kernarium/kernel/common/abi/README.md`：UML 内核和宿主的 C ABI 维护规则。

需要保持区别：

| 层 | 执行位置 | HarmonyOS 移植含义 |
|---|---|---|
| UML 内核宿主代码 | HarmonyOS 应用进程内，宿主 arm64 原生代码 | 需要 OHOS ABI 编译，并适配宿主 API、线程、信号、映射等能力 |
| Android Guest 用户态，包括 ART 与 `app_process64` | Guest Linux/Android 环境 | 继续使用 Android 镜像与 Guest 启动链；不是 OHOS ELF，也不从 HAP 沙盒直接执行 |
| Worker APK 与 JNI `.so` | Guest Android ABI | 保持 Android arm64-v8a 产物及现有 Worker 启动契约 |
| Node-API addon | HarmonyOS 应用进程内 | 将 ArkTS 命令转换为稳定、窄范围的原生 C API 调用 |

### 2.3 HarmonyOS TVBox 现状

`TVBox_ohos/entry/src/main/ets/services/SourceService.ets` 当前将普通 type=3 Spider 请求发送到远程代理。`TVBox_ohos/DESIGN.md` 也把 Spider/JAR 描述为外部代理能力。移植完成后，这里需要新增 Spider backend 选择和本地 VM 地址来源，但不应改变已有 JSON 请求/响应业务语义。

工程 target SDK 已设置为 HarmonyOS 6.1.1(API 24)。现有构建入口为 [`build.sh`](build.sh)。实际 OHOS NDK 可通过 DevEco Studio 的 `ohos.toolchain.cmake` 构建 arm64-v8a 应用原生库；模块还需添加 N-API addon 的构建、打包和 ArkTS 声明。

## 3. 目标范围与首期非目标

### 首期必须实现

1. 在受支持的 HarmonyOS NEXT arm64 手机或平板上，从 TVBox HAP 加载并启动 OHOS 原生 Runtime。
2. 使用当前已验收的 Android Guest release 和 Worker APK，启动 Android 17 headless Guest。
3. 在 Guest 内启动 ART `ArtHeadlessMain`，通过 Worker 提供 Spider HTTP API。
4. 从 OHOS 应用访问 Worker 的健康检查和 Spider API；ArkTS 调用不阻塞 UI 线程。
5. 提供启动/停止/状态、超时、日志、崩溃恢复、低内存限制以及远程代理回退。
6. 没有可用 JIT 权限时，仍有已验证的解释器/gadget 执行路径；JIT 只能是可选性能提升。
7. 从应用私有目录读取/写入镜像和数据盘，处理首次下载、校验、解包、升级与数据保留。

### 首期不纳入

- Guest Android 桌面、SurfaceFlinger 显示、输入、GPU 透传。
- Android Guest 的摄像头、麦克风、蓝牙、传感器、剪贴板等宿主设备接入。
- 将 Guest Android ART 改造成 OHOS 原生 `.so`。
- 在 ArkTS 中重写 Android Framework 或为每个 DEX 实现独立 VM。
- 对整个手机开放任意 ELF 启动能力；运行时只按所选 HarmonyOS 目标 API 和合法 HAP 能力交付。

## 4. 目标软件分层

```text
┌──────────────────────────────────────────────────────────────┐
│ ArkTS TVBox                                                   │
│ SpiderVMManager · SpiderProxyBackend · SourceService          │
│ 设置/状态显示 · 下载/校验/解包 · 状态恢复 · 远程回退          │
└───────────────────────┬──────────────────────────────────────┘
                        │ Node-API Promise / AsyncWork
┌───────────────────────▼──────────────────────────────────────┐
│ N-API addon（.so）                                            │
│ 参数校验 · AsyncWork/TSFN · handle 管理 · 事件/错误转换       │
└───────────────────────┬──────────────────────────────────────┘
                        │ 稳定 C ABI
┌───────────────────────▼──────────────────────────────────────┐
│ TVBox OHOS Host Adapter（C/C++，应用内 native library）       │
│ Runtime 装载 · run thread · vsock/端口中继 · ADB · 日志/统计  │
└───────────────────────┬──────────────────────────────────────┘
                        │ Kernarium 公开 Runtime C API
┌───────────────────────▼──────────────────────────────────────┐
│ Kernarium OHOS runtime                                       │
│ UML · arm64 gadget interpreter · 内存/MMU · block/console    │
│ vsock · network · signal/thread/file/mmap platform backend    │
└───────────────────────┬──────────────────────────────────────┘
                        │ Guest ABI
┌───────────────────────▼──────────────────────────────────────┐
│ Android Guest image + ART + tvbox-worker                      │
└──────────────────────────────────────────────────────────────┘
```

**边界原则：** ArkTS 负责产品状态、UI、镜像文件流程与 HTTP 请求路由；C/C++ 负责长期运行的 Runtime 生命周期、同步调用和 socket/FD 生命周期。Node-API addon 不复制 Kernarium 实现，不把 Guest 启动命令硬编码成宿主执行行为。

## 5. Kernarium 移植工作分解

必须先完成依赖图和平台 API 审计，然后创建 OHOS 平台 target。不要一开始把整个 Darwin 目录整体塞进一个 `.so`：该目录包含 iOS/macOS 专属图形、媒体、相机和硬件 API，这些能力不属于 Spider 无头模式。

### 5.1 首期构建产品裁剪

首期 runtime product 只链接 Android Guest boot 必需模块：

- Runtime/emulator 的 Android image boot 组合和公开 C API。
- arm64 UML 内核 ELF 的加载与地址布局。
- arm64 gadget CPU engine；保留已有 AOT 能力仅在其 build/runtime requirements 已满足时开启。
- Guest 内存/MMU、内核线程/信号、基本 host 文件/descriptor 能力。
- Android 镜像所需的 block/UBD、console、vsock 设备。
- 用户态网络和所需的 TCP 转发实现（若第一阶段能通过 vsock + ADB relay 满足 Worker API，可把 Guest IP 出口作为单独能力开关验证）。
- Android boot/initramfs/release identity 及 Kernel command line 验证。

首期从产品目标中排除 display/Metal/Mesa/KosmicKrisp、Virtio GPU、VideoToolbox encoder/decoder、Apple camera/audio/battery/thermal/network-path 服务，以及不被 headless Android Guest 使用的 UI 输入路径。模块是否可删以现有 Android 运行时 composition 的真实 CMake 依赖为准，删减后必须过构建和 Guest boot 验收。

### 5.2 新增 OHOS platform backend

为宿主平台能力定义明确的 `ohos` 实现目录/target（具体目录名由现有 CMake 模块布局决定），通过 platform interface 供应下列功能：

| 能力 | 当前 Apple 相关实现/关注点 | OHOS backend 要求 |
|---|---|---|
| 宿主内存映射 | Apple VM / mmap wrapper、固定 Guest kernel window、稀疏/大地址空间映射 | 通过 OHOS NDK libc/mmap 及设备实际限制实现；确定 `MAP_FIXED`、匿名映射、保护变更和 4K Guest 页映射在 16K/4K host 页设备上的行为 |
| 可执行代码策略 | `darwin/cpu/jit_memory`、Apple JIT 写保护与 debugger 准备路径 | 首期固定选择 data-only gadget interpreter；所有 Guest 代码作为数据执行，不申请匿名 RWX；如启用 JIT，走平台显式能力/权限，并在拒绝时可靠回退 |
| 线程与调度 | pthread carrier、Darwin QoS/线程命名和调度语义 | pthread 基础能力、优先级与取消/退出语义；ArkTS 生命周期回调不能直接阻塞或销毁正在运行的载体线程 |
| 信号与异常 | Darwin signal wakeup、SIGALRM timer、mask/disposition restore | 审计 `sigaction/sigprocmask/kill/timer` 等接口和 OHOS linker/app sandbox 运行实际；Guest carrier 收尾后还原进程状态 |
| 时钟与等待 | Mach/Darwin monotonic clock、条件变量、timer | monotonic clock 精度、休眠/后台节流、wait wakeup 行为一致 |
| 文件与块设备 | Darwin file descriptors、iOS app sandbox URL 与文件生命周期 | 映射到应用 Context filesDir/cacheDir 下的专用目录；实现随机访问、同步/异步 I/O、原子替换、磁盘容量和错误处理 |
| 动态库装载 | Apple framework/dyld、`dlopen/dlsym` | OHOS NDK app namespace 下装载随 HAP 签名打包的私有 `.so`；移除 Apple framework discovery/签名假设 |
| 网络 | POSIX sockets/libslirp、Apple 网络路径检测 | 验证普通应用 socket、绑定 loopback、监听与转发行为；按需申请网络权限；Guest 外连应与 OHOS 网络变更协同 |
| vsock | 当前 Host vsock 设备/连接 API | Android adbd/Worker 通道可连通；若依赖 UDS、vsock、eventfd 等接口，逐项验证 OHOS NDK 支持，不可把可编译等同可运行 |
| 资源限制 | iOS phys footprint、Jetsam、Metal/GPU 预算 | 用 HarmonyOS 可用设备内存/进程信息和自有保守预算；对应用后台限制、系统内存回收和低内存事件作主动停止/降载策略 |
| Host 特性 | Apple CPU feature、系统版本、拓扑、thermal/power 等 | 只发布实际验证的 arm64 CPU features；未知特性按保守 Guest capability profile 处理 |
| stderr/console | Apple logging、framework callbacks、host fd | 统一通过 callback/环形日志回传 ArkTS；不得依赖改写宿主全局 stderr 来判定状态 |

这里的 `OHOS` 是 HarmonyOS NDK app runtime backend，不是 Linux 普通用户态就自然兼容的同义词。需通过设备和 API 版本验证系统调用、权限、linker namespace 与后台执行规则。

### 5.3 CPU 执行模式与 JIT

首期以 Kernarium 的 arm64 gadget/data-only interpreter 作为正确性基线。其宿主执行的 gadget 本身是运行时随库静态链接的正常原生代码；Guest 指令块按数据结构解码/分派，不生成 Guest JIT 可执行页。这比将 iOS 的 JIT 准备机制照搬到 HarmonyOS 更贴近沙盒应用要求。

实现要求：

1. Runtime boot 参数明确选择无 JIT/gadget 模式，不能依赖默认值或环境变量推断。
2. gadget 路径必须运行 Android 17 Guest 的 arm64 用户态 ART/Worker；以真实 APK 的启动和 Spider 请求为准，不以空 Guest 启动代替。
3. 如后续评估 arm64 JIT，独立核查 HarmonyOS 可执行匿名内存受限权限的申请条件、审核、坚盾守护模式行为和拒绝时回退；在获得授权和设备实测前，不把 JIT 设为必需能力。
4. AOT rewriter / AOT runtime 与 Apple `UmlArm64Aot.framework` 是不同层次：Python 工具可作为转换逻辑起点，Apple framework 二进制不能直接打进 HAP。需审计其生成代码、重定位、CPU feature 假设和 loader/runtime 实现，按 OHOS ABI 重建并对 ART/Android libs 做 Guest 工作负载验证。
5. 对 `FEAT_DotProd`、`FEAT_SHA512` 等 AOT 产物的 CPU 前置条件按当前 AOT README 的约束处理；没有满足条件的设备必须拒绝加载该 AOT 或使用解释器慢路径，不能崩溃或非法指令。

### 5.4 内核和用户态 ABI

必须厘清两个目标：

- **宿主运行时 `.so`**：由 HarmonyOS NDK 构建，OHOS ABI/arm64-v8a；链接 HarmonyOS NDK libc++/musl 及允许的系统 NDK 库。
- **Guest 内核与 Guest 用户态**：继续使用 Android Guest 所需的 Linux UML 内核 artifact、Android EROFS/system image、Guest ELF 和 Android `.so`。它们遵从 Guest Linux/Android ABI，不应拿宿主 OHOS sysroot 重编译。

当前仓库的 UML kernel 及其宿主 bridge ABI 带有 Darwin 项目身份和 Darwin host contract。需要在 Kernarium 项目正式增加 OHOS host ABI/product identity；不能只修改 compiler triple 就宣称支持。kernel 与宿主 C ABI 如有变化，遵循 `kernel/common/abi/README.md` 的独立 ABI identity/sync 规则。

另外需要审计 Android Guest 内核的 UML host assumptions。若 UML 内核源和补丁把 Darwin host syscall/API 嵌入 UML arch 层，需要新增 OHOS 适配代码或调整共用 host abstraction；不能把 `darwin_uml_*` ABI 误当作可无条件复用的通用 OHOS ABI。

## 6. OHOS 原生模块与 ArkTS 桥接契约

### 6.1 模块拆分

建议在 `TVBox_ohos/entry/src/main/cpp/`（或项目当前 native 目录约定）新增：

```text
cpp/
├── CMakeLists.txt                 # OHOS NDK toolchain target
├── napi/
│   ├── spider_vm_napi.cpp          # Node-API 导出、Promise、AsyncWork/TSFN
│   └── spider_vm_napi_types.h
├── tvbox_host/
│   ├── vm_controller.cpp           # 状态机与并发/生命周期协调
│   ├── vm_controller.h
│   ├── runtime_loader.cpp          # C ABI runtime 装载/版本校验
│   ├── adb_client.cpp              # 复用/移植 SpiderVMAdbClient 协议逻辑
│   ├── socket_tunnel.cpp           # vsock、host loopback HTTP relay
│   └── storage_paths.cpp           # ArkTS 注入的沙箱目录，不自行猜物理路径
└── kernarium/                      # 可独立子模块或预构建 OHOS runtime
```

在软件包层面拆成 `libtvbox_spidervm_napi.so`（N-API 模块）和内部/随包的 Kernarium runtime `.so` 或静态合并目标。对外只暴露 Node-API，不把 Kernarium 内部 C++ 类型直接作为 ArkTS ABI。

### 6.2 最小 ArkTS API

模块名称可定为 `libtvbox_spidervm_napi.so`；ArkTS 类型声明至少包含：

```ts
export type SpiderVMState =
  | 'notInstalled' | 'downloading' | 'extracting' | 'stopped'
  | 'booting' | 'running' | 'suspended' | 'failed';

export interface SpiderVMConfig {
  runtimeDirectory: string;
  androidReleaseDirectory: string;
  dataDiskPath: string;
  sessionRecordPath: string;
  ramMiB: number;
  cpuCores: number;
  dataDiskGiB: number;
  headless: true;
  executionEngine: 'gadget';
}

export interface SpiderVMStatus {
  state: SpiderVMState;
  stage: string;
  runtimeVersion: string;
  guestBootCompleted: boolean;
  workerHealthy: boolean;
  lastError?: string;
}

export function start(config: SpiderVMConfig): Promise<void>;
export function stop(): Promise<void>;
export function suspend(): Promise<void>;
export function resume(): Promise<void>;
export function getStatus(): SpiderVMStatus;
export function request(method: string, bodyJson: string, timeoutMs: number): Promise<string>;
export function onStatus(callback: (status: SpiderVMStatus) => void): number;
export function removeStatusListener(id: number): void;
export function trimCaches(): Promise<void>;
```

契约要求：

- 任一 VM 启停、ADB、socket、Runtime `run()` 调用不得在 ArkTS UI 线程同步执行。用 Node-API AsyncWork 或专用 native worker thread，回调事件使用 TSFN。
- 所有传入路径由 ArkTS 通过应用 Context 获取并传入；native addon 不拼写私有物理 sandbox 路径。
- Promise 错误包含稳定 `code`（如 `RUNTIME_UNAVAILABLE`、`IMAGE_INVALID`、`BOOT_TIMEOUT`、`WORKER_UNHEALTHY`、`PERMISSION_DENIED`）和可读信息；不要把 native `errno` 当作完整用户错误。
- `start` 为幂等或明确拒绝重复启动；`stop` 可重入；stop/退出必须 join 所有载体线程，并等待 Runtime C API 的生命周期完成后才释放句柄/文件。
- Runtime API 表大小、版本、必要函数指针逐项校验；OHOS addon 与 runtime 版本不匹配时启动前报错。
- 状态订阅在 ArkTS Ability 销毁时释放。后台生命周期通知只能请求暂停/停止，不能从回调中同步 join 长时间运行线程。
- `request` 仅传递 Worker 的受控 HTTP Spider API，不提供宿主命令行、任意 shell 或任意进程执行接口。

### 6.3 C ABI 边界

优先复用现有 [`KernariumRuntime.h`](../TVBoxCore/Runtime/KernariumRuntime.h) 的公开 C ABI 概念和 boot contract，但必须对 OHOS 有独立的头文件安装/导出、结构体版本策略和 ABI 验证。N-API 层调用一层项目自有窄 C wrapper，避免把 Swift/iOS backend 的内部 C struct 直接暴露到 ArkTS。

建议 wrapper 负责：

- `tvbox_vm_create(config, callbacks, &handle)`
- `tvbox_vm_start(handle)` / `tvbox_vm_stop(handle)` / `tvbox_vm_suspend(handle)` / `tvbox_vm_resume(handle)`
- `tvbox_vm_connect_vsock(handle, port, timeout_ms)` 或等价的抽象通道
- `tvbox_vm_get_status(handle, &status)` / `tvbox_vm_destroy(handle)`
- Worker ready 探测和代理通道由应用控制层管理，Runtime API 不混入 TVBox Spider 业务数据。

接口名称可随实现调整，但必须保持单一所有权：handle 由创建它的 controller 持有；一个进程/Runtime 当前版本如限制同一时刻只能运行一个 Guest，则明确返回 BUSY，不允许多个 UI 页面各自创建实例。

## 7. Guest 资源与镜像交付

### 7.1 Guest 资源

复用 iOS 现有镜像准备/校验思路：Android release 至少包含 Guest `system.img`、partition layout 和 kernel command line 对应文件；数据盘独立持久化。参考 [`prepare-android-vm-image.sh`](../scripts/prepare-android-vm-image.sh)、`LocalSpiderVMManager.swift` 中的 release 路径和校验逻辑，以及 Kernarium Android release README。

OHOS 侧存储目录从 Ability Context 的受支持 API 获取，例如应用 files/cache 下专用 `SpiderVM` 目录：

```text
<context.filesDir>/SpiderVM/
├── android-release/     # 校验后的只读/不可变 release 文件
├── userdata.img         # 每设备 Guest 持久数据盘
├── session/             # session record、临时 boot 文件
├── worker/              # 需要安装的 APK 临时落点/版本标记
└── logs/                # 限额环形日志（若需持久）
```

不要把大镜像解压到 cache 后假设系统不清理；持久 Guest 数据盘不能放 cache。安装包可仅携带 runtime `.so` 和小体积 bootstrap 资源，Android Guest release 按需获取或由用户导入。

### 7.2 下载、完整性、升级

- 复用现有 release identity、manifest 和 SHA-256 校验逻辑；校验 release 身份、布局、必需文件、版本和数据盘 layout 后再启动。
- 下载写入 `.partial` 临时文件，完成并校验后原子 rename；中断下载可继续或安全清除。
- 解包需限制路径穿越、符号链接逃逸、单文件尺寸、总展开尺寸和磁盘剩余空间；所有目标路径须留在 `SpiderVM` 目录内。
- 升级 Android release 与保留 `userdata.img` 的兼容规则必须明确。数据盘 layout 版本不匹配时拒绝原地修改，保留备份/迁移工具路径。
- Worker APK 版本验证与 iOS 逻辑对齐：用版本标记决定是否推送/更新；Guest 内执行 chmod、解包 arm64 Android JNI 库、`app_process64` 等命令只能经 Guest ADB shell 执行。
- 明文 Worker APK 是否随 HAP 打包由产品选择决定；如需隐藏/加密，沿用 iOS `spider-engine.dat` 解密流程前先抽象算法与密钥管理，不能将加密视作代码可信边界。

## 8. Guest 网络与 Spider HTTP 通道

当前 iOS 运行时在 Guest 中提供 Android adbd 的 vsock 端口，Host 侧建立本机端口转发/HTTP relay；应用按本地代理 URL 调用 Worker。HarmonyOS 实现应优先复用这个逻辑拓扑：

```text
ArkTS Http request
  → 本地 SpiderProxyBackend
  → host loopback listener 或 native direct request bridge
  → host vsock/tunnel
  → Guest adbd / worker HTTP service
```

设计时先确认实际 Guest 服务端口与通道：iOS 现有配置中有 host `127.0.0.1` 端口到 Guest Worker `9090`、ADB 通道 `5555`，`LocalSpiderVMManager.swift` 也有端口转发和 relay 生命周期。不要把已在 iOS 上使用的端口号、协议或 tunnel 假设无验证地复制到 OHOS。

实现选项按优先顺序：

1. **原生直接通道**：如果 Kernarium 公开 API 能提供 Guest vsock 连接，并且 Worker 通信可通过既有 ADB 或 Guest service 通道完成，native controller 持有 FD 并直接实现有界请求转发。
2. **本机 loopback listener**：保留 iOS 对 ArkTS 的 HTTP 接口兼容性，在 native 层监听仅本机 loopback 的端口，再代理到 Guest。确认 HarmonyOS 权限、端口 bind、生命周期和本应用 HTTP 明文策略。
3. 不默认使用 Guest IP + 手机 LAN 地址，也不将代理暴露到 `0.0.0.0`。本地 Spider worker 只应接受本机应用请求。

`SourceService.ets` 的 `/api/spider/{method}` 业务请求 body、鉴权同步、缓存清理、协议解析 API 和错误响应应保持现有合同。把“代理 URL”抽象成 `SpiderProxyBackend`：`remote` 使用现有网络请求；`embedded` 先 await VM ready 后发本地请求；失败时是否自动 fallback 远程由用户配置决定，不能静默把本地运行失败改成远端代码执行。

## 9. HarmonyOS 生命周期、权限与产品行为

- **网络权限**：声明和使用 HarmonyOS 网络访问能力；如只访问本地 loopback，也要在目标 API/设备验证应用的 HTTP 网络策略。远端下载/Worker Spider 外连仍依赖正常网络权限。
- **可执行内存**：无 JIT 首期不应申请 RWX 或匿名可执行内存权限。若产品后续启用 JIT，则必须按目标版本申请所需受限权限、检测授权状态、在坚盾守护模式下安全降级，并通过发布审核；性能收益不能成为功能正确性条件。
- **应用后台**：长时间 Guest 不等于默认可无限后台运行。明确应用退后台时 VM 策略：首期可暂停/停止并在回前台重启；若要求长时后台 Spider，需另行确认 HarmonyOS 后台任务/持续任务许可及应用场景资格，不以 iOS 后台行为推断。
- **低内存**：使用按设备级别的保守 RAM/vCPU 配置；禁止照抄 iPhone RAM 档位。创建前检查可用资源，低内存时拒绝或降级到远程代理；运行中收到内存压力时先 trim Guest page cache，再暂停/停止，保存错误状态。
- **设备温控/耗电**：后台、温控和长时间运行要有 CPU 上限、空闲关闭和用户可停止入口；不能由 Spider 请求隐式永久保持 VM。
- **数据安全**：镜像、Guest userdata、ADB key 和 Worker state 都属于应用私有文件；Guest 虽然隔离在 VM 内，仍需视作执行远程下载 DEX/JAR 的不可信环境。限制 Worker 外连能力和磁盘/内存资源，更新来源做签名/摘要校验。
- **用户透明度**：设置页展示远程/本地模式、VM 状态、镜像体积和下载进度、Guest/Worker readiness、启动/停止动作、失败原因与日志导出入口。

## 10. 移植实施阶段

每阶段均先保留远程 Spider backend，新增本地能力通过设置开关启用。阶段顺序不能跨越：运行时可编译并不代表能 boot Guest，Guest 可 boot 也不代表 ART Worker 能执行。

### 阶段 A：基线锁定与依赖审计

1. 锁定本次 iOS 可工作的 Kernarium revision、runtime API version、Android Guest release identity/AOT identity、Worker APK version/hash。
2. 从 Android runtime 的 CMake composition 建立首期目标依赖清单，逐个核查 `.mm`、Apple frameworks、Mach APIs、darwin-only headers、asm 和 linker flags。
3. 建立 native syscall/API 调查表：mmap/protect/remap、signals/timers、pthread、file descriptor、socket/vsock/UDS/eventfd、dlopen、page size、CPU feature、clock。
4. 确认目标设备矩阵（HarmonyOS NEXT 版本、设备 CPU、host 页大小、最低 RAM、目标手机/平板），确认首期只支持 arm64。
5. 给现有 iOS 稳定启动流程记录可重复行为基线：VM ready、ADB ready、Worker ready、最小 Spider 方法响应及冷启动/内存数据。

**阶段退出条件：** 有一份完整依赖图和每个宿主能力的“OHOS NDK 可用 / 需重写 / 暂不需要”结论；确认目标设备和镜像来源。不能用一次 NDK compile 取代审计。

### 阶段 B：OHOS 最小 native addon

1. 以 DevEco NDK 创建 CMake/N-API native target，输出可由 OHOS ArkTS 加载的 arm64 addon `.so`。
2. 实现状态、错误转换、async task、TSFN 事件和 Context 路径注入；先提供 `getStatus`、`probeRuntime`、`probePlatformCapabilities`。
3. 不链接完整 Kernarium，验证签名 HAP 可装载 addon、可持续线程、fd/socket 由正确所有者关闭。
4. native addon API/TS 声明及 package/load 方式固定，成为后续 Runtime ABI adapter 的消费者。

**阶段退出条件：** 设备上 ArkTS 可加载 addon，异步调用/事件/错误/生命周期清理正常；普通 UI 操作不会被 native work 阻塞。

### 阶段 C：Kernarium headless Runtime 编译与宿主适配

1. 创建 OHOS CMake toolchain/preset 或与主仓构建集成的 OHOS product，不改变现有 Darwin product 的 source lists/默认行为。
2. 先编译 portable C/C++/arm64 gadget 子集，禁用 GPU/Apple 媒体等首期不需要的目标。
3. 实现 OHOS platform backend；针对受限 API 做 configure-time detection 和运行时 capability reporting。
4. 定义 OHOS Runtime kernel/bridge ABI identity，构建对应 OHOS 兼容的 UML kernel artifact；如需保留公共 C API，完成 headers、symbol visibility、API version、struct-size 检查。
5. 对照现有 runtime loader：改为 OHOS `.so` 装载、版本校验和 handle 生命周期；不加载/伪装成 `.framework`。
6. 把 Android release boot 所需 Guest file access 迁到 OHOS 私有路径；完成块设备读写、session record 和 fd 清理。

**阶段退出条件：** 设备运行 platform probes；Runtime 可创建/停止最小 UML Guest 或至少执行专用 kernel boot smoke；每个被启用宿主能力有设备级验证。

### 阶段 D：Android Guest boot

1. 在应用目录选择/导入 Android Guest release，校验 identity、partition layout、system image 和 kernel command line。
2. 通过 OHOS Runtime 启动 headless Android Guest，使用无 JIT gadget 模式。
3. 串口/console 日志可回传 ArkTS；检测 kernel panic、early exit、boot_completed 超时和用户取消。
4. 连接 Guest adbd vsock；通过 ADB `getprop`、`pidof` 和只读文件检查确认 Android 系统状态。
5. 验证数据盘初次创建、重启复用、被中断和损坏时的错误保护。

**阶段退出条件：** 多次冷启动、正常停止、再次启动可稳定完成；进程退出无悬挂 carrier thread；数据盘保留；low-memory 和超时都有可恢复结果。

### 阶段 E：ART Worker 与 Spider API

1. 用现有 iOS ADB 逻辑的行为作为基准，移植 Worker APK 版本检查、必要 JNI `.so` 提取/推送、授权 key 和 Guest shell 协议。
2. 优先使用 Guest init 原生拉起的 `tvbox_worker`/`dnsproxyd_shim`；按 iOS 逻辑在服务未启动时使用 ADB shell fallback 执行 Guest 内的 `app_process64`。
3. 探测 ART 日志和 Worker `/health`；区分 Android 尚未 boot、ART/APEX 未就绪、Worker 崩溃、HTTP tunnel 断开。
4. 覆盖 Worker 的 Spider 方法、鉴权同步、Spider cache 清理、特殊协议解析、play resolver 和长请求超时。
5. 完成 host→Guest Worker HTTP 通道；验证外部 Spider 本身的网络出口、DNS 和 TLS 行为。

**阶段退出条件：** 相同 Worker APK、镜像、输入请求在 iOS 和 OHOS 对照运行，响应 JSON 结构和关键状态一致；选定真实 Spider 集合通过验收。

### 阶段 F：ArkTS 产品集成

1. 新建 ArkTS `SpiderVMManager` 与 `SpiderProxyBackend`，职责对照 `LocalSpiderVMManager`，避免把控制逻辑塞入 `SourceService`。
2. `SourceService.ets` 只依赖 backend 接口；type=3 分发仍调用同一业务方法/JSON contract。
3. 设置页加入远程/本地选择、镜像导入/下载/校验、内存档位、启动状态、启动/停止和日志入口。
4. 接入 Ability foreground/background、内存压力、应用退出和重复启动；落实单 Guest ownership 和自动清理。
5. 远程 backend 保持可用，用户能切换或在本地 backend 故障时明确选择回退。

**阶段退出条件：** type=3 Spider 不经外部 Android Worker 服务器即可从 HarmonyOS 本机执行；退出、重启、切换设置和镜像错误均不破坏本机 TVBox 基本功能。

### 阶段 G：设备矩阵与发布

1. 在首期声明的设备矩阵验证冷启动、温启动、长请求、并发请求、连续运行、退后台/前台、内存压力、温控和网络切换。
2. 记录 Runtime/Guest/Worker 三层版本和镜像 identity；每个版本更新做 release compatibility 校验。
3. 对安装包大小、镜像下载、解包空间、userdata 增长和升级回滚做发布方案。
4. 对 Android Worker/JAR 视为不可信代码，执行权限/联网/持久化风险审查，限制并发、请求体、请求时长和磁盘用量。
5. 确认 Huawei 应用分发对嵌入运行时、动态代码执行、受限权限、HAP 内容和后台行为的审核要求；产品模式与分发渠道写入发布约束。

## 11. 验收矩阵

| 层 | 验收内容 | 通过标准 |
|---|---|---|
| HAP/N-API | addon 装载、参数校验、async、状态回调、Ability 销毁 | 无 UI 线程阻塞；无 leaked handle/fd/thread；异常转为稳定错误 |
| ABI/loader | runtime API/struct size、OHOS `.so` namespace | 不匹配启动前拒绝；只加载应用内随包库/许可 NDK 库 |
| platform | mmap、pthread、信号/时钟、socket、文件、CPU profile | 所有实际使用的 API 在目标真机验证；失败可诊断，不静默假成功 |
| Guest boot | Android kernel + system image + userdata | 连续冷启动、停止、再启动稳定；console 可诊断；userdata 持久 |
| 无 JIT | gadget 模式下 ARM64 Guest 用户态执行 | 未授予匿名可执行内存也能完成 ART Worker 工作负载 |
| AOT（如启用） | artifact identity、CPU feature、重写覆盖/慢路径 | 不满足 host feature 时拒绝 AOT 或安全回退；与解释器结果一致 |
| ADB/vsock | 握手、授权、shell、推送、断线恢复 | Guest boot 后能稳定连接；FD 和 tunnel 正确关闭/重建 |
| ART Worker | 启动、升级、健康检查、日志、重启 | Worker ready 判定正确；未 ready 时报告具体失败层 |
| Spider API | home/category/detail/search/play/proxy/auth/cache | 对照 iOS 的协议、body、header、JSON/错误合同；目标源集成功 |
| 网络 | Guest DNS、HTTPS、重定向、host isolation | 只允许配置的 Guest 网络能力；本地 Worker listener 不暴露 LAN |
| 资源 | RAM/vCPU/磁盘/冷启耗时/温控 | 在目标机型预算内；超限时拒绝/降级/停止，不造成持续系统失稳 |
| 生命周期 | 后台、前台、关闭、强制终止、升级 | 符合声明策略；不会留下不可恢复的锁、损坏盘或孤儿 listener |
| 回退 | 切回 remote backend | 本地 runtime 不可用/用户未安装 Guest 时，已有远程功能仍可用 |

测试矩阵需分开报告：OHOS toolchain compile、OHOS emulator/device native probes、真实手机 Guest boot、真实 ART/Worker、Spider e2e。模拟器 compile 或 x86_64 desktop build 不能替代 arm64 HarmonyOS 真机验收。

## 12. 已知风险与处理

### 12.1 Darwin 宿主层深度耦合

**风险：** 当前 Kernarium 目录明确是 Darwin host。即使核心 C++ 使用 POSIX 风格接口，Apple VM、Mach、signals、thread scheduling、Mach-O kernel loading、Apple linker sections 等契约仍可能深入 platform/runtime/loader/kernel glue。

**处理：** 阶段 A 做代码级依赖审计；抽离真正通用的 Runtime/kernel loader contract；OHOS 新建 host backend 和 kernel image carrier。逐个阻塞点做原型，估算以真实编译和设备 probe 更新计划。

### 12.2 Host 页大小与 Guest 固定映射

**风险：** Kernarium 为 4 KiB Guest 页设计，当前 Apple 文档同时约束 16 KiB host 页下的地址布局和映射。OHOS 手机上的 host 页大小、地址空间和 `MAP_FIXED` 行为不能假定一致。

**处理：** 启动时读取/验证 host page size；按 OHOS 目标实现 layout/映射策略；确认 4 KiB guest 结构在目标 host 页上可表达；对齐失败时明确拒绝设备，而不是以偶发 Guest crash 暴露。

### 12.3 Android Guest UML kernel 对 host ABI 的依赖

**风险：** iOS runtime bundle、内核 ELF carrier 和 host/kernel bridge 是 Darwin 适配产品。把 `.framework` 包装成 OHOS `.so` 不会自动令其中 UML kernel 能在 OHOS carrier 下运行。

**处理：** 新建 OHOS runtime product 与 ABI identity，确认 host-side kernel entry、signal、memory 和 syscalls 全链路适配后才发行 kernel artifact。

### 12.4 JIT 与执行内存

**风险：** 权限可能受审核、系统版本或坚盾守护模式限制；JIT 不可成为启动 ART 的单点依赖。

**处理：** 首期强制 gadget/无 JIT 实测；JIT 后续单独能力门控。系统拒绝时必须稳定运行解释器路径。

### 12.5 Guest AOT 的 host feature 假设

**风险：** AOT blob 是为宿主执行优化而不是 Android ELF 自身。编译/载入 ABI、地址重定位或特定 CPU feature 未满足会造成错误或 SIGILL。

**处理：** AOT 可单独关闭；先通过纯解释器正确性验收，再将 AOT 作为可选优化，对 Guest 工作负载做 differential 验证。

### 12.6 HarmonyOS 应用生命周期和后台策略

**风险：** iOS 的应用挂起/恢复、Jetsam 和后台网络策略不能直接映射为 HarmonyOS。

**处理：** 将前后台行为列为产品能力契约；首期采用前台本地执行、退后台暂停或停止的保守路径。长后台能力需另行获得平台许可并验收。

### 12.7 镜像体积、磁盘与冷启动

**风险：** Android release 大，下载解压和 Guest boot 占用空间、内存、CPU，设备间差异明显。

**处理：** 镜像按需下载/导入、SHA-256/identity 校验、原子安装和磁盘空间预检；设置 RAM 档位；显示真实阶段；超过预算可转远程代理。

### 12.8 分发和许可

**风险：** Kernarium GPL-2.0-or-later、Android/LineageOS/第三方依赖许可、动态代码执行政策和平台受限权限都会影响发布。

**处理：** OHOS 发行产物按文件/依赖生成 notices 和 source offer；审核嵌入 runtime、下载 Android image/Worker 以及 Spider JAR 执行模式的许可与平台发布政策。技术可运行与可上架是不同验收项。

## 13. 实施时的明确禁区

- 不将 Android Guest 内的 `app_process64` 改成宿主 `execve`。
- 不把 ART、Android framework 或 Worker Android `.so` 改编译成 OHOS ABI。
- 不把 iOS `.framework`、Mach-O image、Apple signing、UIKit、Metal/Mach entitlement 直接放入 HAP。
- 不以构建出一个 `.so`、在 DevEco 模拟器加载 addon 或 Guest Linux kernel 单独启动作为 ART 移植完成。
- 不默认要求 JIT、不默认授予 RWX、不因 JIT 权限缺失而崩溃。
- 不把 Guest 服务监听到 `0.0.0.0`，不提供宿主任意 shell/命令执行 N-API。
- 不在 ArkTS UI/Ability callback 同步运行长时间 Runtime API、ADB 或磁盘操作。
- 不修改现有远程 Spider backend 的 body/响应合同；本地 backend 必须复用同一合同并可回退。

## 14. 第一个可执行里程碑

首个工程里程碑不是“完成全部 Android 兼容层”，而是：

> 在一台明确记录 HarmonyOS NEXT 版本与 arm64 型号的真机上，从 HAP 调用 N-API，运行 OHOS NDK 构建的 headless Kernarium Runtime，以无 JIT gadget 模式启动当前 Android Guest，连接 Guest adbd，并通过 Guest 内 ART `ArtHeadlessMain` 的 `/health` 检查。

达到该里程碑后，再接入 ArkTS type=3 Spider API、设置页面、远程回退和真实 Spider 源验收。该切分能尽早回答实际最大未知：Kernarium Darwin host/UML kernel 的核心内存、信号、线程和设备 contract 是否能在 HarmonyOS 应用进程内成立。

## 15. 代码入口索引

| 能力 | 现有参考 |
|---|---|
| iOS VM 状态、启动、资源预算、镜像路径和 worker provisioning | [`TVBoxCore/Services/LocalSpiderVMManager.swift`](../TVBoxCore/Services/LocalSpiderVMManager.swift) |
| Runtime boot、运行、停止、vsock、转发的 C ABI | [`TVBoxCore/Runtime/KernariumRuntime.h`](../TVBoxCore/Runtime/KernariumRuntime.h) |
| ADB host client | [`TVBoxCore/Services/SpiderVMAdbClient.swift`](../TVBoxCore/Services/SpiderVMAdbClient.swift) |
| iOS Spider API 请求分发与 Worker 参数语义 | [`TVBoxCore/Services/SourceService.swift`](../TVBoxCore/Services/SourceService.swift) |
| HarmonyOS Spider API 当前实现 | [`entry/src/main/ets/services/SourceService.ets`](entry/src/main/ets/services/SourceService.ets) |
| HarmonyOS 既有 app 结构与 platform mappings | [`DESIGN.md`](DESIGN.md) |
| iOS embedded VM 总体设计和镜像流程 | [`../docs/EMBEDDED_ANDROID_VM_SPIDER_PLAN.md`](../docs/EMBEDDED_ANDROID_VM_SPIDER_PLAN.md) |
| Kernarium Darwin host module ownership | `../ThirdParty/Kernarium/darwin/README.md` |
| Kernarium memory, execution and platform architecture | `../ThirdParty/Kernarium/docs/architecture.md` |
| Android guest producer and release contract | `../ThirdParty/Kernarium/android/lineage-24/README.md` |
| Guest ARM64 AOT tool/artifact contract | `../ThirdParty/Kernarium/tools/aot/README.md` |

