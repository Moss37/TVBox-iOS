import { promptAction } from '@kit.ArkUI';
import { ApiConfig, STORAGE_KEY_SWITCHING_REPO } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken } from '../services/AppEvents';
import { HawkConfig, MultiRepoEntry, SourceBean } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { WallpaperBackground } from '../components/WallpaperBackground';
import { SourcePickerDialog } from '../components/SourcePickerDialog';
import { RoutePickerDialog } from '../components/RoutePickerDialog';
import { HomePage } from './HomePage';

/**
 * 影视仓 2.0 常驻应用外壳，对齐 iOS 2.0 `HomeViewController` 顶层容器：
 * - 底层挂载全局 `WallpaperBackground`（动态壁纸 + 暗化蒙层）；
 * - 顶栏：左侧影视仓风格「首页源名 ▾」玻璃态胶囊按钮，右侧 `yyyy年MM月dd日 HH:mm:ss` 实时时钟；
 * - 顶层承载居中白色圆角 `SourcePickerDialog` 与 `RoutePickerDialog`（均自动居中定位当前选中项）。
 */
@Component
export struct AppShell {
  @StorageLink(STORAGE_KEY_SWITCHING_REPO) switchingRepo: boolean = false;
  @State private sources: SourceBean[] = [];
  @State private repos: MultiRepoEntry[] = [];
  @State private currentSourceName: string = 'TVBox';
  @State private currentSourceKey: string = '';
  @State private currentRepoUrl: string = '';
  @State private pickerVisible: boolean = false;
  @State private routePickerVisible: boolean = false;
  @State private clockText: string = '';
  @State private sourceVersion: number = 0;
  private eventToken: EventToken = 0;
  private clockTimer: number = -1;
  private clockEpoch: number = 0;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.reloadSources();
    this.eventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => this.reloadSources());
    this.updateClock();
    this.startClock();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.clockEpoch = this.clockEpoch + 1;
    if (this.clockTimer >= 0) {
      clearTimeout(this.clockTimer);
      this.clockTimer = -1;
    }
    if (this.eventToken !== 0) {
      AppEvents.off(CONFIG_DID_RELOAD, this.eventToken);
      this.eventToken = 0;
    }
  }

  private reloadSources(): void {
    this.sources = ApiConfig.sourceBeanList.filter((source: SourceBean): boolean => source.isSupported);
    this.repos = ApiConfig.multiRepoList.slice();
    this.currentRepoUrl = Prefs.getString(HawkConfig.API_URL).trim();
    const current: SourceBean | null = ApiConfig.homeSourceBean;
    this.currentSourceKey = current === null ? '' : current.key;
    this.currentSourceName = current === null || current.name.length === 0 ? 'TVBox' : current.name;
  }

  private chooseSource(source: SourceBean): void {
    this.pickerVisible = false;
    if (source.key === this.currentSourceKey) {
      return;
    }
    ApiConfig.setHomeSource(source);
    this.reloadSources();
    this.sourceVersion = this.sourceVersion + 1;
  }

  private chooseRepo(repo: MultiRepoEntry): void {
    this.routePickerVisible = false;
    const url: string = repo.url.trim();
    if (url.length === 0) {
      return;
    }
    if (url === this.currentRepoUrl && ApiConfig.sourceBeanList.length > 0) {
      return;
    }
    const started: boolean = ApiConfig.applyRepo(url);
    if (started) {
      this.currentRepoUrl = url;
      this.sourceVersion = this.sourceVersion + 1;
      try {
        promptAction.showToast({ message: `正在切换线路：${repo.name || '默认线路'}` });
      } catch (_e) {
        // ignore
      }
    }
  }

  private openRoutePicker(): void {
    this.repos = ApiConfig.multiRepoList.slice();
    this.currentRepoUrl = Prefs.getString(HawkConfig.API_URL).trim();
    this.routePickerVisible = true;
  }

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private updateClock(): void {
    const now: Date = new Date();
    this.clockText = `${now.getFullYear()}年${this.two(now.getMonth() + 1)}月${this.two(now.getDate())}日  ` +
      `${this.two(now.getHours())}:${this.two(now.getMinutes())}:${this.two(now.getSeconds())}`;
  }

  private startClock(): void {
    const epoch: number = this.clockEpoch + 1;
    this.clockEpoch = epoch;
    const tick = (): void => {
      if (!this.active || epoch !== this.clockEpoch) {
        return;
      }
      this.updateClock();
      this.clockTimer = setTimeout(tick, 1000);
    };
    this.clockTimer = setTimeout(tick, 1000);
  }

  build() {
    Stack() {
      // 底层全局动态壁纸
      WallpaperBackground()

      Column() {
        // 影视仓 2.0 顶栏
        Row({ space: 12 }) {
          Row({ space: 6 }) {
            Text(this.currentSourceName)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 260 })
            Text('▾')
              .fontSize(13)
              .fontColor('#CCFFFFFF')
          }
          .height(36)
          .padding({ left: 14, right: 12 })
          .backgroundColor('#26FFFFFF')
          .borderRadius(18)
          .border({ width: 0.5, color: '#33FFFFFF' })
          .focusable(true)
          .onClick((): void => {
            this.reloadSources();
            this.pickerVisible = true;
          })

          if (this.switchingRepo) {
            Text('线路切换中…')
              .fontSize(12)
              .fontColor('#91CAFF')
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .backgroundColor('#331890FF')
              .borderRadius(12)
          }

          Blank()

          Text(this.clockText)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#E6FFFFFF')
            .textAlign(TextAlign.End)
            .maxLines(1)
        }
        .width('100%')
        .height(54)
        .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })

        HomePage({
          sourceVersion: this.sourceVersion,
          onOpenRoutePicker: (): void => this.openRoutePicker(),
          onOpenSourcePicker: (): void => {
            this.reloadSources();
            this.pickerVisible = true;
          }
        })
          .layoutWeight(1)
      }
      .width('100%')
      .height('100%')

      if (this.pickerVisible) {
        SourcePickerDialog({
          sources: this.sources,
          currentKey: this.currentSourceKey,
          onSelect: (source: SourceBean): void => this.chooseSource(source),
          onDismiss: (): void => {
            this.pickerVisible = false;
          }
        })
      }

      if (this.routePickerVisible) {
        RoutePickerDialog({
          repos: this.repos,
          currentUrl: this.currentRepoUrl,
          onSelect: (repo: MultiRepoEntry): void => this.chooseRepo(repo),
          onManage: (): void => {
            this.routePickerVisible = false;
            RouterModule.push(RouteName.REPO);
          },
          onDismiss: (): void => {
            this.routePickerVisible = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
