import { promptAction } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { media } from '@kit.MediaKit';
import { ApiConfig } from '../services/ApiConfig';
import { DanmakuItem, DanmakuService } from '../services/DanmakuService';
import { DataStore, VodPlaybackState } from '../services/DataStore';
import { describeError } from '../services/Http';
import { Episode, HawkConfig, MovieVideo, SourceBean, VodInfo } from '../services/Models';
import { PlaybackCallbacks, PlaybackController } from '../services/PlaybackController';
import { Prefs } from '../services/Preferences';
import { PlayQualityOption, PlayResult, SourceService } from '../services/SourceService';
import { PlayerRouteParam } from '../common/RouteParams';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { DanmakuOverlay } from '../components/DanmakuOverlay';

const PERIODIC_SAVE_MS: number = 10000;
const AUTO_HIDE_MS: number = 5000;
const SPEED_OPTIONS: number[] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
const SCALE_LABELS: string[] = ['默认', '铺满', '16:9', '4:3'];

/**
 * 影视仓 2.0 沉浸式全屏点播播放器，完全对齐 iOS 2.0 `VodPlayerViewController.swift`：
 * - 无缝承接详情页小窗已解析流、多画质、弹幕与进度（零重复请求）；
 * - 顶部渐变栏：返回、剧名/集名、真实分辨率、实时系统时钟；
 * - 弹幕渲染覆盖层（支持字号/速度/透明度/区域实时调节与持久化）；
 * - 底部两行影视仓控条：进度滑杆 + 上/下集、刷新、重播、选集浮层、倍速、画面比例、弹幕开关、弹幕设置、片头/片尾跳过、退出全屏 + 多画质行；
 * - 播放卡顿自动展示缓冲 Loading。
 */
@Component
struct PlayerPage {
  @Prop route: PlayerRouteParam = new PlayerRouteParam(new MovieVideo(), '', new Episode('', ''), 0);

  @State private episodes: Episode[] = [];
  @State private currentIndex: number = 0;
  @State private currentTimeMs: number = 0;
  @State private durationMs: number = 0;
  @State private playing: boolean = false;
  @State private loading: boolean = true;
  @State private buffering: boolean = false;
  @State private completed: boolean = false;
  @State private errorMessage: string = '';
  @State private statusText: string = '正在加载播放…';

  @State private controlsVisible: boolean = true;
  @State private clockText: string = '';
  @State private resolutionText: string = '';
  @State private speedIndex: number = 2; // 1.0x
  @State private scaleModeIndex: number = 0; // 0=默认FIT, 1=铺满CROP, 2=16:9, 3=4:3
  @State private qualities: PlayQualityOption[] = [];
  @State private selectedQualityIndex: number = 0;

  @State private danmakuEnabled: boolean = true;
  @State private danmakuItems: DanmakuItem[] = [];
  @State private danmakuSettingsVer: number = 0;
  @State private danmakuPanelVisible: boolean = false;
  @State private episodeDrawerVisible: boolean = false;
  @State private skipPanelVisible: boolean = false;

  @State private introSkipSec: number = 0;
  @State private outroSkipSec: number = 0;
  @State private draggingSlider: boolean = false;
  @State private sliderPreviewMs: number = 0;

  private readonly surfaceController: XComponentController = new XComponentController();
  private readonly playback: PlaybackController = new PlaybackController();
  private source: SourceBean | null = null;
  private activeHeaders: Record<string, string> = {};
  private activeUrl: string = '';
  private active: boolean = false;
  private loadEpoch: number = 0;
  private activeToken: number = -1;
  private lastPersistAt: number = 0;
  private hideTimer: number = -1;
  private clockTimer: number = -1;
  private introSkippedForCurrent: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.danmakuEnabled = DanmakuService.enabled;
    this.scaleModeIndex = Math.max(0, Math.min(3, Prefs.getInt(HawkConfig.PLAY_SCALE, 0)));
    this.loadSkipPrefs();
    this.updateClock();
    this.startClock();
    this.configureCallbacks();
    this.bootstrapInitialPlayback();
    this.scheduleHideControls();
  }

  aboutToDisappear(): void {
    this.persistProgress();
    this.active = false;
    this.loadEpoch = this.loadEpoch + 1;
    this.activeToken = -1;
    this.clearHideTimer();
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.playback.teardown().catch((): void => {});
  }

  private skipPrefKey(suffix: string): string {
    return `skip_${this.route.video.sourceKey}_${this.route.video.id}_${suffix}`;
  }

  private loadSkipPrefs(): void {
    this.introSkipSec = Prefs.getInt(this.skipPrefKey('intro'), 0);
    this.outroSkipSec = Prefs.getInt(this.skipPrefKey('outro'), 0);
  }

  private updateClock(): void {
    const d: Date = new Date();
    const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
    const mm: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
    const ss: string = d.getSeconds() < 10 ? `0${d.getSeconds()}` : `${d.getSeconds()}`;
    this.clockText = `${hh}:${mm}:${ss}`;
  }

  private startClock(): void {
    this.clockTimer = setInterval((): void => {
      if (this.active) {
        this.updateClock();
      }
    }, 1000);
  }

  private clearHideTimer(): void {
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
      this.hideTimer = -1;
    }
  }

  private scheduleHideControls(): void {
    this.clearHideTimer();
    this.hideTimer = setTimeout((): void => {
      if (this.active && this.playing && !this.draggingSlider &&
        !this.episodeDrawerVisible && !this.danmakuPanelVisible && !this.skipPanelVisible) {
        this.controlsVisible = false;
      }
    }, AUTO_HIDE_MS);
  }

  private toggleControls(): void {
    if (this.episodeDrawerVisible || this.danmakuPanelVisible || this.skipPanelVisible) {
      this.episodeDrawerVisible = false;
      this.danmakuPanelVisible = false;
      this.skipPanelVisible = false;
      return;
    }
    this.controlsVisible = !this.controlsVisible;
    if (this.controlsVisible) {
      this.scheduleHideControls();
    } else {
      this.clearHideTimer();
    }
  }

  private configureCallbacks(): void {
    const cb: PlaybackCallbacks = new PlaybackCallbacks();
    cb.onStateChange = (state: media.AVPlayerState, token: number): void => {
      if (!this.active || token !== this.activeToken) {
        return;
      }
      if (state === 'playing') {
        this.loading = false;
        this.buffering = false;
        this.playing = true;
        this.completed = false;
        this.errorMessage = '';
        this.applyScaleMode();
        this.playback.setSpeed(SPEED_OPTIONS[this.speedIndex]);
        this.scheduleHideControls();
      } else if (state === 'paused') {
        this.playing = false;
      } else if (state === 'completed') {
        this.playing = false;
        this.completed = true;
        this.persistProgress();
        if (this.currentIndex + 1 < this.episodes.length) {
          this.switchEpisode(this.currentIndex + 1);
        }
      }
    };
    cb.onTimeUpdate = (positionMs: number, token: number): void => {
      if (!this.active || token !== this.activeToken) {
        return;
      }
      if (!this.draggingSlider) {
        this.currentTimeMs = Math.max(0, positionMs);
      }
      // 自动跳过片头
      if (!this.introSkippedForCurrent && this.introSkipSec > 0 && positionMs > 500 &&
        positionMs < this.introSkipSec * 1000 - 1500) {
        this.introSkippedForCurrent = true;
        this.playback.seek(this.introSkipSec * 1000).catch((): void => {});
        this.toast(`已跳过片头 ${this.formatTime(this.introSkipSec * 1000)}`);
      }
      // 自动跳过片尾连播
      if (this.outroSkipSec > 0 && this.durationMs > 30000 &&
        this.durationMs - positionMs <= this.outroSkipSec * 1000 &&
        this.currentIndex + 1 < this.episodes.length) {
        this.switchEpisode(this.currentIndex + 1);
        return;
      }
      const now: number = Date.now();
      if (now - this.lastPersistAt >= PERIODIC_SAVE_MS) {
        this.lastPersistAt = now;
        this.persistProgress();
      }
    };
    cb.onDurationUpdate = (durationMs: number, token: number): void => {
      if (this.active && token === this.activeToken) {
        this.durationMs = Math.max(0, durationMs);
      }
    };
    cb.onVideoSizeChange = (width: number, height: number, token: number): void => {
      if (this.active && token === this.activeToken && width > 0 && height > 0) {
        this.resolutionText = `${width}×${height}`;
      }
    };
    cb.onBufferingChange = (isBuffering: boolean, token: number): void => {
      if (this.active && token === this.activeToken) {
        this.buffering = isBuffering;
      }
    };
    cb.onError = (err: BusinessError, token: number): void => {
      if (!this.active || token !== this.activeToken) {
        return;
      }
      this.loading = false;
      this.buffering = false;
      this.playing = false;
      this.errorMessage = err.message || '播放器发生错误';
    };
    this.playback.setCallbacks(cb);
  }

  private resolveSource(): SourceBean | null {
    const key: string = this.route.video.sourceKey;
    if (key === 'push_agent') {
      return null;
    }
    return key.length === 0 ? ApiConfig.homeSourceBean : ApiConfig.getSource(key);
  }

  private bootstrapInitialPlayback(): void {
    this.source = this.resolveSource();
    if (this.route.episodes.length > 0) {
      this.episodes = this.route.episodes.slice();
      this.currentIndex = Math.max(0, Math.min(this.route.episodeIndex, this.episodes.length - 1));
    } else {
      this.episodes = [this.route.episode];
      this.currentIndex = 0;
      this.fetchFullEpisodesInBackground();
    }

    // 若详情页已解析出直链，直接无缝接力播放，不再重复解析
    if (this.route.preResolvedUrl.trim().length > 0) {
      this.qualities = this.route.qualities.slice();
      this.selectedQualityIndex = 0;
      this.activeUrl = this.route.preResolvedUrl;
      this.activeHeaders = this.route.preResolvedHeaders;
      this.introSkippedForCurrent = this.route.resumeMs > 3000;
      this.loadDanmaku(this.route.danmakuUrl);
      this.startNativePlayback(this.activeUrl, this.activeHeaders, this.route.resumeMs);
      return;
    }

    this.resolveAndPlayCurrent(this.route.resumeMs);
  }

  private fetchFullEpisodesInBackground(): void {
    const src: SourceBean | null = this.source;
    if (src === null) {
      return;
    }
    SourceService.getDetail(src, this.route.video.id).then((info: VodInfo | null): void => {
      if (!this.active || info === null) {
        return;
      }
      const list: Episode[] | undefined = info.playUrlMap.get(this.route.flag);
      if (list !== undefined && list.length > 0) {
        this.episodes = list.slice();
        this.currentIndex = Math.max(0, Math.min(this.route.episodeIndex, this.episodes.length - 1));
      }
    }).catch((): void => {});
  }

  private resolveAndPlayCurrent(resumeMs: number = 0): void {
    const ep: Episode | null = this.currentEpisode();
    if (ep === null) {
      this.loading = false;
      this.errorMessage = '无可播放剧集';
      return;
    }
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.loading = true;
    this.buffering = false;
    this.completed = false;
    this.errorMessage = '';
    this.statusText = `正在解析「${ep.name}」…`;
    this.qualities = [];
    this.selectedQualityIndex = 0;
    this.danmakuItems = [];
    this.introSkippedForCurrent = resumeMs > 3000;

    if (this.route.video.sourceKey === 'push_agent' || this.source === null) {
      this.activeUrl = ep.url;
      this.activeHeaders = {};
      this.startNativePlayback(ep.url, {}, resumeMs);
      return;
    }

    SourceService.resolvePlay(this.source, this.route.flag, ep.url).then((res: PlayResult): void => {
      if (!this.active || epoch !== this.loadEpoch) {
        return;
      }
      this.qualities = res.qualities;
      this.selectedQualityIndex = 0;
      this.activeUrl = res.url;
      this.activeHeaders = res.headers;
      this.loadDanmaku(res.danmakuUrl);
      if (res.url.trim().length === 0) {
        this.loading = false;
        this.errorMessage = '未解析到播放地址';
        return;
      }
      this.startNativePlayback(res.url, res.headers, resumeMs);
    }).catch((err: Object): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.loading = false;
        this.errorMessage = `解析失败：${describeError(err)}`;
      }
    });
  }

  private startNativePlayback(url: string, headers: Record<string, string>, resumeMs: number): void {
    this.loading = true;
    this.errorMessage = '';
    this.statusText = '正在缓冲视频流…';
    this.playback.load(url, headers, resumeMs).then((token: number): void => {
      if (this.active) {
        this.activeToken = token;
      }
    }).catch((err: Object): void => {
      if (this.active) {
        this.loading = false;
        this.errorMessage = describeError(err);
      }
    });
  }

  private loadDanmaku(url: string): void {
    this.danmakuItems = [];
    if (url.trim().length === 0) {
      return;
    }
    DanmakuService.fetchDanmaku(url).then((list: DanmakuItem[]): void => {
      if (this.active) {
        this.danmakuItems = list;
      }
    }).catch((): void => {});
  }

  private currentEpisode(): Episode | null {
    if (this.currentIndex < 0 || this.currentIndex >= this.episodes.length) {
      return null;
    }
    return this.episodes[this.currentIndex];
  }

  private switchEpisode(index: number): void {
    if (index < 0 || index >= this.episodes.length) {
      return;
    }
    this.persistProgress();
    this.currentIndex = index;
    this.currentTimeMs = 0;
    this.durationMs = 0;
    this.episodeDrawerVisible = false;
    this.resolveAndPlayCurrent(0);
  }

  private switchQuality(index: number): void {
    if (index < 0 || index >= this.qualities.length || index === this.selectedQualityIndex) {
      return;
    }
    this.selectedQualityIndex = index;
    this.activeUrl = this.qualities[index].url;
    this.startNativePlayback(this.activeUrl, this.activeHeaders, this.currentTimeMs);
    this.toast(`已切换清晰度：${this.qualities[index].label}`);
  }

  private cycleSpeed(): void {
    this.speedIndex = (this.speedIndex + 1) % SPEED_OPTIONS.length;
    const rate: number = SPEED_OPTIONS[this.speedIndex];
    this.playback.setSpeed(rate);
    this.toast(`倍速 ${rate}x`);
    this.scheduleHideControls();
  }

  private cycleScaleMode(): void {
    this.scaleModeIndex = (this.scaleModeIndex + 1) % SCALE_LABELS.length;
    Prefs.setInt(HawkConfig.PLAY_SCALE, this.scaleModeIndex);
    this.applyScaleMode();
    this.toast(`画面比例：${SCALE_LABELS[this.scaleModeIndex]}`);
    this.scheduleHideControls();
  }

  private applyScaleMode(): void {
    const mode: media.VideoScaleType = this.scaleModeIndex === 1
      ? media.VideoScaleType.VIDEO_SCALE_TYPE_FIT_CROP
      : media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
    this.playback.setVideoScaleType(mode);
  }

  private toggleDanmaku(): void {
    this.danmakuEnabled = !this.danmakuEnabled;
    DanmakuService.enabled = this.danmakuEnabled;
    this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
    this.toast(this.danmakuEnabled ? '弹幕已开启' : '弹幕已关闭');
    this.scheduleHideControls();
  }

  private seekByStep(direction: number): void {
    const stepSec: number = Math.max(5, Prefs.getInt(HawkConfig.PLAY_TIME_STEP, 15));
    const target: number = Math.max(0, Math.min(this.durationMs || Number.MAX_SAFE_INTEGER,
      this.currentTimeMs + direction * stepSec * 1000));
    this.currentTimeMs = target;
    this.playback.seek(target).catch((): void => {});
    this.scheduleHideControls();
  }

  private persistProgress(): void {
    const ep: Episode | null = this.currentEpisode();
    if (ep === null || this.currentTimeMs < 1000) {
      return;
    }
    const state: VodPlaybackState = new VodPlaybackState(
      this.route.flag,
      this.currentIndex,
      this.currentTimeMs / 1000
    );
    DataStore.addRecord(this.route.video, ep.name, state);
  }

  private formatTime(ms: number): string {
    const totalSec: number = Math.max(0, Math.floor(ms / 1000));
    const h: number = Math.floor(totalSec / 3600);
    const m: number = Math.floor((totalSec % 3600) / 60);
    const s: number = totalSec % 60;
    const mm: string = m < 10 ? `0${m}` : `${m}`;
    const ss: string = s < 10 ? `0${s}` : `${s}`;
    return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  private toast(msg: string): void {
    try {
      promptAction.showToast({ message: msg });
    } catch (_e) {
      // ignore
    }
  }

  @Builder
  private pillBtn(label: string, active: boolean, onTap: () => void) {
    Button(label)
      .height(32)
      .fontSize(12)
      .fontWeight(active ? FontWeight.Bold : FontWeight.Medium)
      .fontColor('#FFFFFF')
      .backgroundColor(active ? '#1890FF' : '#33FFFFFF')
      .borderRadius(16)
      .padding({ left: 12, right: 12 })
      .focusable(true)
      .onClick((): void => onTap())
  }

  @Builder
  private episodeDrawer() {
    Stack({ alignContent: Alignment.End }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick((): void => {
          this.episodeDrawerVisible = false;
        })

      Column({ space: 12 }) {
        Row() {
          Text(`选集（共 ${this.episodes.length} 集）`)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .layoutWeight(1)
          Button('关闭')
            .height(28)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor('#33FFFFFF')
            .borderRadius(14)
            .onClick((): void => {
              this.episodeDrawerVisible = false;
            })
        }
        .width('100%')

        Grid() {
          ForEach(this.episodes, (ep: Episode, idx: number) => {
            GridItem() {
              Row() {
                Text(ep.name)
                  .fontSize(12)
                  .fontColor('#FFFFFF')
                  .maxLines(1)
                  .textOverflow({ overflow: ep.name.length > 8 ? TextOverflow.MARQUEE : TextOverflow.Ellipsis })
                  .textAlign(TextAlign.Center)
                  .width('100%')
              }
              .width('100%')
              .height(36)
              .padding({ left: 6, right: 6 })
              .backgroundColor(idx === this.currentIndex ? '#1890FF' : '#26FFFFFF')
              .borderRadius(8)
              .onClick((): void => this.switchEpisode(idx))
            }
          }, (ep: Episode, idx: number): string => `${idx}_${ep.name}`)
        }
        .columnsTemplate('1fr 1fr 1fr')
        .columnsGap(8)
        .rowsGap(8)
        .layoutWeight(1)
      }
      .width('42%')
      .constraintSize({ minWidth: 280, maxWidth: 420 })
      .height('100%')
      .padding(18)
      .backgroundColor('#EB141820')
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private danmakuSettingsDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick((): void => {
          this.danmakuPanelVisible = false;
        })

      Column({ space: 14 }) {
        Row() {
          Text(this.danmakuItems.length > 0 ? `弹幕设置（已加载 ${this.danmakuItems.length} 条）` : '弹幕设置')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .layoutWeight(1)
          Button('完成')
            .height(30)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor('#1890FF')
            .borderRadius(15)
            .onClick((): void => {
              this.danmakuPanelVisible = false;
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          Text('字号').fontSize(13).fontColor('#CBD2DF').width(54)
          this.pillBtn('14px', DanmakuService.fontSize === 14, () => {
            DanmakuService.fontSize = 14;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('18px', DanmakuService.fontSize === 18, () => {
            DanmakuService.fontSize = 18;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('22px', DanmakuService.fontSize === 22, () => {
            DanmakuService.fontSize = 22;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('26px', DanmakuService.fontSize === 26, () => {
            DanmakuService.fontSize = 26;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
        }.width('100%')

        Row({ space: 8 }) {
          Text('速度').fontSize(13).fontColor('#CBD2DF').width(54)
          this.pillBtn('0.7x', Math.abs(DanmakuService.speed - 0.7) < 0.08, () => {
            DanmakuService.speed = 0.7;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('1.0x', Math.abs(DanmakuService.speed - 1.0) < 0.08, () => {
            DanmakuService.speed = 1.0;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('1.3x', Math.abs(DanmakuService.speed - 1.3) < 0.08, () => {
            DanmakuService.speed = 1.3;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('1.6x', Math.abs(DanmakuService.speed - 1.6) < 0.08, () => {
            DanmakuService.speed = 1.6;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
        }.width('100%')

        Row({ space: 8 }) {
          Text('透明度').fontSize(13).fontColor('#CBD2DF').width(54)
          this.pillBtn('40%', Math.abs(DanmakuService.alpha - 0.4) < 0.08, () => {
            DanmakuService.alpha = 0.4;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('65%', Math.abs(DanmakuService.alpha - 0.65) < 0.08, () => {
            DanmakuService.alpha = 0.65;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('85%', Math.abs(DanmakuService.alpha - 0.85) < 0.08, () => {
            DanmakuService.alpha = 0.85;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('100%', Math.abs(DanmakuService.alpha - 1.0) < 0.08, () => {
            DanmakuService.alpha = 1.0;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
        }.width('100%')

        Row({ space: 8 }) {
          Text('区域').fontSize(13).fontColor('#CBD2DF').width(54)
          this.pillBtn('1/4屏', Math.abs(DanmakuService.areaRatio - 0.25) < 0.05, () => {
            DanmakuService.areaRatio = 0.25;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('半屏', Math.abs(DanmakuService.areaRatio - 0.5) < 0.05, () => {
            DanmakuService.areaRatio = 0.5;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('3/4屏', Math.abs(DanmakuService.areaRatio - 0.75) < 0.05, () => {
            DanmakuService.areaRatio = 0.75;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
          this.pillBtn('全屏', Math.abs(DanmakuService.areaRatio - 1.0) < 0.05, () => {
            DanmakuService.areaRatio = 1.0;
            this.danmakuSettingsVer = this.danmakuSettingsVer + 1;
          })
        }.width('100%')
      }
      .width('56%')
      .constraintSize({ minWidth: 360, maxWidth: 520 })
      .padding(20)
      .backgroundColor('#F0181C24')
      .borderRadius(16)
      .border({ width: 1, color: '#33FFFFFF' })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private skipSettingsDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick((): void => {
          this.skipPanelVisible = false;
        })

      Column({ space: 14 }) {
        Text('片头 / 片尾自动跳过')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')

        Text(`当前片头跳过：${this.formatTime(this.introSkipSec * 1000)}   ·   当前片尾跳过：${this.formatTime(this.outroSkipSec * 1000)}`)
          .fontSize(12)
          .fontColor('#B8C0D0')

        Row({ space: 10 }) {
          Button('设当前为片头')
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor('#1890FF')
            .borderRadius(10)
            .onClick((): void => {
              this.introSkipSec = Math.floor(this.currentTimeMs / 1000);
              Prefs.setInt(this.skipPrefKey('intro'), this.introSkipSec);
              this.toast(`片头跳过已设为 ${this.formatTime(this.introSkipSec * 1000)}`);
            })

          Button('设剩余为片尾')
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor('#722ED1')
            .borderRadius(10)
            .onClick((): void => {
              const remain: number = Math.max(0, Math.floor((this.durationMs - this.currentTimeMs) / 1000));
              this.outroSkipSec = remain;
              Prefs.setInt(this.skipPrefKey('outro'), this.outroSkipSec);
              this.toast(`片尾跳过已设为最后 ${this.formatTime(this.outroSkipSec * 1000)}`);
            })
        }
        .width('100%')

        Row({ space: 10 }) {
          Button('清除跳过')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .fontColor('#FFCCC7')
            .backgroundColor('#44D93025')
            .borderRadius(10)
            .onClick((): void => {
              this.introSkipSec = 0;
              this.outroSkipSec = 0;
              Prefs.setInt(this.skipPrefKey('intro'), 0);
              Prefs.setInt(this.skipPrefKey('outro'), 0);
              this.toast('已清除片头片尾设置');
            })

          Button('关闭')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor('#33FFFFFF')
            .borderRadius(10)
            .onClick((): void => {
              this.skipPanelVisible = false;
            })
        }
        .width('100%')
      }
      .width('50%')
      .constraintSize({ minWidth: 340, maxWidth: 460 })
      .padding(20)
      .backgroundColor('#F0181C24')
      .borderRadius(16)
      .border({ width: 1, color: '#33FFFFFF' })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Center }) {
        // 1. 全屏视频画布
        XComponent({
          id: 'vod_fullscreen_xcomponent',
          type: XComponentType.SURFACE,
          controller: this.surfaceController
        })
          .width('100%')
          .height('100%')
          .onLoad((): void => {
            this.playback.setSurfaceId(this.surfaceController.getXComponentSurfaceId());
          })
          .onClick((): void => this.toggleControls())

        // 2. 弹幕覆盖层
        DanmakuOverlay({
          items: this.danmakuItems,
          currentTimeSec: this.currentTimeMs / 1000,
          durationSec: this.durationMs / 1000,
          danmakuEnabled: this.danmakuEnabled,
          playing: this.playing,
          playbackRate: SPEED_OPTIONS[this.speedIndex] ?? 1.0,
          settingsVersion: this.danmakuSettingsVer
        })

        // 3. 中央缓冲 / 错误 / 暂停浮层
        if (this.loading || this.buffering) {
          Column({ space: 10 }) {
            LoadingProgress()
              .width(42)
              .height(42)
              .color('#FFFFFF')
            Text(this.loading ? this.statusText : '正在缓冲…')
              .fontSize(13)
              .fontColor('#E6FFFFFF')
          }
          .padding({ left: 20, right: 20, top: 14, bottom: 14 })
          .backgroundColor('#AA000000')
          .borderRadius(12)
        } else if (this.errorMessage.length > 0) {
          Column({ space: 10 }) {
            Text('播放失败')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FF7875')
            Text(this.errorMessage)
              .fontSize(12)
              .fontColor('#D9D9D9')
              .maxLines(3)
              .textAlign(TextAlign.Center)
            Button('重试播放')
              .height(36)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .backgroundColor('#1890FF')
              .borderRadius(18)
              .padding({ left: 20, right: 20 })
              .onClick((): void => this.resolveAndPlayCurrent(this.currentTimeMs))
          }
          .padding(20)
          .backgroundColor('#CC141820')
          .borderRadius(14)
        } else if (!this.playing && !this.completed && !this.controlsVisible) {
          Row({ space: 8 }) {
            Text('⏸ 已暂停')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text(`${this.formatTime(this.currentTimeMs)} / ${this.formatTime(this.durationMs)}`)
              .fontSize(13)
              .fontColor('#91CAFF')
          }
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .backgroundColor('#AA000000')
          .borderRadius(20)
          .onClick((): void => {
            this.playback.toggle().catch((): void => {});
          })
        }

        // 4. 影视仓 2.0 顶部 + 底部两行沉浸控条
        if (this.controlsVisible) {
          Column() {
            // 顶部信息栏
            Row({ space: 10 }) {
              Button('‹ 返回')
                .height(32)
                .fontSize(13)
                .fontColor('#FFFFFF')
                .backgroundColor('#33FFFFFF')
                .borderRadius(16)
                .padding({ left: 12, right: 12 })
                .onClick((): void => {
                  this.persistProgress();
                  RouterModule.pop();
                })

              Text(`${this.route.video.name}${this.currentEpisode() !== null ? ' · ' + (this.currentEpisode() as Episode).name : ''}`)
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)

              if (this.resolutionText.length > 0) {
                Text(this.resolutionText)
                  .fontSize(11)
                  .fontColor('#91CAFF')
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .backgroundColor('#441890FF')
                  .borderRadius(10)
              }

              Text(this.clockText)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#E6FFFFFF')
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 14, bottom: 16 })
            .linearGradient({
              angle: 180,
              colors: [['#CC000000', 0.0], ['#00000000', 1.0]]
            })

            Blank()
              .onClick((): void => this.toggleControls())

            // 底部控制面板
            Column({ space: 8 }) {
              // 进度滑杆行
              Row({ space: 10 }) {
                Text(this.formatTime(this.draggingSlider ? this.sliderPreviewMs : this.currentTimeMs))
                  .fontSize(12)
                  .fontColor('#FFFFFF')
                  .width(56)

                Slider({
                  value: this.durationMs > 0
                    ? (this.draggingSlider ? this.sliderPreviewMs : this.currentTimeMs)
                    : 0,
                  min: 0,
                  max: Math.max(1000, this.durationMs),
                  step: 1000
                })
                  .layoutWeight(1)
                  .trackColor('#4DFFFFFF')
                  .selectedColor('#1890FF')
                  .blockColor('#FFFFFF')
                  .onChange((value: number, mode: SliderChangeMode): void => {
                    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
                      this.draggingSlider = true;
                      this.sliderPreviewMs = value;
                      this.clearHideTimer();
                    } else {
                      this.draggingSlider = false;
                      this.currentTimeMs = value;
                      this.playback.seek(value).catch((): void => {});
                      this.scheduleHideControls();
                    }
                  })

                Text(this.formatTime(this.durationMs))
                  .fontSize(12)
                  .fontColor('#CBD2DF')
                  .width(56)
                  .textAlign(TextAlign.End)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              // 功能按钮行
              List({ space: 8 }) {
                ListItem() {
                  this.pillBtn(this.playing ? '⏸ 暂停' : '▶ 播放', true, () => {
                    this.playback.toggle().catch(() => {});
                    this.scheduleHideControls();
                  })
                }
                ListItem() {
                  this.pillBtn('⏪ 快退', false, () => this.seekByStep(-1))
                }
                ListItem() {
                  this.pillBtn('⏩ 快进', false, () => this.seekByStep(1))
                }
                if (this.currentIndex > 0) {
                  ListItem() {
                    this.pillBtn('上一集', false, () => this.switchEpisode(this.currentIndex - 1))
                  }
                }
                if (this.currentIndex + 1 < this.episodes.length) {
                  ListItem() {
                    this.pillBtn('下一集', false, () => this.switchEpisode(this.currentIndex + 1))
                  }
                }
                ListItem() {
                  this.pillBtn('刷新', false, () => this.resolveAndPlayCurrent(this.currentTimeMs))
                }
                ListItem() {
                  this.pillBtn('重播', false, () => {
                    this.currentTimeMs = 0;
                    this.playback.seek(0).catch(() => {});
                    this.playback.play().catch(() => {});
                  })
                }
                if (this.episodes.length > 1) {
                  ListItem() {
                    this.pillBtn(`选集 (${this.episodes.length})`, false, () => {
                      this.clearHideTimer();
                      this.episodeDrawerVisible = true;
                    })
                  }
                }
                ListItem() {
                  this.pillBtn(`倍速 ${SPEED_OPTIONS[this.speedIndex]}x`, this.speedIndex !== 2,
                    () => this.cycleSpeed())
                }
                ListItem() {
                  this.pillBtn(`画面 ${SCALE_LABELS[this.scaleModeIndex]}`, this.scaleModeIndex !== 0,
                    () => this.cycleScaleMode())
                }
                ListItem() {
                  this.pillBtn(this.danmakuEnabled ? '弹幕 开' : '弹幕 关', this.danmakuEnabled,
                    () => this.toggleDanmaku())
                }
                ListItem() {
                  this.pillBtn('弹幕设置', false, () => {
                    this.clearHideTimer();
                    this.danmakuPanelVisible = true;
                  })
                }
                ListItem() {
                  this.pillBtn('片头/片尾', this.introSkipSec > 0 || this.outroSkipSec > 0, () => {
                    this.clearHideTimer();
                    this.skipPanelVisible = true;
                  })
                }
                ListItem() {
                  this.pillBtn('退出全屏', false, () => {
                    this.persistProgress();
                    RouterModule.pop();
                  })
                }
              }
              .listDirection(Axis.Horizontal)
              .width('100%')
              .height(34)
              .scrollBar(BarState.Off)

              // 多画质行（若有）
              if (this.qualities.length > 1) {
                List({ space: 8 }) {
                  ForEach(this.qualities, (q: PlayQualityOption, qIdx: number) => {
                    ListItem() {
                      this.pillBtn(q.label, qIdx === this.selectedQualityIndex, () => this.switchQuality(qIdx))
                    }
                  }, (q: PlayQualityOption, qIdx: number): string => `${qIdx}_${q.label}`)
                }
                .listDirection(Axis.Horizontal)
                .width('100%')
                .height(34)
                .scrollBar(BarState.Off)
              }
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 16, bottom: 16 })
            .linearGradient({
              angle: 180,
              colors: [['#00000000', 0.0], ['#DD000000', 1.0]]
            })
          }
          .width('100%')
          .height('100%')
        }

        if (this.episodeDrawerVisible) {
          this.episodeDrawer()
        }

        if (this.danmakuPanelVisible) {
          this.danmakuSettingsDialog()
        }

        if (this.skipPanelVisible) {
          this.skipSettingsDialog()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
    }
    .hideTitleBar(true)
    .backgroundColor('#000000')
  }
}

@Component
struct PlayerPageHost {
  @Prop param: Object = new Object();

  private routeParam(): PlayerRouteParam | null {
    return PlayerRouteParam.from(this.param);
  }

  build() {
    if (this.routeParam() !== null) {
      PlayerPage({ route: this.routeParam() as PlayerRouteParam })
    } else {
      NavDestination() {
        Column({ space: 12 }) {
          Text('播放参数无效')
            .fontSize(18)
            .fontColor('#FFFFFF')
          Button('返回')
            .fontColor('#FFFFFF')
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => {
              RouterModule.pop();
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#000000')
      }
      .hideTitleBar(true)
      .backgroundColor('#000000')
    }
  }
}

@Builder
export function playerPage(param: Object) {
  PlayerPageHost({ param: param })
}
