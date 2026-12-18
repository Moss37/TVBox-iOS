# TVBox → HarmonyOS 移植设计文档 (TVBox_ohos)

> 本文档只做**设计**，不含实现代码。目标是把 iOS 版 TVBox（同仓 `../TVBoxCore` 服务层 +
> `../TVBoxTV` tvOS UI）完整移植到 HarmonyOS(ArkTS/ArkUI)，功能对齐。
> 配套进度锚点见 `PORT_PLAN.md`；本文件负责“怎么设计、为什么这么设计、难点在哪”。
>
> 约定：**字段名 / 默认值 / 枚举 raw value 与 iOS 逐一对齐，不臆造**。行为以 iOS 源为准。

---

## 0. 术语与阅读须知

- **iOS 源三层**：`TVBox`（app 壳）、`TVBoxCore`（纯逻辑服务层，无 UI）、`TVBoxTV`（tvOS 焦点 UI）。
- **VOD**：点播；**Live**：直播；**Spider/jar**：catvod 的 Java 爬虫，运行在外部 `tvbox-worker` 代理里。
- **源类型 type**：`0`=XML、`1`=JSON、`3`=JAR(Spider 代理)、`4`=Remote(聚合)，另有 `csp_Local` / `csp_WebDAV` 特殊源。
- 沙箱内**无 HarmonyOS 工具链**：本设计只能靠“读源码 + 结构一致性”验证，无法编译；见 §12。

---

## 1. 移植目标与约束

| 维度 | 目标 |
|---|---|
| bundleName | `com.yung.tvbox_ohos` |
| deviceTypes | **phone / tablet / 2in1 / tv**（去掉 car/wearable） |
| targetSdk | 6.1.1(24) |
| 输入模型 | **同时支持 TV 遥控器 D-pad 与 手机/平板触摸**（对齐 migutv「两者都要」） |
| 功能范围 | 与 iOS 对齐：配置/多仓/换源、点播浏览与播放、直播、搜索、历史/收藏、网盘文件浏览与查看器（下载·图片·电子书·音频·日志）、Spider 鉴权浮层、阿里云盘扫码 |
| 参照工程 | migutv_ohos（同团队约定：services 分层、Preferences 同步缓存、EntryAbility 分设备沉浸式、aspect 映射） |

### 明确不做 / 简化（沿用上个会话结论）

- **VOD 播放器简化**：不做倍速、画面比例切换、锁屏；不自动播下一集（上/下集仍是手动按钮）。
- 直播播放器保留画面比例切换（对齐安卓 LivePlayerManager sc）。
- **无“信任所有证书”API**：TVBox 走用户填的 `api_url`，多为普通 http 或有效证书；本地 Spider 代理是明文 http。不实现全局忽略证书。
- iOS 端 tvOS 已裁掉的能力（PiP、音量滑杆、AirPlay 路由、IJK 内核）在 HarmonyOS 同样不做。

---

## 2. 总体架构

分层与 iOS 一致，UI 层换成 ArkUI 声明式：

```
┌─────────────────────────────────────────────────────────────┐
│  UI 层  ets/pages/ + ets/components/                          │
│  声明式页面 + 可复用组件（海报卡/剧集格/分类标签/浮层）      │
│  ── 通过 @State/@Link/@Provide 与 ViewModel/Store 绑定 ──     │
├─────────────────────────────────────────────────────────────┤
│  协调 / 状态层  ets/pages/*ViewModel + ets/store/*            │
│  路由(router)、当前源/分类/多仓状态、配置重载事件分发         │
├─────────────────────────────────────────────────────────────┤
│  服务层  ets/services/  （= iOS TVBoxCore 逐文件对应）        │
│  Models / Preferences / Http / ApiConfig / SourceService /   │
│  FileServices / DataStore / LogManager / NetworkMonitor /    │
│  SourceNameCache / Json(已存在)                              │
├─────────────────────────────────────────────────────────────┤
│  系统 Kit                                                     │
│  @ohos.net.http · AVPlayer+XComponent · Preferences ·        │
│  fileIo · @kit.AbilityKit/ArkUI/BasicServicesKit · cryptoFw  │
└─────────────────────────────────────────────────────────────┘
```

**关键原则**：服务层不依赖任何 UI/ArkUI 类型，纯 TS 逻辑 + 系统 Kit，保证可单元测试、可被任意页面复用（与 iOS `TVBoxCore` 无 UIKit 依赖一致）。

### 目录布局（目标）

```
entry/src/main/ets/
├─ entryability/EntryAbility.ets        # 已存在：分设备沉浸式 + 深色
├─ services/                            # 阶段 1：服务层
│  ├─ Json.ets            (已存在，已加 getIntOpt/getStringOpt)
│  ├─ Models.ets          Movie/Video/VodInfo/SourceBean/MovieSort/Live*/枚举/HawkConfig
│  ├─ Preferences.ets     HawkConfig 键读写 + 同步内存缓存
│  ├─ Http.ets            NetworkManager：get/post/DoH/重试/超时/charset
│  ├─ LogManager.ets      文件滚动 + 内存环缓冲 + 敏感字段脱敏
│  ├─ NetworkMonitor.ets  连通性 + 恢复事件
│  ├─ SourceNameCache.ets 短源名缓存
│  ├─ AppEvents.ets       事件总线（替代 NotificationCenter）
│  ├─ ApiConfig.ets       配置解析/首页源/jar/多仓/直播分组
│  ├─ SourceService.ets   home/category/detail/search/play + Spider + 豆瓣兜底
│  └─ FileServices.ets     网盘浏览/下载/Local/WebDAV/解压
├─ store/                               # 阶段 3：跨页共享状态
│  └─ AppStore.ets        当前源、分类、多仓、配置加载态（AppStorage 支撑）
├─ pages/                               # 阶段 2：页面
│  ├─ Index.ets           根容器/协调器（替换默认 Hello World）
│  ├─ ConfigPage / HomePage / CategoryPage / DetailPage /
│  │  VodPlayerPage / LivePage / SearchPage / HistoryPage /
│  │  FavoritesPage / SettingsPage /
│  │  DownloadPage / ImageBrowserPage / EbookReaderPage / AudioPlayerPage / LogViewerPage
└─ components/                          # 可复用 UI
   ├─ PosterCard / EpisodeCell / CategoryPill / NavChip / FocusableButton
   ├─ OptionPicker（替代 iOS action sheet / 双列表设置）
   ├─ SpiderAuthDialog / AliyunQRService(逻辑属 services)
   └─ VideoSurface（XComponent + AVPlayer 封装）
```

---

## 3. 技术映射表（iOS → HarmonyOS）

| iOS / Swift | HarmonyOS / ArkTS | 备注 |
|---|---|---|
| `Codable` 灵活解码 | 手写 `fromJson()` 工厂 + `Json.ets` 助手 | ArkTS 严格模式禁 `any`；String/Int 混用字段两种都兜底 |
| `struct`/`enum` + 关联值 | `class`/`interface` + `enum`(数值 raw) | raw value 与 iOS 对齐 |
| `URLSession` | `@ohos.net.http` createHttp() | 见 Http.ets |
| `actor`（串行隔离） | 单例 class + 内部串行化（Promise 链/队列） | ArkTS 无 actor；靠约定与 await 顺序 |
| `@MainActor ObservableObject` + `@Published` | `AppStorage`/`@StorageLink` + 事件总线 | ApiConfig 的发布状态改走 store |
| `NotificationCenter`（`.configDidReload` 等） | `emitter`(@ohos.events.emitter) 或自建 `AppEvents` | 见 §4.7 |
| `UserDefaults` | `@ohos.data.preferences` + 同步内存缓存 | 见 Preferences.ets |
| `AVPlayer` + `AVPlayerLayer` | `media.AVPlayer` + `XComponent`(surfaceId) | 原生支持请求头 |
| `TVVLCKit`（FLV/边缘格式兜底） | **无直接对应** | 见 §11 难点：直播 FLV/多格式 |
| `CommonCrypto` md5 | `@kit.CryptoArchitectureKit` cryptoFramework(异步) | md5 变异步，注意调用链 |
| `Compression`(zlib raw deflate) | `@ohos.zlib` / 自研 inflate | epub/zip/gzip 解压 |
| `PDFKit` / `XMLParser` | PDF 用系统能力或降级；XML 用 `@ohos.xml` | 电子书/office 抽取 |
| `UIFocus*`（tvOS 焦点） | ArkUI `focusable`/`focusOnTouch`/`tabIndex` + `onKeyEvent` | 见 §7 焦点模型 |
| `CoreImage` 生成二维码 | `@ohos.graphics` / 三方 qrcode 生成到 PixelMap | 扫码浮层 |

---

## 4. 服务层详细设计（阶段 1）

服务层是移植的“地基”，UI 完全依赖它。以下逐模块给出**职责、对外接口形状、移植要点**（不含实现）。

### 4.1 Models.ets

对应 `Models/Models.swift`(448 LOC)。纯数据 + 常量，无副作用。

**HawkConfig（键常量集合）**——必须与 iOS 字面量逐字一致，因为它们是 `Preferences` 的持久化键，跨端/历史数据要对得上：
`api_url`、`live_api_url`、`live_api_url_for`、`home_api`、`play_type_vod`、`play_type_live`、
`live_channel`、`live_scale`、`doh_url`、`search_view`、`home_rec`、`spider_proxy_url`、
`ali_token`、`pan_sort_order`、`multi_repos`、`api_history`(数组)、`api_history_names` 等。
常量 `SPIDER_PROXY_DEFAULT = "http://192.168.1.19:8090"`（内网默认代理，见 §11 风险）。

**Movie / Movie.Video**——列表条目。iOS CodingKeys 映射必须在 `fromJson` 里复刻：
`vod_id→id`、`vod_name→name`、`vod_pic→pic`、`vod_remarks→note`、`type_name→type`、
`vod_content→des`、`vod_tag→tag`、`vod_size→size`。附带 `sourceKey`（运行时注入，非 JSON 字段）。
辅助判定：`isDirectoryItem`（目录下钻）、`tag=="folder"/"cover"` 语义。

**VodInfo**——详情聚合。核心是 `from(video:playFrom:playUrl:)` 解析：
`playFrom` 与 `playUrl` 先按 `$$$` 拆多线路(flag)，每条再按 `#` 拆集，集内按 `$` 拆「名$地址」。
`playFlags`(有序)、`playUrlMap[flag]→[Episode(name,url)]`、`playFlag`(当前)、`playIndex`(当前集)。
选默认 flag 时**优先全为直链媒体**的旗标（对齐 iOS 逻辑）。

**SourceBean**——源定义：`key/name/api/type(0/1/3/4)/ext/jar/playerType/categories/…`。
`isSupported`、`typeDesc`（“XML/JSON/Spider/聚合”）。

**MovieSort.SortData**——分类：`id/name(+filters)`；`home()` 恒为 `id="home", name="推荐"`（首页归一化为“主页”见 §7）。

**枚举（raw value 对齐）**：`PlayerEngine{system=0,vlc=10,ijk=20}`、`VideoDecodeMode{auto=0,hardware=1,software=2}`、`VLCBufferMode`、`FileCategory{folder/video/audio/ebook/image/archive/code/office/other}`（各带扩展名数组用于分发查看器）。

**AppConfigData** 及子结构 `SiteConfig/ParseConfig/LiveConfig/DoHConfig`、`MultiRepoEntry(name,key,url)`。

> 移植要点：所有可选数值/字符串字段用 `getIntOpt/getStringOpt`（已在 Json.ets 加好）保留“字段缺失”语义，避免把 `0`/`""` 误当有效值。

### 4.2 Preferences.ets

对应 iOS 散落的 `UserDefaults` 读写。**migutv 同步缓存模式**：
启动时一次性把所有 HawkConfig 键预载入内存 `Map`，供 ArkUI `build()` **同步读**；写入时先更新内存、再异步 `preferences.put()+flush()`。默认值表与 iOS 对齐（如 `home_rec` 默认 0=豆瓣、`search_view` 默认 0、各 `play_type_*` 默认 0=system）。
`api_history` 维护为最多 10 条、去重、最近置顶（对齐 Home 的 `applyConfigURL`）。

### 4.3 Http.ets（NetworkManager）

对应 `NetworkManager.swift`(257 LOC)。单例，串行安全。

对外：`getString(url,headers,timeout) / getData / getJSON / postJSON`。默认 UA `"okhttp/3.12.1"`；jar 源（type=3 代理请求）超时放宽到 **120s**，其余默认。
**DoH**：`doh.pub`、`dns.alidns`——**只用 HTTP（非 HTTPS）**，因为 HTTPS 的 TLS SNI 与解析目标域不符会失败（iOS 结论，务必保留）。`doh_url` 可覆盖。
**重试**：指数退避 `retryBase=0.5s`、`retryMax=8`；可重试状态码 `408/429/500/502/503/504`。
**超时包装**：等价 iOS `withTimeout<T>`——用 `Promise.race([task, timeoutReject])`。
`file://` 分支：走 `fileIo` 读本地（LocalSpider/下载文件）。
charset 兜底：非 UTF-8（GBK 等）响应按声明/探测解码。

> HarmonyOS `http.request` 原生支持自定义 header，**无需 iOS 那套 AVURLAsset 绕行**；但播放器请求头是 AVPlayer 的事，见 §8。

### 4.4 LogManager.ets

对应 `LogManager.swift`(188)。文件滚动（1MB×7）到 app 沙箱、内存环缓冲（~1000 行，供日志查看器）、`redact()` **脱敏** query 参数：`token/auth/key/secret/cookie/password/sign`。保留 `tvboxLog()` 兼容入口 + `lifecycle()/action()` 便捷方法。

### 4.5 NetworkMonitor.ets

对应 `NetworkMonitor.swift`(34)。用 `@ohos.net.connection` 监听连通性，暴露 `isConnected` + `onRestored` 事件（断网恢复后触发重载）。

### 4.6 SourceNameCache.ets

对应 `SourceNameCache.swift`(30)。`key→短名` 映射；监听配置重载事件后重建。详情/历史/收藏页显示源名用。

### 4.7 AppEvents.ets（替代 NotificationCenter）

iOS 用 `.configDidReload` / `.liveChannelsDidLoad` 两个通知驱动 UI 刷新。HarmonyOS 用 `emitter` 或轻量自建总线，事件名对齐：`CONFIG_DID_RELOAD`、`LIVE_CHANNELS_DID_LOAD`。
配合 `AppStorage`：把 `isSwitchingRepo`、`configDidLoad`、`homeSourceName` 等做成可观察 store 键，页面 `@StorageLink` 绑定（替代 Combine `$isSwitchingRepo`）。

### 4.8 DataStore.ets

对应 `DataStore.swift`(120)。持久化历史/收藏到 app 沙箱 `collects.json`/`records.json`。
`bizKey = "sourceKey::vodId"`；记录上限 **200** 条（超出丢最旧）。
接口：`addCollect/removeCollect/isCollected`、`addRecord/getPlaybackState/allRecords/allCollects/clearHistory/removeRecord`。
`VodPlaybackState{flag,episodeIndex,progressSeconds}` 支撑详情页续播恢复。

### 4.9 ApiConfig.ets（配置中枢）

对应 `ApiConfig.swift`(687)。**最复杂的服务之一**。单例，状态发布改走 store/事件。

职责：`loadConfigs(vodApiUrl, liveApiUrl)`（30s 超时）→ 拉取并解析配置，产出可观察状态：
`sourceBeanList`、`homeSourceBean`、`parseBeanList`、`liveChannelGroupList`、`wallpaper`、`multiRepoList` 等，完成后发 `CONFIG_DID_RELOAD` / `LIVE_CHANNELS_DID_LOAD`。

关键子流程（见 §6 展开）：多仓解析与线路切换（`applyRepo/performRepoSwitch/resetConfigState`、`isSwitchingRepo` 观察态）、`fetchConfig` 递归重定向解析、直播 M3U + genre 双格式解析、`normalizeUrl/stripComments/extractRedirects/convertGitHubBlob`。
默认首页源：**优先 type≠3（非 Spider）**，避免一进来就打代理。

### 4.10 SourceService.ets（取数中枢）

对应 `SourceService.swift`(557)。单例，串行安全。按源类型分发：
`getSort(bean)`、`getCategoryList(bean,sort,page)`、`getDetail(bean,vodId)`、`search(bean,kw)`、`getPlay(bean,flag,url)`。
返回给 UI 的播放结果形状：`{ "url": string, "header": Record<string,string> }`（详情页据此进播放器）。

**Spider(type=3) 代理契约**：POST 到 `{proxyUrl}/api/spider/{method}`，body 带 `jarUrl/sourceKey/api/ext(+extra)`。`resolveSpider` 负责把 `jar/ext/api` 的相对路径按配置 base 解析成绝对；对 `Token.jar / csp_Ali / csp_KungFu404` 注入 `ali_token`。`spiderJarURL(bean)` + `md5Hex(jarUrl)` 生成 jarKey（鉴权浮层用）。
辅助：`syncAliToken`、`clearSpiderCache`。

当前实现使用配置的远程 Spider 代理。本地 Android Guest + ART Worker 的 HarmonyOS 移植设计（复用 iOS Kernarium 执行链路，另建 OHOS native runtime 与 N-API 桥接）见 [`ART_RUNTIME_PORT.md`](ART_RUNTIME_PORT.md)。

**豆瓣热播兜底 `getDoubanHot()`**：首页无推荐位/未配置时用。走 `new_search_subjects` API，**浏览器 UA + douban Referer**；封面 URL 追加 `@User-Agent=…@Referer=…` 后缀（供播放/加载时带头）；结果 `tag="douban_hot"`，点击走搜索而非详情。
**流式搜索 `searchAllStream`**：多源并发增量产出（iOS AsyncStream）→ HarmonyOS 用 `AsyncIterable`/回调分批 emit。

**特殊源分发**：`csp_Local`→LocalSpider、`csp_WebDAV`→WebDAVSpider（在 FileServices）。

### 4.11 FileServices.ets（网盘/文件）

对应 `FileServices.swift`(788)。支撑目录浏览与四个查看器。

- `resolveFileURL`：目录型源把条目解析成可访问 URL。
- **DownloadManager**：分段下载、进度/速度、暂停(断点续传 resumeData)/取消，落 app 沙箱 `下载/` 目录（对齐 iOS Documents/下载）。HarmonyOS 用 `request.downloadFile` 或自研分段 + `fileIo`。
- **LocalSpider(csp_Local)**：`file://` 浏览沙箱 `下载/`。
- **WebDAVSpider(csp_WebDAV)**：`PROPFIND` + XML 解析（对齐 DAVParserDelegate）、Basic 认证、支持内嵌 `user:pass@` URL。
- **ZipUnarchiver**：epub/zip/gzip 解压（iOS 用 zlib raw deflate）→ HarmonyOS 用 `@ohos.zlib`。

---

## 5. 数据模型总览

```
AppConfigData
 ├─ sites: [SiteConfig]      → sourceBeanList: [SourceBean]
 ├─ parses:[ParseConfig]     → parseBeanList
 ├─ lives: [LiveConfig]      → liveChannelGroupList: [LiveGroup[LiveChannel[urls]]]
 ├─ doh:   DoHConfig
 └─ wallpaper / spider(jar) / …

SourceBean{key,name,api,type,ext,jar,…}
Movie.Video{id,name,pic,note,type,des,tag,size,sourceKey}
VodInfo{name,pic,des,playFlags[],playUrlMap{flag:[Episode]},playFlag,playIndex,msg}
  Episode{name,url}
MovieSort.SortData{id,name,filters?}
MultiRepoEntry{name,key,url}
VodCollect / VodRecord / VodPlaybackState{flag,episodeIndex,progressSeconds}
LiveGroup{name,channels:[LiveChannel{name,urls[],logo?}]}
```

---

## 6. 关键流程设计

### 6.1 首次配置 → 进主界面

对齐 `AppDelegate`：启动读 `api_url`，空→配置引导页(`ConfigPage`)，非空→主界面并后台 `loadConfigs`。
配置页加载成功写 `api_url`/`live_api_url` 并发 `CONFIG_DID_RELOAD`；根协调器监听后从配置页切主界面。

### 6.2 配置解析（fetchConfig 递归）

`normalizeUrl` → 拉取文本 → `stripComments`(去 JSON 注释) → 若是 HTML/重定向壳则 `extractRedirects` 提取真实地址递归（`convertGitHubBlob` 把 `blob` 转 `raw`）。**环检测 maxDepth=6**，整体 30s 超时。多仓入口(`multi_repos`)展开为 `multiRepoList`。

### 6.3 多仓线路切换

`applyRepo(url)` → `isSwitchingRepo=true`（UI 显示“正在切换线路…”遮罩、清空列表）→ `resetConfigState` → 重新 `loadConfigs` → 完成发 `CONFIG_DID_RELOAD`、`isSwitchingRepo=false`。UI 收到后重载分类与首页推荐。

### 6.4 播放地址解析（详情页 → 播放器）

`selectEpisode(index)` 取 `episode.url`：
- 含 `play404` → 提示“不可播/需升级源”，不进播放器。
- 伪视频/下载型（无 scheme 占位，`isDownloadPseudoSource`）→ 进 `DownloadPage`。
- 否则 `getPlay(bean,flag,url)` → `{url,header}`；`url` 为空回退原始 url。
- 结果若是**网盘分享页/空地址**（`quark+/ali+/driveUc+` 前缀、`pan.quark.cn`、`drive.uc.cn`、`alipan.com`、`aliyundrive.com`）→ 弹 **Spider 鉴权浮层** 而非报错；已解析的 CDN 直链（带子域）直接进播放器。

### 6.5 Spider 鉴权浮层（SpiderAuthDialog）

对齐 `TVSpiderAuthAlert`：catvod 通用 `do=input` 契约。
`authData` 接口反射 jar 字符串表拿到标题/按钮名/二维码链接/推送参数 → 展示「Cookie 输入框 + 扫码授权 + 取消 + 确定」。
- 确定 → `GET {proxy}/proxy?do={push.do}&type=input&{cookieParam}=<cookie>&_jar=<md5>`，HTTP 200 视为成功、自动重试播放。
- 扫码 → 全屏二维码浮层 + 每 ~2s 轮询 `authPoll`，扫到 cookie 自动收起并重试。
`isAuthorized(sourceKey)` 记录避免每次自动弹；过期由播放路径兜底再弹。

### 6.6 阿里云盘扫码登录（AliyunQRService）

对齐 `AliyunQRService`：passport `generate.do` 生成会话 → 展示二维码 → `query.do` 轮询 → 出现 `bizExt` 时 Base64 解码取 `pds_login_result.refreshToken` → 写 `ali_token`，经 ext 注入回 jar。**必须在客户端做**（jar 在 headless 环境弹不出对话框）。

### 6.7 DoH / 重试 / 超时

见 §4.3。播放器不走这套（走 AVPlayer）；仅 API/配置/取数请求经 Http.ets。

---

## 7. UI 页面与导航设计（阶段 2 & 3）

### 7.1 焦点 / 输入双模型（核心）

iOS tvOS 用 `UIFocusEnvironment`/`UIFocusGuide`/`preferredFocusEnvironments`/`didUpdateFocus`。
HarmonyOS 对应：

- **可聚焦**：组件 `.focusable(true)`；触摸设备用 `.focusOnTouch(true)`。
- **焦点样式**（对齐 `TVFocusableView` 的“聚焦放大 1.1 + 阴影 + 橙色描边”）：用 `.onFocus/.onBlur` 切 `@State`，驱动 `scale/shadow/border` 动画。做成公共组件 `FocusableButton`。
- **方向路由**（对齐 UIFocusGuide 菜单↔内容）：用 `tabIndex` + `@ohos.arkui` 的 `focusControl.requestFocus(id)`；必要处 `onKeyEvent` 拦截方向键手动跳转。
- **默认焦点**：页面出现时 `requestFocus` 到主区域（Home→海报网格、Detail→播放键、Player→播放键）。
- **返回键**：TV 的 Menu/Back 与手机返回手势统一走 `router.back()`；播放器/浮层先关自身再返回。
- **触摸**：所有可聚焦项同时绑 `.onClick`，手机/平板直接点选，不依赖焦点。

### 7.2 根协调器（Index.ets，替换 Hello World）

对齐 `TVRootViewController`：顶部菜单栏（首页/直播/搜索/我的）+ 内容区。
HarmonyOS 用 `Tabs`/自绘顶栏 + `Navigation`(路由栈)。菜单↔内容焦点用 §7.1 路由。
二级页（详情/播放/查看器）走 `Navigation` push，Back 自动 pop。
**按设备**：TV/2in1 顶栏横向、焦点驱动；phone 可用底部 tab 更顺手（保持四项一致）。

### 7.3 首页 HomePage

对齐 `TVHomeViewController`(862) 四行布局：
1. 顶栏：左源名按钮（下拉换源）+ 右实时时钟 `yyyy/MM/dd HH:mm`。
2. 分类条：横向可聚焦文字标签，选中=白粗体+橙下划线，「主页」置首（`normalizeHomeSort`）。
3. 导航行：历史/直播/搜索/配置/线路/推送/收藏/设置（“推送”与 iOS 一致仅提示未接入）。
4. 节目网格：**5 列**海报（`GridItem`），触底加载下一页（`willDisplay` 距底 6 项预取）。

首页推荐来源 `home_rec`：`1`=源自带、`2`=历史、默认=**豆瓣兜底**。换源/换线路/配置变更用 `sourceEpoch` 竞态守卫（异步回来若 epoch 变了就丢弃）。加载/切换/失败三种全屏遮罩（重载/取消按钮）。
换源/配置/线路选择：iOS 用 `UIAlertController` 动作列表 → HarmonyOS 用 **OptionPicker 组件**（一列可聚焦圆角卡片，替代 action sheet）。

### 7.4 分类下钻 CategoryPage

对齐 `TVCategoryViewController`：网盘/文件夹型源与普通分类列表。
`folder/cover`→以条目 id 作新 tid 继续下钻；空 id / `msearch:` 前缀→走搜索；
文件条目按 `FileCategory` 分发：视频→详情页，音频/图片/电子书→对应查看器，压缩包/其他→下载确认。

### 7.5 详情 DetailPage

对齐 `TVDetailViewController`(516)：16:9 封面 + 标题/元信息/简介 + 播放/收藏；下方线路旗标行(>1 才显示) ↔ **8 列**剧集网格。
`getDetail` → 若 `msg` 非空且≠“数据列表”按功能卡弹提示并退出 → 续播恢复(`getPlaybackState`) → 网盘直链源自动弹鉴权(`autoPresentAuthIfNeeded`)。
播放走同一播放器实例换集（不重复 push）；从播放器返回时写历史(`addRecord` + 进度)。

### 7.6 播放器 VodPlayerPage

见 §8。控制条：上一集/−15s/播放暂停/+15s/下一集 + 标题/时间；6s 自动隐藏；隐藏后按“选择”唤出。无倍速/比例/锁屏。

### 7.7 直播 LivePage

对齐 `TVLiveViewController`(780)：**左（分组+频道列表）右（全屏预览）双栏**。
焦点在列表：上下换频道、右移进预览、点按播放；焦点在预览：上下换台、点按呼出/收起设置行、Back 收设置行或返回。
看门狗：**连接超时**(`LIVE_CONNECT_TIMEOUT` 默认 10s)→黑屏；**卡顿**→自动换下一线路。
进入恢复 `live_channel` 上次频道、跳过密码分组。设置行（内核/比例/线路）用 OptionPicker 弹取值列表。
画面比例：默认/16:9/4:3/填充/原始/裁剪（见 §8）。

### 7.8 搜索 SearchPage

对齐 `TVSearchViewController`：搜索框聚焦弹屏上键盘（HarmonyOS `TextInput` 拉起输入法）；搜索历史可聚焦行点按直搜；结果 5 列海报（`searchAllStream` 流式增量）或文字列表（`search_view=0`）；点按进详情或二次搜索（`msearch:`）。

### 7.9 历史 / 收藏 HistoryPage / FavoritesPage

海报网格 + 底部动作条（聚焦项名称 + 播放/删除该条/清空）。数据来自 DataStore。

### 7.10 设置 SettingsPage

对齐 `TVSettingsViewController`：无标题卡片瀑布流，卡片点按 push OptionPicker（枚举）或弹文本输入（API 地址/Token）。
含：点播/直播接口、DoH、播放内核(VOD/Live)、首页推荐来源、搜索视图、Spider 代理地址、阿里云盘 Token(手输/扫码/清除)、首页源选择、API 历史、清历史、清图片缓存、关于。

### 7.11 文件查看器（对齐 iOS，均基于共享基类）

iOS 有 `TVFileBaseViewController` 基类，HarmonyOS 抽 `FileViewerBase` 组件（公共返回栏/加载/失败）。
- **DownloadPage**：进度/百分比/大小/速度/状态；暂停(续传)/取消；完成后 zip/gzip 一键解压。无分享，文案“已保存到下载”。
- **ImageBrowserPage**：横向分页全屏；缩放 1~4 倍；标题“文件名 (n/N)”。注意内层缩放容器不抢焦点。
- **EbookReaderPage**：txt(GBK/UTF-8)/epub(zip+OPF)/pdf；源码语法高亮；office(OOXML) 文本抽取；iWork 取内嵌 preview。epub 的 HTML 片段降级为“去标签+实体解码+保留内嵌图”。字号 A-/A+。
- **AudioPlayerPage**：AVPlayer 通吃常见格式；wma/ogg/opus/ape 等冷门格式在 iOS 靠 VLC——HarmonyOS 见 §11 难点。封面+标题+进度+上一曲/播放/下一曲。
- **LogViewerPage**：读 LogManager 环缓冲；刷新/导出（写 `下载/logs-<时间戳>.txt`，无剪贴板/分享）。

---

## 8. 播放器设计（AVPlayer + XComponent）

### 8.1 引擎抽象

iOS 有 `TVPlaybackEngine` 协议(System=AVPlayer / VLC)，并按 `play_type_*` 选内核、直播 system→VLC 兜底、有 header 时 system→VLC 兜底。
HarmonyOS **主用 `media.AVPlayer` + `XComponent`**（surfaceId 绑定）。抽一层 `PlaybackController` 保留同样对外接口：
`load(url,headers) / play / pause / seek / stop`、`isPlaying/currentTime/duration/videoSize`、`onReady/onFailure`、`aspectRatio`。

- **请求头**：AVPlayer 原生支持 `setMediaSource` 携带 header（网盘 CDN 的 Cookie/Referer/UA），**无需 iOS 那套 AVURLAsset 绕行**。
- **就绪/失败**：监听 `stateChange`(`prepared/playing/error`)；`prepared` 后若有续播 `seek(resumeAt)` 再 `play`。
- **进度**：`timeUpdate` 事件刷新时间标签（iOS 用 0.5s Timer）。

### 8.2 画面比例映射（沿用 migutv 结论）

| 语义 | 实现 |
|---|---|
| Fit（等比留黑） | AVPlayer `videoScaleType = CONTAIN` |
| Fill（拉伸填充） | `videoScaleType = STRETCH` |
| Zoom / 裁剪 | `videoScaleType = CROP` |
| 16:9 / 4:3 | 调整 **XComponent 的 surfaceRect** 尺寸达成固定比例 |
| 原始 | 按视频 `videoSize` 1:1 摆放 |

直播比例取值（默认/16:9/4:3/填充/原始/裁剪）映射到上表；VOD 简化不切比例。

### 8.3 引擎兜底与直播 FLV

iOS 靠 VLC 承接 FLV 直播、边缘容器、冷门音频。HarmonyOS 当前尚未接入 VLC；libVLC/OHOS native 移植与集成方案见 [`VLC_PORT.md`](VLC_PORT.md)：
- 直播优先 AVPlayer（HLS/部分 FLV 视 ROM 编解码支持而定）。
- 失败兜底策略：每个 URL 只兜底一次（对齐 iOS `engineFallbackUsed`）；先重试，再进错误态提示。
- VLC 完成前，FLV/RTMP 与冷门音频仍按现有能力降级或报错，不假设系统播放器支持。

---

## 9. 设备类型适配（EntryAbility 已就绪）

`EntryAbility.ets` 已按设备分沉浸式（对齐 migutv）：
- **2in1(PC)**：`maximize(ENTER_IMMERSIVE)` + `setTitleAndDockHoverShown(true,false)` + `setWindowLayoutFullScreen(true)`（system bar API 在 2in1 是 no-op，必须走 maximize+immersive）。
- **tablet**：保留窗口边框。
- **phone/tv**：横屏(tv 跳过旋转) + 全屏 + `setWindowSystemBarEnable([])`。
- 全局 `COLOR_MODE_DARK`（对齐 iOS `overrideUserInterfaceStyle=.dark`）。

UI 布局按 `deviceInfo.deviceType` + 断点：TV/2in1 大间距、焦点优先；phone 紧凑、底部 tab、触摸优先；tablet 居中。网格列数可随宽度自适应（首页默认 5、剧集 8，phone 相应降列）。

---

## 10. 关键决策（已定）

1. 服务层零 UI 依赖，逐文件对应 iOS TVBoxCore，字段/默认值/枚举 raw 严格对齐。
2. 灵活解码用手写 `fromJson()` + Json.ets 助手；可选字段用 `getIntOpt/getStringOpt` 保“缺失”语义。
3. Preferences 同步内存缓存 + 异步落盘（ArkUI build 需同步读）。
4. NotificationCenter → `emitter`/AppEvents + AppStorage 可观察态。
5. 播放器 AVPlayer + XComponent；请求头原生携带；比例走 videoScaleType + surfaceRect。
6. VOD 播放器简化（无倍速/比例/锁屏/自动下一集）；直播保留比例与看门狗。
7. action sheet / 双列表设置 → 统一 OptionPicker 组件。
8. D-pad 与触摸双支持：可聚焦项同时绑焦点样式与 onClick。
9. 无“信任所有证书”；DoH 只用 HTTP。
10. 阿里云盘扫码在客户端实现并注入 jar。

---

## 11. 已知难点与风险

| 难点 | 说明 | 应对 |
|---|---|---|
| **无 VLC** | 直播 FLV/RTMP、冷门音频(wma/ogg/opus/ape)、边缘容器 iOS 全靠 VLC | 优先 AVPlayer + ROM 原生编解码；失败提示；FLV/冷门格式列为后续增强，不阻塞主线 |
| **焦点系统差异** | tvOS UIFocusGuide 的“区域间引导”比 ArkUI 细腻 | 用 tabIndex + focusControl.requestFocus + onKeyEvent 手动补方向路由；重点页逐一验证 |
| **actor→无并发原语** | SourceService/Http 依赖串行隔离 | 单例内用 Promise 链/await 顺序 + 必要处加互斥标记（对齐 iOS actor 语义）|
| **md5 变异步** | CommonCrypto 同步 → cryptoFramework 异步 | jarKey/bizKey 计算处改 async，注意调用链上浮 |
| **解压/办公文档** | zlib raw deflate、epub/OOXML/iWork | 用 @ohos.zlib + @ohos.xml；epub HTML 降级纯文本（对齐 iOS 无 DTCoreText 的降级）|
| **内网默认代理** | `SPIDER_PROXY_DEFAULT=http://192.168.1.19:8090` 是内网地址 | 保持与 iOS 一致（用户可在设置改）；文档标注，勿硬依赖 |
| **明文 http / 证书** | 无“信任所有证书” | 依赖用户填的有效地址；本地代理明文 http 需在 `module.json5`/网络配置放行 cleartext |
| **屏上键盘/输入法** | 搜索、API 地址、Cookie 输入 | TextInput 拉起输入法；TV 上验证遥控输入体验 |
| **二维码生成** | iOS CoreImage | 用系统 graphics 或三方生成到 PixelMap |

---

## 12. 验证方法（沙箱无工具链）

无法编译，故：
1. **结构一致性**：每个 ets 模块对照 iOS 源逐接口/字段核对（本文档即核对基线）。
2. **常量/枚举/键名 diff**：HawkConfig 键、枚举 raw、默认值与 Models.swift 逐一比对。
3. **流程走查**：配置解析、多仓切换、play 解析、鉴权、扫码按 §6 流程静态走查分支完整性。
4. **ArkTS 严格模式自检**：无 `any`、无动态属性访问、`Record<string,Object>`+受控转换。
5. 交付后由用户在 DevEco 编译，按 `PORT_PLAN.md` 阶段回填状态、记录到 `FIX_LOG.md`。

---

## 13. 阶段划分（对应 PORT_PLAN.md）

- **阶段 1 服务层**：Models → Preferences → Http → LogManager/NetworkMonitor/SourceNameCache/AppEvents → DataStore → ApiConfig → SourceService → FileServices。（先无 UI 依赖的地基）
- **阶段 2 UI 页面**：根协调器 → Home/Category/Detail/VodPlayer → Live → Search/History/Favorites/Settings → 文件查看器 → 浮层(鉴权/扫码)。
- **阶段 3 主导航/协调器**：设备分流（TV 焦点 / 手机触摸）、路由栈、跨页状态 store。
- **阶段 4 验证**：结构一致性核对 + 更新 memory。

> 每完成一块立即更新 `PORT_PLAN.md` 状态，防连接中断丢进度。
