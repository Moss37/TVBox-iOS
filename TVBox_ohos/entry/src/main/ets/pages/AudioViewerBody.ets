import { media } from '@kit.MediaKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MovieVideo, SourceBean } from '../services/Models';
import { SourceService } from '../services/SourceService';
import { PlaybackCallbacks, PlaybackController } from '../services/PlaybackController';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { LoadingOverlay } from '../components/LoadingOverlay';

/**
 * 音频播放器正文，对齐 iOS `AudioPlayerViewController`
 * （`TVBox/ViewControllers/FileViewerControllers.swift:78-377`）。
 *
 * 与 iOS 的三处真实差异，都写在这里而不是假装没有：
 *   1. **引擎**：iOS 用 MobileVLCKit（`VLCMediaPlayer`）是因为 AVPlayer 播不了 wma/ogg/opus/ape；
 *      鸿蒙侧无 VLC，只能用系统 AVPlayer，所以那些格式大概率不可播。这与计划里已声明的
 *      「三引擎退化为单引擎」一致，不做假按钮、不改文件名去糊弄。
 *   2. **必须挂一个 XComponent**：`PlaybackController.queuePrepare` 在 `surfaceId` 为空时直接返回
 *      （`PlaybackController.ets:321`），纯音频也一样 —— 拿不到 surface id 就永远停在 initialized。
 *      这里把 XComponent 当作封面底图（iOS 那块占位方块），既满足播放器要求又不浪费版面。
 *   3. **没有后台音频**：`module.json5` 声明了 `backgroundModes: ["audioPlayback"]` 与
 *      `KEEP_BACKGROUND_RUNNING`，但全工程没有任何 `backgroundTaskManager.startBackgroundRunning` 调用，
 *      所以退到后台会停。属 H2-11b，本轮不实现。
 *
 * 封面：iOS 并没有解析音频内嵌封面，只显示一个音符占位（`UIImage(systemName: "music.note")`），
 * 这里照做，不额外去猜。
 */

/** iOS 的 `AudioPlayerViewController.browserUA`：VLC 默认 UA 会被部分 CDN 拒流，故用浏览器 UA。 */
const BROWSER_UA: string = 'Mozilla/5.0 (Linux; Android 10; SM-G960F) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/91.0.4472.120 Mobile Safari/537.36';

@Component
export struct AudioViewerBody {
  @Prop source: SourceBean = new SourceBean();
  @Prop playlist: MovieVideo[] = [];
  @Prop initialIndex: number = 0;

  @State private index: number = 0;
  @State private positionMs: number = 0;
  @State private durationMs: number = 0;
  @State private progress: number = 0;
  @State private playing: boolean = false;
  @State private loading: boolean = true;
  @State private errorMessage: string = '';

  private readonly surfaceController: XComponentController = new XComponentController();
  private readonly playback: PlaybackController = new PlaybackController();
  private onStage: boolean = false;
  private loadEpoch: number = 0;
  private activePlaybackToken: number = -1;
  /** 拖动进度条期间不让播放器回调覆写滑块位置（对齐 iOS 的 `!slider.isTracking`）。 */
  private dragging: boolean = false;

  aboutToAppear(): void {
    this.onStage = true;
    this.index = Math.max(0, Math.min(this.initialIndex, Math.max(0, this.playlist.length - 1)));
    this.configureCallbacks();
    this.loadCurrent();
  }

  aboutToDisappear(): void {
    this.onStage = false;
    this.loadEpoch = this.loadEpoch + 1;
    this.activePlaybackToken = -1;
    this.playback.teardown().catch((_error: Object): void => {});
  }

  private currentItem(): MovieVideo | null {
    if (this.index < 0 || this.index >= this.playlist.length) {
      return null;
    }
    return this.playlist[this.index];
  }

  private configureCallbacks(): void {
    const callbacks: PlaybackCallbacks = new PlaybackCallbacks();
    callbacks.onStateChange = (state: media.AVPlayerState, sourceToken: number): void => {
      if (this.accepts(sourceToken)) {
        this.onPlayerState(state);
      }
    };
    callbacks.onTimeUpdate = (positionMs: number, sourceToken: number): void => {
      if (!this.accepts(sourceToken)) {
        return;
      }
      this.positionMs = Math.max(0, positionMs);
      if (!this.dragging && this.durationMs > 0) {
        this.progress = Math.min(1, this.positionMs / this.durationMs);
      }
    };
    callbacks.onDurationUpdate = (durationMs: number, sourceToken: number): void => {
      if (this.accepts(sourceToken)) {
        this.durationMs = Math.max(0, durationMs);
      }
    };
    callbacks.onError = (error: BusinessError, sourceToken: number): void => {
      if (!this.accepts(sourceToken)) {
        return;
      }
      this.loading = false;
      this.playing = false;
      this.errorMessage = error.message.length > 0 ? error.message : '无法播放该音频';
    };
    this.playback.setCallbacks(callbacks);
  }

  private accepts(sourceToken: number): boolean {
    return this.onStage && sourceToken === this.activePlaybackToken;
  }

  private onPlayerState(state: media.AVPlayerState): void {
    if (!this.onStage) {
      return;
    }
    this.playing = state === 'playing';
    if (state === 'prepared' || state === 'playing') {
      this.loading = false;
      this.errorMessage = '';
    } else if (state === 'paused') {
      this.loading = false;
    } else if (state === 'completed') {
      // 对齐 iOS：一曲放完自动下一曲（列表循环）。
      this.loading = false;
      this.nextTrack();
    } else if (state === 'error') {
      this.loading = false;
      this.playing = false;
      if (this.errorMessage.length === 0) {
        this.errorMessage = '无法播放该音频';
      }
    }
  }

  private loadCurrent(): void {
    const item: MovieVideo | null = this.currentItem();
    if (item === null) {
      this.loading = false;
      this.errorMessage = '音频列表为空';
      return;
    }
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.loading = true;
    this.errorMessage = '';
    this.playing = false;
    this.positionMs = 0;
    this.durationMs = 0;
    this.progress = 0;
    // 换曲即作废旧曲的 token，旧曲的迟到达时间/状态事件不会再打进 UI。
    this.activePlaybackToken = -1;
    this.playback.reset().catch((_error: Object): void => {});

    SourceService.resolveFileURL(this.source, item).then((resolved): void => {
      if (!this.onStage || epoch !== this.loadEpoch) {
        return;
      }
      const headers: Record<string, string> = resolved.headers;
      if (!AudioViewerBody.hasHeader(headers, 'user-agent')) {
        headers['User-Agent'] = BROWSER_UA;
      }
      const load: Promise<number> = this.playback.load(resolved.url, headers, 0);
      const sourceToken: number = this.playback.sourceToken;
      if (!this.onStage || epoch !== this.loadEpoch) {
        return;
      }
      this.activePlaybackToken = sourceToken;
      load.catch((error: Object): void => {
        if (!this.onStage || epoch !== this.loadEpoch) {
          return;
        }
        this.loading = false;
        this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
      });
    }).catch((error: Object): void => {
      if (!this.onStage || epoch !== this.loadEpoch) {
        return;
      }
      this.loading = false;
      this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
    });
  }

  /** 请求头不区分大小写：本地源可能给 `ua`，播放器给的可能是 `User-Agent`。 */
  private static hasHeader(headers: Record<string, string>, lowerName: string): boolean {
    for (const key of Object.keys(headers)) {
      if (key.toLowerCase() === lowerName) {
        return true;
      }
    }
    return false;
  }

  private static formatTime(seconds: number): string {
    if (!Number.isFinite(seconds) || seconds < 0) {
      return '00:00';
    }
    const total: number = Math.floor(seconds);
    const mm: string = Math.floor(total / 60).toString().padStart(2, '0');
    const ss: string = (total % 60).toString().padStart(2, '0');
    return `${mm}:${ss}`;
  }

  private togglePlay(): void {
    this.playback.toggle().catch((error: Object): void => {
      this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
    });
  }

  /** 首尾相接循环，对齐 iOS 的 `(index ± 1 + count) % count`。 */
  private prevTrack(): void {
    if (this.playlist.length === 0) {
      return;
    }
    this.index = (this.index - 1 + this.playlist.length) % this.playlist.length;
    this.loadCurrent();
  }

  private nextTrack(): void {
    if (this.playlist.length === 0) {
      return;
    }
    this.index = (this.index + 1) % this.playlist.length;
    this.loadCurrent();
  }

  @Builder
  private header() {
    Row({ space: 14 }) {
      Button('返回')
        .fontColor(AppTheme.TEXT)
        .backgroundColor(AppTheme.SURFACE_RAISED)
        .onClick((): void => {
          RouterModule.pop();
        })
      Text(this.currentItem() !== null ? (this.currentItem() as MovieVideo).name : '音频播放')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(AppTheme.HEADER_HEIGHT)
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
  }

  /** 封面位：iOS 是一块音符占位方块；这里同时充当播放器必需的 surface。 */
  @Builder
  private artwork() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: 'audio-player-surface',
        type: XComponentType.SURFACE,
        controller: this.surfaceController
      })
        .width('100%')
        .height('100%')
        .onLoad((): void => {
          this.playback.setSurfaceId(this.surfaceController.getXComponentSurfaceId());
        })
      Text('♪')
        .fontSize(56)
        .fontColor(AppTheme.TEXT_MUTED)
        .hitTestBehavior(HitTestMode.None)
    }
    .width(240)
    .aspectRatio(1)
    .constraintSize({ maxWidth: '70%' })
    .borderRadius(16)
    .clip(true)
    .backgroundColor(AppTheme.SURFACE_RAISED)
  }

  build() {
    Column() {
      this.header()

      Stack() {
        Column() {
          this.artwork()

          Text(this.currentItem() !== null ? (this.currentItem() as MovieVideo).name : '')
            .fontSize(19)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.TEXT)
            .maxLines(1)
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ top: 20 })

          Text(`${this.index + 1} / ${this.playlist.length}`)
            .fontSize(13)
            .fontColor(AppTheme.TEXT_MUTED)
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 4 })

          Slider({
            value: this.progress,
            min: 0,
            max: 1,
            step: 0.001,
            style: SliderStyle.OutSet
          })
            .selectedColor(AppTheme.WARM)
            .trackColor('#33FFFFFF')
            .width('100%')
            .enabled(this.durationMs > 0)
            .onChange((value: number, mode: SliderChangeMode): void => {
              if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                // 拖动中：只更新滑块，不 seek —— 每帧 seek 会把播放器打满。
                this.dragging = true;
                this.progress = value;
                return;
              }
              this.dragging = false;
              this.progress = value;
              const target: number = Math.round(value * this.durationMs);
              this.playback.seek(target).catch((_error: Object): void => {});
            })
            .margin({ top: 22 })

          Row() {
            Text(AudioViewerBody.formatTime(this.positionMs / 1000))
              .fontSize(11)
              .fontColor(AppTheme.TEXT_MUTED)
            Blank()
            Text(AudioViewerBody.formatTime(this.durationMs / 1000))
              .fontSize(11)
              .fontColor(AppTheme.TEXT_MUTED)
          }
          .width('100%')

          if (this.errorMessage.length > 0) {
            Text(this.errorMessage)
              .fontSize(13)
              .fontColor(AppTheme.DANGER)
              .textAlign(TextAlign.Center)
              .width('100%')
              .padding({ top: 14 })
          }

          Row({ space: 64 }) {
            Button('上一曲')
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .enabled(this.playlist.length > 1)
              .onClick((): void => this.prevTrack())
            Button(this.playing ? '暂停' : '播放')
              .fontColor(AppTheme.ACCENT_DARK)
              .backgroundColor(AppTheme.ACCENT)
              .enabled(this.errorMessage.length === 0)
              .onClick((): void => this.togglePlay())
            Button('下一曲')
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .enabled(this.playlist.length > 1)
              .onClick((): void => this.nextTrack())
          }
          .justifyContent(FlexAlign.Center)
          .width('100%')
          .padding({ top: 28 })
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .justifyContent(FlexAlign.Center)

        if (this.loading) {
          LoadingOverlay({ message: '正在加载音频…' })
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.BG)
  }
}
