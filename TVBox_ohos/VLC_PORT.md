# HarmonyOS NEXT VLC 播放引擎集成移植方案

本文设计在当前 `TVBox_ohos` 播放架构中增加 VLC/libVLC 引擎，用于弥补 HarmonyOS 系统播放器在部分直播流、封装格式、音频格式和源站 HTTP 行为上的差异。VLC 作为可选播放 backend 接入，不替换现有 `media.AVPlayer` 和 FFmpeg native 播放核心。

## 1. 结论与推荐方案

**推荐：基于固定版本的 VLC 3.x/libVLC 源码构建 arm64 HarmonyOS 原生库，添加窄范围 Node-API 绑定，并把它封装成 ArkTS `PlaybackEngine`。** 先做软件解码 + XComponent surface 验证；稳定后再接入 HarmonyOS 硬件解码和性能优化。

当前已知有社区维护的 [VLC for OpenHarmony/HarmonyOS 项目](https://github.com/eclipse-oniro4openharmony/app-vlc-ohos)，采用 libVLC、OpenHarmony NDK、Node-API、XComponent/`OHNativeWindow`，同时维护 OpenHarmony 自定义 I/O 模块。该项目 README 自述仍处于 functional prototype 阶段，因此适合作为 build scripts、VLC plugin 适配、surface 和音频输出的代码参考，**不应未经审计直接作为 TVBox 的生产二进制依赖**。本方案要求固定源码 revision、完整可复现构建、按本应用 API/设备矩阵验收。

高层结构：

```text
PlayerPage / LivePage / AudioViewerBody
                 │
                 ▼
ArkTS PlaybackEngine interface / PlaybackFactory
       ┌─────────┼────────────────┐
       ▼         ▼                ▼
 AVPlayer    FFmpeg engine       VLC engine (new)
 system      existing native      libvlc
                 │                │
                 └───────┬────────┘
                         ▼
     Node-API bridge + OHOS native media adapters
       XComponent surface / OHNativeWindow / OHAudio
                         │
                         ▼
     libvlc + VLC plugins + selected contrib libraries
```

VLC 的产品能力目标是覆盖现有 UI 和 iOS VLC 引擎用例：直播 FLV/TS/HLS 等、常见容器与协议、用户自定义 HTTP 请求头、seek/pause/resume、播放状态和媒体统计、冷门音频文件。VLC 不能承诺所有源、codec、加密流或硬件解码路径都支持，能力以打包的 VLC modules 和真机验收结果为准。

## 2. 当前项目基线

### 2.1 HarmonyOS 播放路径

- `PlaybackController.ets` 当前直接持有 `media.AVPlayer`，负责 surface、状态事件、换源 generation、超时、释放、播放头、seek/倍速和播放属性。
- `PlayerPage.ets`、`LivePage.ets`、`DetailPage.ets` 通过 `XComponentController` 获取 surface ID 后交给播放控制器。
- `LivePlaybackCoordinator.ets` 管理直播频道、线路切换、错误恢复和重试，目前将 AVPlayer 状态作为播放状态输入。
- `AudioViewerBody.ets` 也使用 AVPlayer；当前注释指出 OGG/OPUS/APE/WMA 等冷门音频依赖缺失。
- `Models.ets` 已定义与 iOS 对齐的 `PlayerEngine` raw values（System=0、VLC=10、IJK=20）和 `VLCBufferMode`，但枚举存在不代表 OHOS VLC backend 已经接线。
- `TVBox_ohos/entry/src/main/cpp/player_core.c` 与 `player_core.h` 是现有 FFmpeg C 播放核心。其 callback API、generation token、surface/native-window、音频 pull、HTTP header 和 native render 设计可以作为 OHOS 原生播放器边界参考；它不是 libVLC。
- 当前 native CMake target 名为 `tvbox_ffmpeg_player`，并由 `napi_init.cpp` 注册 N-API 模块；FFmpeg 依赖由 `entry/src/main/cpp/third_party/install/arm64-v8a` 提供。新增 VLC 必须审计并管理 VLC 自带/依赖的 FFmpeg 版本，避免同进程加载时 SONAME 和符号冲突。
- 把 VLC N-API binding 作为独立 target 接入；不把 VLC 生命周期与 FFmpeg `napi_init.cpp` 混在同一个源文件中。基线构建验证应确认现有 FFmpeg target 和 VLC target 都被 Hvigor 正确触发及打包。

代码入口：

- [`PlaybackController.ets`](entry/src/main/ets/services/PlaybackController.ets)
- [`LivePlaybackCoordinator.ets`](entry/src/main/ets/services/LivePlaybackCoordinator.ets)
- [`PlayerPage.ets`](entry/src/main/ets/pages/PlayerPage.ets)
- [`LivePage.ets`](entry/src/main/ets/pages/LivePage.ets)
- [`AudioViewerBody.ets`](entry/src/main/ets/pages/AudioViewerBody.ets)
- [`Models.ets`](entry/src/main/ets/services/Models.ets)
- [`entry/src/main/cpp/player_core.h`](entry/src/main/cpp/player_core.h)
- [`entry/src/main/cpp/player_core.c`](entry/src/main/cpp/player_core.c)
- [`entry/src/main/cpp/CMakeLists.txt`](entry/src/main/cpp/CMakeLists.txt)
- iOS/tvOS VLC 行为基准：[`TVPlaybackEngines.swift`](../TVBoxTV/Playback/TVPlaybackEngines.swift)、[`PlaybackEngines.swift`](../TVBoxShared/ViewControllers/PlaybackEngines.swift)、[`FileViewerControllers.swift`](../TVBox/ViewControllers/FileViewerControllers.swift)

### 2.2 产品集成原则

1. AVPlayer 继续作为系统默认引擎；VLC 是可选 backend，也是系统引擎失败时可配置的 fallback。
2. 现有 FFmpeg native player 如仍在 HarmonyOS 页面使用，保留为独立 backend。VLC 接入后再根据用户选择和实际能力决定引擎顺序，不把其悄悄替换成 VLC。
3. 播放页面和直播协调器依赖统一播放接口，不直接 import libVLC N-API 对象。
4. audio-only 播放可以使用 VLC 音频输出而不要求可见 video surface；视频播放必须等待 Surface ready 后才绑定输出。
5. 线程/回调必须经 generation/session token 隔离，停止或换源后丢弃迟到事件。
6. 系统引擎和 VLC 的能力差异由 factory/capabilities 明确表达，设置页只显示实际可用引擎。

## 3. 集成边界与 native 打包

### 3.1 源码/构建布局

建议的目录所有权如下（按仓库实际构建约定调整）：

```text
TVBox_ohos/
├── third_party/vlc/                      # 固定 tag/commit 的 VLC 源码或受管 submodule
├── scripts/build_vlc_ohos.sh             # 源码、contrib、核心、plugins 的可重复构建入口
├── entry/src/main/cpp/
│   ├── CMakeLists.txt                    # 原 FFmpeg target 与 VLC target 分开声明
│   ├── napi/vlc_napi.cpp                  # libvlc instance/media/player/events binding
│   ├── napi/vlc_audio_output.cpp          # OHAudio adapter 或 libvlc audio callbacks
│   ├── napi/vlc_surface_registry.cpp      # Surface ID / NativeWindow 与 player 映射
│   └── vlc_ohos/                          # VLC custom module patch 或 native adapter
├── entry/src/main/cpp/types/libtvbox_vlc/
│   ├── Index.d.ts                         # ArkTS 公开声明
│   └── oh-package.json5
└── entry/libs/arm64-v8a/
    ├── libtvbox_vlc_napi.so
    ├── libvlc.so / libvlccore.so           # 由固定构建生成
    ├── libvlc_*.so                        # 被选择的 plugins/modules
    └── VLC plugin manifest/cache          # 符合 VLC 插件发现规则的资产
```

构建产物目录不应作为人工复制/升级的唯一流程。`build_vlc_ohos.sh` 应从锁定 revision 开始，准备 contrib、构建 VLC、拷贝所选动态库与 modules、生成 manifest、校验 ABI 和依赖闭包，再进入 Hvigor HAP 构建。构建中间目录和可重生成产物按仓库 ignore 规则管理。

### 3.2 保留 native CMake 模块边界

现有 CMake target 负责 FFmpeg player 和其依赖。推荐拆成独立 CMake targets：

- `tvbox_ffmpeg_player`：当前 FFmpeg backend，不因 VLC 接入改变源文件/依赖语义。
- `tvbox_vlc_player`：VLC N-API binding 和少量宿主桥接代码。
- `vlc` / `vlccore` / VLC modules：由 pinned VLC build 输出导入，不把巨大的 VLC source file list 混进 TVBox player target。
- `tvbox_media_platform`（若多个 backend 共用）：`OHNativeWindow` 生命周期、OHAudio 生命周期、日志、路径/插件目录获取。

同一 HAP 中如果需要 FFmpeg 和 VLC，先确定两者是否会同时装载各自 `libav*`。推荐按以下顺序处理：

1. 选定一套 FFmpeg 版本和 configure flags；让 VLC 与现有 native player 共用一份 ABI 完全匹配的 FFmpeg build，前提是 VLC contrib 和 TVBox player 所用 headers、SONAME、configure feature、symbol set 均核实一致。
2. 若不能共用，构建时对某一方做完整 symbol/SONAME namespace 隔离并验证所有依赖重定位；普通改文件名不足以消除 ELF symbol interposition。
3. 若无法可靠隔离，首版 HAP 不同时载入两个引擎的 FFmpeg 栈：按 build flavor 或产品配置只打包一个 native stack，再由 AVPlayer + 被打包的 backend 组合交付。

不要同时打包多个同 SONAME 的 `libavcodec.so` / `libavformat.so` 并依赖加载顺序碰巧正确。通过 `llvm-readelf` 检查每个 ELF 的 `DT_NEEDED`、SONAME、符号版本、ABI，实机验证动态 linker 实际加载目标。

### 3.3 VLC plugin/module 部署

libVLC 通过插件发现机制加载 demux、access、codec、stream filter、audio output 和 video output modules。仅打包 `libvlc.so` 与 `libvlccore.so` 不代表支持相应格式。

- 由 build script 生成 TVBox 的最小 plugin set 和 plugin manifest/cache，固定每个 plugin 的来源、license、ABI 和 hash。
- HAP 中插件随签名包只读放置，运行时通过可取得的 bundle path 设置 plugin path（例如编译时安装布局或运行时 `VLC_PLUGIN_PATH`/VLC option）。不能把社区原型中的 `/data/storage/...` 固定路径照搬。
- 所需动态依赖全部随包或来自允许的 HarmonyOS NDK API；禁止依赖设备恰好预装的私有 system/vendor `.so`。
- 不在首次播放时扫描未知目录或联网下载插件；启动阶段做目录与 manifest 检查，缺少模块时报出 native diagnostic。
- VLC configuration/cache 若需要写入，只放在 application Context 提供的 cache/files 子目录；插件和可执行代码仍从签名 HAP 中加载，避免从可写路径加载 native modules。

## 4. Vulkan/视频输出策略

VLC 在 HarmonyOS 的成败关键不仅是交叉编译，还在于视频输出 module 和 XComponent/Surface 生命周期。建议分两步实现。

### 4.1 第一阶段：libVLC software callback → 现有 GL renderer

先为 libVLC player 配置 video callbacks（format setup、lock/unlock/display 或等价 API），输出稳定的软件像素格式（建议先限定 RV32/RGBA 或 NV12）。native bridge 收到帧后交给现有 GL renderer / NativeWindow 展示。现有 FFmpeg `gl_video_renderer.cpp` 可复用 EGL/GL surface 生命周期和图像绘制实现，但不可假设 VLC 的帧布局、stride、颜色矩阵与现有 FFmpeg callback 相同。

优势：较快完成 demux/codec/headers/状态/ArkTS 集成，便于隔离问题。限制：CPU 颜色转换、frame copy 和软件解码可能使高分辨率直播掉帧或发热；它是功能验证路径，不保证是最终性能路径。

处理要求：

- VLC video callback 线程只做有界的 frame handoff；不要在 VLC decoder callback 里等待 ArkTS/UI 线程。
- VLC 回调帧生命周期通常只在回调期间有效，交给异步渲染前必须复制到由 render queue 拥有的缓冲区，或使用在锁定期内完成的同步 upload。
- Surface detach、页面销毁、换源时按顺序暂停/停止 VLC，解绑 video callbacks/native window，释放 surface/native window 引用，清空队列，再销毁 player。
- 使用 queue 上限和丢帧策略，不能让慢 UI/render queue 无限占用内存。
- 对宽高、stride、pixel format、rotation、色彩范围/矩阵进行显式传递；不将 RGB buffer 默认解释为宽度紧密排列。

### 4.2 第二阶段：OHOS native vout + `OHNativeWindow`

稳定的产品视频输出采用 libVLC OHOS video output module，或经验证的 NativeWindow/GLES backend：

1. ArkTS 页面通过 `XComponentController` 获取 Surface ID，把它传给 VLC N-API player。
2. native 层通过 HarmonyOS NativeWindow API 从 Surface ID 创建/获取 `OHNativeWindow`。
3. 每个 VLC player/session 持有独立 Surface/NativeWindow 引用；支持 attach/detach/resize，禁止全局单窗口假设。
4. 选择可行的呈现方式：VLC GLES/EGL vout 将 decoded frames 渲染到 surface；或自定义 vout module 通过 NativeWindow buffer queue 提交图像。
5. 在 Surface destroy 前停止输出并销毁/解绑 NativeWindow；异步 VLC callback 通过 session generation 拦截过期 Surface ID。
6. 先接通软件解码输出，逐步验证 VLC GLES/EGL、surface transform、横竖屏、缩放和色彩格式。

社区 HarmonyOS port README 描述了 XComponent/`OHNativeWindow` 和 software/GLES video paths，其 implementation plan 也提醒基于 Surface ID/Controller 明确管理 surface 生命周期。实现时必须对照目标 HarmonyOS SDK 头文件和真机 API，不把第三方 port 的 prototype 代码视作稳定 API contract。

### 4.3 硬件解码

将硬解作为性能增强阶段：

- 优先选择设备支持的 HarmonyOS 媒体解码 API，并核实对应 VLC video output/decoder module 是否真实实现零拷贝或 NativeWindow 输出；只存在 FFmpeg `hwcontext_oh.h` 不代表 libVLC 自动具备相同支持。
- 设备不支持、codec/profile/分辨率不符、Surface 尚未绑定、解码 session 创建失败时，按 codec 能力回退到 software decode；在设置中允许用户选择 auto/software（如需求和 API 可行）。
- 释放 VLC player 前停止硬解 session，避免 OHCodec、NativeWindow、VLC callbacks 跨生命周期使用。
- 真机验证 HEVC、H.264、AV1 等具体 codec/profile；不能以“VLC 可解码”推导硬解可用。

## 5. Audio 输出策略

`libvlc_audio_set_callbacks` 允许把解码 PCM 交给应用音频输出。第一版可以通过该机制接入 HarmonyOS OHAudio renderer；也可开发 VLC `aout` module。推荐先做 libVLC audio callbacks adapter，避免一开始维护完整插件接口。

Audio adapter 必须实现：

- VLC audio setup callback 报告采样率、声道布局、PCM format；将其映射到 OHOS audio renderer 支持的格式，必要时经 libVLC audio callback format negotiation 转为固定的 signed PCM。
- VLC audio play callback 接收 PCM 数据，写入有界 ring buffer 或直接提交 OHAudio buffer；处理 partial write、underrun、flush、pause/resume 和 drain。
- 不在实时音频 callback 中分配大块内存、做磁盘/网络操作或等待 ArkTS。
- VLC seek、换源、stop 后 flush 旧 PCM；generation token 阻止旧 source 音频写入新 session。
- audio-only page 不依赖视频 Surface；track change、声道变化和采样率变化可重建 renderer。
- 音量、静音、音频焦点/打断、后台播放行为需与 HarmonyOS 产品策略一致；系统音频 focus/API 若未接入，应在产品行为中明确。

若社区 OHOS VLC fork 已有 `aout_ohos`，应优先评审其设备 API 使用、audio callback 线程、错误恢复和 license，再决定复用或改用 libVLC callbacks。不能同时让 VLC 自己创建 `aout_ohos` 和 TVBox 创建 OHAudio 输出，否则会双重出声。

## 6. libVLC N-API 接口

### 6.1 JS/ArkTS API 范围

不要对 ArkTS 暴露完整 libVLC C API。实现 TVBox 播放所需的最小模块，例如 `libtvbox_vlc.so`：

```ts
export interface VlcPlayer {
  setSurfaceId(surfaceId: string): void;
  clearSurface(): void;
  load(url: string, headers: Record<string, string>, options: VlcOptions,
       generation: number): Promise<void>;
  play(): void;
  pause(): void;
  stop(): Promise<void>;
  seek(positionMs: number): void;
  setVolume(percent: number): void;
  setMuted(muted: boolean): void;
  setAspectRatio(ratio: string | null): void;
  getPositionMs(): number;
  getDurationMs(): number;
  getVideoSize(): { width: number; height: number };
  getInputBytesPerSecond(): number;
  release(): Promise<void>;
}

export interface VlcOptions {
  networkCachingMs: number;
  liveCachingMs: number;
  userAgent: string;
  hardwareDecode: 'auto' | 'disabled';
  audioOnly: boolean;
}

export interface VlcEvent {
  generation: number;
  state: 'opening' | 'buffering' | 'playing' | 'paused' |
         'stopped' | 'ended' | 'error';
  timeMs: number;
  durationMs: number;
  width: number;
  height: number;
  inputBitrate: number;
  errorCode: number;
  errorMessage: string;
}
```

ArkTS API 应按实际 libVLC event semantics 校准；`ready` 可在 `playing` 或媒体可播放事件到达时构造，不能把 `buffering` 事件错误当作启动失败。事件注册通过 TSFN 或 N-API thread-safe callback，释放时保证 callback 停止后再销毁 JS references。

### 6.2 Native ownership 与线程安全

- 每个 ArkTS `VlcPlayer` wrapper 持有 `libvlc_instance_t`/`libvlc_media_player_t` 对象或共享实例的强引用；明确 instance 是进程单例还是每 player 创建。建议可复用一个 instance，player 独立，按配置缓存共享。
- 每个 media source 创建独立 `libvlc_media_t`，设置 URL、HTTP 头、UA、缓存选项后绑定到 player。替换 media 时先停止旧 media。
- VLC events 可能从 libVLC 内部线程触发；事件只复制必要标量/字符串并投递到 TSFN，不能在回调内调用 JS/ArkTS。
- 所有回调携带 player ID 和 generation。ArkTS 只处理当前 generation 的事件。
- `stop/release` 必须支持幂等；顺序为 stop playback → detach audio/video callbacks/surfaces → 等待 VLC 线程退出/事件回调 quiesce → release media/player/instance/native references。
- Native handles 不以可猜测整数作为裸指针；使用 N-API wrapped object 或校验 generation 的 handle registry，析构时移除注册。
- VLC log callback 接入项目 `LogManager`/native hilog，过滤敏感 URL query、Cookie、Authorization 头，不记录完整 headers。

## 7. ArkTS 播放层重构

### 7.1 抽出 backend interface

当前 `PlaybackController` 把 AVPlayer 生命周期和 UI 合同混在同一服务。先将公开 playback contract 抽象为 `PlaybackEngine` interface，保持页面现有方法的语义：

```ts
interface PlaybackEngine {
  setCallbacks(callbacks: PlaybackCallbacks): void;
  setSurfaceId(surfaceId: string): void;
  clearSurface(surfaceId?: string): void;
  load(url: string, headers: Record<string, string>, resumeMs?: number): Promise<number>;
  play(): void;
  pause(): void;
  seek(positionMs: number): void;
  stop(): Promise<void>;
  release(): Promise<void>;
  setMuted(muted: boolean): void;
  setVolume(percent: number): void;
  get state(): PlaybackState;
  get currentTimeMs(): number;
  get durationMs(): number;
  get videoWidth(): number;
  get videoHeight(): number;
  get bytesPerSecond(): number;
}
```

`AVPlaybackEngine` 由当前 `PlaybackController` 迁出，保持其实例隔离、迟到释放、超时和 generation 保护。新建 `VlcPlaybackEngine`，把 N-API module 包装成同一接口。若现有 FFmpeg native engine 确需作为可选 backend，也实现同一接口，不要在页面中出现三套播放器分支。

### 7.2 Factory、设置和兼容

- 保持 `PlayerEngine` raw values 0/10/20，避免改写已有用户 Preferences。
- 新增能力表 `PLAYBACK_ENGINE_CAPABILITIES`，按 native library 是否成功加载、当前设备是否支持和产品开关筛选列表。
- `PLAYER_ENGINE_AVAILABLE` 不能在 VLC 未打包或初始化失败时仍把 VLC 显示为可用；VLC 初始化失败应在本次进程标记 unavailable，设置项回落为 system 并给出原因。
- VOD、直播的设置项分别保存；直播系统引擎遇到 FLV 可按现有业务策略默认选 VLC 或一次 fallback；若 VLC 未可用，再回到 FFmpeg/native 支持路径或显示错误。
- 对带自定义 headers 的 CDN 流，先由当前 AVPlayer header 支持结果决定；仅当系统播放实际失败或当前 source class 被确认必须走 libVLC 时才切换，避免无条件将所有带 header 流路由 VLC。
- `VLCBufferMode` 映射到独立缓存策略；具体 `network-caching/live-caching/file-caching` 值由设置模型和实测延迟决定，不硬写未经实测的默认毫秒值。
- `VideoDecodeMode` / `PLAY_DECODE_MODE` 要映射到 backend 支持的实际选项。UI 不可把 VLC 软件硬解开关伪装成完全等同 FFmpeg/Android MediaCodec 的行为。
- `PlaybackEngine.IJK` 当前在 HarmonyOS 无实际 IJK backend。保持现有历史 raw value，但从可选项中过滤或明确回退 AVPlayer，直到 IJK 真正实现。

### 7.3 LivePlaybackCoordinator 适配

`LivePlaybackCoordinator` 现在直接使用 AVPlayer 类型和枚举。VLC 集成时需将其依赖收敛到 backend-neutral state：

- 用统一 `PlaybackState` 和 `PlaybackEvent` 替代 `media.AVPlayerState`，覆盖 opening/preparing、buffering、playing、paused、completed、error、released。
- 保留现有频道/线路 recovery epoch、connect timeout、stable-playing watchdog、busy retry 和用户选台状态机。
- `buffering` 与 `playing` 的业务判断需要对照 tvOS `TVVLCPlaybackEngine.isPlaying`：播放意图 + time 进度不能因 VLC 在直播时长时间 buffering 状态而误判停播。
- 网速数据显示使用 VLC 输入字节速率/bitrate 或 native byte counter，统一单位为 bytes/s；未知值为 0，页面不得猜测。
- `videoSize` 从 VLC video-size callback/event 获取；音频-only 及尚未协商尺寸时为 0x0。
- 换台和错误恢复时正确 stop 当前 backend；如果 Surface 仍有效，可以复用但必须刷新 generation 和 video callback。

### 7.4 UI Surface 管理

VLC/AVPlayer 使用同一 ArkUI `XComponent` 时，Surface ID 传给当前 backend；不要因为选择 VLC 就创建第二个叠在同位置的 XComponent。

- 播放器 backend 启动前确保 surface ready；Surface 销毁时先 `clearSurface`，再销毁 player。
- `DetailPage` 的内嵌预览可能与全屏 PlayerPage 同时存在。每个 surface 和 player 独立，不能用全局 VLC video window 指针。
- 旋转、裁剪和 aspect ratio 统一由 renderer/video output 承担。libVLC `videoAspectRatio` 与 AVPlayer `VideoScaleType` 不完全等价，定义 mapping，并真机核查 Fill/Crop/16:9/4:3/原始。
- 若先用 software frame callbacks + GL renderer，保证 callback thread 与 render thread 同步模型稳定；若用 NativeWindow vout，surface 尺寸更新和 buffer queue 用 HarmonyOS 原生 API。

## 8. 与现有 FFmpeg player 的共存策略

当前项目投入了原生 FFmpeg decoder/player：自有 buffer/resilience、OHAudio pull API、OpenHarmony OHCODEC hardware context、GL renderer、字幕 tap 等。VLC 接入不应重复开发已经满足的功能，也不能假设其能力全被 VLC 覆盖。

建议明确三类引擎定位：

| Backend | 主要用途 | 优缺点 |
|---|---|---|
| AVPlayer | HarmonyOS 原生支持良好的 VOD/HLS/常用 codec | 系统集成和能耗好；格式/直播协议依赖 ROM |
| FFmpeg native | 当前 TVBox 已有的自定义 decode/render/audio 路径、精细 native 控制 | 项目可控；目前 native CMake/FFmpeg 已占用一套 libav ABI |
| libVLC | 需 VLC demux/access/codec/module 行为的直播、容器和冷门音频回退 | plugin 包体较大；OHOS vout/aout 集成和 license/ABI 维护成本高 |

首个 VLC MVP 可选两种组合策略：

**策略 A（推荐优先验证）：VLC 仅做 AVPlayer fallback。** 页面先走 AVPlayer；识别出不支持流或播放失败时，按 source policy 重新由 VLC 打开。同一时间只保留一个 active playback engine，降低 Surface、内存和 FFmpeg duplicate-load 风险。

**策略 B：用户可显式选择 AVPlayer / FFmpeg / VLC。** 适用于用户需要指定协议、解码、缓存行为的情况；要求设置 capability gating、三 backend 兼容状态机和 FFmpeg/LibVLC 依赖冲突解决方案。

不要在首发版同时启动两个 backend 探测同一流；不要双开解码器后只显示其中一个画面。VLC fallback 只执行一次，失败后进入统一错误态，避免 AVPlayer↔VLC 无限来回切换。

## 9. HTTP、协议和 iOS 行为对齐

从 iOS `TVVLCPlaybackEngine`、`TVVLCPlaybackEngineFactory`、`AudioPlayerViewController` 迁移以下可观察行为：

- User-Agent：TVBox 当前使用浏览器 UA，应继续由应用明确传递，不依赖 libVLC 默认 UA（部分直播/CDN 会基于 UA 拒流）。
- 自定义请求头：把 `Record<string,string>` 稳定编码成 libVLC media option/header API；正确处理大小写、空格、重复头和 Cookie。日志必须脱敏。
- VLC media options：网络缓存、live caching、file caching、HTTP reconnect/user-agent 等逐项核查 VLC 3.x 实际 option 语法；option 作用范围（global/media/player）需测试，不拼接未经 escape 的单字符串 shell 风格参数。
- 直播 buffering：保持状态提示、防卡 watchdog 和“一条 URL 最多一次 fallback”逻辑。
- 多轨/分辨率：当前 tvOS UI 可展示视频尺寸和网络速率；HarmonyOS first cut 可实现基本分辨率/网速，再逐项添加 audio/subtitle track UI。
- seek：VOD 位置单位统一毫秒；直播 seek 未必支持，应返回无操作或具体能力，不伪报成功。
- aspect ratio：映射默认/16:9/4:3/填充/原始/裁剪；libVLC 只接受部分显式 ratio，其他模式使用默认渲染模式或由 surface container 实现。
- audio-only：浏览器 UA、Cookie/Referer、自定义头、封面与进度控制、15 秒快进/快退（当前 iOS 行为）在 VLC audio backend 上保留。
- 文件来源：本地 file URI、网络 URL、带 header 的网盘 URL 都要单独验证权限、fd 生命周期与 VLC access module。

TVBox `SourceService` 返回的视频 URL 与 headers 不变；播放器层按选定引擎消费它们，不在 Spider 解析层拼接播放引擎参数。

## 10. VLC 构建和交付工程

### 10.1 锁定输入

首次实现前固定：

- VLC source release/tag/commit，及 OHOS fork/patch revision。
- VLC configure flags、模块白名单和 plugins manifest。
- contrib 项目版本、toolchain、sysroot 和所有构建补丁。
- FFmpeg 版本/配置，以及与项目现存 FFmpeg library 的共用或隔离方案。
- HarmonyOS SDK/NDK API、目标 ABI `arm64-v8a` 和 minimum API。
- 每个动态库、plugin、model/resource 的 license/SPDX/hash。

禁止从 GitHub `main` 下载未固定二进制直接打入 HAP；每次更新都由脚本重建、审计依赖、检查包体大小和设备回归。

### 10.2 Build script 阶段

构建脚本执行顺序：

1. 校验 HarmonyOS NDK/toolchain、host build tools、所需依赖工具版本。
2. 初始化固定 VLC source tree 和 contrib 输入；复用下载缓存但校验 hash。
3. 使用 OHOS NDK toolchain 交叉编译依赖；禁用不支持功能（例如需守护进程/桌面服务/系统私有 API 的模块）。
4. 编译 libvlccore/libvlc 和精选 VLC modules。
5. 编译 `libtvbox_vlc_napi.so`，链接 Node-API、NativeWindow、OHAudio/必要的图形库及 libVLC。
6. 生成完整 `DT_NEEDED` 闭包和插件 manifest；检查不允许的 system/vendor 依赖、undefined symbols、架构不符和重复 FFmpeg SONAME。
7. 将库和插件映射到 HAP native library/resource 目录；确认 libVLC plugin loader 可解析最终安装路径。
8. 输出 licenses/notices 和 source archive/offer 所需材料。

HarmonyOS CMake 使用 DevEco SDK 附带的 `ohos.toolchain.cmake` 和 `OHOS_ARCH=arm64-v8a`。VLC autoconf/contrib build 可能需要单独 toolchain wrapper；不能直接把 Android NDK 工具链参数用于 OHOS 目标。

### 10.3 Package 与包体

- 先统计完整 HAP 增量：libvlc、vlccore、必要 plugins、FFmpeg/contrib 和可能的模型资源。
- 不打包没有启用的 codec/GUI/interface plugins；同时不删除被启用 modules 的动态依赖。
- 先采用 arm64 单 ABI 产品，后续再引入其他 OHOS ABI。
- 若包体不能接受，考虑 VLC runtime 按需拆分 HSP/HAR 或由授权的应用分发机制提供，但不能直接从普通可写目录动态加载未经签名/平台允许的 native code。
- Debug 版本打开 VLC module/loader diagnostic；Release 版本关闭高频日志并保留用户可导出的精简日志。

## 11. 实施阶段

### 阶段 0：基线与 prototype 评估

1. 确认当前 `TVBox_ohos` HAP/native target 可以按仓库现有方式构建，并记录输出和依赖 ABI。
2. 检查当前 FFmpeg libs 的真实版本、SONAME、OHCODEC build config 和现有 runtime linker 情况。
3. 固定一个 libVLC OHOS prototype revision 作只读参考；对 build patches、NAPI、surface、audio、plugin path 逐项做安全/许可/SDK 适配审阅。
4. 选定目标手机/TV 设备及 HarmonyOS NEXT build，列出希望支持的 stream/format/codec fixture 集。
5. 通过 iOS VLC 行为确定首期真实需求集：FLV live、HLS、MPEG-TS、MP4/MKV VOD、Cookie/Referer header、WMA/OGG/OPUS/APE audio。

退出条件：依赖版本策略、license 策略和 FFmpeg coexistence 决策明确；native baseline 构建问题已定位。

### 阶段 1：最小 libVLC runtime build

1. 将 pinned VLC/contrib 构建成 arm64 OHOS libs，只启用一个本地 media 测试源所需模块。
2. 实现 N-API `createInstance/createPlayer/release` 和 VLC log callback。
3. 设备 HAP 中 `dlopen`/linker 正确加载 `libvlc`、`libvlccore` 与 plugin module；从 bundle path 发现插件。
4. 对本地受支持测试视频读取 metadata/playing/end/error。

退出条件：最小 local file 播放在目标设备上通过；插件加载、动态库依赖、退出清理稳定。

### 阶段 2：软件视频 Surface 与 audio

1. 用 XComponent surface ID 驱动 VLC software output，初始通过 video callbacks + 现有 GL renderer 验证。
2. 完成尺寸、stride、format、scale、rotation、detach 和换源处理。
3. 接通 OHAudio 输出 callback/module，覆盖有声视频和 audio-only。
4. 建立所有 VLC callback/ArkTS event 的 session generation 和 teardown 顺序。

退出条件：本地 H.264/AAC 与一段高分辨率样片连续播放、pause/resume/seek/stop、surface destroy/recreate 正常；后台退场没有 native crash 或线程残留。

### 阶段 3：网络、headers、直播和格式覆盖

1. 接入 HTTP access、UA、headers、Cookie/Referer、timeout/caching/reconnect options。
2. 接入 FLV、HLS、TS、MP4/MKV、重定向、TLS、带鉴权源的测试集。
3. 验证 buffering 状态、网络恢复、坏包、EOF、长时间直播和用户切台。
4. 接入分辨率、进度、网速/bitrate、静音和 aspect ratio。
5. 加入冷门音频播放格式和 audio-only 页面行为。

退出条件：VLC 相对 AVPlayer/现有 FFmpeg 的预期差异清楚；所有首期格式有实际设备结果记录。

### 阶段 4：统一 PlaybackEngine 与产品接线

1. 抽 `PlaybackEngine` interface，将现有 AVPlayer controller 包成 `AVPlaybackEngine`。
2. 新增 `VlcPlaybackEngine` 和 `PlaybackFactory`；按设置和能力决定 backend。
3. 将 PlayerPage、LivePage、DetailPage、AudioViewerBody、LivePlaybackCoordinator 改为 backend-neutral contract。
4. SettingsPage 仅在 VLC native libs 初始化成功时显示 VLC；实现 VOD/live 分设与 VLC 缓存选项。
5. 对 system failure 做最多一次 VLC fallback；保留错误原因为用户展示。

退出条件：核心页面不直接访问 AVPlayer/VLC N-API 类型；切换引擎和历史设置值不损坏。

### 阶段 5：硬件解码、性能与正式打包

1. 实现 OHOS VLC hardware decoder/output integration；逐设备探测 codec/profile。
2. 测试 720p/1080p/HDR、长直播功耗、Surface 重建、内存释放和网络抖动。
3. 调整 modules、contrib、缓存档位和 package composition。
4. 完成 GPL/LGPL notices、源码提供、应用分发策略审核、第三方 license attribution。
5. 锁定 HAP release 产物和 VLC/runtime source manifest，建立后续更新流程。

退出条件：目标 HarmonyOS 设备矩阵通过；fallback 和软件解码路径有完整覆盖；license 和 package 可发布。

## 12. 验收矩阵

| 范畴 | 验收项 | 验收要求 |
|---|---|---|
| 构建/ABI | arm64 OHOS build、DT_NEEDED、plugins | 从锁定 source 脚本重建；无错 ABI、未解析私有系统库、未解决的重复 SONAME |
| HAP load | N-API module、libvlc、vlccore、plugin path | 真机安装后可创建/release；找不到 plugin 时错误明确，不 crash |
| 文件播放 | MP4/MKV/本地 URI | 路径、fd、权限、音视频 track、seek/end 状态正确 |
| 网络 VOD | HTTP/HTTPS、UA、header、redirect、Cookie | server fixture 验证收到预期 headers；敏感头不会进入日志 |
| 直播 | FLV、TS、HLS、断线/缓冲 | 连接超时、buffering、恢复/失败状态符合协调器行为；切台不泄漏 player |
| 音频 | OGG/OPUS/WMA/APE（按 modules） | OHAudio 播放、pause/resume/seek/stop、声道/采样率变化正确 |
| UI surface | attach/resize/detach/rotation/recreate | 无黑屏死锁、native window 泄漏、过期 callback 绘制 |
| Audio focus | 电话/系统打断/应用后台（按产品范围） | 输出按策略暂停/恢复，退出后无后台残留音频 |
| 运行稳定性 | 连续播放、重复换源、释放、内存压力 | 多次生命周期无 native crash、线程/FD/Surface/NativeWindow 泄漏 |
| 画面显示 | 分辨率、aspect、色彩、方向 | 尺寸从实际 decoder 事件取得；Fit/Crop/Fill 与 UI 语义一致 |
| fallback | AVPlayer → VLC 与 VLC 不可用 | 一条 URL 最多一次 fallback；VLC 缺失时回到系统/FFmpeg 或明确失败 |
| 设置迁移 | raw value/历史 Preferences | system/VLC/IJK raw values 保持不变；未实现的 IJK 正确过滤/回退 |
| 包体/许可 | HAP 大小、notices、source offer | 精简模块实际可用；所有 GPL/LGPL/contrib 义务经发行审查完成 |

验证应覆盖 API 24 对应 HarmonyOS NEXT 真机和实际发行目标设备。Host Linux/macOS 成功构建、HarmonyOS 模拟器加载或单一 MP4 成功都不足以证明直播和硬解兼容。

## 13. License 和分发

VLC 项目的主要代码涉及 GPL-2.0-or-later，libVLC/部分模块的许可可能为 LGPL-2.1-or-later 或各自独立许可证；FFmpeg、contrib 和编解码组件也有独立许可。最终义务取决于选入的具体源码文件、模块和构建方式，不能只根据“libVLC API 是 LGPL”判断整个 HAP。

发布前必须：

1. 从锁定 revision 和实际构建文件生成 source/notice 清单，按每个二进制对应到具体源码和 license。
2. 审查静态/动态链接、修改过的 VLC 插件、独立插件分发和用户可替换性要求。
3. 按适用 license 提供许可证文本、版权声明、对应源代码/修改补丁及构建方式。
4. 评估 TVBox 的分发和闭源/开源策略是否与 GPL 义务冲突；若不能满足 GPL 要求，缩小到许可允许且经过法律/发布审查的组件组合，或停止该集成方案。
5. 社区 prototype 的源码/patch 也要逐文件确认其 license 和作者 notice，不能因公开 GitHub 仓库就默认可随意拷贝。

## 14. 风险与解决办法

| 风险 | 影响 | 处理 |
|---|---|---|
| 社区 OHOS port 是 prototype | build/Surface/audio 部分可能在目标 API 或 ROM 不稳定 | 作为参考；逐 patch 审核、固定 revision、缺失处由本项目适配并真机测试 |
| VLC plugin closure 大 | HAP 包体、加载时间、RAM 上升 | modules 白名单；精简 contrib；统计完整包体；必要时分产品 flavor |
| 与现有 FFmpeg 冲突 | linker 错误、错误符号绑定、运行时崩溃 | 共用同一 FFmpeg 构建或彻底 namespace 隔离；否则首期不要同时加载 |
| NativeWindow vout 复杂 | 黑屏、Surface 崩溃、换页资源泄漏 | 先 callback 软件路径，后 NativeWindow/GLES；严格所有权/teardown |
| 软件解码性能不足 | 高分辨率掉帧、发热、耗电 | 首先验中低分辨率；后续接 OHOS hardware decoder；对不够设备限制能力 |
| OHAudio callback 调度不匹配 | underrun、延迟、杂音、stop 后回调 | 固定 PCM format、预分配环形缓冲、无阻塞写入、生命周期和压力实测 |
| VLC option/header 语义差异 | CDN 403、Cookie 丢失、直播断流 | server fixture + 真实源对照；逐项 media options 验证；统一脱敏 |
| VLC 和 ArkTS 回调竞态 | use-after-free、旧事件污染新流 | session registry、generation token、先停止 callback 再释放引用 |
| HarmonyOS API/SysCap 版本差异 | 编译或运行环境能力变化 | 只链接目标 SDK 支持的 NDK API；按实际最低版本声明和实机测试 |
| GPL/LGPL 与 TVBox 发布模式不符 | 不能按预期方式分发 | 在大规模移植前完成 license 策略审查；依赖和方案可因此调整 |

## 15. 第一阶段里程碑

第一条可评审的端到端里程碑应定义为：

> 在一台明确记录 HarmonyOS NEXT 版本和 arm64 型号的真机上，HAP 加载从固定源码构建的 libVLC/native addon；ArkTS 创建 VLC player，通过 XComponent Surface 播放一段本地 H.264/AAC 文件；状态、进度、pause/resume、stop/release 和 audio output 正常；随后播放一个要求自定义 User-Agent/Referer 的 HTTP fixture，服务端可验证实际请求头。

这个里程碑先回答 NDK/插件加载、Node-API、Surface 和音频这些基础问题，再扩展直播协议与格式覆盖。硬件解码和全量 codec 模块不属于第一条里程碑。

## 16. 参考资料

- [VLC for OpenHarmony/HarmonyOS 社区移植](https://github.com/eclipse-oniro4openharmony/app-vlc-ohos)：架构与代码参考；项目标注为 prototype。
- [该项目的 HarmonyOS implementation plan](https://github.com/eclipse-oniro4openharmony/app-vlc-ohos/blob/main/docs/vlc_ohos_implementation_plan.md)：交叉编译、NativeWindow、plugin path 和 N-API 的工程参考；需按当前分支/SDK/设备重新验证。
- [HarmonyOS NDK CMake 构建说明](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/build-with-ndk-cmake/)：应用 native library 的 OHOS toolchain 构建方式。
- [HarmonyOS C/C++ library mechanism](https://developer.huawei.com/consumer/en/doc/HarmonyOS-Guides/c-cpp-overview/)：应用 native library linker namespace 和可见库边界。
- [VLC source and licensing](https://code.videolan.org/videolan/vlc)：具体许可需以固定 revision 中的文件与 modules 为准。

