import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { Bootstrap } from '../services/Bootstrap';

const DOMAIN = 0x0000;
const TAG = 'TVBox';

/**
 * 按设备类型设置沉浸式窗口（沿用 migutv_ohos 的踩坑结论）：
 * - phone / tv：横屏 + 全屏沉浸（隐藏系统栏）。tv 不强制旋转。
 * - 2in1(PC)：maximize(ENTER_IMMERSIVE) + setTitleAndDockHoverShown + 全屏。
 *   关键坑：setWindowSystemBarEnable 在 2in1 上自 API12 起是 no-op，PC 全屏必须走 maximize+immersive。
 * - tablet：保留窗口边框，不做沉浸。
 */
export default class EntryAbility extends UIAbility {
  /** 启动编排 Promise：onCreate 起跑，onWindowStageCreate 里等它完成再 loadContent。 */
  private bootReady: Promise<void> | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // TVBox 是深色 UI，锁定深色模式，避免跟随系统浅色导致底色发白。
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'setColorMode failed: %{public}s', JSON.stringify(err));
    }
    // 启动顺序（日志 → Prefs → 收藏/历史 → 网络监听 → configured 标志）全收在 Bootstrap 里，
    // 对齐 iOS AppDelegate。onCreate 是同步签名不能 await，等待放在 onWindowStageCreate。
    this.bootReady = Bootstrap.init(this.context);
  }

  onDestroy(): void {
    Bootstrap.shutdown();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // 必须等预载完再 loadContent：ArkUI 的 build() 是同步的，首帧就要同步读到 api_url / play_type
    // 以及收藏、历史。先 loadContent 的话首页第一帧读到的全是默认值（看起来像「配置丢了」）。
    // init() 幂等且返回同一个 Promise，所以这里再调一次也只是拿回同一个 Promise。
    const ready: Promise<void> = this.bootReady ?? Bootstrap.init(this.context);
    ready.then(() => {
      this.loadEntry(windowStage);
    }).catch((err: Object) => {
      // Bootstrap 内部每一步都已 try/catch，正常到不了这里；真到了也要把页面开起来（宁可全用默认值）。
      hilog.error(DOMAIN, TAG, 'Bootstrap.init failed: %{public}s', JSON.stringify(err));
      this.loadEntry(windowStage);
    });
  }

  private loadEntry(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      this.applyImmersive(windowStage);
    });
  }

  private applyImmersive(windowStage: window.WindowStage): void {
    let win: window.Window;
    try {
      win = windowStage.getMainWindowSync();
      win.setWindowKeepScreenOn(true);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'getMainWindowSync failed: %{public}s', JSON.stringify(e));
      return;
    }
    const dt: string = deviceInfo.deviceType; // phone | tablet | tv | 2in1 | ...

    if (dt === '2in1') {
      try {
        win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE);
        win.setTitleAndDockHoverShown(true, false);
        win.setWindowLayoutFullScreen(true);
      } catch (e) {
        hilog.error(DOMAIN, TAG, '2in1 immersive failed: %{public}s', JSON.stringify(e));
      }
      return;
    }

    if (dt === 'tablet') {
      // 平板保留窗口边框，不做沉浸。
      return;
    }

    // phone / tv
    try {
      if (dt !== 'tv') {
        win.setPreferredOrientation(window.Orientation.LANDSCAPE);
      }
      win.setWindowLayoutFullScreen(true);
      win.setWindowSystemBarEnable([]);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'phone/tv immersive failed: %{public}s', JSON.stringify(e));
    }
  }

  onWindowStageDestroy(): void {}
  onForeground(): void {}
  onBackground(): void {}
}
