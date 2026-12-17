# TVBox 四端功能对齐计划 (PORT_PARITY_PLAN)

> 用途：以 **iOS 手机端 (TVBox target)** 为功能基准，追踪 macOS / tvOS / iPad / HarmonyOS 四端的
> 功能缺口与补全进度。每完成一项，把对应 checkbox 从 `[ ]` 改成 `[x]` 并在末尾「变更日志」追加一行。
> 后续会话读本文件即可恢复上下文，不必重新做全量分析。
>
> 最后更新：2026-09-05（iPad P1–P9 全完成；tvOS 快赢批 T1/T2/T3/T10/T11/T12/T13/T14 + T4 完成；Mac 第 1 波 M1–M5b + M21 完成；
> 鸿蒙 H0-1/H0-2/H0-3 三个阻塞缺陷已修；**鸿蒙 H1 服务层 H1-1 … H1-11 全部完成**（含原判「硬阻塞」的
> H1-11 WebDAV —— 用 rcp 下 PROPFIND 已跑通），ets 侧共 21 个文件约 8300 行；
> 基准端首页折叠顶栏 + 青底选中态已实现，并已同步到 iPad（C7）；
> **搜索页三栏布局（D6–D10）已在 iOS/iPad/tvOS/macOS 四端落地**，鸿蒙那份规格写在 H2-3。
> **D7「指定搜索源」已由单源锁定改成多选**（默认全选、顶部 全选/全不选、多列勾选），Apple 四端同步。
> **详情页已按安卓改成横版（F1/F2/F9/F10）**：Apple 四端（含手机基准端）都是左 16:9 内嵌播放器 + 右信息栏、
> 一行四色按钮（全屏/快速搜索/倒序/加入收藏）、flag 下划线标签条、剧集分组 chips、选中集只染青字；
> 规格集中在 `TVBoxCore/Models/DetailSpec.swift`，鸿蒙那份写在 H2-5。
> **基准端首页加载已加 30 秒上限（C8）**：超时即停（取消请求 + 作废在途结果 + 挂「首页加载超时」页），
> 失败/超时页的「取消」= 本次加载彻底结束、直接回到首页（底下那层 loading 遮罩、看门狗、后台配置加载
> 发来的那条重载通知一并停掉，绝不自动重来）；仅手机端，其余四端登记为 M24 / T15 / P10 / H2 UI 波。
> **播放历史已改成海报网格（I2）**：手机 5 列 / iPad 5–8 列自适应 / Mac 随窗宽自适应（M22a），三端各自复用
> 首页海报卡，播放备注走 note 角标、上次播放时间进长按或右键菜单；单条删除统一落盘（顺手修掉手机端
> 「左滑删除不落盘」的老 bug）。tvOS 本来就是网格，鸿蒙没有历史页（留在 H2）。
> 下一步：把 C8 补到 Mac/tvOS/iPad（M24/T15/P10），或鸿蒙 H2 UI 波（先 H2-1 外壳 + H2-2 首页），或回到 Mac M6–M23 / tvOS T5–T9）
>
> ✅ pbxproj 已手工补上 `TVBoxCore/Models/SearchSpec.swift`、`TVBoxCore/Models/DetailSpec.swift`（各四个 target）
> 与 `TVBoxPad/Support/PadMetrics.swift`（仅 TVBoxPad），不跑 xcodegen 也能编。以后新增文件仍建议 `xcodegen generate`
> （pbxproj 是显式文件列表，不是同步分组，漏加就是 "cannot find X in scope"）。

---

## 0. 平台构成（来自 project.yml）

| Target | 平台 | 编译源 | 说明 |
|---|---|---|---|
| `TVBox` | iOS phone (family 1) | TVBoxCore + TVBoxShared + TVBox | **功能基准，禁止修改行为** |
| `TVBoxPad` | iPad (family 2) | TVBoxCore + TVBoxShared + TVBox(排除 3 个 swift 文件) + TVBoxPad | 复用手机页面，仅 Home/Settings/Card 自有 |
| `TVBoxMac` | macOS 13 | TVBoxCore + TVBoxMac | **拿不到 TVBoxShared/TVBox，全部 AppKit 重写** |
| `TVBoxTV` | tvOS | TVBoxCore + TVBoxTV | 拿不到 TVBoxShared，覆盖层已本地重写 |
| `TVBox_ohos` | HarmonyOS API 24 | ArkTS 独立工程 | 服务层已完成（21 文件 ~8300 行），UI 仍为 Hello World |

TVBoxPad 排除清单：`App/AppDelegate.swift`、`ViewControllers/HomeViewController.swift`、`Views/VodCardCell.swift`、
`Info.plist`、`Base.lproj/LaunchScreen.xib`。

### 三方库可用性（Podfile）

| 库 | iOS phone/Pad | macOS | tvOS | HarmonyOS |
|---|---|---|---|---|
| VLC | MobileVLCKit 3.6.0b10 | VLCKit 3.7.3 | TVVLCKit 3.7.3 | ❌ 无 |
| IJKMediaFramework | ✅ | ❌ | ❌ | ❌ |
| DTCoreText (EPUB 渲染) | ✅ | ❌（用 NSAttributedString(html:) 或 WKWebView） | ❌（降级纯文本） | ❌（用 Web 组件） |
| CocoaLumberjack | ✅ | ✅ | ✅ | ❌（用 hilog） |
| PiP / AirPlay | ✅ | AVPiP 10.15+ / AVRoutePicker ✅ | ❌ 均无 | PiPWindow ✅ / 投屏仅 Cast Engine |
| UIActivityViewController 分享 | ✅ | NSSharingServicePicker | ❌ 无（导出到下载目录替代） | 系统分享 API |

图例：`OK` 已对齐 · `PART` 部分实现 · `MISS` 缺失 · `N/A` 平台不适用 · `DIFF` 有意的平台差异

---

## 1. 功能差异总表

### A. 启动 / 外壳

| ID | 功能 | iOS | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|---|
| A1 | 首启配置向导 + 最近使用 top3 | OK | **PART**（`Config/InitialConfigViewController.swift` 已写好但无实例化点=死代码，无 top3） | **OK**（T2：`api_url` 为空时接 `TVConfigViewController`，一次性 `.configDidReload` 观察者切主界面；带最近使用 top3） | **DIFF**（P6 定论：有意保持安卓风格，首启落到空首页 + 提示语；引导页独有的「最近使用 top3」由 配置 chip / 设置→配置历史 覆盖，且上限 20 > 10） | MISS |
| A2 | 横屏锁定 + 黑底橙 tint + 返回手势 | OK | DIFF（自建 child VC 栈 + 顶部返回条；单层 pop bug 已修） | OK（Menu 键代替） | PART（缺 `UIRequiresFullScreen`，分屏/台前调度下横屏锁失效；依赖私有 KVC 转屏） | MISS |
| A3 | 后台 loadConfigs，成败都 post `.configDidReload` | OK | OK | OK | OK | MISS |

### B. 核心服务层（TVBoxCore 全 Apple 端共用，故 Apple 三端天然 OK）

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| B1 | ApiConfig 配置抓取/注释容错/多仓递归 | OK | OK | OK | MISS（需 @ohos.net.http） |
| B2 | 多仓 + api_history + 改名 | OK | OK | OK | PART（模型与 cap20 已有，applyRepo/改名缺） |
| B3 | 直播源解析 M3U/TXT + 多线路聚合 | OK | OK | OK | **PART**（代码已实现：M3U/TXT/内联 + 每线路 UA/EPG/源名/播放器类型对齐；**未编译、未上机**） |
| B4 | SourceService 全部入口 | OK | OK | OK | MISS |
| B5 | 下载/LocalSpider/WebDAV/Zip | OK（Zip 无 UI 调用） | OK（csp_Local 无界面） | OK | MISS（**WebDAV PROPFIND 无对应 API=硬阻塞**） |
| B6 | NetworkManager 重试/DoH/编码兜底 | OK | OK | OK | MISS |
| B7 | DataStore 收藏+历史 | OK（Detail 不写回，见 F3） | OK | OK | MISS（无 actor，需串行 Promise + fileIo） |
| B8 | LogManager | OK | OK | OK | MISS（hilog） |
| B9 | 图片加载 + @Referer/@UA 后缀 | OK | OK | OK | MISS（需手写 http→PixelMap） |

### C. 首页

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| C1 | 源按钮 + 1s 时钟 | OK（NSPopUpButton） | OK | OK | MISS |
| C2 | 8 功能 chip（含推送仅提示） | OK | OK | OK | MISS |
| C3 | 分类 pill + 海报网格 + 翻页预加载 | PART（itemSize 写死 164×287 规避崩溃，列数随窗宽；标题 1 行） | OK（标题 1 行、灰徽标） | PART（列数硬编码 /5，未按 iPad 尺寸类适配） | MISS |
| C4 | HOME_REC 三模式 | OK | OK | OK | MISS |
| C5 | 切源遮罩 / 豆瓣失败页 / 空态 | OK | OK | OK | MISS |
| C6 | 目录型源自动直入 | **OK**（M4：`loadCategory(page:1)` 命中 `isDirectoryItem` 即 push 目录页） | OK | OK | MISS |
| C7 | 顶栏折叠（列表上滑时源栏 + 导航行渐隐上移，持有「主页」的分类行钉在安全区顶端）+ 青底白字选中胶囊 | MISS（AppKit NSScrollView，折叠需另写一套 clipView 观察） | N/A（TV 焦点驱动，无滑动折叠语义） | **OK**（C7：几何与基准端逐行一致，胶囊按 60 高 cell 重算内缩） | MISS（H2 UI 波） |
| C8 | 首页加载 30 秒上限（一轮加载超时即停：取消请求 + 作废在途结果 + 挂「首页加载超时」页；失败/超时页的「取消」= 彻底结束本次加载、直接回到首页，不自动重来） | MISS（M24） | MISS（T15） | MISS（P10） | MISS（H2 UI 波） |

### D. 搜索

> 2026-09-05：按用户提供的安卓 `SearchActivity` 截图，把搜索页统一重写成**三栏布局**
> （左：指定搜索源 / 输入框 / [搜索][清空] / [远程搜索][删除] / A–Z+0–9 六列字母键盘；
> 中：热门搜索；右：搜索历史 ⇄ 搜索结果）。四个 Apple 端已落地，鸿蒙留到 H2 波（见 H2-3）。
> 四端共用常量与偏好放在 `TVBoxCore/Models/SearchSpec.swift`。

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| D1 | 搜索框 + 网格 | OK | OK | **OK**（D6 三栏重写后不再沿用手机横屏常量） | MISS |
| D2 | search_history 上限 20 | **OK**（M5：key 统一为 `search_history`，旧 `mac_search_history` 首次读取时迁移） | OK | OK | MISS |
| D3 | searchAllStream 逐源追加 | OK | OK | OK | MISS |
| D4 | 空 id / msearch → 嵌套搜索页 | **OK**（M5：`pushNestedSearch` 新实例入栈，判定改 trim + 前缀） | OK | OK | MISS |
| D5 | SEARCH_VIEW 文字列表模式 | **OK**（D6 一并接入 `SearchSpec.isTextResultMode`） | OK | **OK** | MISS |
| D6 | 三栏布局 + 36 键字母键盘 | **OK** | **OK**（焦点引擎版） | **OK**（含手机端，`#if TVBOX_PAD` 两套尺寸） | MISS → H2-3 |
| D7 | 指定搜索源（**多选**，默认全选，顶部 全选/全不选） | **OK**（sheet 面板 + 多列 `NSButton` 复选框） | **OK**（可聚焦多列勾选页） | **OK**（formSheet + 多列勾选网格，含手机端） | MISS → H2-3 |
| D8 | 热门搜索（安卓走自家热搜接口，本项目复用豆瓣热播 `getDoubanHot()`） | **OK** | **OK** | **OK** | MISS → H2-3 |
| D9 | 远程搜索 | **N/A**（仓库内无 HTTP 服务，按钮保留 + `SearchSpec.remoteSearchMessage` 说明弹窗） | **N/A**（同左） | **N/A**（同左） | N/A |
| D10 | 结果行 = 源名+片名+备注 内联一行 | **OK** | **OK** | **OK** | MISS → H2-3 |

### E. 目录浏览（文件/网盘列表）

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| E1 | 文件行样式（图标/日期/大小）+ 预加载 | **PART**（2 列表格，无图标无日期；`page:1` 硬编码=**完全没有翻页**） | **MISS**（渲染成海报网格，非文件列表） | OK | MISS |
| E2 | 点击分派表（含已下载 action sheet） | **PART**（非媒体交给 Finder；缺 msearch/解压/分享/内置播放器） | **OK**（T10 已补解压；分享为 tvOS 平台不支持，改为「已保存到「下载」」） | OK | MISS |

### F. 详情

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| F1 | 内嵌播放器 + InfoCard + 可展开简介（**基线已改为安卓横版**） | **OK**（M21 横版重写：左 16:9 内嵌播放器，右信息栏＝标题＋来源/年份/地区/类型 一行＋演员/导演/播放地址/简介；简介 3 行折叠可点开） | PART（横版信息栏 + 可展开简介已补；**内嵌播放器仍缺**（tvOS 无内嵌播放习惯），首按钮槽位＝立即播放，见 T8） | **OK**（同一份自适应布局：宽容器分栏、窄容器回落竖排） | MISS（H2-5） |
| F2 | flag 标签条 + 剧集分组选择器 | **OK**（M21：flag 改**下划线标签条**（选中色 `1890FF`）＋ `DetailSpec.groupSize` 分组 chips；列数按宽度 8/6/5/4/3 分档） | **OK**（T4：共用同一份 `DetailSpec` 分组规则，长剧不再无限滚动） | **OK**（P3+M21：列数按宽度分档，不再写死 4 列） | MISS（H2-5） |
| F3 | 历史恢复 + 写回 | **OK**（M1：进页恢复线路/集数/秒数，开播即写 + 离页写回） | OK | OK | MISS |
| F4 | 收藏 toggle | **OK**（M2：☆/★ 按钮，乐观翻转后按落盘状态回正） | OK | OK | MISS |
| F5 | 功能卡 cardUi / PAN_SORT_ORDER / 404_set_* | **MISS**（只弹纯 NSAlert） | **MISS**（只弹 alert 后 pop） | PART（**iPad 崩溃点**，见 §3） | MISS |
| F6 | 下载型伪视频 + 进度卡 + 分享 | PART（有下载，无进度卡/已下载提示/分享） | PART（走全页下载器，无进度卡） | OK | MISS |
| F7 | 网盘授权自动弹窗 | **MISS**（Mac 侧 0 处 SpiderAuth） | OK | OK | MISS |
| F8 | 投屏/单集下载/相关推荐/解析选择 | MISS（手机也无） | MISS（手机也无） | MISS | MISS |
| F9 | 一行四色按钮：全屏 / 快速搜索 / 倒序 / 加入收藏 | **OK** | **OK**（首槽位＝立即播放） | **OK** | MISS（H2-5） |
| F10 | 选中集**只染文字**为 `02F8E1`（底色恒定，对齐安卓 `SeriesAdapter`） | **OK** | **OK** | **OK** | MISS（H2-5） |

> **F1/F2/F9/F10 的基线注记**：这四行的「基线」不再是 iOS 手机的老竖版详情页，而是安卓 TVBox 的**横版**详情页
> （用户 2026-09-05 指定：*详情页改成横版样式*，范围＝**四个 Apple 端全改（含手机）**）。手机端因此同步重写，
> 不再受「手机行为冻结」约束（属显式授权改动，见 §3）。四端共用 `TVBoxCore/Models/DetailSpec.swift` 作为唯一事实源：
> 四色按钮 `FF5F00`/`1890FF`/`90CA09`/`FF0057`、flag 下划线 `1890FF`、选中集文字 `02F8E1`、chip 底 `3D3D3D@0.42`、
> 分栏阈值 `wideMinWidth 700`、`episodeColumns(availableWidth:)`、`groupSize(count:columns:)`。
> 「快速搜索」＝拿标题跨源搜（`SourceService.searchAllStream`，排除当前条目）；「倒序」＝`VodInfo.reverse()` 后同步
> `playIndex`/分组 chips/按钮标题（对齐安卓 `tvSort`）；「全屏」在有内嵌播放器的端＝各自的全屏切换，tvOS 无内嵌播放器故该槽位＝立即播放。

### G. 播放器

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| G1 | 点播控制条全套 | PART（有音量滑块**优于手机**；缺 ±15s/下一集/AirPlay/PiP/4s 自动隐藏/剩余时间/进度恢复） | PART（有 ±15s/上下集/6s 隐藏；**无进度条**、无 AirPlay/PiP） | OK | MISS |
| G2 | 三引擎 + PiP | PART（System+VLCKit，无 IJK → PLAY_DECODE_MODE 失效；无 PiP 层） | PART（System+TVVLCKit，无 IJK/PiP） | OK | MISS（**仅 AVPlayer，VLC/IJK 无解**） |
| G3 | 倍速/画面比例/字幕轨/音轨/手势 | MISS（手机也无；直播端有画面比例） | MISS（手机也无） | MISS | MISS（AVPlayer 原生支持，反而更易做） |
| G4 | 直播页双面板 + 5 组设置 + 信息条 | PART（键盘替代滑动；**超时不自动换源**） | **OK**（T3：1s 信息条 = 预览区左上分辨率/右上时钟/右下网速 + 连接中/卡顿 spinner；偏好设置补齐 5 项开关；卡顿轮询改 0.5s，1.5s 起转圈、4s 换线路） | **OK**（P4：面板宽度改走 `PadMetrics.live*`，按视图宽度取值） | **PART**（代码已实现：双面板 + 6 档画面比例 + EPG 当前/下一 + 独立收藏 + 遥控/键盘/触摸三通道 + 有界恢复；**网速刻意不显示**（平台无可靠吞吐数据）；**未编译、未上机**） |
| G5 | 旧 LivePlayerViewController | OK（同为不可达） | N/A | OK | N/A |

### H. 共享覆盖层

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| H1 | SpiderAuthAlert + 扫码轮询 | **MISS** | OK（本地重写） | OK | MISS（**ArkUI 无二维码生成器，需 ohpm 包**） |
| H2 | 阿里云盘扫码登录 | **MISS** | OK（本地重写） | OK | MISS |
| H3 | 下载进度覆盖层 | **MISS** | PART（全页替代） | OK | MISS |

### I. 库页面

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| I1 | 收藏 4 列网格 + 长按删除 | PART（表格非网格；F4 已补(M2)，列表不再永远空 → 网格化仍待 M22b） | OK | PART（4 列未适配） | MISS |
| I2 | 历史 **5 列海报网格** + 清空 + 单条删除（落盘） | **OK**（M22a：`NSCollectionView` 海报网格，复用首页 `VodCardCollectionViewItem`；右键「删除该条」→ `DataStore.removeRecord`；列数随窗宽自适应） | **OK**（5 列海报网格 + 底栏 播放/删除该条/清空） | **OK**（与手机同一份文件，列数 5–8 按宽自适应） | MISS |
| I3 | 日志查看器 刷新/复制/分享 | PART（NSPanel，缺刷新/复制/分享，多了「打开日志文件夹」） | OK（导出到下载目录替代分享） | OK | MISS |

> **I2 的基线注记**：基线已由「单列列表」改为**安卓 `HistoryActivity` 的 5 列海报网格**（用户 2026-09-05 指定：
> *播放历史改成多列展示*，范围＝手机 + iPad + Mac；tvOS 早就是网格，鸿蒙留给 H2 UI 波）。安卓那张卡就是首页
> `item_grid`，所以三端都直接复用各自首页的海报卡（手机/iPad `VodCardCell`、Mac `VodCardCollectionViewItem`），
> 播放备注「第X集」走卡片的 note 角标，**上次播放时间挪进长按/右键菜单标题**（安卓卡上也没有这行）。
> 顺带修掉手机端一个既有 bug：旧左滑删除只 `items.remove(at:)` 没落盘，退出重进又全回来了；现在统一走
> `DataStore.removeRecord`（tvOS 一直是这么做的）。

### J. 配置管理

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| J1 | 订阅历史（添加/应用/改名/删除） | **OK（更强，单弹窗完成）** | **PART**（内联 alert，无改名/删除 → T9；cap 已统一 20；保存即解析并 post `.configDidReload`，无需重启） | OK | PART |
| J2 | 多仓线路切换 | OK | PART（无当前项 ✓） | OK | MISS |

### K. 设置

四端实现形态各异：手机=6 段表格、iPad=7 行加权卡片瀑布流、Mac=卡片瀑布流、tvOS=加权卡片网格。

| 项 | Mac | tvOS | iPad |
|---|---|---|---|
| 首页数据源 / 首页推荐 | OK | OK | OK |
| 搜索视图 SEARCH_VIEW | 死设置 | **已生效** | 死设置（但卡片更显眼） |
| 点播接口地址 | PART（缺解析 HUD + 成功 toast） | **OK**（T1：保存即解析，HUD +「N 个视频源, M 个直播分组」toast + 失败重试；空地址拦截；post `.configDidReload`） | OK（P5 已补 HUD/toast/失败重试） |
| 直播接口地址 | OK（发现列表+自定义） | **OK**（T11：发现列表选择器带 ✓ + 跟随点播 + 自定义输入；tvOS 无剪贴板故无粘贴入口） | OK（P5 已补粘贴剪贴板） |
| Spider 代理地址 | OK | OK | OK |
| 阿里云盘 Token | **PART（纯文本编辑，不调 /api/token、不 clearSpiderCache）** | OK（扫码/输入/清除 + sync） | OK |
| 点播/直播播放器 | OK | OK | OK |
| 视频解码 PLAY_DECODE_MODE | 死（无 IJK） | 死（无 IJK） | OK |
| 快进步长 PLAY_TIME_STEP | 死（无跳转按钮） | 死（硬编码 15） | 死（硬编码 15） |
| 安全 DNS DOH_URL | 存储显示（同手机） | 同 | 同 |
| 历史保留数量 | 未生效（DataStore 硬上限 200） | 同 | 同 |
| 播放历史入口 | OK | OK | OK（P5 已补设置行） |
| 清空播放历史 | OK | OK | OK |
| 清除图片缓存 | **OK**（M3 已修：加清 `NSImage+Load` 私有 NSCache） | OK（T12 已修：加清 tvOS 本地 `UIImageView` 私有 NSCache） | OK（P5 已修：加清 `UIImageView` 私有 NSCache；**手机端同 BUG 未修**，属基准端不动的范围） |
| 关于 | **OK**（M3 已补源数量/技术栈/播放引擎，多行放 informativeText） | OK（T12 已补源数量/技术栈/播放引擎） | OK（P5 已补技术栈/播放引擎） |
| 查看日志 | PART（见 I3） | OK | OK |

### L. 文件查看器 / 下载

| ID | 功能 | Mac | tvOS | iPad | 鸿蒙 |
|---|---|---|---|---|---|
| L1 | FileBase 基类 | **MISS** | OK | OK | MISS |
| L2 | 音频播放器（列表/自动下一首/后台） | **MISS** | PART（进度条只读；无后台音频） | OK | MISS |
| L3 | 图片浏览器（翻页/捏合缩放） | **MISS** | OK（焦点翻页） | OK | MISS |
| L4 | 电子书阅读器（PDF/EPUB/源码/Office） | **MISS**（PDFKit 可用；EPUB 需换渲染） | PART（EPUB 降级为纯文本） | OK | MISS |
| L5 | Office 预览（iWork/OOXML） | **MISS** | OK | OK | MISS |
| L6 | 源码高亮（21 种语言） | **MISS** | OK | OK | MISS |
| L7 | 下载管理页（暂停/续传/解压/分享） | **MISS** | OK（无分享） | OK | MISS |

---

## 2. 各端实施路线（按依赖顺序）

### 2.1 macOS — 缺口最大（约 20 项）

**第 1 波 · 数据闭环（S，无依赖，收益最高）**

- [x] M1 F3 详情页历史恢复/写回（解锁 I2 有内容、C4 HOME_REC=2、G1 续播）
- [x] M2 F4 收藏 toggle（解锁 I1 有内容）
- [x] M3 K 修复：清除图片缓存改清 `NSImage+Load` 私有 NSCache；关于补源数量/技术栈
- [x] M4 C6 目录型源自动直入（照搬手机 HomeViewController 判定）
- [x] M5 D2 统一 `search_history` key；D4 改为 push 嵌套搜索页
- [x] M5b D6–D10 搜索页三栏重写（指定搜索源 NSMenu / 36 键字母键盘 / 热门搜索 / 历史⇄结果双态 / SEARCH_VIEW 双形态）；
      顺带修掉「每敲一个字就全源搜一遍」（`sendsWholeSearchString = true`）

**第 2 波 · 播放体验（依赖 M1）**

- [ ] M6 G1 控制条齐平：±15s（让 PLAY_TIME_STEP 生效）、下一集、4s 自动隐藏、已播/剩余双时间
- [ ] M7 G4 直播超时自动换源（`handlePlaybackFailure` → `nextSource`）
- [ ] M8 G2 PiP + AirPlay（仅系统引擎，AVPiP/AVRoutePickerView 10.15+）

**第 3 波 · 网盘可用性（H1 是底座）**

- [ ] M9 F7/H1 SpiderAuthAlert AppKit 版（NSAlert+accessoryView / NSPanel + CIQRCode）
- [ ] M10 H2 阿里扫码登录（服务层可直搬，仅 UIImage→NSImage）
- [ ] M11 K 阿里 Token 保存时调 `/api/token` + `clearSpiderCache`
- [ ] M12 F5 功能卡 cardUi（clear/sort/qr/toast）+ PAN_SORT_ORDER + 404_set_*

**第 4 波 · 文件域（最大块）**

- [ ] M13 H3 下载进度覆盖层 + F6 已下载提示/分享（NSSharingServicePicker）
- [ ] M14 L7 下载管理页
- [ ] M15 E1/E2 目录页齐平：**翻页/预加载**、FileCategory 图标、日期列、完整分派表
- [ ] M16 L3 图片浏览器（NSPageController + NSScrollView magnification）
- [ ] M17 L1+L2 音频播放器（VLCKit 播放列表，去掉 AVAudioSession）
- [ ] M18 L6 源码高亮（最易移植，仅 UIColor/UIFont→NSColor/NSFont）
- [ ] M19 L5 Office 预览（逻辑与 UI 无关，UIImage→NSImage）
- [ ] M20 L4 电子书阅读器（PDFKit 原生可用；EPUB 换 `NSAttributedString(html:)` 或 WKWebView）

**第 5 波 · 收尾**

- [x] M21 F1/F2 详情页**横版重写**（提前到本波做，因用户直接指定）：`NSScrollView` + 翻转 documentView 全手写 frame 布局；
      左 16:9 内嵌播放器（`MacPlaybackEngineFactory` + VLC 兜底 + `MacPlayerControlsView`，隐藏其自带全屏键），右 `MacDetailInfoPanel`；
      `MacDetailActionBar` 四色按钮 + 右端下载；`MacDetailChipBar(style:.underline)` 做 flag、`(style:.pill)` 做分组；
      `MacQuickSearchViewController` 跨源快速搜索面板。**顺带修掉两个既有 BUG**：全屏返回后
      `PlaybackWindowController.restoreToOrigin()` 把 `engine.view` 加回到控制条**之上**（补 `ensureControlsOnTop()`）；
      切标签页时引擎不停（`viewWillDisappear` 现在有引擎就 `stopPlaybackIfNeeded()`、没有才只 `saveHistory()`）；下载改为下**当前选中集**而非第一集
- [x] M22a I2 历史页改**海报网格** + 右键「删除该条」（落盘）— S
      `TVBoxMac/Data/HistoryViewController.swift` 由 `NSTableView` 单列改成 `NSCollectionView` 网格，
      复用首页 `VodCardCollectionViewItem`（"VodCard"），`playNote` → 卡片 note 角标；上次播放时间进右键菜单首行；
      「清空历史」保留。**网格照抄首页那套崩溃安全写法**：`itemSize` 固定 `164×287` 绝不运行时改、
      `autoresizingMask=[.width]` 让列数随窗宽自适应、文档帧宽度容差写 + 高度 `DispatchQueue.main.async` 延后写
      （`collectionViewContentSize` 不可在布局回合里读+写）。`Date.displayString` 在 TVBoxShared，Mac 编译不到，
      本文件内自带 `MM/dd HH:mm` formatter
- [ ] M22b I1 收藏改网格（长按/右键删除） + I3 日志查看器 刷新/复制/分享
- [ ] M23 A1 首启向导接入（或明确删除死代码）
- [ ] M24 C8 首页加载 30 秒上限：把手机端的看门狗模式搬到 `TVBoxMac/Home/HomeViewController.swift`
      （`launchHomeLoad` 单入口 + 30s `Task.sleep` 看门狗 + `sourceEpoch` 作废在途结果 + 取消任务 + 「首页加载超时」页）— S
      **别漏了「取消」的语义**：取消 = 本次加载彻底结束、直接回到首页 —— 撤失败页的同时要撤压在它底下那层
      loading 遮罩、撤看门狗、并用 `loadCancelledByUser` 标志拦住后台配置加载发来的 `configDidReload`，
      否则就是「点了取消又自动重新加载」（手机端踩过，见 §4 最后一行）。

### 2.2 tvOS — 基础完整，原 13 项 + 后续追加

- [x] T1 设置里改配置地址**没有反馈**（保存后不解析、退回首页才知道成没成；空地址也能存进去）；顺带统一 api_history 上限（首页 10 vs 设置 20）— S
      注：原判断「需重启才生效」不成立 —— `TVHomeViewController.viewWillAppear` + `reloadForConfigChange()` 已按 `api_url`/`live_api_url` 变化重载，`ApiConfig.reconcileLiveSelection` 也会自愈失效的 `live_api_url`。
- [x] T2 A1 首启路由接入（`TVConfigViewController` 已写好，只差 `api_url` 为空的分支）— S
- [x] T3 G4 直播 1s 信息条（分辨率/时钟/网速）+ 卡顿 spinner（引擎已有 `videoSize`/`downloadSpeed`）— S
- [x] T4 ~~F2 剧集每 50 集分组选择器~~ **已随 T14 横版改造落地，且规则升级**：不再写死 50，改用共享的
      `DetailSpec.groupSize(count:columns:)`（列数正好 3 或 6 → 一组 30，其它 → 20；100<n≤400 → 60，>400 → 120），
      配 `shouldShowGroups` 决定分组条是否出现、`groupTitles(count:groupSize:reversed:)` 出标签，四端同一份 — S/M
- [ ] T5 G1 进度条/拖动（tvOS 无 UISlider，需自绘焦点轨道 + 左右键 seek）— M
- [ ] T6 E1 目录页改文件列表样式（图标/日期/大小），当前是海报网格 — M
- [ ] T7 F5 功能卡 cardUi + PAN_SORT_ORDER + 404_set_*（H1/TVOptionPicker 已就绪，纯协议搬运）— M/L
- [ ] T8 F1 详情**内嵌播放器**（依赖 T5 的控制条）— M
      注：F1 里的「可展开简介」+ 横版信息栏已随 T14 落地，本项只剩内嵌播放器本身；tvOS 无内嵌播放习惯，
      故按钮行首槽位现在是**立即播放**（推全屏播放页），补上内嵌播放器后再改回「全屏」语义即可。
- [ ] T9 J1/J2 独立配置/线路页（改名+删除+当前项 ✓）— M
- [x] T10 E2 已下载菜单补「解压」— S
- [x] T11 直播接口地址改为发现列表选择器；阿里 Token 保持现状（已完善）— S
- [x] T12 K 清除图片缓存 BUG（同 Mac）+ 关于补技术栈 — S
- [x] T13 D6–D10 搜索页三栏重写（焦点引擎版：左栏控件全可聚焦、36 键网格、`TVOptionPickerViewController` 选源、
      `preferredFocusEnvironments` 优先结果区以免流式 reload 把焦点弹回左栏）；顺带修掉老文件里 `searchAllStream` 漏 `await` 的编译错误 — M
- [x] T14 F1/F2/F9/F10 详情页**横版重写**（用户直接指定，非原 11 项之列）：左侧海报位 + 右侧信息栏、四色按钮行
      （首槽位＝立即播放）、flag 下划线标签条、`DetailSpec` 分组 chips、选中集只染文字；焦点顺序按钮行 → flag → 分组 → 剧集网格。
      顺带修掉老 tvOS 文件里 5 处 `DataStore` actor 方法漏 `await`（会直接编译失败）与续播恢复时的焦点交接 — M
- [ ] T15 C8 首页加载 30 秒上限（同 M24，落在 `TVBoxTV/ViewControllers/TVHomeViewController.swift`；
      超时页要能被遥控聚焦：沿用 tvOS 现有失败页/`TVOptionPicker` 的可聚焦按钮，别照搬手机的 `UIButton` 无焦点写法）— S

### 2.3 iPad — 主要是适配与入口，原 7 项 + 后续追加（P1–P9 完成，P10 待做）

- [x] P1 F5 **崩溃修复**：`DetailViewController.showPanSortDialog` 的 `.actionSheet` 无 popover 锚点，iPad 上抛 `NSInvalidArgumentException`（见 §3 范围说明）— S
- [x] P2 Info.plist 补 `UIRequiresFullScreen`（否则分屏/台前调度下横屏锁失效，手写布局比例错乱）— S
- [x] P3 网格列数按 iPad 适配：首页 5 列、搜索 6 列、收藏 4 列、剧集 4 列均为手机常量 — S/M
- [x] P4 G4 直播面板宽度（`min(400, w*0.88)` / `min(320, w*0.6)` / `settingItemWidth 155` / `groupW 130`）在 iPad 上偏窄 — S
- [x] P5 设置补「播放历史」入口行 + 技术栈；点播接口地址补解析 HUD/toast；直播接口补粘贴剪贴板 — S
- [x] P6 A1 首启向导：**定论=保持安卓风格（不接入 `InitialConfigViewController`）**，理由与回退方式写在 `TVBoxPad/App/AppDelegate.swift` 注释里 — S
- [x] P7 D1 搜索列数、E1 行高 58 等按 iPad 尺寸类微调 — S
- [x] P8 D6–D10 搜索页三栏重写（与手机共用 `TVBox/ViewControllers/SearchViewController.swift`，
      `#if TVBOX_PAD` 两套 `Metrics`；用户明确授权改基准端 UI，故手机端一起改）— M
- [x] P9 F1/F2/F9/F10 详情页**横版重写**（同样与手机共用 `TVBox/ViewControllers/DetailViewController.swift`：
      宽度 ≥ `DetailSpec.wideMinWidth` 走左右分栏、窄容器回落竖排，**一份自适应布局而非两套代码**；
      剧集列数改走 `DetailSpec.episodeColumns(availableWidth:)`，顺带修掉 `EpCell` 的 inset 让文字不再贴边）— M
- [ ] P10 C8 首页加载 30 秒上限：iPad 有**独立**的 `TVBoxPad/ViewControllers/HomeViewController.swift`（不与手机共用），
      故手机端那套看门狗要单独搬一份过来 — S

### 2.4 HarmonyOS — 等于整个应用重写

**已完成（唯一有产出的部分）**

- `services/Models.ets` (769 行)：`HawkConfig` 全 26 键、`MovieVideo`/`Movie`/`Episode`/`VodInfo`（含 `$$$`/`#`/`$` 拆分）、
  `SortData`/`MovieSort`、`SourceBean`、`LiveChannel*`/`EpgInfo`、`PlayerEngine`/`VideoDecodeMode`/`VLCBufferMode`、
  `AppConfigData`/`MultiRepoConfigData`/`ParseBean` — 与 Swift 版 1:1。
- `services/Json.ets` (183 行)：Codable 替代（`getFlexibleString` 对应 `FlexibleStringOrDict`）。
- `services/Preferences.ets` (182 行)：`Prefs` 单例 + 同步读缓存 + `apiHistory`/`recordApiHistory`(cap 20)。
- `entryability/EntryAbility.ets`：暗色 + 按 deviceType 沉浸式（2in1 最大化/手机 TV 横屏；**tablet 有意跳过**）+
  启动预载 Prefs（H0-2）+ `loadEntry` 拆分。
- `common/RouterModule.ets` (110 行)：全局唯一 `NavPathStack` + 「路由名 → NavDestination 构造器」注册表（H0-3）。
- `pages/Index.ets`：`Navigation` 宿主 + 占位首页（显示权限/持久层/页面栈自检状态），H2-2 时替换根内容。
- `services/Log.ets` (281 行)：`LogManager` 单例 + `tvboxLog(_:_:)`，hilog + 1MB×7 文件轮转 + 1000 行内存环（H1-6）。
- `services/AppEvents.ets` (122 行)：`NotificationCenter` 替代，emitter 单分发器 + 自管订阅表。
- `services/Http.ets` (784 行)：`NetworkManager`（H1-1），退避重试 / 编码兜底 / `file://` 直读 / DoH 走 `addCustomDnsRule`。
- `services/NetworkMonitor.ets` (164 行)：`connection.createNetConnection` 监听 + 「网络恢复」事件（iOS 侧此类从未启动）。
- `services/Paths.ets` (162 行)：沙箱目录集中处（filesDir / cacheDir / `下载` / tmp / 文件名合法化）。
- `services/DataStore.ets` (398 行)：收藏 + 历史 json 落盘（H1-5），启动预载 → 读同步、写串行 + 临时文件 rename。
- `services/ApiConfig.ets` (1454 行)：配置加载 / 多仓 / 历史名称 / 直播解析（H1-2 + H1-3 + H1-8）。
- `services/SourceService.ets` (818 行)：type0/1/3/4 分派 + 多源并发搜索（H1-4）。
- `services/LocalSpider.ets` (237 行) / `services/WebDAVSpider.ets` (727 行)：本地源与 WebDAV 源（H1-4 / H1-11）。
- `services/SourceError.ets` (47 行)：源层错误类型（单独成文件以断开 import 环）。
- `services/ImageLoader.ets` (354 行)：海报下载 + PixelMap LRU（H1-7），解析 `@Referer=`/`@User-Agent=`。
- `services/Downloads.ets` (354 行)：`request.agent` 下载 + 暂停/续传/取消 + 0.3s 测速（H1-9）。
- `services/Zip.ets` (760 行)：手写 RFC1951 inflate + zip 条目读取 / 解压 / gzip（H1-10）。
- `services/Bootstrap.ets` (181 行)：启动编排（Log → Paths → Prefs → DataStore → NetworkMonitor → 配置加载）。

**三个阻塞缺陷（先修这三个，否则任何功能都跑不起来）**

- [x] H0-1 `module.json5` 无 `requestPermissions` → 缺 `ohos.permission.INTERNET`，**当前一个网络请求都发不出去**。后续还需 `GET_NETWORK_INFO`、`KEEP_BACKGROUND_RUNNING` + `backgroundModes:["audioPlayback"]`
- [x] H0-2 `Prefs.init(context)` **全仓无调用**（只在自身注释里出现）→ `store` 恒为 null，持久层完全失效。须在 `EntryAbility.onCreate` 中 await 后再 `loadContent`
- [x] H0-3 `main_pages.json` 只有 `pages/Index`，无 `Navigation`/`NavPathStack` → 没有任何页面栈宿主

**服务层（H1 波，全部完成）**

- [x] H1-1 NetworkManager：`@ohos.net.http` + 手写指数退避重试 + `TextDecoder` 编码兜底 + `fileIo` 读 `file://`；DoH 走 `connection.addCustomDnsRule`
- [x] H1-2 ApiConfig：抓取/注释剥离/图片 HTML 拒绝/多仓递归/redirect/github raw 修正
- [x] H1-3 直播解析：M3U+TXT、多线路聚合、`Promise.all` 代 TaskGroup、`emitter` 代 NotificationCenter
- [x] H1-4 SourceService：type0/1/3/4 分派（type3 仍走现成的 Spider 代理，**不需要 JVM**）；type0 响应实测是 JSON，**不需要 XML 解析器**
- [x] H1-5 DataStore：`@ohos.file.fs` 读写 collects.json/records.json + 启动预载后同步读、写走串行 Promise 链 + 临时文件 rename
- [x] H1-6 LogManager：`@ohos.hilog` + fileIo 做 1MB×7 轮转 + 内存环形缓冲
- [x] H1-7 图片加载：`http.request` → `image.createImageSource` → PixelMap + LRU Map，解析 `@Referer=`/`@User-Agent=`
- [x] H1-8 B2 补 `applyRepo`/`configDisplayName`/`setHistoryName`（`api_history_names` 以 JSON 字符串往返）
- [x] H1-9 下载管理：`@ohos.request` 的 `request.agent`（原生暂停/续传），下到 cacheDir 再 `moveFileSync` 搬进 `下载`
- [x] H1-10 Zip：手写 RFC1951 inflate（`@ohos.zlib` 只有整包 `decompressFile`，进不了内存里的单条目）+ 防穿越 + gzip
- [x] H1-11 ~~**WebDAV 硬阻塞**~~ **已解除**：`@kit.RemoteCommunicationKit`(rcp) 的 method 是字符串，可下 PROPFIND；无需 socket 手写 HTTP，也无需原生模块

**直播（H3 波：代码完成，尚未编译、未上机）**

- `services/PlaybackController.ets`：唯一 `media.AVPlayer` 生命周期所有者。带 token 的换源隔离（迟到回调按 generation 丢弃）、
  创建/释放槽预算（`creatingPlayers + releasingPlayers` 上限 4，超限抛 `PlaybackResourceBusyError` 而不是把线路判死）、
  幂等且有界等待的 `release()`（`WeakSet` 记已释放实例，不长期持有历史播放器）、`videoSizeChange` 上报真实分辨率、
  `videoScaleType` 支持 6 档画面比例（仅 prepared/playing/paused/completed 可设）。
- `services/LivePlaybackCoordinator.ets`：分组/频道/线路选择 + 恢复与持久化 + epoch 守卫（回调可重入，发射后必须重新校验 epoch，
  否则会旧状态覆盖新频道）、连接看门狗（1–120s 夹取）、稳定播放 5s 才停表、单次恢复会话最多 40 次尝试（防止超长列表被逐条试死）、
  槽位繁忙按同线路重试（≤3 次）且不消耗线路/频道。
- `services/EpgService.ets`：独立拉取 + 30 分钟缓存（上限 64 条）+ 当前/下一节目 + request token 拒收过期结果；EPG 失败不影响播放。
- `services/LiveData.ets`：独立直播收藏（键 = 源名 + 频道名）。
- `pages/LivePage.ets`：全屏 `XComponent(SURFACE)` + 左频道面板 / 右设置面板 + 顶部信息条（频道/分组/线路/源 + 分辨率 + 时钟）
  + 底部 EPG 当前/下一。输入三通道：遥控器（↑↓换台、←频道列表、→换线、确定/空格/播放暂停、菜单键开关设置）、
  键盘（字母 `s`/`c`/`f`/`r` + Esc）、触摸（点击开面板、上下滑换台、左右滑换线）。
  面板内容全部 `focusable(false)`，按键集中在单一全屏层处理，且对未识别按键也返回 true
  —— 返回 false 会让 ArkUI 自行做方向焦点移动，焦点一旦离开输入层遥控器就失灵。返回键先关面板再退路由。
  **刻意不显示网速**：鸿蒙没有可用的流吞吐量数据，宁可整块不显示也不编数字；分辨率只显示播放器真实上报值，未上报显示占位符。
  VLC/IJK 引擎未实现，界面只呈现系统播放器。
- `pages/PageRegistry.ets`：注册 `RouteName.LIVE` → `livePage`，首页「直播」按钮直达。

**直播待办（按优先级）**

- [ ] H3-1 Hvigor/DevEco 真机编译（当前工作区只有 `hvigor/hvigor-config.json5`，没有 CLI，只能结构校验）
- [ ] H3-2 上机验证：换源不串台（epoch/token）、恢复不无限循环、面板开合与返回键、遥控器/键盘/触摸三通道、6 档比例
- [ ] H3-3 解析层遗留：去重仅按 URL（不同 UA/EPG 的同 URL 线路会被合并）、频道稳定 ID 用「显示名 + 下标」组合（收藏可能撞键）、
      M3U 的 tvg-id/每条目 header 未解析、显式日期 EPG 未处理
- [ ] H3-4 增量直播列表变化时避免无谓重启播放（`LivePage.signatureOf` 已按全量分组指纹拦截相同内容）

**UI 层（H2 波）**

- [ ] H2-1 外壳：`Navigation` + `NavPathStack`，`AppStorage`/`emitter` 代 NotificationCenter；tablet 横屏策略确认
- [ ] H2-2 首页：`Grid`+`LazyForEach` 海报网格、横向 pill/chip 行、`Stack`+`Visibility` 遮罩、`promptAction.showActionMenu` 切源、`setInterval` 时钟
- [ ] H2-3 搜索：**三栏布局**（对齐安卓 `SearchActivity`，Apple 四端已落地，鸿蒙照抄同一份信息结构）
      · 左栏 `Column`：指定搜索源按钮 → `TextInput` → [搜索][清空] → [远程搜索][删除] → `Grid` 6 列 36 键（A–Z + 0–9）
      · 中栏：`热门搜索` 标题居中 + `List` 圆角词条（复用豆瓣热播接口，点按即搜）
      · 右栏：空闲=搜索历史（带清空），搜索后=结果；`search_view==0` 走「源名 + 片名 + 备注 内联一行」文字列表，`==1` 走海报 `Grid`
      · 指定搜索源 = **多选**：顶部 [全选][全不选] + 已勾选计数，下面多列 `Checkbox`（`Grid`），默认全部勾上（偏好键不存在即全选）；全不选后点搜索要拦下并提示（照 `SearchSpec.noSourceSelectedMessage`）
      · 常量与偏好照 `TVBoxCore/Models/SearchSpec.swift` 搬：36 键键位、6 列、`search_selected_sources`（多选，键不存在=全选；旧键 `search_locked_source` 做一次性迁移后删除）、`search_history`(cap 20)、`search_view`
      · 远程搜索:鸿蒙同样没有内置 HTTP 服务 → 按钮保留 + 说明弹窗（文案抄 `SearchSpec.remoteSearchMessage`）
      · 增量追加靠 `SourceService.ets` 的多源并发搜索，取消走 `http.destroy()`
- [ ] H2-4 目录浏览：`List`+`LazyForEach` + `showActionMenu`
- [ ] H2-5 详情：**横版**布局（对齐安卓 & 已落地的 Apple 四端，见 §F 基线注记）—— `Row` 分栏（左 `Stack` 内嵌播放器 + 右信息栏）、
      四色按钮行、flag 下划线标签条、`DetailSpec` 同规则分组 chips、剧集 `Grid`（选中集**只染文字** `02F8E1`）、
      `CustomDialogController` 功能卡；快速搜索面板复用 H2-3 的搜索服务
- [ ] H2-6 播放器：`AVPlayer` + `XComponent`（或 `Video`），header 走 `setMediaSource(AVMediaSource, strategy)`；**VLC/IJK 无对应实现，三引擎退化为单引擎**（rmvb/异种 mkv/冷门直播协议将不可播，除非 NDK 自带 ffmpeg）；PiP 用 `@ohos.PiPWindow`；倍速/字幕/音轨 AVPlayer 原生支持
      · 直播侧已完成（`PlaybackController.ets`，见 H3 波）；点播侧仍按本条待做
- [ ] H2-7 直播页：~~双面板 + `PanGesture`/`TapGesture` + 信息条~~ **代码已完成**（`pages/LivePage.ets`，见 H3 波），剩余仅 H3-1/H3-2 的编译与上机验证
- [ ] H2-8 覆盖层：`CustomDialogController` ×3；**二维码生成需引入 ohpm 包（如 zxing 移植）**
- [ ] H2-9 库页面：收藏 `Grid`+`bindContextMenu`、历史 `List`+`swipeAction`、日志 `Text`+`pasteboard`
- [ ] H2-10 配置管理 + 设置（所有 key 已在 Models.ets 就位）
- [ ] H2-11 文件查看器：图片 `Swiper`+`PinchGesture`；PDF 用 `@kit.PDFKit`(API14+)；EPUB 用 `Web` 组件代 DTCoreText；音频 `AVPlayer`+`AVSession`+后台权限；源码高亮纯正则；重活丢 `@ohos.taskpool`

---

## 3. 硬性约束与注意事项

**范围铁律**：不修改 iOS 手机端（`TVBox` target）的行为。但 iPad 复用 `TVBox` 组，改共享文件会同时命中手机——
iPad-only 问题必须在 `TVBoxPad/` 内解决，或写成 `#if TVBOX_PAD` 分支（`#else` 保留手机原值）。

**已获用户显式授权、可以改手机端的例外（其余一律照铁律办）**：

1. **P1 崩溃修复** —— `showPanSortDialog` 的 `.actionSheet` 只能在共享文件里补 popover 锚点，对 iPhone 无副作用（iPhone 忽略 popover 配置）。
2. **首页折叠顶栏 + 青底选中态（C7）** —— 用户直接对基准端下的需求。
3. **搜索页三栏布局 + 指定搜索源多选（D6–D10）** —— 用户明确「包含 iOS」，故手机与 iPad 共用同一份重写。
4. **详情页横版（F1/F2/F9/F10）** —— 用户明确「四个 Apple 端全改（含手机）」。
5. **真 bug 修复**（如 `sourceBtn` 的 `self` 元类型崩溃、`restoreHistory` 续播秒数被清零）—— 修 bug 不算改行为。
6. **首页加载 30 秒上限（C8）** —— 用户直接对基准端下的需求「iOS 首页加载限时 30 秒，超时停止」。
7. **播放历史改多列海报网格 + 落盘的单条删除（I2）** —— 用户直接对基准端下的需求「播放历史改成多列展示」，
   范围＝手机 + iPad + Mac；顺带把「左滑删除不落盘」这个既有 bug 一起修了（也落在第 5 类里）。

除以上七类，其它对齐工作仍不得触碰手机端可见行为。

**`TVBOX_PAD` 编译开关（2026-09-04 引入）**：iPad 的布局常量必须写在共享文件里（搜索/收藏/剧集/目录/直播都是
共享页面），为此在 `project.yml` 给 TVBoxPad target 加了 `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "DEBUG TVBOX_PAD"`。
共享文件中一切 iPad 专属分支都写成 `#if TVBOX_PAD … #else …（手机原值）… #endif`，**手机 target 编译时这些分支
根本不参与编译**，所以「不改手机行为」仍然成立。具体数值集中在 `TVBoxPad/Support/PadMetrics.swift`，改布局只动这一处。
新增 `#if TVBOX_PAD` 分支时务必同时保留 `#else` 里的手机原值。

**AppKit 布局死循环**（已踩过，会启动即崩）：任何 `viewDidLayout`/`layout()` 内不得无条件
`invalidateLayout()` 或置 `needsLayout = true`；必须先比较（itemSize 差值 > 0.5、frame 不相等）再写。
新增 Mac 页面一律沿用此模式，且 Mac 各网格都靠 `lay.itemSize` 定尺寸（无 `sizeForItemAt` 代理）。

**Mac 详情页的手写 frame 模式（M21 横版重写后的定型做法，改这页前先读这段）**：`NSScrollView` +
翻转 documentView（`MacDetailFlippedView.isFlipped = true`），全部子视图由 `layoutContent()` 从 `viewDidLayout`
里算 frame，**不用 AutoLayout**。四条铁律：①每个父级 frame 写入都过 `setFrame(_:_:)`（差值 ≤ 0.5pt 直接跳过）；
②**永不回读** `collectionViewContentSize`（读它会触发 layout，再写 frame 就成环）——剧集网格高度按行数自己算；
③`lay.itemSize` 只在变化 > 0.5pt 时写；④宽度变化才 `rebuildGroupBar(keepGroup: true)`（`lastLaidOutWidth` 闸门），
布局过程里绝不置 `needsLayout`。**给后代视图（标签/chip）置 `needsLayout` 是安全的**——`NSView.needsLayout`
只把该视图加进下一轮更新列表，不会重新触发祖先的 `viewDidLayout`，所以 `MacDetailInfoPanel.layoutRows` 内部无需加闸门。
另外两个 AppKit 细节：`isBordered = false` 的 `NSButton` 只认 `attributedTitle` 里的颜色（普通 `title` 会被染黑）；
给 `NSTextField` 设 `attributedStringValue` 会盖掉它自己的 font/lineBreakMode，段落样式必须一起烘进属性串，
而**量一个带截断段落样式的属性串只会返回一行高**，所以测量时要临时换成 `.byWordWrapping`。

**macOS 导航**：`RootViewController` 自建 `stack`，基础 tab 不入栈；`pop()` 规则是 `!stack.isEmpty` 即弹。

**新增文件后必须 `xcodegen generate`** 再编译（pbxproj 用显式分组）。

**Mac 端已优于手机、不要在对齐中回退的能力**：`RepoPopups` 单弹窗管线路+订阅；设置卡片瀑布流 +
`NSAlert+accessoryView` 通用编辑器；播放器音量滑块 + 拖动节流；`PlaybackWindowController` 无边框全屏窗口；
直播键盘操控（↑↓换台 ←→换线路）+ 三分区点击；日志「打开日志文件夹」；非媒体交给 Finder 预览；
`ProfileViewController`（Mac 独有，目前无入口，别顺手删）。

**tvOS 端已优于手机的能力**：SEARCH_VIEW 文字列表模式（`TVSearchResultRowCell`）；单条历史删除已持久化
（手机是 bug）；`TVOptionPickerViewController` 通用选择器；日志导出到下载目录；**gzip 解压落成目录内同名文件**
（手机端 `FileViewerControllers.swift` 把 gzip 输出 `write(to:)` 到目录 URL 上，必然抛错；tvOS `TVArchiveExtractor`
是正确实现）。**这几项建议反向回灌手机/iPad/Mac。**

**tvOS 平台限制**：无 UISlider（进度条要自绘 + 左右键）、无 PiP/AirPlay、无分享/剪贴板、无 `.actionSheet`、
无用户可见文件系统（`csp_Local` 实际无用）、无 `AVAudioSession`、无 DTCoreText。焦点约定：
`canBecomeFocused` + `TVFocusableView`/`TVSettingsCard`/`didUpdateFocus`，控件统一绑 `.primaryActionTriggered`。
目前全仓**没有** `UIFocusGuide`（原先 `TVDetailViewController` 那句声称有的过期注释已随 T14 重写删掉），
双栏布局靠几何关系，是潜在焦点陷阱来源。

**四端共有的死设置**（对齐时顺手处理或统一标注）：~~`SEARCH_VIEW`（仅 tvOS 生效）~~ **已修，四端都生效**（D6–D10 那轮，
统一走 `SearchSpec.isTextResultMode`）；`PLAY_TIME_STEP`（各端硬编码 15）、`history_num`（DataStore 硬上限 200）、
`PLAY_VLC_BUFFER_MODE`（无任何消费者）、`DOH_URL`（NetworkManager 内部硬编码 DoH 列表且 `useDoH = true`，设置项纯装饰）。

**安全备忘**：`TVBoxSessionDelegate` 无条件信任服务端证书（为 DoH IP 直连），WebDAV 凭据以 `user:pass@`
拼进播放 URL（可能出现在日志与播放器状态里）。移植到鸿蒙时不要照搬这两处，鸿蒙端应做证书校验白名单。

**`DataStore` 冷启动覆盖隐患（全 Apple 端共用，2026-09-04 定位）**：只有 `allCollects()` / `allRecords()` 会懒加载
json，`addCollect` / `isCollected` / `addRecord` / `getPlaybackState` 都直接读写内存数组。所以在「还没进过收藏页/
历史页」的进程里，读恒为空（收藏态显示错、续播恢复不了），写会以空数组为基础落盘——**直接把 json 覆盖掉**。
已在 `TVBoxCore/Persistence/DataStore.swift` 纯新增 `ensureLoaded()`（手机端无调用点，基准端行为不变），
**macOS 与 tvOS 详情页每次读写前都先 `await ensureLoaded()`**（tvOS 另在首页/历史页各补一处）。
**手机/iPad 的详情页仍未加这道保险**：手机靠首页 `HOME_REC=2` 顺带触发的 `allRecords()` 兜底，
`HOME_REC≠2` 时同样有覆盖风险，后续对齐时补上（改动很小，但要动基准端的 async 上下文，留到下一波）。

**~~手机端 `restoreHistory` 的续播秒数是失效的~~ 已修（2026-09-05，随详情页横版改造）**：老实现先设
`resumeSec = st.progressSeconds`，紧接着调 `selectEpisode(index:)`，而后者第一行就是 `resumeSec = 0`
——线路和集数能恢复，秒数恒被清零。现在 iOS/iPad/tvOS/macOS 四端统一是 `selectEpisode(index:resumeAt:)`
显式传参（换集/换线路一律归零），失效原因写在 `TVBox/ViewControllers/DetailViewController.swift:971` 的注释里。

**小 bug 备忘**：`TVBoxMac/Home/FolderListViewController.swift:135` 注释写 `~/Downloads/下载`，实际是
`~/Documents/下载`；~~`project.yml:57` 仍排除已删除的 `MainTabBarController.swift`~~ **已清理（2026-09-04）**；
`SourceService.getDoubanHot()` 的「iOS 手机端不调用」注释已过期（默认 HOME_REC=0 就会调）。

---

## 4. 变更日志

| 日期 | 内容 |
|---|---|
| 2026-09-04 | 初次生成：完成四端 A1–L7 全量差异分析，产出 Mac 23 项 / tvOS 12 项 / iPad 7 项 / 鸿蒙 3 阻塞+21 模块的实施清单。尚未开始编码。 |
| 2026-09-04 | **iPad P1** 修复必崩点：`DetailViewController.showPanSortDialog` 的 `.actionSheet` 补 popover 锚点（共享文件，已获授权；iPhone 忽略该配置故无副作用）。复查确认其余 iPad 可达路径的 actionSheet 都已锚定。 |
| 2026-09-04 | **iPad P2** `TVBoxPad/Info.plist` 补 `UIRequiresFullScreen`，横屏锁在分屏/台前调度下不再失效。 |
| 2026-09-04 | **iPad P3/P4/P7** 布局适配：引入 `TVBOX_PAD` 编译条件 + 新建 `TVBoxPad/Support/PadMetrics.swift`（网格列数按目标卡宽自适应、目录行高/图标/字号、直播面板宽高与字号）。改动点：首页 `gridItemSize` 由写死 /5 改为 5–8 列自适应；搜索由 6 列改自适应；收藏补 `viewDidLayoutSubviews` 重算并让 cell 在 `layoutSubviews` 里重排；剧集由 4 列改按 92pt 目标宽（11" ≈ 12 列）；`CategoryListViewController` 行高 58→66、图标 26→30、字号 15/12→17/13；直播左右面板与分类列宽、标题栏高 34→40、行高 38→46、字号 12/13→14/15；iPad 海报卡排版随卡宽等比缩放。 |
| 2026-09-04 | **iPad P5** 设置齐平：①最后一行 `[1,1,1,1,1]` 拆成 `[1,1]`（阿里云盘Token + 新增「播放历史」→ `HistoryViewController`）+ `[1,1,1,1]`（清空历史/清图缓存/关于/查看日志），避免 5 列窄卡截标题；②点播接口地址保存后立即解析（`showAPIInput(loadAfter:)` + `loadConfig` + `showLoadingHUD`/`hideLoadingHUD` 照搬手机端），成功 toast「N 个视频源, M 个直播分组」并 post `.configDidReload`（首页 `loadSorts()` 会重刷 `appliedConfigURL`，故返回首页不会重复加载），失败弹「重试/取消」；③直播接口选择器补「📋 粘贴剪贴板」；④关于补技术栈 + 播放引擎列表；⑤「清除图片缓存」补清海报私有 NSCache —— 为此在 `TVBoxShared/Views/UIImageView+loadImage.swift` **纯新增** `static func clearImageCache()`（手机端无调用点，行为不变）。 |
| 2026-09-04 | **iPad P6** 定论：不接入 `InitialConfigViewController`（在 Pad 目标里是死代码），保持安卓风格「空首页 + 配置 chip」。理由与「日后想改主意怎么接」写进 `TVBoxPad/App/AppDelegate.swift` 注释，避免后续会话反复推翻。**iPad 7 项全部完成。** |
| 2026-09-04 | 文档纠错：§0 三方库表 MobileVLCKit 版本 3.7.3 → **3.6.0b10**（`Podfile` 实际值）；§1 K 表「清除图片缓存」iPad 原标 OK 属误判 —— 海报缓存是共享 `UIImageView` 扩展里的 `private static NSCache`，手机/iPad 同样清不掉（iPad 已随 P5 修复，手机端按「基准端不动」保留）。 |
| 2026-09-04 | **tvOS T1** 设置改点播接口地址补反馈：空地址拦截；保存后立即 `loadConfigs`（`live_api_url` 为空则跟随点播），HUD「正在解析配置...」→ 成功 toast「N 个视频源, M 个直播分组」+ post `.configDidReload`，失败弹「重试/取消」。顺带把首页 `api_history` 上限由 10 统一到 20。**纠正原判断**：并不需要重启 —— `TVHomeViewController.viewWillAppear` + `reloadForConfigChange()` 已按 `api_url`/`live_api_url` 变化重载，`ApiConfig.reconcileLiveSelection` 也会自愈失效的 `live_api_url`。 |
| 2026-09-04 | **tvOS T2** 首启路由接入：`AppDelegate` 在 `api_url` 为空时以 `TVConfigViewController` 作为根（原本无实例化点=死代码），一次性 `.configDidReload` 观察者切主界面；引导页补「最近使用 top3」填充、空地址提示、多仓入口线路选择、`api_history` cap 20。 |
| 2026-09-04 | **tvOS T3** 直播页悬浮信息条 + 卡顿指示：预览区左上分辨率 / 右上时钟（`hh:mm a`）/ 右下网速，1s 刷新、等宽数字、`RunLoop .common`；`viewDidAppear` 起表、`viewWillDisappear` 停表（弹 `TVOptionPicker` 会 disappear）。新增无遮罩 spinner：`loadURL` 起转、`startStallMonitoring`（onReady）与 `stopPlayback` 收。卡顿看门狗由「2s×2 拍」改为 0.5s 轮询累加 `stalledSeconds`，1.5s 起转圈、4s 判卡死换线路（总时长不变）；**去掉 `engine.isPlaying` 前置条件**（系统引擎卡顿时 `timeControlStatus == .waitingToPlayAtSpecifiedRate`，isPlaying 为 false，原逻辑等于死代码），只排除用户暂停/已放弃，改用进度推进为唯一判据（容差 0.05s）；自动换线路加 `channelUrls.count > 1` 闸门，避免单线路每 0.5s 白跑并刷日志。设置行「偏好设置」chip 由 2 项扩到手机端的 5 项（显示时间/网速/分辨率/换台反转/跨选分类），chip 标题回显已开启项简称；`rebuildSettingsRow` 补 `setNeedsLayout()` 修复标题变宽后不重新居中的老 bug。 |
| 2026-09-04 | **tvOS T10** 目录页「已下载」菜单补「解压到「下载」」（tvOS 无「文件」App，不给入口下载下来就是死文件）；解压逻辑抽到 `TVArchiveExtractor`，与下载页共用同一套目录规则（`下载/<去扩展名>/`，重复解压先清旧目录），gzip 按正确行为落成目录内同名文件。 |
| 2026-09-04 | **tvOS T11** 直播接口地址改为选择器：配置内发现的直播源列表（当前项带 ✓）+「跟随点播」+「✏️ 自定义输入…」；自定义输入经 `pendingPresent` 推迟到本页 `viewDidAppear`（`TVOptionPicker` 回调后会立刻 pop 自己，当场 present 会失败）。阿里云盘 Token 复查后保持现状（扫码/输入/清除 + sync 已完善）。 |
| 2026-09-04 | **tvOS T12** 「清除图片缓存」补清 tvOS 本地 `UIImageView+loadImage` 的私有 NSCache（tvOS 不编译 TVBoxShared，故为独立一份）；「关于」补数据源数量 / 技术栈 / 播放引擎列表（过滤掉不存在的 IJK）。**tvOS 快赢批次（T1/T2/T3/T10/T11/T12）全部完成**，余下 T4–T9 为 M/L 尺寸。 |
| 2026-09-04 | **Mac M1+M2** 详情页历史 + 收藏。①历史：进页 `loadDetail` 后 `restoreHistory()` 恢复线路/集数/秒数，只选中不自动起播（内嵌播放器一进页出声不合适），播放按钮改写成「▶ 续播 mm:ss」；写回有三处——开播时、`viewWillDisappear`（切 tab 不经过返回条）、`stopPlaybackIfNeeded()` 开头（teardown 后 `onTimeUpdate` 不再来）。`selectEpisode(_:resumeAt:)` 显式传续播秒数，换集/换线路一律归零。②收藏：操作行加 ☆/★ 按钮，乐观翻转后按落盘真实状态回正（与收藏页右键取消并发时不打架）。③支撑改动：`TVBoxCore/Persistence/DataStore.swift` 纯新增 `ensureLoaded()`（见 §3 冷启动覆盖隐患），手机端无调用点。 |
| 2026-09-04 | **Mac M1 连带修掉的 4 个既有缺陷**（都在 `TVBoxMac/Detail/DetailViewController.swift`）：① VLC 兜底只 `wire()` 了视图，没转移 `onReady`/`onTimeUpdate`/`onEnd`，兜底后续播、进度记录、自动下一集全丢 → 改为 `attachEngine(…, forceVLC: true)` 递归，并用 `forceVLC` 阻断换引擎死循环；② `onEnd` 里 `self!` 强解 + 无边界检查，最后一集播完会把 `selectedEpisode` 顶出界（越界值还会被写进历史）；③ `URL(string: ustr)!` 强解，解析结果带未编码字符即崩，改 guard + 「播放地址无效」；④ 引擎视图挂在封面**下面**却没人隐藏封面，画面被海报整块盖住 → `wire()` 里补 `coverImageView.isHidden = true`（`teardownEngine` 早有对应复位）。另修：`selectedFlag` 变化时同步写回 `info.playFlag`（`VodInfo.currentEpisodes` 认的是 `playFlag`，原来切线路网格还是旧集数）、`selectEpisode` 写回 `info.playIndex` 并异步刷网格高亮（自动下一集不经过点击选中）。 |
| 2026-09-04 | **Mac M3** 设置修复：「清除图片缓存」补清海报私有 NSCache —— `TVBoxMac/Support/NSImage+Load.swift` 新增 `static func clearImageCache()`（与 iPad P5 的 `UIImageView.clearImageCache()` 对称）；「关于」补数据源数量 / 技术栈 AppKit / 播放引擎（过滤 IJK），多行内容改放 `NSAlert.informativeText`（`messageText` 是加粗标题样式，多行很难看）。 |
| 2026-09-04 | **Mac M4** 目录型源自动直入：`HomeViewController.loadCategory` 首页命中 `isDirectoryItem` 即以 `Movie.Video(id: sort.id, …)` 合成入口条目 push `FolderListViewController`（该页正是按 `video.id` 当 tid 请求，语义天然吻合）。只在 `page == 1` 触发，且 `loadCategory(page:1)` 仅由 `pillTapped` 调用，从目录页返回不会重跑，故不会反复弹页。 |
| 2026-09-04 | **Mac M5** 搜索齐平：①`search_history` key 由 `mac_search_history` 统一为各端一致的 `search_history`，首次读取时把旧 key 的历史迁移过来再删；②空 id / `msearch:` 结果改为 `RootViewController.pushNestedSearch(keyword:)` push **新实例**（`searchVC` 是共享单例，原地重搜会冲掉上一层结果、返回条也回不去）；③判定统一为手机端语义 `trim` + `hasPrefix("msearch:")`（原 `contains` 会误伤 id 中恰好含该串的正常条目），首页 msearch 卡同步改。**Mac 第 1 波 M1–M5 全部完成。** |
| 2026-09-04 | **鸿蒙 H0-1/H0-2/H0-3** 三个阻塞缺陷一次修完。①`entry/src/main/module.json5` 补 `requestPermissions`：`INTERNET`（缺它一个请求都发不出去）+ `GET_NETWORK_INFO`（NetworkManager 判网络可用性/退避）+ `KEEP_BACKGROUND_RUNNING`，三者均 system_grant 故不写 reason/usedScene；EntryAbility 补 `backgroundModes:["audioPlayback"]`（拼写坑：早期中文文档的 `audioPlaybook` 是错的，写错会静默失效；运行时仍需 `backgroundTaskManager.startBackgroundRunning`）。②`EntryAbility.onCreate` 起跑 `Prefs.init(this.context)` 存进 `prefsReady`，`onWindowStageCreate` 里 `then` 完成后才 `loadEntry`→`loadContent`（onCreate 是同步签名不能 await；ArkUI 的 `build()` 是同步的，首帧就要读到 `api_url`/`play_type`，先 loadContent 会让首页第一帧全是默认值）；`init()` 幂等返回同一 Promise，失败路径也照样开页面（宁可用默认值起来）。③新建 `ets/common/RouterModule.ets`：全进程唯一 `NavPathStack` + 「路由名→`WrappedBuilder<[Object]>`」注册表 + `push/replace/pop/popTo/popToRoot/depth/topName`；`pages/Index.ets` 重写为 `Navigation(RouterModule.getStack())` 宿主（`@Provide('pageStack')`，`.mode(NavigationMode.Stack)` 强制锁栈式——deviceTypes 含 tablet/2in1，默认 Auto 会变左右分栏），`navDestination` 按名取构造器、未注册则渲染「页面未实现」占位页；根内容是占位首页，把权限/持久层/页面栈三项自检状态显示出来（真机一眼确认 H0 已修），带「路由自检」按钮 push 未注册路由验证栈可用。**约定：全应用只有 `pages/Index` 一个 @Entry，二级页都是 `NavDestination` 并在各自文件底部 `RouterModule.register(name, wrapBuilder(...))` 自注册，故 `main_pages.json` 保持单条不变，Index 也不 import 任何具体页面（避免根页面成为全应用编译依赖 + 循环 import）。** |
| 2026-09-04 | **鸿蒙 H1-6** 新建 `ets/services/Log.ets`（273 行）：对齐 `LogManager.swift` 的行格式 `[yyyy-MM-dd HH:mm:ss.SSS][信息/错误/调试/详细] msg`、1MB×7 文件轮转（`tvbox.log` + `tvbox.1..6.log`）、1000 行内存环（供日志查看器同步读）、`redact()` 打码 11 个敏感 query 参数、`request/requestFailed/lifecycle/action` 四个语义化入口，并保留 `tvboxLog(msg, detail?)`（detail 截断 500 字符）以对齐 iOS 全仓约 40 处调用点。**与 iOS 的一处有意差异：攒批落盘**——iOS 的 `DDFileLogger` 自带后台串行队列，ArkTS 只有单 UI 线程，每行都 open/write/close 会把写日志变成掉帧源，故改为「写内存环 + pending，满 64 行或 500ms 到点才异步落一次盘」（进程被杀最多丢 500ms 日志）。另两个坑：落盘失败只能走 `hilog`（走 `logError` 会递归回 `emit` → 再次落盘失败），`durationMs` 统一以毫秒入参再转秒（iOS 传的是秒）。 |
| 2026-09-04 | **基准端（iOS 手机）首页改动**，按需求新增两项：①分类条选中态由「白字加粗」改为**青底(#00E5FF)白字加粗**（`CategoryPillCell` 增 `pill` 圆角底层，左右各 inset 6 避免与相邻项贴死——分类条 `minimumInteritemSpacing` 是 0）；②**顶栏折叠 + 导航行吸顶**：列表上滑时源栏(54)+分类条(40)跟手上移并渐隐，导航行(74)移到安全区顶端后停住，列表继续从它底下滑过。实现要点：列表 frame 改为铺满安全区顶端以下全屏、用 `contentInset.top = 168` 让位（折叠时只动三段 frame，不动列表 frame，避免整网格重排掉帧）；`addSubview` 顺序改为列表在最底层；分类条与导航行底色由 `.clear` 改为 `#0d0d1a`（否则海报会从底下透出来）；折叠量取 `contentOffset.y + adjustedContentInset.top` 并 clamp 到 0…94，`scrollViewDidScroll` 里必须 `guard sv === collectionView`（分类条/导航行也是 `UIScrollView`，横向滚动会误触）；换分类/换源/切配置三处补 `expandHeader()`（列表内容重建后若停在折叠态且新内容不够长，顶栏就再也滑不回来）。**新增 C7 行记录这项四端差异（Mac/iPad/鸿蒙 MISS，tvOS 焦点驱动无此语义）。** 白字压 #00E5FF 对比度仅约 1.6:1，代码注释里给了 #007A85（对白字 4.5:1）作为备选。 |
| 2026-09-04 | **鸿蒙 H1-1 + 事件总线 + 网络监听 + 沙箱目录**（4 个新文件）：①`services/AppEvents.ets`（122 行）用 emitter 代 `NotificationCenter`，事件名字符串与 iOS 完全一致（`tvbox.configDidReload` / `tvbox.liveChannelsDidLoad`），每个事件只向 emitter 注册**一个**分发器、N 个订阅者由本文件扇出（ArkTS 闭包身份在组件重建时容易失配，靠 `emitter.off(id, cb)` 退订不可靠）；**与 iOS 的差异：投递是异步的**（iOS 的 post 是同步的）。②`services/Http.ets`（784 行）= `NetworkManager`：UA 固定 `okhttp/3.12.1`、退避 0.5s→8s + 0–0.5s 抖动、重试 408/429/5xx、`file://` 绕过 HTTP 栈、`postJSON` 读超时 120s（jar 源首次要下 jar）、`maxLimit` 提到 64MB（默认 5MB 会截断电子书/大 JSON）、`usingCache: false`（源站常不带 no-cache，命中缓存会「改了配置刷不出来」）。**三处刻意差异**：保留证书校验（DoH 走 `connection.addCustomDnsRule(host, ip[])`，URL 不改写故 SNI/证书都正常，因此**不照搬 iOS `TVBoxSessionDelegate` 的无条件信任**，见 §3 安全约束）；DoH 因此对 https 也生效（iOS 只能对 http）；`doh_url` 这个键在 iOS 是死设置（从没读过），这里真读它（0关/1腾讯/2阿里/3-360，**键缺失时按 iOS 实际行为「腾讯+阿里依次试」**而非设置页显示的「关闭」）。③`services/NetworkMonitor.ets`（164 行）：`createNetConnection` + `netAvailable/netLost/netCapabilitiesChange`，另发「网络恢复」事件并写 AppStorage 供 `@StorageLink` 绑定 —— iOS 侧这个类**全工程 0 引用**（`connectionType` 永远是「未知」），这里补全并在 Bootstrap 真正启动。④`services/Paths.ets`（162 行）：filesDir/cacheDir/`下载`/tmp 目录集中处 + `safeFileName`，避免各服务各存一份 context 出现「init 早于赋值」的空路径。 |
| 2026-09-04 | **鸿蒙 H1-5** `services/DataStore.ets`（398 行）：收藏 `collects.json` + 历史 `records.json`（filesDir 下，键名照抄 iOS Codable 字段名），200 条上限、`bizKey = sourceKey::vodId`、`getPlaybackState` 续播口径与 iOS 一致。**三处刻意差异**：①iOS 用 `actor` 串行化、读也是 async，而 ArkUI 的 `build()` 是同步的 —— 改成 Prefs 那一套「启动 await 预载进内存 → 之后读全同步、写先改内存再排串行队列落盘」；②顺带消掉 iOS 的 `ensureLoaded()` 陷阱（没读过盘就写会把 json 覆盖成空数组）；③落盘走「临时文件 + rename」（iOS 的 `Data.write(to:)` 没开 `.atomic`，写一半被杀进程会留半截 json）。`updateTime` 用 epoch **毫秒**（iOS JSONEncoder 默认是 2001 纪元秒），两端沙箱不互通、各自自洽即可 —— 但别把 iOS 的 json 直接塞进鸿蒙沙箱。 |
| 2026-09-04 | **鸿蒙 H1-2 + H1-3 + H1-8** `services/ApiConfig.ets`（1454 行，一个文件覆盖 iOS 同名类全部职责）：`loadConfigs`/`fetchConfig`（多仓递归 + HTML 跳转 + 图片/网页响应拒绝 + 注释剥离 + github raw 修正，`maxDepth = 6`）、多仓线路（`multiRepoList` 持久化 / `applyRepo` / `performRepoSwitch`）、配置历史名称（`configDisplayName` / `setHistoryName` / `recordLoadedSiteName`，`api_history_names` 以 JSON 字符串往返 —— preferences 没有字典类型）、直播解析（首行 `#EXTM3U` 走 M3U，否则按 TXT `name,url` + `,#genre#` 分组；内联 channels；`Promise.all` 并行拉取 + 每条完成即合并的**增量发布**语义与 iOS `withTaskGroup` 一致）。**两处实现差异**：①`NSRegularExpression` → 手写扫描（配置动辄几百 KB，手写没有回溯风险，也不必担心 `(?!/)` 断言的实现差异）；②去尾逗号按字符串状态跳过引号内内容 —— iOS 那条正则 `,\s*([\]\}])` 会把字符串里的 `, }` 也吃掉。`@Published` → 普通字段 + AppStorage 标志位（`isSwitchingRepo`/`isLoaded`/版本号）+ 事件驱动重建。 |
| 2026-09-04 | **鸿蒙 H1-4 + H1-11** 源分发与两个本地 Spider（4 个文件）：①`services/SourceService.ets`（818 行）type0/1/3/4 分派 —— **纠正原判断**：type0 的 `typeDesc` 虽写着 "XML"，iOS 实际走 JSONSerialization，**不需要 `XmlPullParser`**；type3 POST 到 Spider 代理但 `csp_Local`/`csp_WebDAV` 在本地拦下（代理跑在服务器上，看不到本机文件、也没有 WebDAV 客户端）。差异：iOS 的 `actor` 不照搬（本类无可变状态，套串行链反而把并发搜索退化成串行）、`AsyncStream` → 「每搜完一源回调一次 + `SearchAllHandle.cancel()`」、`md5Hex` 只有 Promise 版故变异步、jarUrl 解析合并成一份（iOS 在 `resolveSpider`/`spiderJarURL` 写了两遍）。②`services/LocalSpider.ets`（237 行）：浏览根 `filesDir/下载`，`listFileSync`/`statSync` 全同步，自写自然序比较（`第2集` 在 `第10集` 前）。③`services/WebDAVSpider.ets`（727 行）：**原判「硬阻塞」解除** —— `@ohos.net.http` 的 `RequestMethod` 是固定枚举下不了 PROPFIND，但 `@kit.RemoteCommunicationKit`(rcp) 的 method 是字符串，PROPFIND Depth:1 直接可发，无需 socket 手写 TLS/HTTP 也无需原生模块；**凭据不进 URL**（§3 安全要求）：返回干净 URL + `header.Authorization = Basic …`，播放层须用 `createMediaSourceWithUrl(url, headers)` 带上 —— 顺带修掉 iOS 上「密码含 `@`/`:`/`/` 时内嵌 userinfo 解析错」的真 bug。④`services/SourceError.ets`（47 行）单独成文件：`SourceService` 要 import `WebDAVSpider`、后者又抛同一套错误，放一起会形成 import 环，环里被后初始化的 `class X extends Error` 在 `extends` 求值时可能拿到 undefined，直接崩在启动期。 |
| 2026-09-04 | **鸿蒙 H1-6 + H1-7** `services/Http.ets`（784 行）+ `services/ImageLoader.ets`（354 行）。Http：`get/post/postForm/download` + UA 池 + 超时 + 重定向 + gzip、`text()` 用 `util.TextDecoder` 按响应头 charset 解（GBK 走 `'gbk'` 解码器，失败退回 utf-8 忽略错误）。ImageLoader：内存 LRU + 磁盘二级缓存 + 并发去重。**修正 iOS 的标记解析**：iOS 只按 `@Referer=` 切一刀，遇到 `url@Referer=x@User-Agent=y` 会把 UA 连着 referer 一起塞进 header；这里从右往左逐个识别标记，两者都能拿对。另加：失败 URL 记 30s 短记忆（避免列表滚动时对同一张坏图反复发请求）、LRU 用「条数 + 字节数」双上限（只数条数时几张大图就能把内存吃穿）、淘汰时**不**调 `pixelMap.release()`（可能仍挂在某个 `Image` 组件上，release 了会渲染出空白 —— 交给 GC）。 |
| 2026-09-04 | **鸿蒙 H1-9** `services/Downloads.ets`（354 行）：M3U8/MP4 下载队列 + 进度事件 + 断点信息持久化，对齐 iOS `DownloadService`。用 `@ohos.request` 的 `agent`（新 API，旧 `downloadFile` 不支持自定义 header 与暂停）；`request.agent` 不允许直接写 `filesDir`，故先下到 `cacheDir` 再 `fs.moveFileSync` 到目标目录；`Mode.FOREGROUND` —— BACKGROUND 需要额外的后台任务申请，且本 App 的下载都是用户在前台触发的。 |
| 2026-09-04 | **鸿蒙 H1-10** `services/Zip.ets`（760 行）：EOCD 反向扫描 + 中央目录遍历 + **手写 RFC1951 inflate**（ArkTS 无 zlib 绑定，`@ohos.zlib` 只能整包解压到目录、拿不到单条 entry 的字节流）。数据起点一律取**本地头** `off+30+nameLen+extraLen`（中央头与本地头的 extraLen 常不一致）；zip 的 deflate 是裸流，**不前置 `0x78 0x9C`**；重叠回拷必须逐字节（`dist < length` 正是 deflate 表达长重复串的方式）。**三处刻意不照搬 iOS 的 bug**：①gzip 按 FLG 位算负载起点（iOS 固定 `10..<count-8`，带 FNAME 的 `gzip file.txt` 输出会解出 0 字节）；②不支持的压缩方法（bzip2/AES）报独立错误而不是「ZIP 内找不到指定文件」；③截断流返回已解出的部分而不是空。路径守卫拒绝空名/绝对路径/任何 `..` 段，但**不**对每段做 `safeFileName`，否则 `10:30.mp4` 这类合法文件名会被改写。验证：把真源码机械去类型后在 node 里配 `fileIo`/`Paths` 替身跑通 **92 项断言 0 失败**（混合 stored/deflate、epub、zlib 0–9 级、随机/高重复/空负载、带与不带 FNAME 的 gzip、截断流、坏 zip、解压到盘、`readFile` 往返，以及一个含 `../evil.txt`/`/abs.txt`/`a/../../deep.txt` 的对抗 zip —— 只落地了两个合法条目）。 |
| 2026-09-04 | **鸿蒙 H1 收尾** `services/Bootstrap.ets`（181 行）：把启动编排从 UI 里摘出来，顺序为 目录就绪 → DataStore 同步预载 → NetworkMonitor 起监听 → ApiConfig 载入 → 源分发就绪 → 首页数据。第 6 步**不 await**（首页数据慢，await 会把冷启动白屏拉长；改为发事件让 UI 自己刷）。至此 ets 侧 21 个文件约 8300 行，H1 服务层全部完成。 |
| 2026-09-04 | **C7（基准端 + iPad）** 首页折叠顶栏改为「分类行悬停 / 导航行渐隐」：按用户指定把两行角色对调 —— 持有「主页」胶囊的分类行滚到安全区顶部后钉住，历史/直播/搜索/配置/线路/推送/收藏/设置那一行随上滑淡出。列表从安全区顶端起满屏、用 `contentInset.top` 让位，折叠只动三个 header 的 frame，`layoutHeaderStack()` 每帧直接改 frame（不用 `setNeedsLayout`，否则会连带重排整个网格）；钉住的那行必须不透明（`#0d0d1a`）且最后添加（在最上层）；`scrollViewDidScroll` 里 `guard sv === collectionView`（分类行/导航行自己也是 UIScrollView）。同时把选中态改成青底白字（`00E5FF` 胶囊 + 加粗白字），并整套同步到 iPad：`TVBoxPad/ViewControllers/HomeViewController.swift` 的折叠几何与基准端逐行一致，`CategoryPillCell` 补上青色胶囊，因平板 cell 高 60（手机 40）故 `insetBy(dx: 6, dy: 10)` 让胶囊高 40，与导航行 52 高按钮成比例。 |
| 2026-09-05 | **搜索页三栏重写（D6–D10，Apple 四端）**：按用户提供的安卓 `SearchActivity` 截图，把 iOS/iPad/tvOS/macOS 的搜索页统一改成「左控件+字母键盘 / 中热门搜索 / 右历史⇄结果」。新建 `TVBoxCore/Models/SearchSpec.swift` 收拢四端共用件：36 键键位（A–Z+0–9）与 6 列、`search_locked_source`（指定搜索源，nil=全部）、`search_history`(cap 20) 与 `addHistory/clearHistory`、`isTextResultMode`(`search_view`)、`fieldPlaceholder`、`resultLine(source:name:note:)`（把三段拼成一行并回三段 NSRange 供各端着色）、远程搜索说明文案。`SourceService.searchAllStream(keyword:sourceKeys:)` **纯新增**白名单参数（默认 nil，既有调用点行为不变）。三处平台差异：手机/iPad 共用一份文件靠 `#if TVBOX_PAD` 切两套 `Metrics`；tvOS 四个 collection view + `TVOptionPickerViewController` 选源，`preferredFocusEnvironments` 优先结果区（否则流式 `reloadData` 会把焦点弹回左栏），item 尺寸全在 `sizeForItemAt` 里算以避开 invalidate 循环；macOS 用原生 dark-aqua 控件 + 翻转根视图（`MacFlippedView`）让三栏布局数学与其它端同构，选源走 NSMenu 打勾，36 键放在可滚动容器里（窄窗口滚动而非裁切）。**远程搜索**四端一致处理成说明弹窗——仓库内没有任何 HTTP 服务，安卓那套「手机浏览器遥控输入」实现不了。**热门搜索**复用现成的 `getDoubanHot()`（安卓走自家热搜接口，本项目没有）。**顺手修掉的既有缺陷**：tvOS 老文件 `searchAllStream` 漏 `await`（编译不过）；Mac `NSSearchField` 默认逐字回调导致每敲一个字就全源搜一遍（改 `sendsWholeSearchString = true`）；Mac 结果行按比例分栏在长源名下会把片名挤断（连同其它三端一起改成源名+片名+备注内联一行、整体左对齐、尾部截断，与参考图一致）。`search_view` 设置项四端本来都在设置页里，之前 Mac/iPad 读都没读 —— 现在四端都真生效。**鸿蒙按用户决定跳过，布局规格写进 H2-3。** |
| 2026-09-05 | **编译前必做**：比对 `TVBox.xcodeproj/project.pbxproj`（pbxproj 用显式文件列表，不是 Xcode 16 同步分组）与磁盘，发现两个新文件还没进工程 —— `TVBoxCore/Models/SearchSpec.swift`（本轮新增）和 `TVBoxPad/Support/PadMetrics.swift`（P3/P4/P7 那轮新增，会连带打断 iPad target 编译）。跑一次 `xcodegen generate` 即可，两者所在目录在 `project.yml` 里都是 `type: group`（递归收全部文件），无需手改 yml。 |
| 2026-09-05 | **pbxproj 手工补齐（用户实测报 `cannot find 'SearchSpec' in scope`，共 24 个 error，全部由这一个缺文件级联而来 —— `.formSheet` / `.foregroundColor` 那几条「cannot infer contextual base」是 `SearchSpec.resultLine`、picker 初始化失败后的连带报错）**：本机没有 xcodegen，直接改 pbxproj —— 新增 1 个 `PBXFileReference`(SearchSpec) + 4 个 `PBXBuildFile`（TVBox/TVBoxPad/TVBoxMac/TVBoxTV 各一），挂进 `TVBoxCore/Models` group；`PadMetrics.swift` 同样补 1 个 fileRef + 1 个 buildFile，并新建 `TVBoxPad/Support` group。校验：花括号/圆括号配平（438/438、133/133）、无重复 ID、无悬空引用、四个 Sources phase 各含 SearchSpec 且 PadMetrics 只在 TVBoxPad。以后再跑 `xcodegen generate` 会重新生成（ID 会变但无冲突）。 |
| 2026-09-05 | **顺手修掉一个真崩溃（首页来源切换按钮）**：`TVBox`/`TVBoxPad` 的 `HomeViewController` 里 `sourceBtn` 是 `private let ... = { ... }()` 存储属性，闭包内 `b.addTarget(self, ...)` 的 `self` 会被解析成 `HomeViewController.self`（元类型，编译器只给 warning：*'self' refers to the method 'HomeViewController.self'*），点按等于给类对象发 `switchSource` → unrecognized selector 崩溃。改成在 `viewDidLoad` 里 `headerBar.addSubview(sourceBtn)` 之后绑定，并在原处留注释说明。已全仓扫过同类写法（存储属性初始化闭包里用实例 `self`），其余 29 处命中都是 `lazy var`（`self` 合法）或 `SomeType.self` 元类型，只有这两处是真 bug。日志里其余诊断都是 warning 且与本轮改动无关（Swift 6 Sendable、`contentEdgeInsets` 弃用但仍生效因为没用 `UIButtonConfiguration`、`@MainActor ApiConfig` 上多余的 `await`、`SpiderAuthOverlayView` 未使用的 `guard let presenter` 绑定），暂未动。 |
| 2026-09-05 | 静态复核记录（本轮无编译环境，只做了读码 + 脚本核对）：四个搜索文件括号/编译条件全配平（SearchSpec 103 行、TVBox 829、TVBoxTV 824、TVBoxMac 772，`#if/#else/#endif` 各 2/2/2 仅出现在手机+iPad 共用文件里）；`SearchSpec` 声明的 14 个成员与四端引用一一对上，无未声明成员；三端 `Metrics`/`M` 常量表「声明 = 使用」（Mac 的 `corner` 未用，行圆角由文件级私有 row 类各自写死，`M` 是类内 private 不可见）；`resultLine` / `fieldPlaceholder` / `hotTitle` 居中三端齐；旧的按比例分栏标签（`sourceLabel`/`noteLabel`）已无残留引用；四端各自的 target 内无顶层类型重名；`TVSearchViewController(initialKeyword:)`、Mac `search(keyword:)`/`didBecomeVisible()`、`RootViewController.push(_:title:)`/`pushNestedSearch(keyword:)`、`TVOptionPickerViewController(title:options:selectedIndex:onSelect:)`、`TVPosterCardCell.configure(_:)`、`VodCardCollectionViewItem`(id `VodCard`) 全部对得上；`TVBox/`+`TVBoxShared/` 里 20 处 `PadMetrics` 引用全部落在 `#if TVBOX_PAD` 内（手机 target 零影响，已用脚本按条件编译栈逐行验证）；`searchAllStream` 的 `sourceKeys` 白名单在 `SourceService.swift:287-292` 真生效。 |
| 2026-09-05 | **D7 指定搜索源：单源锁定 → 多选（Apple 四端）**。按用户要求改成「多列显示 + 默认全部选中 + 顶部 全选/全不选」，语义对齐安卓 `SearchCheckboxDialog` + `SearchHelper`。`SearchSpec` 换掉 `lockedSourceKey`，新增 `storedSelection/saveSelection/reconcileSelection/isAllSelected/whitelist/sourceButtonTitle/sourceColumns/sourceCountText` 与 `全选`/`全不选`/`noSourceSelectedMessage` 文案。**默认值靠「偏好键不存在 = 全选」表达**（不是存一份全量 key 列表）——这样配置里以后新增的源会自动被搜到，与安卓 `getSourcesForSearch()` 没存过就回落 `getSources()` 一致；勾满全部时 `saveSelection` 反而**删掉**偏好，回到这个状态。`reconcileSelection` 在源列表加载后校准：换配置/多仓后原来勾的 key 一个都对不上（交集为空）或勾满，都归一成全选并写回，避免用户一直搜不出东西还看不出原因。**全不选必须显式拦下**：`searchAllStream` 把空数组也当「不过滤」（`SourceService.swift` 里是 `if let keys, !keys.isEmpty`），不拦就变成静默搜全部源 —— 四端在 `doSearch` 开头用 `noSourceSelectedMessage` 提示后 return。列数**不照搬安卓的 `floor(n/10)` 夹 1…3**（源少时只剩一列，与用户要求相反），改成各端按容器宽度算 `maxColumns` 再交给 `SearchSpec.sourceColumns`：iOS/iPad 每列 ≥150pt、tvOS ≥300pt、Mac ≥180pt，都至少两列。各端形态：手机/iPad = formSheet 里的 `UICollectionView` 勾选卡片（青色 `00E5FF` 选中态）；tvOS = 新的可聚焦页 `TVSearchSourcePickerViewController`（顶部 [返回][全选][全不选] + 计数，橙色 `FF8C00` 焦点态，勾选后**不 pop**，可以连着勾多个）；macOS = `presentAsSheet` 面板 + 原生 `NSButton(checkboxWithTitle:)` 多列（替掉原来的 `NSMenu`，`sourcePicked(_:)` 已删）。三端都是**勾一下即时回调保存**，用户直接下拉/返回/点完成关掉也不会丢。按钮标题改成 全选→「指定搜索源」、只勾一个→「源:名字」、多选→「源:3/12」。旧偏好 `search_locked_source` 在 `storedSelection()` 里做一次性迁移（锁过的源→只勾它）后删除。**新类全部塞进各端已有的搜索文件（file-private）**，没有新增文件 → 不用再动 pbxproj（tvOS 的勾选页还必须待在同一文件里才能用 file-private 的 `TVSearchButton`）。 |
| 2026-09-05 | **修编译错误：`Ambiguous use of 'selectAll'`**。三端勾选页里的 `selectAll` / `selectNone` 与 `UIResponder.selectAll(_:)`（iOS/tvOS）、`NSResponder.selectAll(_:)`（macOS）同名，`#selector(selectAll)` 因此二义。统一改名 `tapSelectAll` / `tapSelectNone`（`TVBox`、`TVBoxTV`、`TVBoxMac` 三份搜索文件的声明与 `#selector` 都改），并在声明处留注释说明原因。顺手把 Mac 勾选框的 `toggle(_:)` 改成 `toggleSource(_:)` 预防同类撞名。**教训：这个 VM 里没有 swift/xcodebuild，只能静态检查，`@objc` 方法名从此避开 responder 链上的通用动词**（selectAll/copy/cut/paste/delete/print/toggle/…），已加一遍全仓扫描确认没有其它同类命名。 |
| 2026-09-05 | **详情页横版 · 共享规格（F1/F2/F9/F10 的地基）**。按用户提供的安卓 TVBox 截图（`activity_detail.xml` + `DetailActivity`）新建 `TVBoxCore/Models/DetailSpec.swift`（147 行，四端唯一事实源）：四色按钮 `FF5F00`(全屏/立即播放)、`1890FF`(快速搜索)、`90CA09`(倒序/正序)、`FF0057`(加入收藏/取消收藏)——**不跟各端主题色走**（用户要「照图上的四色」）；`primaryTitle(hasInlinePlayer:)`/`sortTitle(reversed:)`/`collectTitle(collected:)` 三个会翻的标题；信息字段标签 + `field(_:_:)`（全角冒号、空值返回 nil 让整行不占位）+ `headline(source:year:area:type:)`；`flagUnderlineHex 1890FF`、`episodeSelectedHex 02F8E1`、`chipHex 3D3D3D` @ `chipAlpha 0.42`；横版阈值 `wideMinWidth 700` + `isWide(_:)` + `playerWidth(containerWidth:)`（0.4 比例，夹在 300…720）；`episodeColumns(availableWidth:)` 按宽度分档 8/6/5/4/3（**不按固定格宽硬算** —— 剧集名常是「[5.04GB] 01.mp4」这种长文件名，老算法在 iPad 上出十几列全被截断）；`groupSize(count:columns:)` 对齐安卓 `setSeriesGroupOptions()`（列数 3 或 6 → 30，其它 → 20；100<n≤400 → 60；>400 → 120，**不是 iOS 老实现写死的 50**）+ `shouldShowGroups` + `groupTitles(count:groupSize:reversed:)`（倒序时标号从大到小，如 `48 - 19`）；快速搜索四条文案。`TVBoxCore/Models/Models.swift` 的 `VodInfo` 纯新增 `reverseSort` 状态位与 `mutating func reverse()`（遍历 `playUrlMap` **每个 flag** 都反排，切线路后仍保持方向；显式包 `Array(eps.reversed())` —— `reversed()` 在 `BidirectionalCollection` 上返回 `ReversedCollection`，靠上下文推断成 `[Episode]` 容易踩重载歧义）。pbxproj 手工登记 DetailSpec：1 个 `PBXFileReference` + 4 个 `PBXBuildFile`（四个 target 的 Sources phase 各一），挂进 `TVBoxCore/Models` group。 |
| 2026-09-05 | **iOS + iPad 详情页横版（P9，共用 `TVBox/ViewControllers/DetailViewController.swift`，1786 行）**：一份自适应布局，`applyLayoutMode(wide:)` 按 `DetailSpec.isWide(view.bounds.width)` 在「左 16:9 内嵌播放器 / 右信息栏」与竖排之间切换（**两套约束集合互斥激活，不是两份代码**；`isWideLayout` 记住当前模式，只在跨阈值时切一次，避免每帧重排）。播放器宽度用比例约束 + `playerMaxWidth/playerMinWidth` 上下夹。信息栏＝标题 + 来源/年份/地区/类型 一行（`headline` 拼、`来源：` 灰 + 值亮白的两段式富文本）+ 演员/导演/播放地址 + 3 行折叠简介（点按展开）。`actionBar` 四色胶囊按钮 + 右端下载；flag 改下划线标签条；剧集分组胶囊条按 `DetailSpec` 出标签，`EpCell` 选中只染青字。**顺带修掉两处**：①`restoreHistory` 的续播秒数恒被清零（`selectEpisode(index:)` 第一行就 `resumeSec = 0`）→ 改签名为 `selectEpisode(index:resumeAt:)` 显式传参，原因写在方法注释里（§3 那条备忘同步划掉）；②`EpCell` 文字贴边 → 补 inset。iPad 侧因此不再需要 `PadMetrics.episodeTargetWidth` 算剧集列数（改走 `DetailSpec.episodeColumns(availableWidth:)`，常量保留并在注释里说明用途已变）；该文件**零 `#if TVBOX_PAD`** —— 横版全靠宽度判定，手机横屏/iPad 分屏都自动落到对的分支。 |
| 2026-09-05 | **tvOS 详情页横版（T14 + T4，`TVBoxTV/ViewControllers/TVDetailViewController.swift` 1154 行）**：左 16:9 **封面**（tvOS 无内嵌播放器，这格放海报）+ 右信息栏，下面一行四个 `TVDetailActionButton`（主按钮＝立即播放）、flag 线路条（选中蓝下划线）、分组胶囊条、剧集网格；字号行高按 10 尺观看距离整体放大，规则与配色仍全取 `DetailSpec`。**焦点处理**：返回/四按钮/flag/分组/网格全部左对齐到同一条竖线（遥控上下键靠 x 轴重叠找目标，不对齐会「按下去跳不过去」）；`preferredFocusEnvironments` 在详情加载完成后把首焦点交给主按钮、未加载时留给返回键。**顺带修掉**：tvOS 五个文件（详情/收藏/历史/首页/设置）里的 `DataStore.shared` 调用漏 `await`（`DataStore` 是 actor，这是**编译错误**而不是隐患）—— 全部补齐，现在 tvOS 侧 20 处调用点都带 `await`；并在详情页的收藏、写历史、读续播三处前面加 `await DataStore.shared.ensureLoaded()`（冷启动直接进详情会以空数组落盘、覆盖 collects.json / records.json，见 §3）；另删掉那句「已用 UIFocusGuide」的过期注释（全仓从来没有 `UIFocusGuide`）。 |
| 2026-09-05 | **macOS 详情页横版（M21，`TVBoxMac/Detail/DetailViewController.swift` 约 1490 行，整页重写）**：`NSScrollView` + 翻转 documentView 全手写 frame（模式与四条铁律写进 §3，改这页前先读）。左 16:9 内嵌播放器走 `MacPlaybackEngineFactory.make(for: false)` + VLC 兜底 + `MacPlayerControlsView`（隐藏其自带全屏键，全屏交给按钮行的「全屏」），一次性 `pendingResume` 在 `onReady` 里 seek，`onEnd` 有界自动下一集；右 `MacDetailInfoPanel`（两段式富文本行 + 3 行折叠简介 + 播放地址点按复制）。新增三个文件内私有类型：`MacDetailActionBar`（四色按钮 + 右端下载，`isBordered = false` 故必须用 `attributedTitle` 上色）、`MacDetailChipBar`（`.underline` 做 flag、`.pill` 做分组，同一个类两种皮肤）、`MacQuickSearchViewController` + `MacQuickSearchRow`（跨源搜索面板，`presentAsSheet`）。剧集格子（`EpisodeCollectionViewItem.swift`）改成**只染文字**为 `02F8E1`、底色恒为 `chipHex@0.42` —— 原来那个 `BD0CADE2` 选中底色与 `DetailSpec` 和安卓 `SeriesAdapter` 都不符。**顺带修掉三个既有缺陷**：①全屏返回后 `PlaybackWindowController.restoreToOrigin()` 把 `engine.view` 加回到控制条**之上**，控制条点不动 → `layoutPlayerControls()` 里补 `ensureControlsOnTop()`；②切标签页时引擎不停（只有返回条的 `backTapped` 会停）→ `viewWillDisappear` 改成「有引擎就 `stopPlaybackIfNeeded()`、没有才只 `saveHistory()`」；③下载按钮固定下第一集 → 改为下**当前选中集**。 |
| 2026-09-05 | **「快速搜索」与「倒序」四端一致实现（F9）**。快速搜索＝拿当前片名跨源搜（`SourceService.searchAllStream(keyword:sourceKeys:)`，源白名单沿用搜索页的 `SearchSpec.storedSelection()`，**一个源都没勾时先弹 `SearchSpec.noSourceSelectedMessage` 并 return** —— `searchAllStream` 把空数组当「不过滤」，不拦就变成静默搜全部源），结果里滤掉当前这条（同源 + 同 id，对齐安卓 `DetailActivity.quickSearch`），流式追加、标题实时回显 `DetailSpec.quickSearchCountText`；选中一条就换详情页（macOS 上先把 `parent as? RootViewController` 取出来**再** `stopPlaybackIfNeeded()`，teardown 之后再取 parent 会拿到 nil）。倒序＝`VodInfo.reverse()` 反排所有 flag → `playIndex` 翻成 `(count - 1) - i` → 重建分组条（标签随之倒排成 `48 - 19` 这种，当前分组下标夹回有效范围）→ 按钮标题在「倒序/正序」之间切，对齐安卓 `tvSort`；**倒序不重新起播**，只换网格与高亮（正在播的还是同一集，只是序号变了）。 |
| 2026-09-05 | 静态复核记录（本轮仍无编译环境：VM 里没有 swift/xcodebuild/xcodegen，也不是 git 仓库，只能读码 + 脚本核对）。核过并通过的项：①四个详情文件 + `DetailSpec` 括号/引号配平，无未闭合作用域（脚本先剥注释与字符串再配平）；②每个 `#selector(...)` 都有同名 `@objc func`，且避开了 responder 链上的通用动词（上一轮 `selectAll` 二义的教训）；③`DetailSpec` 声明的成员与四端引用一一对上，无未声明成员；④`VodInfo`/`Movie.Video` 字段名逐个对过（`typeName` 与 `Video.type` 是两个名字，信息栏取 `vodInfo?.typeName ?? video.type`）；⑤`DataStore` 全仓调用点都在 async 上下文里带 `await`（actor）；`ApiConfig` 是 `@MainActor class`，同步取 `getSource(key:)`/`homeSourceBean` 合法；⑥macOS 侧确认 `NSTableView.style` 需 macOS 11+（target 13.0，OK）、单列表格必须 `col.resizingMask = .autoresizingMask` 否则行视图拿不到全宽、`MacDetailChipBar` 定义了新的指定初始化器故只能 `MacDetailChipBar(style:)` 调用；⑦全仓 `.swift`/`.ets` 无 TODO 占位、无冲突标记。**自查中改掉的三个缺陷**：`MacDetailChipBar.setItems` 原来写 `addSubview(b, positioned: .above, relativeTo: underline)`，而 `.pill` 皮肤根本没有 underline（传非兄弟视图是未定义行为）→ 改普通 `addSubview`；快速搜索表格漏设列宽 → 行内容渲染在默认宽度上；`coverImageView` 只有 `autoresizingMask` 没有初始 frame（0×0 缩放不出东西）→ `layoutContent()` 里补一次 `setFrame`。 |
| 2026-09-05 | **基准端（iOS 手机）首页加载 30 秒上限（C8，用户需求「iOS首页加载限时30秒，超时停止」）**，只改 `TVBox/ViewControllers/HomeViewController.swift`。**为什么需要在控制器这一层再罩一道**：`ApiConfig.loadConfigs`（`configLoadTimeout=30`）与 `SourceService.getSort`（`homeLoadTimeout=30`）各自已有**请求级**上限，但一轮首页加载串起「配置 + 分类 + 豆瓣热播」，叠起来能等一两分钟；更要紧的是启动时若配置迟迟不出结果，首页只是在等 `configDidReload` 通知，**压根没有任务在跑** —— 这种「转着圈但没人负责收场」只有看门狗兜得住（这正是用户看到的挂死）。做法：①所有会让首页转圈的入口收拢成单一 `launchHomeLoad(_ kind: HomeLoadKind)`（`.sorts/.configReload/.switchSource/.douban` 四条路径，启动、`configDidReload`、`viewWillAppear` 配置变化、换源、失败页重试、`showError` 重试全走它），顺手把换源的内联逻辑提成 `switchHomeSource(_:)`；②看门狗按**加载态出现**起算而不只按任务启动（`setSwitchOverlay(visible:true)`、`setFailMode(loading:true)`、`launchHomeLoad` 三处 `armHomeTimeout()`），30s 到点执行「停止」：`sourceEpoch += 1` 作废在途结果（沿用全文件既有的 `guard epoch == sourceEpoch`）+ `homeLoadTask?.cancel()`（URLSession 响应取消，连接真断）+ `isLoading = false` + `indicator.stopAnimating()` + 撤遮罩 + 挂「首页加载超时」页（重新加载/取消，重试重新计时）。**三个必须这样写的地方**：`disarmHomeTimeout()` 要 `guard homeLoadTask == nil`——没配置地址时 `$isSwitchingRepo` 的初值回放会立刻撤遮罩，若顺手撤了看门狗就退回挂死；`reloadForConfigChange` 的 catch 要 `guard !Task.isCancelled`——否则看门狗取消引发的「配置加载失败(cancelled)」会盖掉超时页；`homeLoadFinished(seq)` 要 `homeLoadSeq` 守卫——被取消的旧轮恢复执行时不能清掉新一轮的句柄/看门狗。超时收尾还要补 `ApiConfig.shared.configDidLoad = true`（否则下一轮 `loadSorts` 以为配置还在加载而不收 loading）与 `startupLoading = false`（切线路那条路的遮罩由 `isSwitchingRepo` 驱动、不带 `startupLoading` 标记，不清会在失败页底下压一层转圈）。**分类翻页故意不挂看门狗**（滚动到底时突然盖一层全屏超时页很怪）：`loadCategory` 改成请求级 `withTimeout(Self.homeLoadBudget)` 包住 `getCategoryList`，超时抛 `NetworkError.timeout` 走既有 catch 弹「加载失败」。**顺带修掉一个既有真 bug**：`loadCategory` 的两处 `guard epoch == sourceEpoch else { return }` 从不复位 `isLoading`，而 `reloadForConfigChange`/换源都会在途中 bump epoch —— 一旦撞上，分页锁永久卡住、列表再也翻不动页；两处改为 `else { await MainActor.run { isLoading = false }; return }`。`deinit` 一并 cancel 任务与看门狗。**仅手机端**：Mac/tvOS/iPad 各有独立的 `HomeViewController`，已登记为 C8 / M24 / T15 / P10。**本轮无编译环境**（VM 里没有 swift/xcodebuild/xcodegen），只做静态核对：括号配平 205/205、491/491，4 个 `#selector` 均有同名 `@objc func`，`SourceBean`(`Models.swift:346`)/`tvboxLog(_:_:)`/`withTimeout`/`showFailOverlay(message:title:kind:)`/`loadDoubanFallback(epoch:)` 签名逐个对过，`ApiConfig` 是 `@MainActor class` 故同步写 `configDidLoad` 合法；**未新增文件，不需要动 pbxproj**。 |
| 2026-09-05 | 文档同步：§F 表新增 F9（四色按钮行）/F10（选中集只染文字）两行并重写 F1/F2，加「基线注记」说明**详情页基线已由 iOS 老竖版改成安卓横版**、四端共用 `DetailSpec`；§2 勾掉 `M21`（提前到第 1 波做）、`T4`（规则由写死 50 升级为 `DetailSpec.groupSize`）、新增并勾掉 `T14`/`P9`，`T8` 保持未完成但缩小到「只剩内嵌播放器」；§3 的「范围铁律」改成列出**五类已获用户显式授权可改手机端**的例外（P1 崩溃、C7 首页、D6–D10 搜索、F1/F2/F9/F10 详情、真 bug 修复），新增「Mac 详情页手写 frame 模式」四条铁律 + 三个 AppKit 坑（`attributedTitle` 上色、`attributedStringValue` 盖掉 font/lineBreakMode、带截断段落样式的属性串只量出一行），划掉已修的「续播秒数失效」与「`SEARCH_VIEW` 仅 tvOS 生效」，`ensureLoaded` 那条改为「Mac + tvOS 已加保险，手机/iPad 仍缺」。 |
| 2026-09-05 | 文档同步（C8 首页加载上限）：§C 表新增 C8 行（Mac/tvOS/iPad/鸿蒙 全 MISS）；§2 新增 `M24`/`T15`/`P10` 三条待做项（tvOS 那条附注超时页按钮必须可聚焦，别照搬手机的无焦点 `UIButton`；iPad 那条附注它有独立的 `HomeViewController`，要单独搬一份）；§2.3 标题由「全部完成」改为「P1–P9 完成，P10 待做」；§3 的手机端授权例外由**五类扩到六类**（新增第 6 条：首页加载 30 秒上限）。 |
| 2026-09-05 | **修 bug（C8 的一部分，仅手机端 `TVBox/ViewControllers/HomeViewController.swift`）：失败页点「取消」后又自动重新加载**。两条机制：①启动时 `loadSorts` 的 `guard let srcBean` 早退分支只在 `configWasLoaded` 时才 `hideStartupLoading()`，所以全屏「正在加载…」`switchOverlay` 一直压在失败页**底下**，原来的取消只 `hideFailOverlay()` → 立刻露出满屏转圈，看着就是「又加载了」；而且 `homeLoadFinished` 见 `switchOverlay != nil` 会留着看门狗，30 秒后再弹一次「首页加载超时」。②`TVBox/App/AppDelegate.swift` 那条后台 `loadConfigs` 不受首页控制，**成功失败都** `post(.configDidReload)`，首页观察者把它变成新的一轮加载。修法：`failCancelTapped` 改成彻底收场 —— `sourceEpoch += 1`（作废在途结果）+ 取消 `homeLoadTask` + `disarmHomeTimeout()`（必须在 `homeLoadTask = nil` 之后，它有 task==nil 守卫）+ `isLoading = false` + 停小转圈 + `ApiConfig.shared.configDidLoad = true` + `startupLoading = false` + `setSwitchOverlay(visible: false)` + `hideFailOverlay()` + 刷空态；并新增持久标志 `loadCancelledByUser`，置起后 `.configDidReload` 观察者直接忽略。复位有三条路：`launchHomeLoad`（换源/失败页重试）自动清零、`viewWillAppear` 的 guard 里把 `loadCancelledByUser` 追加成一个「或」条件（离开首页再回来算新意图，重来一轮）。**没有**用一次性抑制 + `viewWillDisappear` 清零的写法：那样会误吃设置页发的通知，也会在配置「晚到但成功」时把页面留在旧状态。附带把空态文案分成三档（地址空→「请在设置中配置接口地址」／地址有但 srcBean 空→「配置未加载成功，可换源或进设置重试」／其余→「暂无数据」），取消后不再叫用户去配一个他已经配好的地址。 |
| 2026-09-05 | **播放历史改多列海报网格（I2，用户需求「播放历史改成多列展示」，范围＝手机 + iPad + Mac）**。对齐安卓 `HistoryActivity` —— 它用的就是首页那张 `item_grid` 卡（`V7GridLayoutManager(isBaseOnWidth() ? 5 : 6)`，横屏 5 列），`tvNote` 放播放备注、`tvYear` 槽位放源名，所以三端都**直接复用各自首页的海报卡**，不新造卡片类型：手机/iPad `VodCardCell`（两个 target 各有同名同 API 的一份，共享文件引用它天然各取各的）、Mac `VodCardCollectionViewItem`（"VodCard"）。①`TVBox/ViewControllers/HistoryViewController.swift`（手机 + iPad 共用）由 `UITableView` 单列改 `UICollectionView` 网格，间距/内缩照首页（12/20/(14,14,24,14)、高宽比 1.75）；列数手机固定 5、iPad 走 `PadMetrics.grid(targetWidth: posterTargetWidth, minColumns: 5, maxColumns: 8)` 且写在 `#if TVBOX_PAD` 里（共享文件，手机 target 也要编译它）；`itemSize` 在 `viewDidLayoutSubviews` 里按**实际宽度**算并加 0.5pt 阈值（不加就是「写 itemSize → 触发布局 → 又回到这里」的无限循环；旧收藏/历史那种「懒加载闭包里读一次 `view.bounds`」在首次布局前拿的是初始尺寸，横屏与 iPad 上都会算歪）。②`TVBoxMac/Data/HistoryViewController.swift` 由 `NSTableView` 改 `NSCollectionView`（M22a），**照抄首页那套崩溃安全写法**：`itemSize` 固定 `164×287` 绝不运行时改（改它会在窗口布局回合里反复失效 →「Layout Window pass 超限」崩溃）、列数交给 `autoresizingMask=[.width]` 的「文档宽 = clip 宽」、文档帧宽度容差写、高度靠 `DispatchQueue.main.async` 延后写（`collectionViewContentSize` 不可在布局回合里读+写）；右键菜单用 `NSCollectionView` 子类覆写 `menu(for:)` + `indexPathForItem(at:)` 反查（`NSCollectionView` 没有 `NSTableView` 的 `menuForRows` 代理），空白处右击返回 nil。③**上次播放时间不再占卡片空间**（安卓那张卡也没有），挪进长按/右键菜单的标题行，信息不丢；Mac 那份自带 `MM/dd HH:mm` formatter，因为 `Date.displayString` 住在 TVBoxShared，Mac target 编译不到。④**顺带修掉手机端一个既有 bug**：旧左滑删除只 `items.remove(at:)` 没落盘，退出重进历史全都回来了 —— 现在长按/右键「删除该条」统一走 `DataStore.removeRecord(vodId:sourceKey:)`（tvOS 历史页一直是这么做的）。tvOS 早已是 5 列海报网格 + 底栏删除，无需改动；鸿蒙没有历史页，留在 H2 UI 波。**本轮无编译环境**（VM 无 swift/xcodebuild/xcodegen），静态核对：两文件括号配平（手机 27/65/10、Mac 33/105/9）、`#selector` 与 `@objc func` 一一对上、`PadMetrics.grid` 与 `VodCardCell.configure(_:)` 与 `VodCardCollectionViewItem.configure(_:)` 与 `DataStore.removeRecord` 与 `Movie.Video` 字段逐个对过、无残留 `HistoryCell` 或 `NSTableView` 引用；**未新增文件，不需要动 pbxproj**。 |
| 2026-09-05 | 文档同步（I2 历史网格）：§I 表重写 I1/I2 两行并加「I2 基线注记」（基线由单列列表改成安卓 5 列海报网格，同时清掉两处过期备注 —— Mac 收藏/历史「因 F4/F3 缺失实际永远空」在 M1/M2 完成后已不成立，iPad「继承手机未持久化 bug」也随本轮消失）；§2.1 把 `M22` 拆成已完成的 `M22a`（历史网格 + 右键删除）与仍待做的 `M22b`（收藏网格 + 日志器刷新/复制/分享）；§3 的手机端授权例外由**六类扩到七类**（新增第 7 条：播放历史多列网格 + 落盘单条删除）。 |





