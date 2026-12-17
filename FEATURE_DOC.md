# TVBox-iOS 功能实现文档

> 基于 Android 版 [TVBox](https://github.com/o0HalfLife0o/TVBoxOSC) 和 Swift 版 [tvbox-Swift](https://github.com/) 的完整功能清单。  
> 标记说明：✅ 已有（Swift参考实现） | 🔲 待实现 | ❌ 不适用/iOS限制

---

## 一、项目架构

### 1.1 技术栈

| 层级 | Android 版 | Swift 参考版 | iOS 版计划 |
|------|-----------|-------------|-----------|
| UI | Activity/Fragment + XML | SwiftUI | SwiftUI |
| 架构 | MVVM + EventBus | MVVM + Combine | MVVM + Combine |
| 数据库 | Room (SQLite) | SwiftData | SwiftData |
| 网络 | OkHttp3 + OkGo | URLSession | URLSession |
| 配置持久化 | Hawk (SharedPreferences) | UserDefaults | UserDefaults |
| 播放器 | IJK/Exo/System | AVPlayer + VLCKit | AVPlayer + VLCKit |
| 图片加载 | Picasso | CachedAsyncImage (自定义) | CachedAsyncImage |
| 依赖注入 | 手动 | @EnvironmentObject | @EnvironmentObject |
| 最低系统 | Android 4.1 (API 16) | macOS 13 / iOS 16 | iOS 16+ |

### 1.2 模块结构

```
TVBox-iOS/
├── App/
│   └── TVBoxApp.swift              # @main 入口 + AppState
├── Models/
│   ├── Movie.swift                 # 视频列表模型
│   ├── VodInfo.swift               # 视频详情 + 剧集
│   ├── MovieSort.swift             # 分类 + 筛选
│   ├── SourceBean.swift            # 视频源配置
│   ├── LiveModels.swift            # 直播频道/分组/EPG
│   ├── PlayerEngine.swift          # 播放器引擎/解码/缓冲枚举
│   └── AppConfig.swift             # API配置 + JSON兼容类型
├── Services/
│   ├── ApiConfig.swift             # 核心配置管理器
│   ├── SourceService.swift         # 视频源数据服务
│   ├── NetworkManager.swift        # HTTP客户端 (重试/编码)
│   └── NetworkMonitor.swift        # 网络状态监控
├── Persistence/
│   └── CacheStore.swift            # SwiftData CRUD (收藏/历史/缓存)
├── ViewModels/
│   ├── HomeViewModel.swift         # 首页分类+推荐
│   ├── DetailViewModel.swift       # 详情+播放+清晰度
│   ├── LiveViewModel.swift         # 直播频道+EPG
│   ├── SearchViewModel.swift       # 搜索+历史
│   └── SettingsViewModel.swift     # 设置+配置加载
├── Views/
│   ├── ContentView.swift           # 根视图 (首次配置/主Tab)
│   ├── Home/HomeView.swift         # 首页 (分类Tab+视频网格)
│   ├── Home/VodCardView.swift      # 视频卡片组件
│   ├── Detail/DetailView.swift     # 详情页+全屏播放器
│   ├── Detail/EpisodeListView.swift # 剧集分组列表
│   ├── Live/LiveView.swift         # 直播播放页
│   ├── Live/ChannelOverlayView.swift # iOS频道全屏选择
│   ├── Search/SearchView.swift     # 搜索页+历史
│   ├── Favorites/FavoritesView.swift # 收藏页
│   ├── History/HistoryView.swift   # 历史记录页
│   ├── Profile/ProfileView.swift   # 个人中心 (仅iOS)
│   ├── Settings/SettingsView.swift # 设置页
│   ├── Player/PlayerView.swift     # 播放器核心组件
│   ├── Player/VLCPlayerView.swift  # VLC播放器封装
│   ├── Player/PlayerGestureLayer.swift # iOS手势层
│   ├── Common/EmptyStateView.swift # 空状态组件
│   └── DesignSystem.swift          # 主题/颜色/组件 (已合并到Extensions)
├── Utils/
│   ├── Extensions.swift            # 通用扩展+主题+图片缓存+SelectionModal
│   └── HapticManager.swift         # 触觉反馈 (仅iOS)
└── Assets/
    └── AppIcon                     # 应用图标
```

---

## 二、核心功能清单

### 2.1 配置管理

| 功能 | 说明 | 状态 |
|------|------|------|
| 远程JSON配置 | 单一URL加载视频源、直播源、解析器、DoH等全量配置 | ✅ |
| 点播+直播独立地址 | 分别配置vod和live接口地址 | ✅ |
| 多仓库入口 | 自动检测tvboxmulti.json格式，弹出候选仓库选择 | ✅ |
| 配置跳转解析 | 多层跳转/重定向自动追踪 (最多6层) | ✅ |
| GitHub URL规范化 | github.com/blob → raw.githubusercontent.com 自动转换 | ✅ |
| gh-proxy代理URL | 自动解析嵌套的代理地址 | ✅ |
| 配置缓存 | 20秒TTL短时缓存，避免重复请求 | ✅ |
| JSON注释兼容 | 支持Gson风格的 // 行注释和尾部逗号 | ✅ |
| 配置历史 | 最近使用的接口地址 (最多10条) | ✅ |
| API历史自动保存 | 成功加载后自动记录到历史 | ✅ |
| 网络恢复自动重试 | 断网恢复后自动重新加载上次失败的配置 | ✅ |
| 剪贴板读取 | 粘贴按钮一键填入剪贴板URL | ✅ |
| 🔲 TV配置接口识别 | 自动识别HTML页面中的TVBox配置链接 | 🔲 |

### 2.2 视频源管理

| 功能 | 说明 | 状态 |
|------|------|------|
| 多源支持 | XML (type=0)、JSON (type=1)、Remote (type=4) | ✅ |
| JAR/Spider源 | type=3 动态Java插件 — iOS不支持 | ❌ |
| 源列表展示 | 主页顶部下拉菜单切换视频源 | ✅ |
| 源详情展示 | 名称、类型标签、API地址、是否可搜索 | ✅ |
| 源搜索过滤 | 源选择器中按名称/API关键词搜索 | ✅ |
| 首页源持久化 | UserDefaults保存当前选中源key | ✅ |
| 🔲 源收藏/置顶 | 常用源置顶或收藏 | 🔲 |
| 🔲 源分组 | 自定义源分组管理 | 🔲 |

### 2.3 首页

| 功能 | 说明 | 状态 |
|------|------|------|
| 分类标签栏 | 水平滚动分类选择（含固定"推荐"tab） | ✅ |
| 推荐内容 | 首页推荐视频网格 | ✅ |
| 分类视频列表 | 分页加载、下拉刷新、自动加载更多 | ✅ |
| 视频卡片 | 海报+标题+备注+分类标签 | ✅ |
| 海报异步加载 | 自定义请求头(UA/Referer)、内存缓存、缩略图解码 | ✅ |
| 防盗链代理 | img.picbf.com 等域名走weserv.nl代理 | ✅ |
| 分类切换动画 | 选中指示条 + 平滑滚动 | ✅ |
| 🔲 首页数据源切换 | 推荐/豆瓣热榜/历史记录 切换 | 🔲 |
| 🔲 分类筛选弹窗 | 年份、地区、类型的多选筛选 | 🔲 |
| 🔲 视频卡片3D Touch预览 | iOS Context Menu 预览详情 | 🔲 |
| 🔲 首页Widget | iOS 桌面小组件显示最近/推荐 | 🔲 |

### 2.4 视频详情

| 功能 | 说明 | 状态 |
|------|------|------|
| 基本信息展示 | 海报、片名、年份、地区、类型、导演、演员、简介 | ✅ |
| 多线路切换 | 播放线路(flag)的横向选择 | ✅ |
| 剧集列表 | 分组(每50集)+自适应网格 | ✅ |
| 播放按钮 | 从第一集开始播放 | ✅ |
| 收藏/取消收藏 | 一键收藏+状态实时刷新 | ✅ |
| 🔲 快速搜索 | 详情页关联词拆分搜索(类似pullword API) | 🔲 |
| 🔲 豆瓣评分/IMDb | 外部评分数据展示 | 🔲 |
| 🔲 相关推荐 | 基于类型/演员的相似推荐 | 🔲 |
| 🔲 分享功能 | 分享影片链接/信息 | 🔲 |

### 2.5 视频播放 (点播)

| 功能 | 说明 | 状态 |
|------|------|------|
| 双播放器引擎 | 系统AVPlayer + VLCKit (可选) | ✅ |
| 播放/暂停 | 点击切换 + OSD图标反馈 | ✅ |
| 进度条拖拽 | Slider拖拽+实时时间显示 | ✅ |
| 快进/快退 | 跳过按钮 (步长可设5/10/15/30/60秒) | ✅ |
| 倍速播放 | 0.5x / 0.75x / 1.0x / 1.25x / 1.5x / 2.0x | ✅ |
| 下一集 | 播放结束后自动/手动切换 | ✅ |
| 上一集/下一集按钮 | 控制栏导航按钮 | ✅ |
| 全屏播放 | iOS: fullScreenCover; macOS: 原生全屏 | ✅ |
| 全屏关闭按钮 | 全屏下返回内联播放 | ✅ |
| 音量控制 | macOS: Slider+静音按钮; iOS: 系统音量 | ✅ |
| 控制栏自动隐藏 | 3秒无操作渐隐 | ✅ |
| 播放器内核切换 | 点播/直播分别设置 | ✅ |
| 视频解码模式 | 自动/硬解/软解 (VLC用) | ✅ |
| VLC缓冲策略 | 低延迟/均衡/流畅优先 (三档network+live+file缓存) | ✅ |
| HLS清晰度解析 | 自动解析#EXT-X-STREAM-INF生成多清晰度选项 | ✅ |
| 清晰度切换 | 播放中实时切换子流 | ✅ |
| 续播 | 记住播放线路/剧集/进度，详情页恢复 | ✅ |
| 历史自动保存 | 每20秒+页面离开+切剧集时保存 | ✅ |
| 播放器状态观察 | KVO监听timeControlStatus/rate/volume/reasonForWaiting | ✅ |
| 播放失败处理 | KVO+通知监听，显示错误原因 | ✅ |
| iOS手势层 | 左半屏上下滑亮度、右半屏上下滑音量、左右滑进度、双击暂停、双指缩放 | ✅ |
| macOS键盘快捷键 | ←→ 快进退、↑↓ 音量、Space/K 暂停、F 全屏 | ✅ |
| 内联↔全屏播放器复用 | SystemPlayerSessionController/VLCPlayerController跨视图共享 | ✅ |
| 播放器URL编码处理 | 自动百分号编码未编码URL | ✅ |
| AVPlayer HTTP头 | 自定义UA解决CDN拒绝请求 | ✅ |
| 🔲 播放器比例切换 | 16:9 / 4:3 / 填充 / 原始 | 🔲 |
| 🔲 画面缩放模式 | 5级缩放模式切换 | 🔲 |
| 🔲 字幕支持 | 外挂字幕加载 | 🔲 |
| 🔲 音轨切换 | 多音轨选择 | 🔲 |
| 🔲 画中画 (PiP) | iOS Picture-in-Picture | 🔲 |
| 🔲 AirPlay支持 | 无线投屏 | 🔲 |
| 🔲 锁屏播放控制 | Now Playing Info + Remote Command | 🔲 |
| 🔲 播放列表 | 连续播放队列管理 | 🔲 |
| 🔲 定时关闭 | 倒计时自动停止播放 | 🔲 |

### 2.6 搜索

| 功能 | 说明 | 状态 |
|------|------|------|
| 关键词搜索 | 文本输入+键盘提交 | ✅ |
| 多源并发搜索 | withTaskGroup并发查询所有可搜索源 | ✅ |
| 搜索结果过滤 | 本地token匹配过滤无关结果 | ✅ |
| 搜索历史 | UserDefaults持久化 (最多20条) | ✅ |
| 历史复用 | 点击历史标签直接搜索 | ✅ |
| 历史管理 | 清空全部 / 单条删除 | ✅ |
| 历史流式布局 | FlowLayout自适应换行 | ✅ |
| 空结果提示 | "未找到相关内容" | ✅ |
| 🔲 源切换搜索 | 指定单个源搜索 (Android: searchInSource) | 🔲 |
| 🔲 语音搜索 | Siri/听写输入搜索 | 🔲 |
| 🔲 搜索建议 | 输入联想/热词推荐 | 🔲 |
| 🔲 搜索视图切换 | 列表/缩略图模式切换 | 🔲 |

### 2.7 收藏

| 功能 | 说明 | 状态 |
|------|------|------|
| 收藏列表 | SwiftData持久化，按更新时间倒序 | ✅ |
| 收藏添加 | 详情页一键收藏 | ✅ |
| 收藏取消 | 详情页取消 / 列表右键/滑动删除 | ✅ |
| 收藏状态查询 | 详情页加载时刷新收藏图标 | ✅ |
| 收藏去重 | bizKey (sourceKey+vodId) 唯一约束 | ✅ |
| 兼容旧数据 | legacy记录(无bizKey)自动补写业务键 | ✅ |
| 空状态占位 | "暂无收藏" + 引导文案 | ✅ |
| 🔲 收藏排序 | 按名称/时间/源排序 | 🔲 |
| 🔲 收藏导出 | 导出收藏列表为JSON | 🔲 |

### 2.8 播放历史

| 功能 | 说明 | 状态 |
|------|------|------|
| 历史列表 | SwiftData持久化，按播放时间倒序 | ✅ |
| 播放进度显示 | 卡片上显示"第X集 12:34"进度标签 | ✅ |
| 续播状态保存 | VodPlaybackState (flag + episodeIndex + progressSeconds) | ✅ |
| 续播恢复 | 详情页自动定位到上次播放位置继续 | ✅ |
| 单条删除 | 右键/滑动删除 | ✅ |
| 全部清空 | Toolbar清空按钮 | ✅ |
| 历史时间显示 | 相对时间/绝对时间展示 | ✅ |
| 空状态 | "暂无播放记录"引导 | ✅ |
| 🔲 历史数量限制 | 可配置最大记录数 | 🔲 |
| 🔲 历史自动清理 | 超过N天的历史自动删除 | 🔲 |

### 2.9 直播

| 功能 | 说明 | 状态 |
|------|------|------|
| 频道分组 | 分组Tab+频道名称列表 | ✅ |
| 多线路支持 | 每频道多条播放URL | ✅ |
| 线路切换 | 手动切换线路按钮 + 数量标签 | ✅ |
| 播放失败自动切线 | 失败线路去重+自动切换到下一条有效线路 | ✅ |
| 上下频道切换 | 上一个/下一个频道 (分组边界自动跨组) | ✅ |
| VLC直播播放器 | VLCKit低延迟模式 | ✅ |
| 系统播放器直播 | AVPlayer+AVURLAsset+低缓冲配置 | ✅ |
| 播放器内核切换 | 直播专用内核设置 (默认VLC优先) | ✅ |
| 频道信息浮层 | 底部信息卡 (频道名+线路数+切换按钮) | ✅ |
| 频道信息自动隐藏 | 3秒无操作自动隐藏 | ✅ |
| iOS频道全屏选择 | 半屏覆盖层：左侧分组+右侧频道+拖拽关闭 | ✅ |
| macOS频道抽屉 | 左侧390pt滑出抽屉，Cmd+M快捷键 | ✅ |
| 返回按钮 | iOS: 左上角返回首页 | ✅ |
| 空状态 | "暂无直播源，请配置接口"提示 | ✅ |
| M3U格式解析 | #EXTINF + group-title + 流地址 | ✅ |
| TXT格式解析 | 频道名,URL + ,#genre#分组 | ✅ |
| 远程直播源加载 | live配置中url字段拉取外部m3u/txt | ✅ |
| 频道去重合并 | 同名频道URL合并、logo补全 | ✅ |
| 配置变更自动刷新 | ApiConfig.liveChannelGroupList发布订阅 | ✅ |
| 🔲 EPG节目单 | 当前频道正在播出+后续节目 | 🔲 |
| 🔲 EPG日期切换 | 多天EPG数据切换 | 🔲 |
| 🔲 EPG时间线/网格视图 | 横向EPG布局 | 🔲 |
| 🔲 频道台标 | logo字段展示台标图片 | 🔲 |
| 🔲 频道收藏/常用 | 常用频道置顶 | 🔲 |
| 🔲 加密分组 | 密码保护的直播分组 | 🔲 |
| 🔲 直播设置面板 | 画面比例/解码器/超时/时间显示/网速显示/频道反转/跨组导航 | 🔲 |
| 🔲 直播时移 (TimeShift) | 回看已播内容 | 🔲 |
| 🔲 频道搜索 | 按名称过滤频道 | 🔲 |

### 2.10 设置

| 功能 | 说明 | 状态 |
|------|------|------|
| 数据源配置 | 点播接口地址 + 直播接口地址 | ✅ |
| 主页数据源选择 | 所有可用源列表+搜索+类型标签 | ✅ |
| 点播播放器选择 | 系统播放器 / VLC播放器 | ✅ |
| 直播播放器选择 | 系统播放器 / VLC播放器 | ✅ |
| 视频解码模式 | 自动 / 硬解码 / 软解码 | ✅ |
| VLC缓冲策略 | 低延迟 / 均衡 / 流畅优先 | ✅ |
| 快进步长 | 5 / 10 / 15 / 30 / 60 秒 | ✅ |
| 缓存清理 | URLCache + ImageCache + 用量显示 | ✅ |
| 关于信息 | 版本1.0.0 / 站点数 / 解析数 / 直播分组数 | ✅ |
| 暗色主题 | 固定暗色模式 (.preferredColorScheme(.dark)) | ✅ |
| 玻璃拟态设计 | glassCard + 渐变背景 + 发光装饰 | ✅ |
| 🔲 主题切换 | 深色/浅色/自动 | 🔲 |
| 🔲 DNS-over-HTTPS | 从配置加载DoH服务器列表并启用 | 🔲 |
| 🔲 壁纸设置 | 远程下载壁纸+自定义背景 | 🔲 |
| 🔲 搜索视图模式 | 列表/缩略图切换 | 🔲 |
| 🔲 历史记录数量限制 | 可配置最大条数 | 🔲 |
| 🔲 首页推荐样式 | 推荐/豆瓣热榜/历史 切换 | 🔲 |
| 🔲 数据备份/恢复 | 收藏+历史的JSON导出导入 | 🔲 |
| 🔲 iCloud同步 | 跨设备同步收藏和历史 | 🔲 |
| 🔲 播放器比例 | 默认画面比例设置 | 🔲 |
| 🔲 移动网络提醒 | 蜂窝数据下播放确认 | 🔲 |
| 🔲 应用锁 | Face ID / Touch ID 保护 | 🔲 |

### 2.11 个人中心 (iOS)

| 功能 | 说明 | 状态 |
|------|------|------|
| Profile Hub | 头像+版本+收藏/历史/设置入口 | ✅ |
| 🔲 播放统计 | 总观看时长/次数 | 🔲 |
| 🔲 账号系统 | 登录同步 (若将来有后端) | 🔲 |

---

## 三、网络层功能

| 功能 | 说明 | 状态 |
|------|------|------|
| URLSession封装 | 统一超时(15s请求/30s资源)、连接数限制(5) | ✅ |
| 自动重试 | 指数退避(0.5s×2^n + jitter, 最大8s)，最多2次重试 | ✅ |
| HTTP状态码重试 | 408/429/500/502/503/504 自动重试 | ✅ |
| 网络错误重试 | 超时/DNS失败/连接丢失/无网络等自动重试 | ✅ |
| 中文编码兼容 | 优先响应头charset → gb18030/gbk/gb2312 → utf8兜底 | ✅ |
| IANA字符集转换 | CFStringConvertIANACharSetNameToEncoding | ✅ |
| 等待网络连接 | waitsForConnectivity = true | ✅ |
| 取消安全 | Task.checkCancellation() + CancellationError传播 | ✅ |
| 网络状态监控 | NWPathMonitor实时跟踪连接状态+连接类型 | ✅ |
| 网络恢复通知 | PassthroughSubject发布恢复事件 | ✅ |
| 离线提示条 | 顶部红色胶囊条"网络连接已断开" | ✅ |
| 🔲 DNS-over-HTTPS | 加密DNS解析客户端 | 🔲 |
| 🔲 请求日志 | 网络请求调试日志 | 🔲 |
| 🔲 流量统计 | 数据用量监控 | 🔲 |

---

## 四、数据持久化

| 功能 | 说明 | 状态 |
|------|------|------|
| 收藏 (VodCollect) | SwiftData @Model: bizKey/vodId/vodName/vodPic/sourceKey/updateTime | ✅ |
| 历史 (VodRecord) | SwiftData @Model: bizKey/vodId/vodName/vodPic/sourceKey/playNote/dataJson/updateTime | ✅ |
| 通用缓存 (CacheItem) | SwiftData @Model: key/value/updateTime (unique key) | ✅ |
| 业务唯一键 | sourceKey::vodId 格式化 (trim后拼接) | ✅ |
| 旧数据兼容 | bizKey为空的legacy记录自动回填 | ✅ |
| 重复记录清理 | 同bizKey只保留最新一条 | ✅ |
| 续播状态JSON | VodPlaybackState Codable 编解码 | ✅ |
| UserDefaults | 配置地址/播放器选择/搜索历史/API历史/播放设置 | ✅ |
| 图片内存缓存 | NSCache (120张/40MB) | ✅ |
| 图片磁盘缓存 | URLCache (12MB内存/120MB磁盘) | ✅ |
| 网络缓存 | URLCache (默认配置) | ✅ |
| 🔲 数据库迁移 | Schema版本升级策略 | 🔲 |
| 🔲 数据备份/恢复 | 全量JSON导出+导入验证 | 🔲 |
| 🔲 iCloud同步 | NSPersistentCloudKitContainer | 🔲 |

---

## 五、播放器详细对比

### 5.1 播放器引擎

| 引擎 | Android | Swift参考 | iOS版计划 |
|------|---------|-----------|----------|
| 系统播放器 | MediaPlayer (0) | AVPlayer (0) | AVPlayer (0) |
| IJK Player | 软解/硬解 (1) | — | — |
| ExoPlayer | (2) | — | — |
| VLCKit | — | VLCKitSPM (10) | VLCKit (10) |
| MXPlayer | 外部调用 (10) | — | — |
| ReexPlayer | 外部调用 (11) | — | — |

### 5.2 播放器配置

| 配置项 | Android | Swift参考 | iOS版计划 |
|--------|---------|-----------|----------|
| 播放器选择 | 点播/直播统一 | 点播/直播分别 | ✅ 点播/直播分别 |
| 渲染器 | TextureView/SurfaceView | — | ❌ iOS无需 |
| 画面比例 | 5种 (默认/16:9/4:3/填充/原始/裁剪) | — | 🔲 |
| 解码模式 | IJK硬解/软解 | 自动/硬解/软解 (VLC) | ✅ VLC用 |
| 倍速播放 | IJK支持 | 0.5x-2.0x (6档) | ✅ |
| 进度保存 | CacheManager (MD5 URL) | VodRecord.dataJson | ✅ |

---

## 六、UI/UX设计

### 6.1 已有设计系统

| 元素 | 规范 |
|------|------|
| 主色调 | 深色渐变: #1a1a2e → #16213e → #0f3460 |
| 强调色 | 橙红渐变: orange → red |
| 卡片圆角 | 16px (普通) / 20px (玻璃拟态) |
| 背景 | 固定暗色模式 (.dark) |
| 半透明材质 | .ultraThinMaterial (iOS) / NSVisualEffectView (macOS) |
| 字体 | 系统字体, 动态字号 |
| 触觉反馈 | UIImpactFeedbackGenerator (light/medium) + UISelectionFeedbackGenerator |

### 6.2 iOS特有设计考量

| 项目 | 说明 | 状态 |
|------|------|------|
| 首页TabBar | 首页/直播/搜索/个人中心 4个Tab | ✅ |
| 导航风格 | NavigationStack + inline标题 | ✅ |
| 安全区域 | .ignoresSafeArea() 播放器全屏 | ✅ |
| 横竖屏 | 当前仅竖屏；播放器应支持自动横屏 | 🔲 |
| 🔲 横屏播放 | 播放时强制横屏，退出恢复竖屏 | 🔲 |
| 🔲 iPad适配 | UISplitViewController / NavigationSplitView | 🔲 |
| 🔲 Apple TV (tvOS) | Siri Remote焦点导航 | 🔲 |
| 🔲 灵动岛 | Dynamic Island直播信息 | 🔲 |
| 🔲 StandBy模式 | 横屏待机显示时钟 | 🔲 |

---

## 七、iOS特有功能 (Android无)

| 功能 | 说明 | 状态 |
|------|------|------|
| 🔲 Siri Shortcuts | "播放CCTV1"、"搜索XXX" 语音指令 | 🔲 |
| 🔲 App Intents | iOS 18+ Assistant Schema集成 | 🔲 |
| 🔲 桌面Widget | 最近播放/收藏/直播入口小组件 | 🔲 |
| 🔲 锁屏Widget | Live Activities 显示当前播放 | 🔲 |
| 🔲 画中画 (PiP) | AVPictureInPictureController | 🔲 |
| 🔲 AirPlay 2 | 无线音频/视频投屏 | 🔲 |
| 🔲 SharePlay | FaceTime同步观影 | 🔲 |
| 🔲 CarPlay | 车载音频播放 | 🔲 |
| 🔲 Apple Watch | 手表端播放控制 | 🔲 |
| 🔲 iCloud同步 | CloudKit跨设备数据同步 | 🔲 |
| 🔲 隐私标签 | App Store隐私营养标签 | 🔲 |
| 🔲 Face ID/Touch ID | 应用锁 | 🔲 |

---

## 八、不适用/iOS限制的功能

| Android功能 | iOS限制 | 替代方案 |
|-------------|---------|---------|
| JAR/Spider (DexClassLoader) | iOS禁止动态代码加载 | JavaScriptCore引擎运行JS爬虫 |
| 多个外部播放器 | iOS沙盒限制 | 仅AVPlayer+VLCKit |
| NanoHTTPD内嵌服务器 | iOS后台限制 | 可以用但后台会被挂起 |
| WebView URL嗅探 | WKWebView限制 | 需自行实现JS注入 |
| XWalk/Crosswalk | 仅Android | WKWebView替代 |
| Thunder协议 | 仅Android | 不支持BT/磁力 |
| 文件管理 | iOS无全局文件系统 | 仅沙盒内Documents |
| 后台服务 | iOS后台严格限制 | BGTaskScheduler |

---

## 九、开发优先级建议

### Phase 1 — 核心必备 (MVP)
1. ✅ 配置管理 (远程JSON加载)
2. ✅ 首页视频浏览 (分类+推荐+分页)
3. ✅ 视频详情 (信息+线路+剧集)
4. ✅ 视频播放 (AVPlayer + VLCKit)
5. ✅ 搜索 (多源+历史)
6. ✅ 直播 (播放+频道切换)
7. ✅ 收藏/历史 (SwiftData)
8. ✅ 设置 (接口配置+播放器选择)

### Phase 2 — 完善体验
9. 🔲 分类筛选 (年份/地区/类型)
10. 🔲 EPG节目单 (远程获取+网格展示)
11. 🔲 首页数据源切换 (推荐/热榜/历史)
12. 🔲 快速搜索 (详情页关联搜索)
13. 🔲 画中画 (PiP)
14. 🔲 播放器比例切换
15. 🔲 HLS清晰度切换
16. 🔲 设备横屏自动旋转
17. 🔲 直播频道台标
18. 🔲 DNS-over-HTTPS

### Phase 3 — iOS特性
19. 🔲 Siri Shortcuts + App Intents
20. 🔲 Widget (桌面+锁屏)
21. 🔲 iCloud同步
22. 🔲 AirPlay
23. 🔲 Face ID应用锁
24. 🔲 iPad分屏适配
25. 🔲 CarPlay
26. 🔲 tvOS适配 (Apple TV)

### Phase 4 — 高级功能
27. 🔲 JS爬虫引擎 (JavaScriptCore替代JAR)
28. 🔲 网页URL嗅探 (WKWebView+JS注入)
29. 🔲 字幕下载/外挂
30. 🔲 多音轨切换
31. 🔲 SharePlay同步观影
32. 🔲 直播EPG时间线视图
33. 🔲 数据备份/恢复
34. 🔲 壁纸自定义
