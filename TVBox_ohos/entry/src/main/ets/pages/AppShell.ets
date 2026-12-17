import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken } from '../services/AppEvents';
import { SourceBean } from '../services/Models';
import { AppTheme } from '../common/Theme';
import { SourcePickerDialog } from '../components/SourcePickerDialog';
import { HomePage } from './HomePage';

/** 常驻应用外壳：源选择、时钟和一级导航不会随首页内容重载而重建。 */
@Component
export struct AppShell {
  @State private sources: SourceBean[] = [];
  @State private currentSourceName: string = 'TVBox';
  @State private currentSourceKey: string = '';
  @State private pickerVisible: boolean = false;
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

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private updateClock(): void {
    const now: Date = new Date();
    this.clockText = `${now.getFullYear()}年${this.two(now.getMonth() + 1)}月${this.two(now.getDate())}日  ` +
      `${this.two(now.getHours())}:${this.two(now.getMinutes())}`;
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
      Column() {
        Row({ space: 12 }) {
          Button(`${this.currentSourceName}  ▾`)
            .height(40)
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .fontSize(15)
            .onClick((): void => {
              this.pickerVisible = true;
            })

          Blank()

          Text(this.clockText)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.TEXT_MUTED)
            .textAlign(TextAlign.End)
            .maxLines(1)
        }
        .width('100%')
        .height(AppTheme.HEADER_HEIGHT)
        .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
        .backgroundColor(AppTheme.SURFACE)

        HomePage({ sourceVersion: this.sourceVersion })
          .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.BG)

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
    }
    .width('100%')
    .height('100%')
  }
}
