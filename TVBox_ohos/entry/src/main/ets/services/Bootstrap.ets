/**
 * services/Bootstrap.ets — 启动编排，对齐 iOS `TVBox/App/AppDelegate.swift` 的
 * `application(_:didFinishLaunchingWithOptions:)`（H1 服务层）。
 *
 * iOS 那边的启动顺序是：
 *   LogManager.setup() → lifecycle 日志 → window 深色 → 读 `api_url`
 *   → 有值走 showMain()（并起一个 detached Task 后台加载配置，成败都 post .configDidReload）
 *   → 无值走 showInitialConfig()
 *
 * 鸿蒙侧多了一层「必须先 await 完持久层才能 loadContent」的约束（ArkUI 的 build() 是同步的，
 * 首帧就要同步读到 api_url / 收藏 / 历史），所以把顺序收进这一个文件，EntryAbility 只调
 * `Bootstrap.init(context)` 一次，等它 resolve 再 loadContent：
 *
 *   1. LogManager.init()   —— 同步，放最前，后面每一步的日志才有地方落
 *   1.5 Paths.init()      —— 同步，把沙箱目录挂上（下载/本地源/缓存都靠它）
 *   2. await Prefs.init()  —— 之后所有 Prefs.getXxx 都是同步真值
 *   3. await DataStore.init() —— 之后 allCollects/allRecords/getPlaybackState 都是同步真值
 *   4. NetworkMonitor.start() —— 不 await（内部自己异步探测），iOS 侧这个类根本没启动过
 *   5. 写一份 configured 标志到 AppStorage，首页 @StorageLink 决定进主界面还是首启配置页
 *   6. startConfigLoad() —— **不 await** 的 ApiConfig.loadConfigs，成败都发 CONFIG_DID_RELOAD
 *
 * 第 6 步刻意不进 init() 的 Promise：iOS 的配置加载是 detached Task，首页先出来再收 loading。
 * 一旦 await 它，冷启动就会白屏到配置拉完（弱网下能有 30s）。
 */

import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { LogManager } from './Log';
import { Prefs } from './Preferences';
import { Paths } from './Paths';
import { DataStore } from './DataStore';
import { NetworkMonitor } from './NetworkMonitor';
import { HawkConfig } from './Models';
import { ApiConfig } from './ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD } from './AppEvents';
import { WallpaperService } from './WallpaperService';
import { describeError } from './Http';

/**
 * AppStorage 键：是否已配置点播接口。
 * 仅表示配置状态；应用无论是否配置都直接进入首页，与 Android 端保持一致。
 */
export const STORAGE_KEY_CONFIGURED: string = 'appConfigured';

class BootstrapImpl {
  private promise: Promise<void> | null = null;
  private finished: boolean = false;

  /** 是否已完成启动编排（同步查询，供 UI 兜底判断）。 */
  get ready(): boolean {
    return this.finished;
  }

  /** 幂等：重复调用拿回同一个 Promise（EntryAbility 的 onCreate 与 onWindowStageCreate 各调一次）。 */
  init(context: common.UIAbilityContext): Promise<void> {
    if (this.promise !== null) {
      return this.promise;
    }
    this.promise = this.run(context);
    return this.promise;
  }

  /** 关闭时的清理，对应 EntryAbility.onDestroy。日志的待落盘行由自身定时器负责，这里不强冲。 */
  shutdown(): void {
    LogManager.lifecycle('Bootstrap', 'shutdown');
    NetworkMonitor.stop();
  }

  /** 点播接口是否已配置，对齐 iOS 对 `api_url` 的非空判断。 */
  isConfigured(): boolean {
    return Prefs.getString(HawkConfig.API_URL).length > 0;
  }

  /**
   * 直播配置地址：没单独配就回落点播地址，对齐 iOS
   * `let live = defaults.string(forKey: "live_api_url") ?? vod`。
   * 注意 iOS 用的是 `??`（只挡 nil，空串会照传），这里额外挡了空串 —— 空串传给加载器只会白跑一趟。
   */
  liveApiUrl(): string {
    const live: string = Prefs.getString(HawkConfig.LIVE_API_URL);
    return live.length > 0 ? live : Prefs.getString(HawkConfig.API_URL);
  }

  /**
   * 刷新 AppStorage 中的配置状态，供依赖配置状态的组件同步观察。
   * 本方法只同步标志位；首启表单走 `ApiConfig.applyInitialConfig`，换仓页走 `applyRepo`。
   */
  refreshConfigured(): void {
    const configured: boolean = this.isConfigured();
    try {
      AppStorage.setOrCreate(STORAGE_KEY_CONFIGURED, configured);
    } catch (err) {
      // AppStorage 只在 UI 线程可用；拿不到不该影响调用方。
    }
  }

  private async run(context: common.UIAbilityContext): Promise<void> {
    // 1. 日志最先：init 内部只用 hilog 兜底，失败也只是不落盘。
    LogManager.init(context);
    LogManager.lifecycle('Bootstrap', 'init');

    // 1.5 沙箱路径：同步且不会失败，放在两个持久层之前，下载/本地源/缓存随时可用。
    Paths.init(context);

    // 2/3. 两个持久层。各自 doInit 内部已 try/catch，这里再兜一层，任何一个坏了也要把界面开起来。
    try {
      await Prefs.init(context);
    } catch (err) {
      LogManager.logError(`Prefs 初始化失败（将全部使用默认值）: ${err}`);
    }
    try {
      await DataStore.init(context);
    } catch (err) {
      LogManager.logError(`本地数据初始化失败（收藏/历史本次将为空）: ${err}`);
    }

    // 4. 网络监听：iOS 侧 NetworkMonitor.shared 全工程 0 引用（等于没启动），鸿蒙侧真正启动。
    try {
      NetworkMonitor.start();
    } catch (err) {
      LogManager.logError(`网络监听启动失败: ${err}`);
    }

    // 5. 首帧路由所需的标志与壁纸版本号。
    this.refreshConfigured();
    WallpaperService.syncStorage();

    this.finished = true;
    this.banner();

    // 6. 配置加载：故意放在 finished/banner 之后且**不 await**，init() 的 Promise 立刻 resolve，
    //    EntryAbility 那边马上 loadContent，首页自己收 CONFIG_DID_RELOAD。
    this.startConfigLoad();
  }

  /**
   * 对齐 iOS AppDelegate 的 `Task.detached { try? await ApiConfig.shared.loadConfigs(...) ; post(.configDidReload) }`：
   * 成败都要把 configDidLoad 置真并发事件，否则首页的启动 loading 永远收不掉。
   * 未配置时也置真 —— 那种情况根本不会去加载，UI 走首启配置页。
   */
  private startConfigLoad(): void {
    const standaloneLive: string = Prefs.getString(HawkConfig.LIVE_API_URL).trim();
    if (!this.isConfigured()) {
      LogManager.logInfo('未配置点播接口，跳过点播配置加载');
      ApiConfig.configDidLoad = true;
      if (standaloneLive.length > 0) {
        LogManager.logInfo(`检测到已配置独立直播地址，启动加载: ${standaloneLive}`);
        ApiConfig.applyLiveUrl(standaloneLive);
      }
      return;
    }
    const url: string = Prefs.getString(HawkConfig.API_URL);
    this.runConfigLoad(url).catch((err: Object): void => {
      // runConfigLoad 内部已全包 try/catch，这里只是兜住编程错误。
      LogManager.logError(`启动配置加载异常: ${describeError(err)}`);
    });
  }

  private async runConfigLoad(url: string): Promise<void> {
    const start: number = Date.now();
    const loading: Promise<void> = ApiConfig.loadConfigs(url);
    const operationId: number = ApiConfig.configLoadOperationId;
    try {
      await loading;
      LogManager.logInfo(`启动配置加载完成 (${Date.now() - start}ms): ` +
        `${ApiConfig.sourceBeanList.length} 个源`);
    } catch (err) {
      LogManager.logError(`启动配置加载失败/已被取代 (${Date.now() - start}ms): ${describeError(err as Object)}`);
    }
    // 若用户已在启动请求期间发起换仓，旧启动结果不能更新完成状态或广播。
    if (!ApiConfig.isCurrentConfigLoad(operationId)) {
      return;
    }
    ApiConfig.configDidLoad = true;
    WallpaperService.ensureInitialWallpaper();
    AppEvents.post(CONFIG_DID_RELOAD);
  }

  private banner(): void {
    const configured: boolean = this.isConfigured();
    LogManager.logInfo(`设备: ${deviceInfo.deviceType} · ${deviceInfo.brand} ${deviceInfo.productModel} · ` +
      `OS ${deviceInfo.osFullName} · API ${deviceInfo.sdkApiVersion}`);
    LogManager.logInfo(`点播配置: ${configured ? Prefs.getString(HawkConfig.API_URL) : '未配置（进首启引导）'}`);
    if (configured) {
      LogManager.logInfo(`直播配置: ${this.liveApiUrl()}`);
    }
    LogManager.logInfo(`网络: ${NetworkMonitor.isConnected ? '在线' : '离线'} · ${NetworkMonitor.connectionType}`);
    LogManager.logInfo(`日志目录: ${LogManager.logsDir()}`);
  }
}

/** 全局单例。EntryAbility 只认这一个入口：`await Bootstrap.init(this.context)`。 */
export const Bootstrap: BootstrapImpl = new BootstrapImpl();
