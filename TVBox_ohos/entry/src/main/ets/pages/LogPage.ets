import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileUri } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { LogManager } from '../services/Log';
import { Paths } from '../services/Paths';

@Component
struct LogPage {
  @State private text: string = '';
  @State private loading: boolean = false;
  private readonly scroller: Scroller = new Scroller();
  private refreshEpoch: number = 0;

  aboutToAppear(): void {
    this.refresh(true);
  }

  private refresh(scrollToLatest: boolean): void {
    const epoch: number = this.refreshEpoch + 1;
    this.refreshEpoch = epoch;
    this.loading = true;
    LogManager.exportText().then((value: string): void => {
      if (epoch !== this.refreshEpoch) {
        return;
      }
      this.text = value;
      this.loading = false;
      if (scrollToLatest) {
        setTimeout((): void => this.scroller.scrollEdge(Edge.Bottom), 0);
      }
    }).catch((error: Object): void => {
      if (epoch !== this.refreshEpoch) {
        return;
      }
      this.loading = false;
      this.feedback(`刷新失败：${this.errorMessage(error)}`);
    });
  }

  private copyLogs(): void {
    this.loadForAction().then((value: string): void => {
      if (value.length === 0) {
        this.feedback('暂无可复制的日志');
        return;
      }
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        this.feedback('日志已复制');
      }).catch((error: Object): void => {
        this.feedback(`复制失败：${this.errorMessage(error)}`);
      });
    }).catch((error: Object): void => {
      this.feedback(`复制失败：${this.errorMessage(error)}`);
    });
  }

  private shareLogs(): void {
    this.loadForAction().then((value: string): void => {
      if (value.length === 0) {
        this.feedback('暂无可分享的日志');
        return;
      }
      const context: common.UIAbilityContext | null = Paths.context;
      if (context === null) {
        this.feedback('分享服务尚未就绪');
        return;
      }
      const path: string = LogManager.latestLogFile();
      if (path.length === 0) {
        this.feedback('日志文件尚未就绪');
        return;
      }
      let uri: string;
      try {
        uri = fileUri.getUriFromPath(path);
      } catch (error) {
        this.feedback(`分享失败：${this.errorMessage(error as Object)}`);
        return;
      }
      const record: systemShare.SharedRecord = {
        utd: 'general.file',
        uri: uri,
        title: 'TVBox 运行日志',
        label: 'FILE'
      };
      const controller: systemShare.ShareController =
        new systemShare.ShareController(new systemShare.SharedData(record));
      const options: systemShare.ShareControllerOptions = {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      };
      controller.show(context, options).catch((error: Object): void => {
        this.feedback(`分享失败：${this.errorMessage(error)}`);
      });
    }).catch((error: Object): void => {
      this.feedback(`分享失败：${this.errorMessage(error)}`);
    });
  }

  private async loadForAction(): Promise<string> {
    const value: string = await LogManager.exportText();
    this.text = value;
    return value;
  }

  private feedback(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2200 });
    } catch (_error) {
    }
  }

  private errorMessage(error: Object): string {
    return error instanceof Error && error.message.length > 0 ? error.message : `${error}`;
  }

  build() {
    NavDestination() {
      Column({ space: 14 }) {
        Row({ space: 10 }) {
          Button('返回')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              RouterModule.pop();
            })
          Column({ space: 3 }) {
            Text('运行日志')
              .fontSize(25)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
            Text(this.loading ? '正在读取…' : `${this.text.length} 个字符 · 已定位到最新内容`)
              .fontSize(12)
              .fontColor(AppTheme.TEXT_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('刷新')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .enabled(!this.loading)
            .onClick((): void => this.refresh(true))
          Button('复制')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.copyLogs())
          Button('分享')
            .fontColor('#FFFFFF')
            .backgroundColor(AppTheme.WARM)
            .onClick((): void => this.shareLogs())
        }
        .width('100%')

        Scroll(this.scroller) {
          Text(this.text.length > 0 ? this.text : '暂无日志')
            .fontSize(12)
            .fontFamily('monospace')
            .fontColor(this.text.length > 0 ? AppTheme.TEXT : AppTheme.TEXT_MUTED)
            .lineHeight(18)
            .width('100%')
            .textAlign(TextAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .padding(14)
        .backgroundColor(AppTheme.SURFACE)
        .border({ width: 1, color: AppTheme.LINE })
        .borderRadius(AppTheme.CARD_RADIUS)
        .scrollBar(BarState.Auto)
      }
      .width('100%')
      .height('100%')
      .padding(AppTheme.PAGE_PADDING)
      .backgroundColor(AppTheme.BG)
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Builder
export function logPage(_param: Object) {
  LogPage()
}
