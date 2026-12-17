import { BusinessError } from '@kit.BasicServicesKit';
import { media } from '@kit.MediaKit';
import { ApiConfig } from '../services/ApiConfig';
import { DataStore, VodPlaybackState } from '../services/DataStore';
import { Episode, MovieVideo, SourceBean, VodInfo } from '../services/Models';
import { PlaybackCallbacks, PlaybackController } from '../services/PlaybackController';
import { PlayResult, SourceService } from '../services/SourceService';
import { AppTheme } from '../common/Theme';
import { PlayerRouteParam } from '../common/RouteParams';
import { RouterModule } from '../common/RouterModule';

const PERIODIC_SAVE_MS: number = 12000;

@Component
struct PlayerPage {
  @Prop video: MovieVideo = new MovieVideo();
  @Prop requestedFlag: string = '';
  @Prop initialEpisode: Episode = new Episode('', '');
  @Prop requestedEpisodeIndex: number = 0;
  @State private episodes: Episode[] = [];
  @State private episodeIndexes: number[] = [];
  @State private currentListIndex: number = 0;
  @State private currentTimeMs: number = 0;
  @State private durationMs: number = 0;
  @State private playing: boolean = false;
  @State private loading: boolean = true;
  @State private completed: boolean = false;
  @State private errorMessage: string = '';
  @State private statusText: string = '正在读取播放信息…';
  private readonly surfaceController: XComponentController = new XComponentController();
  private readonly playback: PlaybackController = new PlaybackController();
  private source: SourceBean | null = null;
  private active: boolean = false;
  private loadEpoch: number = 0;
  private activePlaybackToken: number = -1;
  private progressEpisodeIndex: number = -1;
  private knownProgressSeconds: number = 0;
  private lastPersistAt: number = 0;

  aboutToAppear(): void {
    this.active = true;
    this.configurePlaybackCallbacks();
    this.loadInitialEpisodeList();
  }

  aboutToDisappear(): void {
    if (this.activePlaybackToken >= 0 && this.playback.sourceToken === this.activePlaybackToken) {
      const progressMs: number = Math.max(this.currentTimeMs, this.playback.currentTimeMs);
      if (progressMs > this.currentTimeMs) {
        this.currentTimeMs = progressMs;
        this.knownProgressSeconds = Math.max(this.knownProgressSeconds, progressMs / 1000);
      }
    }
    this.persistProgress();
    this.active = false;
    this.loadEpoch = this.loadEpoch + 1;
    this.activePlaybackToken = -1;
    this.playback.teardown().catch((_error: Object): void => {});
  }

  private configurePlaybackCallbacks(): void {
    const callbacks: PlaybackCallbacks = new PlaybackCallbacks();
    callbacks.onStateChange = (state: media.AVPlayerState, sourceToken: number): void => {
      if (this.acceptsPlaybackEvent(sourceToken)) {
        this.onPlayerState(state);
      }
    };
    callbacks.onTimeUpdate = (positionMs: number, sourceToken: number): void => {
      if (this.acceptsPlaybackEvent(sourceToken)) {
        this.onPlayerTime(positionMs);
      }
    };
    callbacks.onDurationUpdate = (durationMs: number, sourceToken: number): void => {
      if (this.acceptsPlaybackEvent(sourceToken)) {
        this.durationMs = Math.max(0, durationMs);
      }
    };
    callbacks.onError = (error: BusinessError, sourceToken: number): void => {
      if (!this.acceptsPlaybackEvent(sourceToken)) {
        return;
      }
      this.loading = false;
      this.playing = false;
      this.completed = false;
      this.errorMessage = error.message.length > 0 ? error.message : '播放器发生错误';
      this.statusText = '播放失败';
    };
    this.playback.setCallbacks(callbacks);
  }

  private acceptsPlaybackEvent(sourceToken: number): boolean {
    return this.active && sourceToken === this.activePlaybackToken;
  }

  private resolveExactSource(): SourceBean | null {
    if (this.video.sourceKey.length === 0) {
      return ApiConfig.homeSourceBean;
    }
    return ApiConfig.getSource(this.video.sourceKey);
  }

  private loadInitialEpisodeList(): void {
    const source: SourceBean | null = this.resolveExactSource();
    if (source === null) {
      this.loading = false;
      this.errorMessage = this.video.sourceKey.length > 0 ?
        '找不到该内容指定的播放源' : '当前没有可用的首页播放源';
      this.statusText = '无法播放';
      return;
    }
    this.source = source;
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    SourceService.getDetail(source, this.video.id).then((info: VodInfo | null): void => {
      if (!this.active || epoch !== this.loadEpoch) {
        return;
      }
      const recovered: Episode[] | undefined = info !== null ? info.playUrlMap.get(this.requestedFlag) : undefined;
      if (recovered !== undefined && recovered.length > 0) {
        const playable: Episode[] = [];
        const indexes: number[] = [];
        recovered.forEach((episode: Episode, index: number): void => {
          if (episode.url.trim().length > 0) {
            playable.push(episode);
            indexes.push(index);
          }
        });
        if (playable.length > 0) {
          this.episodes = playable;
          this.episodeIndexes = indexes;
          this.currentListIndex = this.findInitialListIndex(playable, indexes);
        } else if (!this.useInitialEpisodeFallback()) {
          return;
        }
      } else if (!this.useInitialEpisodeFallback()) {
        return;
      }
      this.startCurrentEpisode(true);
    }).catch((_error: Object): void => {
      if (!this.active || epoch !== this.loadEpoch) {
        return;
      }
      if (this.useInitialEpisodeFallback()) {
        this.startCurrentEpisode(true);
      }
    });
  }

  private useInitialEpisodeFallback(): boolean {
    if (this.initialEpisode.url.trim().length === 0) {
      this.episodes = [];
      this.episodeIndexes = [];
      this.loading = false;
      this.errorMessage = '播放地址为空';
      this.statusText = '无法播放';
      return false;
    }
    this.episodes = [this.initialEpisode];
    this.episodeIndexes = [Math.max(0, this.requestedEpisodeIndex)];
    this.currentListIndex = 0;
    return true;
  }

  private findInitialListIndex(episodes: Episode[], indexes: number[]): number {
    const matched: number = episodes.findIndex((episode: Episode): boolean =>
      episode.url === this.initialEpisode.url && episode.name === this.initialEpisode.name);
    if (matched >= 0) {
      return matched;
    }
    const requested: number = Math.max(0, this.requestedEpisodeIndex);
    const identityMatch: number = indexes.indexOf(requested);
    return identityMatch >= 0 ? identityMatch : 0;
  }

  private startCurrentEpisode(allowResume: boolean, resumeOverrideMs: number = -1): void {
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.activePlaybackToken = -1;
    const source: SourceBean | null = this.source;
    const episode: Episode | null = this.currentEpisode();
    if (source === null || episode === null || episode.url.trim().length === 0) {
      this.loading = false;
      this.errorMessage = '当前线路没有可播放的剧集';
      this.statusText = '无法播放';
      return;
    }
    const resumeMs: number = resumeOverrideMs >= 0 ? Math.max(0, Math.round(resumeOverrideMs)) :
      (allowResume ? this.matchingResumeMs() : 0);
    this.progressEpisodeIndex = this.currentEpisodeIndex();
    this.currentTimeMs = resumeMs;
    this.knownProgressSeconds = resumeMs / 1000;
    this.durationMs = 0;
    this.loading = true;
    this.completed = false;
    this.playing = false;
    this.errorMessage = '';
    this.statusText = '正在解析播放地址…';
    SourceService.resolvePlay(source, this.requestedFlag, episode.url).then((result: PlayResult): Promise<void> => {
      if (!this.active || epoch !== this.loadEpoch) {
        return Promise.resolve();
      }
      this.statusText = '正在加载视频…';
      const load: Promise<number> = this.playback.load(result.url, result.headers, resumeMs);
      const sourceToken: number = this.playback.sourceToken;
      if (!this.active || epoch !== this.loadEpoch) {
        return Promise.resolve();
      }
      this.activePlaybackToken = sourceToken;
      return load.then((loadedToken: number): void => {
        if (!this.active || epoch !== this.loadEpoch || loadedToken !== sourceToken) {
          return;
        }
      });
    }).catch((error: Object): void => {
      if (!this.active || epoch !== this.loadEpoch) {
        return;
      }
      this.loading = false;
      this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
      this.statusText = '播放失败';
    });
  }

  private matchingResumeMs(): number {
    const state: VodPlaybackState | null = DataStore.getPlaybackState(this.video.id, this.video.sourceKey);
    if (state === null || state.flag !== this.requestedFlag ||
      state.episodeIndex !== this.currentEpisodeIndex()) {
      return 0;
    }
    return Math.max(0, Math.round(state.progressSeconds * 1000));
  }

  private currentEpisode(): Episode | null {
    if (this.currentListIndex < 0 || this.currentListIndex >= this.episodes.length) {
      return null;
    }
    return this.episodes[this.currentListIndex];
  }

  private currentEpisodeIndex(): number {
    if (this.currentListIndex < 0 || this.currentListIndex >= this.episodeIndexes.length) {
      return this.requestedEpisodeIndex;
    }
    return this.episodeIndexes[this.currentListIndex];
  }

  private onPlayerState(state: media.AVPlayerState): void {
    if (!this.active) {
      return;
    }
    this.playing = state === 'playing';
    if (state === 'initialized') {
      this.statusText = '正在准备视频…';
    } else if (state === 'prepared' || state === 'playing') {
      this.loading = false;
      this.completed = false;
      this.errorMessage = '';
      this.statusText = state === 'playing' ? '播放中' : '已就绪';
    } else if (state === 'paused') {
      this.loading = false;
      this.statusText = '已暂停';
    } else if (state === 'completed') {
      this.loading = false;
      this.playing = false;
      if (this.currentListIndex + 1 < this.episodes.length) {
        this.replaceEpisode(this.currentListIndex + 1);
      } else {
        this.currentTimeMs = 0;
        this.knownProgressSeconds = 0;
        this.persistProgress(true);
        this.completed = true;
        this.statusText = '播放完成';
      }
    } else if (state === 'error') {
      this.loading = false;
      this.playing = false;
      this.statusText = '播放失败';
      if (this.errorMessage.length === 0) {
        this.errorMessage = '播放器无法播放当前视频';
      }
    }
  }

  private onPlayerTime(positionMs: number): void {
    if (!this.active) {
      return;
    }
    this.currentTimeMs = Math.max(0, positionMs);
    if (positionMs <= 0) {
      return;
    }
    this.knownProgressSeconds = positionMs / 1000;
    const now: number = Date.now();
    if (now - this.lastPersistAt >= PERIODIC_SAVE_MS) {
      this.persistProgress();
    }
  }

  private persistProgress(forceZero: boolean = false): void {
    const episode: Episode | null = this.currentEpisode();
    const episodeIndex: number = this.currentEpisodeIndex();
    if (episode === null || this.progressEpisodeIndex !== episodeIndex) {
      return;
    }
    const currentSeconds: number = this.currentTimeMs > 0 ? this.currentTimeMs / 1000 : 0;
    const saved: VodPlaybackState | null = DataStore.getPlaybackState(this.video.id, this.video.sourceKey);
    let seconds: number = forceZero ? 0 : Math.max(this.knownProgressSeconds, currentSeconds);
    if (!forceZero && this.durationMs > 0 && this.durationMs - this.currentTimeMs <= 3000) {
      seconds = 0;
    }
    if (!forceZero && seconds <= 0 && currentSeconds <= 0 && this.knownProgressSeconds <= 0 &&
      saved !== null && saved.flag === this.requestedFlag &&
      saved.episodeIndex === episodeIndex) {
      seconds = saved.progressSeconds;
    }
    this.knownProgressSeconds = Math.max(0, seconds);
    DataStore.addRecord(this.video, `${this.requestedFlag} · ${episode.name}`,
      new VodPlaybackState(this.requestedFlag, episodeIndex, this.knownProgressSeconds));
    this.lastPersistAt = Date.now();
  }

  private replaceEpisode(listIndex: number): void {
    if (listIndex < 0 || listIndex >= this.episodes.length || listIndex === this.currentListIndex) {
      return;
    }
    this.persistProgress();
    this.progressEpisodeIndex = -1;
    this.activePlaybackToken = -1;
    this.currentListIndex = listIndex;
    this.currentTimeMs = 0;
    this.knownProgressSeconds = 0;
    this.lastPersistAt = 0;
    this.loading = true;
    this.playing = false;
    this.completed = false;
    this.errorMessage = '';
    this.statusText = '正在切换剧集…';
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.playback.reset().then((): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.startCurrentEpisode(false);
      }
    }).catch((error: Object): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.loading = false;
        this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
        this.statusText = '切换失败';
      }
    });
  }

  private retry(): void {
    const retryMs: number = Math.max(this.currentTimeMs, Math.round(this.knownProgressSeconds * 1000));
    this.loading = true;
    this.playing = false;
    this.completed = false;
    this.errorMessage = '';
    this.statusText = '正在重试…';
    this.activePlaybackToken = -1;
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.playback.reset().then((): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.startCurrentEpisode(true, retryMs);
      }
    }).catch((error: Object): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.loading = false;
        this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
        this.statusText = '重试失败';
      }
    });
  }

  private retryFromStart(): void {
    this.loading = true;
    this.playing = false;
    this.completed = false;
    this.errorMessage = '';
    this.statusText = '正在重新播放…';
    this.activePlaybackToken = -1;
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.playback.reset().then((): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.startCurrentEpisode(false);
      }
    }).catch((error: Object): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.loading = false;
        this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
        this.statusText = '重新播放失败';
      }
    });
  }

  private togglePlayback(): void {
    if (this.completed) {
      this.currentTimeMs = 0;
      this.knownProgressSeconds = 0;
      this.retryFromStart();
      return;
    }
    this.playback.toggle().catch((error: Object): void => {
      if (this.active) {
        this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
      }
    });
  }

  private seekBy(deltaMs: number): void {
    let target: number = this.currentTimeMs + deltaMs;
    if (this.durationMs > 0) {
      target = Math.min(target, this.durationMs);
    }
    target = Math.max(0, target);
    const epoch: number = this.loadEpoch;
    const token: number = this.activePlaybackToken;
    const previousTimeMs: number = this.currentTimeMs;
    const previousKnownSeconds: number = this.knownProgressSeconds;
    this.currentTimeMs = target;
    this.knownProgressSeconds = target / 1000;
    this.playback.seek(target).catch((error: Object): void => {
      if (this.active && epoch === this.loadEpoch && token === this.activePlaybackToken) {
        this.currentTimeMs = previousTimeMs;
        this.knownProgressSeconds = previousKnownSeconds;
        this.errorMessage = error instanceof Error ? (error as Error).message : `${error}`;
      }
    });
  }

  private twoDigits(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private formatTime(milliseconds: number): string {
    const total: number = Math.max(0, Math.floor(milliseconds / 1000));
    const hours: number = Math.floor(total / 3600);
    const minutes: number = Math.floor((total % 3600) / 60);
    const seconds: number = total % 60;
    return hours > 0 ? `${hours}:${this.twoDigits(minutes)}:${this.twoDigits(seconds)}` :
      `${this.twoDigits(minutes)}:${this.twoDigits(seconds)}`;
  }

  @Builder
  private controlButton(title: string, enabled: boolean, action: () => void) {
    Button(title)
      .height(44)
      .fontSize(14)
      .fontColor(enabled ? AppTheme.TEXT : AppTheme.TEXT_MUTED)
      .backgroundColor(AppTheme.SURFACE_RAISED)
      .enabled(enabled)
      .focusable(true)
      .onClick(action)
  }

  @Builder
  private playerSurface() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: 'vod-player-surface',
        type: XComponentType.SURFACE,
        controller: this.surfaceController
      })
        .width('100%')
        .height('100%')
        .onLoad((): void => {
          this.playback.setSurfaceId(this.surfaceController.getXComponentSurfaceId());
        })
      if (this.loading) {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(42)
            .height(42)
            .color(AppTheme.ACCENT)
          Text(this.statusText)
            .fontSize(14)
            .fontColor(AppTheme.TEXT)
        }
      } else if (this.errorMessage.length > 0) {
        Column({ space: 12 }) {
          Text('播放失败')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.DANGER)
          Text(this.errorMessage)
            .fontSize(13)
            .fontColor(AppTheme.TEXT_MUTED)
            .maxLines(3)
            .textAlign(TextAlign.Center)
          Button('重试')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.retry())
        }
        .padding(20)
        .backgroundColor('#D9171729')
        .borderRadius(AppTheme.CARD_RADIUS)
      } else if (this.completed) {
        Column({ space: 12 }) {
          Text('播放完成')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.TEXT)
          Button('重新播放')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.togglePlayback())
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder
  private controls() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(this.video.name)
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.TEXT)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${this.requestedFlag} · ${this.currentEpisode() !== null ?
            (this.currentEpisode() as Episode).name : ''}`)
            .fontSize(12)
            .fontColor(AppTheme.TEXT_MUTED)
            .maxLines(1)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(`${this.formatTime(this.currentTimeMs)} / ${this.formatTime(this.durationMs)}`)
          .fontSize(13)
          .fontColor(AppTheme.ACCENT)
      }
      .width('100%')

      Row({ space: 10 }) {
        this.controlButton('上一集', this.currentListIndex > 0,
          (): void => this.replaceEpisode(this.currentListIndex - 1))
        this.controlButton('−10 秒', !this.loading && this.errorMessage.length === 0,
          (): void => this.seekBy(-10000))
        Button(this.completed ? '重播' : (this.playing ? '暂停' : '播放'))
          .height(44)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.ACCENT_DARK)
          .backgroundColor(AppTheme.ACCENT)
          .enabled(!this.loading && this.errorMessage.length === 0)
          .focusable(true)
          .onClick((): void => this.togglePlayback())
        this.controlButton('+10 秒', !this.loading && this.errorMessage.length === 0,
          (): void => this.seekBy(10000))
        this.controlButton('下一集', this.currentListIndex + 1 < this.episodes.length,
          (): void => this.replaceEpisode(this.currentListIndex + 1))
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING, top: 14, bottom: 16 })
    .backgroundColor(AppTheme.SURFACE)
  }

  build() {
    NavDestination() {
      Column() {
        Row({ space: 14 }) {
          Button('返回')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              this.persistProgress();
              RouterModule.pop();
            })
          Text(this.statusText)
            .fontSize(13)
            .fontColor(this.errorMessage.length > 0 ? AppTheme.DANGER : AppTheme.TEXT_MUTED)
            .maxLines(1)
            .layoutWeight(1)
        }
        .width('100%')
        .height(62)
        .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
        .backgroundColor(AppTheme.BG)
        this.playerSurface()
        this.controls()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.BG)
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Component
struct InvalidPlayerPage {
  build() {
    NavDestination() {
      Column({ space: 18 }) {
        Text('页面参数无效')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
        Text('无法打开播放器，请返回后重新选择剧集')
          .fontSize(14)
          .fontColor(AppTheme.TEXT_MUTED)
          .textAlign(TextAlign.Center)
        Button('返回')
          .fontColor(AppTheme.ACCENT_DARK)
          .backgroundColor(AppTheme.ACCENT)
          .onClick((): void => {
            RouterModule.pop();
          })
      }
      .width('100%')
      .height('100%')
      .padding(AppTheme.PAGE_PADDING)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(AppTheme.BG)
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Component
struct PlayerPageHost {
  @Prop param: Object = new Object();

  build() {
    if (PlayerRouteParam.from(this.param) !== null) {
      PlayerPage({
        video: (PlayerRouteParam.from(this.param) as PlayerRouteParam).video,
        requestedFlag: (PlayerRouteParam.from(this.param) as PlayerRouteParam).flag,
        initialEpisode: (PlayerRouteParam.from(this.param) as PlayerRouteParam).episode,
        requestedEpisodeIndex: (PlayerRouteParam.from(this.param) as PlayerRouteParam).episodeIndex
      })
    } else {
      InvalidPlayerPage()
    }
  }
}

@Builder
export function playerPage(param: Object) {
  PlayerPageHost({ param: param })
}