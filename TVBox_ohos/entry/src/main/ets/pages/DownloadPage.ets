import { DownloadHandle, DownloadManager, DownloadProgress, DownloadResult } from '../services/Downloads';
import { MovieVideo, SourceBean } from '../services/Models';
import { SourceService } from '../services/SourceService';
import { ExtractOutcome, FileActions } from '../services/FileActions';
import { DownloadRouteParam } from '../common/RouteParams';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { describeError } from '../services/Http';
import { EmptyState } from '../components/EmptyState';
import { LoadingOverlay } from '../components/LoadingOverlay';

/**
 * 下载页正文，对齐 iOS `DownloadViewController`
 * （`TVBox/ViewControllers/FileViewerControllers.swift:1699-2028`）。
 *
 * 职责链与 iOS 相同：先 `resolveFileURL` 拿直链和请求头，再交给下载管理器落盘到「下载」目录。
 * 文件名沿用条目名（`DownloadManager` 内部会用 `Paths.safeFileName` 清洗），
 * 落盘位置 `filesDir/下载` 正是本地文件源的浏览根 —— 下完就能在目录页里看到，与 iOS 一致。
 *
 * 这是 `services/Downloads.ets` 与 `services/Zip.ets` 的**第一个调用点**（此前全工程零调用），
 * 所以失败路径一律显式回报，不吞异常：下载/解压出问题必须能看见原因。
 */

/** 对齐 iOS 的 `formatBytes`（下载页要显示「已下载 0 B」，所以 0 不能返回空串）。 */
function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '0 B';
  }
  if (bytes < 1024) {
    return `${Math.round(bytes)} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }
  return `${(bytes / 1024 / 1024 / 1024).toFixed(2)} GB`;
}

@Component
struct DownloadPage {
  @Prop source: SourceBean = new SourceBean();
  @Prop video: MovieVideo = new MovieVideo();

  @State private percent: number = 0;
  @State private downloadedBytes: number = 0;
  @State private totalBytes: number = 0;
  @State private speed: number = 0;
  @State private statusText: string = '正在准备下载…';
  @State private errorMessage: string = '';
  @State private finished: boolean = false;
  @State private paused: boolean = false;
  @State private preparing: boolean = true;
  @State private localPath: string = '';
  @State private extracting: boolean = false;

  private handle: DownloadHandle | null = null;
  private onStage: boolean = false;

  aboutToAppear(): void {
    this.onStage = true;
    this.startDownload();
  }

  aboutToDisappear(): void {
    this.onStage = false;
    // 离开页面不取消下载任务：对齐 iOS（pop 时若已完成则保留文件；未完成才由用户显式取消）。
  }

  private feedback(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2200 });
    } catch (_error) {
    }
  }

  private startDownload(): void {
    this.preparing = true;
    this.errorMessage = '';
    SourceService.resolveFileURL(this.source, this.video).then((resolved): void => {
      if (!this.onStage) {
        return;
      }
      DownloadManager.download(this.video.name, resolved.url, resolved.headers,
        (progress: DownloadProgress): void => this.onProgress(progress),
        (result: DownloadResult): void => this.onDone(result)).then((handle: DownloadHandle | null): void => {
          if (!this.onStage) {
            return;
          }
          this.handle = handle;
          this.preparing = handle === null;
          if (handle === null) {
            // download() 已通过 onDone 报过错；这里只保证不再显示「准备中」。
            this.statusText = '下载未能开始';
          }
        }).catch((error: Object): void => {
          if (!this.onStage) {
            return;
          }
          this.failDownload(describeError(error));
        });
    }).catch((error: Object): void => {
      if (!this.onStage) {
        return;
      }
      this.failDownload(describeError(error));
    });
  }

  private onProgress(progress: DownloadProgress): void {
    if (!this.onStage || this.finished) {
      return;
    }
    this.preparing = false;
    this.percent = Math.max(0, Math.min(100, Math.floor(progress.fraction * 100)));
    this.downloadedBytes = progress.downloadedBytes;
    this.totalBytes = progress.totalBytes;
    this.speed = progress.bytesPerSecond;
    this.statusText = `正在下载 ${this.video.name}`;
  }

  private onDone(result: DownloadResult): void {
    if (!this.onStage) {
      return;
    }
    this.preparing = false;
    if (result.error.length > 0) {
      this.failDownload(result.error);
      return;
    }
    this.finished = true;
    this.paused = false;
    this.percent = 100;
    this.speed = 0;
    this.localPath = result.path;
    this.statusText = this.archiveReady() ?
      '下载完成，已保存到「下载」' : '下载完成，已保存到「下载」';
  }

  private failDownload(message: string): void {
    this.preparing = false;
    this.errorMessage = message.length > 0 ? message : '下载失败';
    this.statusText = '下载失败';
  }

  /** 对齐 iOS：只有 .zip/.gz/.gzip 才给「解压」。 */
  private archiveReady(): boolean {
    return FileActions.isExtractable(this.video.name);
  }

  private togglePause(): void {
    const handle: DownloadHandle | null = this.handle;
    if (handle === null || this.finished) {
      return;
    }
    if (this.paused) {
      this.paused = false;
      this.statusText = `正在下载 ${this.video.name}`;
      handle.resume().then((resumed: boolean): void => {
        if (this.onStage && !resumed) {
          this.feedback('继续下载失败');
        }
      }).catch((error: Object): void => {
        if (this.onStage) {
          this.feedback(`继续下载失败：${describeError(error)}`);
        }
      });
      return;
    }
    this.paused = true;
    this.statusText = '已暂停';
    handle.pause().then((ok: boolean): void => {
      if (this.onStage && !ok) {
        // 平台拒绝暂停（例如任务其实已结束）：回到未暂停状态，别显示假的「已暂停」。
        this.paused = false;
        this.feedback('无法暂停，任务可能已结束');
      }
    }).catch((error: Object): void => {
      if (this.onStage) {
        this.paused = false;
        this.feedback(`暂停失败：${describeError(error)}`);
      }
    });
  }

  private cancelDownload(): void {
    const handle: DownloadHandle | null = this.handle;
    if (handle !== null && !this.finished) {
      handle.cancel().catch((_error: Object): void => {});
    }
    RouterModule.pop();
  }

  private redownload(): void {
    this.finished = false;
    this.paused = false;
    this.localPath = '';
    this.percent = 0;
    this.downloadedBytes = 0;
    this.totalBytes = 0;
    this.speed = 0;
    this.handle = null;
    this.startDownload();
  }

  private shareDownload(): void {
    if (this.localPath.length === 0) {
      this.feedback('文件尚未就绪');
      return;
    }
    FileActions.shareLocalFile(this.localPath, this.video.name, (message: string): void => {
      if (this.onStage) {
        this.feedback(message);
      }
    });
  }

  private extractDownload(): void {
    if (this.localPath.length === 0) {
      this.feedback('文件尚未就绪');
      return;
    }
    this.extracting = true;
    this.statusText = '正在解压…';
    FileActions.extractLocalFile(this.localPath).then((outcome: ExtractOutcome): void => {
      if (!this.onStage) {
        return;
      }
      this.extracting = false;
      if (outcome.ok) {
        this.statusText = `已解压到「下载/${this.folderName()}/」`;
        this.feedback('解压完成');
        return;
      }
      this.statusText = '解压失败';
      this.feedback(`解压失败：${outcome.detail}`);
    }).catch((error: Object): void => {
      if (!this.onStage) {
        return;
      }
      this.extracting = false;
      this.statusText = '解压失败';
      this.feedback(`解压失败：${describeError(error)}`);
    });
  }

  private folderName(): string {
    return FileActions.baseName(this.video.name);
  }

  private sizeLine(): string {
    const downloaded: string = `已下载 ${formatBytes(this.downloadedBytes)}`;
    return this.totalBytes > 0 ? `${downloaded} / 共 ${formatBytes(this.totalBytes)}` : downloaded;
  }

  @Builder
  private header() {
    Row({ space: 14 }) {
      Button('返回')
        .fontColor(AppTheme.TEXT)
        .backgroundColor(AppTheme.SURFACE_RAISED)
        .onClick((): void => this.cancelDownload())
      Text('下载文件')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT)
        .maxLines(1)
        .layoutWeight(1)
    }
    .width('100%')
    .height(AppTheme.HEADER_HEIGHT)
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
  }

  @Builder
  private progressCard() {
    Column({ space: 12 }) {
      Text(this.percent === 100 ? '100%' : `${this.percent}%`)
        .fontSize(34)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppTheme.TEXT)
        .width('100%')
        .textAlign(TextAlign.Center)

      Progress({ value: this.percent, total: 100, type: ProgressType.Linear })
        .color(AppTheme.ACCENT)
        .backgroundColor(AppTheme.SURFACE_RAISED)
        .width('100%')

      Text(this.sizeLine())
        .fontSize(12)
        .fontColor(AppTheme.TEXT_MUTED)
        .width('100%')
        .textAlign(TextAlign.Center)

      Text(this.paused ? '速度 --' : `速度 ${formatBytes(this.speed)}/s`)
        .fontSize(12)
        .fontColor(AppTheme.TEXT_MUTED)
        .width('100%')
        .textAlign(TextAlign.Center)

      Text(this.statusText)
        .fontSize(14)
        .fontColor(this.errorMessage.length > 0 ? AppTheme.DANGER : AppTheme.TEXT)
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding(20)
    .backgroundColor(AppTheme.SURFACE)
    .borderRadius(AppTheme.CARD_RADIUS)
  }

  @Builder
  private actions() {
    Row({ space: 12 }) {
      if (!this.finished) {
        Button(this.paused ? '继续' : '暂停')
          .fontColor(AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .enabled(this.handle !== null)
          .layoutWeight(1)
          .onClick((): void => this.togglePause())
        Button('取消')
          .fontColor(AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .layoutWeight(1)
          .onClick((): void => this.cancelDownload())
      } else {
        if (this.archiveReady()) {
          Button(this.extracting ? '解压中…' : '解压')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .enabled(!this.extracting)
            .layoutWeight(1)
            .onClick((): void => this.extractDownload())
        }
        Button('分享')
          .fontColor(AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .layoutWeight(1)
          .onClick((): void => this.shareDownload())
        Button('重新下载')
          .fontColor(AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .layoutWeight(1)
          .onClick((): void => this.redownload())
      }
    }
    .width('100%')
  }

  build() {
    NavDestination() {
      Stack() {
        Column({ space: 16 }) {
          this.header()

          Text(this.video.name)
            .fontSize(15)
            .fontColor(AppTheme.TEXT)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          if (this.errorMessage.length > 0) {
            EmptyState({
              title: '下载失败',
              detail: this.errorMessage,
              showAction: true,
              actionText: '重试',
              onAction: (): void => this.redownload()
            })
            .layoutWeight(1)
          } else {
            this.progressCard()
            this.actions()
            Blank()
          }
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .backgroundColor(AppTheme.BG)

        if (this.preparing) {
          LoadingOverlay({ message: '正在解析下载地址…' })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Component
struct DownloadPageHost {
  @Prop param: Object = new Object();

  build() {
    if (DownloadRouteParam.from(this.param) !== null) {
      DownloadPage({
        source: (DownloadRouteParam.from(this.param) as DownloadRouteParam).source,
        video: (DownloadRouteParam.from(this.param) as DownloadRouteParam).video
      })
    } else {
      NavDestination() {
        EmptyState({ title: '页面参数无效', detail: '无法打开下载页，请返回后重试' })
      }
      .hideTitleBar(true)
      .backgroundColor(AppTheme.BG)
    }
  }
}

@Builder
export function downloadPage(param: Object) {
  DownloadPageHost({ param: param })
}
