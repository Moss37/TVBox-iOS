import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { FfmpegNativePlayer, FfmpegPlayerCallbacks } from './FfmpegNativePlayer';
import { HawkConfig, PlayerEngine, playerEngineFromRaw } from './Models';
import { Prefs } from './Preferences';

const PLAYER_OPERATION_TIMEOUT_MS: number = 15000;
const PLAYER_RELEASE_WAIT_MS: number = 2500;
const MAX_PENDING_PLAYER_RESOURCES: number = 4;

interface ErrorWithCode {
  code?: number;
}

interface PlayerListeners {
  player: media.AVPlayer;
  stateChange: (state: media.AVPlayerState, reason: media.StateChangeReason) => void;
  timeUpdate: (positionMs: number) => void;
  durationUpdate: (durationMs: number) => void;
  videoSizeChange: (width: number, height: number) => void;
  bufferingUpdate: (infoType: media.BufferingInfoType, value: number) => void;
  error: (error: BusinessError) => void;
}

/** 原生播放器创建/释放槽暂时耗尽；协调器应重试当前线路而不是误判所有频道失效。 */
export class PlaybackResourceBusyError extends Error {
  constructor(message: string = '播放器资源正在释放，请稍后重试') {
    super(message);
    this.name = 'PlaybackResourceBusyError';
  }
}

/** AVPlayer 事件的强类型出口；sourceToken 用于页面拒绝过期换源事件。 */
export class PlaybackCallbacks {
  onStateChange: (state: media.AVPlayerState, sourceToken: number) => void =
    (_state: media.AVPlayerState, _sourceToken: number): void => {};
  onTimeUpdate: (positionMs: number, sourceToken: number) => void =
    (_positionMs: number, _sourceToken: number): void => {};
  onDurationUpdate: (durationMs: number, sourceToken: number) => void =
    (_durationMs: number, _sourceToken: number): void => {};
  onVideoSizeChange: (width: number, height: number, sourceToken: number) => void =
    (_width: number, _height: number, _sourceToken: number): void => {};
  onBufferingChange: (buffering: boolean, sourceToken: number) => void =
    (_buffering: boolean, _sourceToken: number): void => {};
  onError: (error: BusinessError, sourceToken: number) => void =
    (_error: BusinessError, _sourceToken: number): void => {};
}

/** 每次换源使用独立 AVPlayer；所有异步操作与事件均以实例和 generation 双重隔离。 */
export class PlaybackController {
  private player: media.AVPlayer | null = null;
  private ffmpegPlayer: FfmpegNativePlayer | null = null;
  private usingFfmpeg: boolean = false;
  private listeners: PlayerListeners | null = null;
  private callbacks: PlaybackCallbacks = new PlaybackCallbacks();
  private retainedFile: fileIo.File | null = null;
  private readonly releasingPlayers: media.AVPlayer[] = [];
  private readonly releasedPlayers: WeakSet<media.AVPlayer> = new WeakSet<media.AVPlayer>();
  private creatingPlayers: number = 0;
  private surfaceId: string = '';
  private generation: number = 0;
  private sourceGeneration: number = 0;
  private preparingGeneration: number = -1;
  private pendingResumeMs: number = 0;
  private preferredScaleType: media.VideoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
  private preferredSpeedRate: number = 1.0;
  private stateValue: media.AVPlayerState = 'idle';
  private positionValue: number = 0;
  private durationValue: number = 0;
  private videoWidthValue: number = 0;
  private videoHeightValue: number = 0;

  constructor(callbacks: PlaybackCallbacks = new PlaybackCallbacks()) {
    this.callbacks = callbacks;
  }

  setCallbacks(callbacks: PlaybackCallbacks): void {
    this.callbacks = callbacks;
    if (this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.setCallbacks(this.buildFfmpegCallbacks());
    }
  }

  setSurfaceId(surfaceId: string): void {
    this.surfaceId = surfaceId;
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.setSurfaceId(surfaceId);
      return;
    }
    const player: media.AVPlayer | null = this.player;
    const token: number = this.sourceGeneration;
    if (player !== null) {
      this.queuePrepare(player, token);
    }
  }

  get sourceToken(): number {
    return this.generation;
  }

  get state(): media.AVPlayerState {
    return this.stateValue;
  }

  get currentTimeMs(): number {
    return this.positionValue;
  }

  get durationMs(): number {
    return this.durationValue;
  }

  get isPlaying(): boolean {
    return this.stateValue === 'playing';
  }

  /** 最近一次视频尺寸回调（px）；未上报或无效时为 0，调用方不得据此伪造分辨率。 */
  get videoWidth(): number {
    return this.videoWidthValue;
  }

  get videoHeight(): number {
    return this.videoHeightValue;
  }

  get currentFps(): number {
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      return this.ffmpegPlayer.currentFps;
    }
    return 0;
  }

  getBytesRead(): number {
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      return this.ffmpegPlayer.getBytesRead();
    }
    return 0;
  }

  /**
   * 设置画面缩放方式。AVPlayer 只允许在 prepared/playing/paused/completed 态赋值，
   * 故先记住偏好，待状态满足后再套用（换台后也能自动恢复）。
   */
  setVideoScaleType(type: media.VideoScaleType): void {
    if (this.preferredScaleType === type) {
      return;
    }
    this.preferredScaleType = type;
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.setVideoScaleType(type);
      return;
    }
    this.applyPreferredScaleType();
  }

  /** 设置播放倍速（0.5x ~ 2.0x），支持在 prepared/playing/paused/completed 态自动套用。 */
  setSpeed(rate: number): void {
    this.preferredSpeedRate = rate;
    this.applyPreferredSpeed();
  }

  private mapPlaybackSpeed(rate: number): media.PlaybackSpeed {
    if (rate <= 0.6) {
      return media.PlaybackSpeed.SPEED_FORWARD_0_50_X;
    }
    if (rate <= 0.85) {
      return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
    }
    if (rate <= 1.1) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
    }
    if (rate <= 1.35) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
    }
    if (rate <= 1.6) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
    }
    if (rate <= 1.85) {
      return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
    }
    return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
  }

  private applyPreferredSpeed(): void {
    const player: media.AVPlayer | null = this.player;
    const token: number = this.sourceGeneration;
    if (player === null || !this.isCurrent(player, token)) {
      return;
    }
    if (player.state !== 'prepared' && player.state !== 'playing' &&
      player.state !== 'paused' && player.state !== 'completed') {
      return;
    }
    try {
      player.setSpeed(this.mapPlaybackSpeed(this.preferredSpeedRate));
    } catch (_error) {
    }
  }

  private shouldUseFfmpeg(): boolean {
    const raw: number = Prefs.getInt(HawkConfig.PLAY_TYPE, PlayerEngine.System);
    return playerEngineFromRaw(raw, PlayerEngine.System) === PlayerEngine.FFmpeg;
  }

  private ensureFfmpegPlayer(): FfmpegNativePlayer {
    if (this.ffmpegPlayer === null) {
      this.ffmpegPlayer = new FfmpegNativePlayer(this.buildFfmpegCallbacks());
    }
    return this.ffmpegPlayer;
  }

  private buildFfmpegCallbacks(): FfmpegPlayerCallbacks {
    return {
      onStateChange: (state: media.AVPlayerState, sourceToken: number): void => {
        if (!this.usingFfmpeg || sourceToken !== this.generation) {
          return;
        }
        this.stateValue = state;
        try {
          this.callbacks.onStateChange(state, sourceToken);
        } catch (_e) {
        }
      },
      onTimeUpdate: (positionMs: number, sourceToken: number): void => {
        if (!this.usingFfmpeg || sourceToken !== this.generation) {
          return;
        }
        this.positionValue = positionMs;
        try {
          this.callbacks.onTimeUpdate(positionMs, sourceToken);
        } catch (_e) {
        }
      },
      onDurationUpdate: (durationMs: number, sourceToken: number): void => {
        if (!this.usingFfmpeg || sourceToken !== this.generation) {
          return;
        }
        this.durationValue = durationMs;
        try {
          this.callbacks.onDurationUpdate(durationMs, sourceToken);
        } catch (_e) {
        }
      },
      onVideoSizeChange: (width: number, height: number, sourceToken: number): void => {
        if (!this.usingFfmpeg || sourceToken !== this.generation) {
          return;
        }
        this.videoWidthValue = width;
        this.videoHeightValue = height;
        try {
          this.callbacks.onVideoSizeChange(width, height, sourceToken);
        } catch (_e) {
        }
      },
      onBufferingChange: (buffering: boolean, sourceToken: number): void => {
        if (!this.usingFfmpeg || sourceToken !== this.generation) {
          return;
        }
        try {
          this.callbacks.onBufferingChange(buffering, sourceToken);
        } catch (_e) {
        }
      },
      onError: (error: BusinessError, sourceToken: number): void => {
        if (!this.usingFfmpeg || sourceToken !== this.generation) {
          return;
        }
        try {
          this.callbacks.onError(error, sourceToken);
        } catch (_e) {
        }
      }
    };
  }

  /** 返回本次加载的 token；超时任务不阻塞后续 generation 的换源。 */
  load(url: string, headers: Record<string, string>, resumeMs: number = 0): Promise<number> {
    const token: number = this.invalidateSource();
    const useFfmpeg: boolean = this.shouldUseFfmpeg();
    const task = async (): Promise<number> => {
      if (this.ffmpegPlayer !== null && !useFfmpeg) {
        this.ffmpegPlayer.stop(true);
      }
      await this.detachCurrentPlayer();
      if (token !== this.generation) {
        return token;
      }
      this.usingFfmpeg = useFfmpeg;
      if (useFfmpeg) {
        const ff: FfmpegNativePlayer = this.ensureFfmpegPlayer();
        this.sourceGeneration = token;
        this.positionValue = 0;
        this.durationValue = 0;
        this.videoWidthValue = 0;
        this.videoHeightValue = 0;
        this.stateValue = 'initialized';
        ff.setVideoScaleType(this.preferredScaleType);
        if (this.surfaceId.length > 0) {
          ff.setSurfaceId(this.surfaceId);
        }
        ff.load(token, url, headers, resumeMs);
        return token;
      }
      await this.createAndLoad(token, url, headers, resumeMs);
      return token;
    };
    return task();
  }

  async reset(): Promise<void> {
    const token: number = this.invalidateSource();
    if (this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.stop(false);
    }
    const detached: Promise<void> = this.detachCurrentPlayer();
    if (token === this.generation) {
      this.stateValue = 'idle';
      this.positionValue = 0;
      this.durationValue = 0;
    }
    await detached;
  }

  async play(): Promise<void> {
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.play();
      return;
    }
    const player: media.AVPlayer | null = this.player;
    const token: number = this.sourceGeneration;
    if (player !== null && this.isCurrent(player, token) &&
      (this.stateValue === 'prepared' || this.stateValue === 'paused' || this.stateValue === 'completed')) {
      await this.withTimeout(player.play(), '恢复播放超时');
    }
  }

  async pause(): Promise<void> {
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.pause();
      return;
    }
    const player: media.AVPlayer | null = this.player;
    const token: number = this.sourceGeneration;
    if (player !== null && this.isCurrent(player, token) && this.stateValue === 'playing') {
      await this.withTimeout(player.pause(), '暂停播放超时');
    }
  }

  async toggle(): Promise<void> {
    if (this.stateValue === 'playing') {
      await this.pause();
    } else {
      await this.play();
    }
  }

  async seek(positionMs: number): Promise<void> {
    const target: number = Math.max(0, Math.round(positionMs));
    if (this.usingFfmpeg && this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.seek(target);
      return;
    }
    const player: media.AVPlayer | null = this.player;
    const token: number = this.sourceGeneration;
    if (player !== null && this.isCurrent(player, token) &&
      (this.stateValue === 'prepared' || this.stateValue === 'playing' ||
        this.stateValue === 'paused' || this.stateValue === 'completed')) {
      player.seek(target, media.SeekMode.SEEK_PREV_SYNC);
      return;
    }
    this.pendingResumeMs = target;
  }

  async teardown(): Promise<void> {
    const token: number = this.invalidateSource();
    if (this.ffmpegPlayer !== null) {
      this.ffmpegPlayer.stop(true);
    }
    this.usingFfmpeg = false;
    const detached: Promise<void> = this.detachCurrentPlayer();
    if (token === this.generation) {
      this.stateValue = 'released';
      this.positionValue = 0;
      this.durationValue = 0;
    }
    await detached;
  }

  private invalidateSource(): number {
    const token: number = this.generation + 1;
    this.generation = token;
    this.preparingGeneration = -1;
    this.pendingResumeMs = 0;
    return token;
  }

  private isCurrent(player: media.AVPlayer, token: number): boolean {
    return player === this.player && token === this.generation && token === this.sourceGeneration;
  }

  private async createAndLoad(token: number, rawUrl: string, headers: Record<string, string>,
                              resumeMs: number): Promise<void> {
    const url: string = rawUrl.trim();
    if (url.length === 0) {
      throw new Error('播放地址为空');
    }
    const created: media.AVPlayer = await this.createPlayerWithSlot();
    if (token !== this.generation) {
      this.releasePlayerOnce(created);
      return;
    }

    this.player = created;
    this.sourceGeneration = token;
    this.pendingResumeMs = Math.max(0, Math.round(resumeMs));
    this.positionValue = 0;
    this.durationValue = 0;
    this.videoWidthValue = 0;
    this.videoHeightValue = 0;
    this.stateValue = created.state;
    try {
      this.subscribe(created, token);
      if (url.toLowerCase().startsWith('file://')) {
        await this.setLocalSource(created, token, url);
      } else if (Object.keys(headers).length === 0) {
        // 无自定义请求头时直接赋值 created.url，兼容所有 HarmonyOS API 版本（避免 setMediaSource 缺 strategy 抛错）
        created.url = url;
      } else {
        const source: media.MediaSource | undefined = media.createMediaSourceWithUrl(url, headers);
        if (source === undefined) {
          created.url = url;
        } else {
          if (!this.isCurrent(created, token)) {
            return;
          }
          const strategy: media.PlaybackStrategy = {
            preferredBufferDuration: 20
          };
          try {
            await this.withTimeout(created.setMediaSource(source, strategy), '媒体源设置超时');
          } catch (_mediaSourceErr) {
            if (!this.isCurrent(created, token)) {
              return;
            }
            created.url = url;
          }
        }
      }
      this.queuePrepare(created, token);
    } catch (error) {
      const cause: Error = this.toError(error);
      if (this.isCurrent(created, token)) {
        await this.detachCurrentPlayer();
      } else {
        await this.releasePlayerOnce(created);
      }
      throw cause;
    }
  }

  /**
   * 预留一个原生播放器槽位后创建实例。
   * 只数 releasingPlayers 是不够的：并发 load 都还没等到 create 返回时，各自看到的释放数都是 0，
   * 于是可以同时起飞任意多个原生实例。真正的预算必须是「正在创建 + 正在释放」。
   */
  private async createPlayerWithSlot(): Promise<media.AVPlayer> {
    if (this.pendingResourceCount() >= MAX_PENDING_PLAYER_RESOURCES) {
      throw new PlaybackResourceBusyError();
    }
    this.creatingPlayers = this.creatingPlayers + 1;
    try {
      return await this.withValueTimeout(
        media.createAVPlayer(), '播放器创建超时', (latePlayer: media.AVPlayer): void => {
          this.releasePlayerOnce(latePlayer);
        });
    } finally {
      this.creatingPlayers = this.creatingPlayers - 1;
    }
  }

  private pendingResourceCount(): number {
    return this.creatingPlayers + this.releasingPlayers.length;
  }

  private async setLocalSource(player: media.AVPlayer, token: number, url: string): Promise<void> {
    const path: string = this.decodeFileUrl(url);
    let opened: fileIo.File | null = null;
    let assigned: boolean = false;
    try {
      opened = await this.withValueTimeout(
        fileIo.open(path, fileIo.OpenMode.READ_ONLY), '本地文件打开超时',
        (lateFile: fileIo.File): void => this.closeFile(lateFile));
      if (!this.isCurrent(player, token)) {
        return;
      }
      const size: number = fileIo.statSync(path).size;
      const descriptor: media.AVFileDescriptor = {
        fd: opened.fd,
        offset: 0,
        length: size
      };
      player.fdSrc = descriptor;
      if (!this.isCurrent(player, token)) {
        return;
      }
      this.retainedFile = opened;
      assigned = true;
    } finally {
      if (!assigned && opened !== null) {
        this.closeFile(opened);
      }
    }
  }

  private decodeFileUrl(url: string): string {
    let encodedPath: string = url.substring('file://'.length);
    if (encodedPath.toLowerCase().startsWith('localhost/')) {
      encodedPath = encodedPath.substring('localhost'.length);
    }
    try {
      const decoded: string = decodeURIComponent(encodedPath);
      return decoded.startsWith('/') ? decoded : `/${decoded}`;
    } catch (_error) {
      throw new Error('本地文件路径编码无效');
    }
  }

  /** Preparation may run independently; generation checks prevent it from mutating a newer source. */
  private queuePrepare(player: media.AVPlayer, token: number): void {
    if (!this.isCurrent(player, token) || this.surfaceId.length === 0 || player.state !== 'initialized' ||
      this.preparingGeneration === token) {
      return;
    }
    this.preparingGeneration = token;
    // 回调声明为 Promise<void>：失败后要先把旧播放器拆掉再让 finally 复位标记，
    // 声明成 void 会把 detachCurrentPlayer() 的 Promise 丢掉（编译期直接报 10505001）。
    this.prepareInitialized(player, token).catch((error: Object): Promise<void> => {
      this.reportError(this.toError(error), player, token);
      if (this.isCurrent(player, token)) {
        return this.detachCurrentPlayer();
      }
      return Promise.resolve();
    }).finally((): void => {
      if (this.preparingGeneration === token) {
        this.preparingGeneration = -1;
      }
    });
  }

  private async prepareInitialized(player: media.AVPlayer, token: number): Promise<void> {
    if (!this.isCurrent(player, token) || this.surfaceId.length === 0 || player.state !== 'initialized') {
      return;
    }
    player.surfaceId = this.surfaceId;
    if (!this.isCurrent(player, token)) {
      return;
    }
    await this.withTimeout(player.prepare(), '播放器准备超时');
  }

  private async startPrepared(player: media.AVPlayer, token: number): Promise<void> {
    if (!this.isCurrent(player, token)) {
      return;
    }
    const resume: number = this.pendingResumeMs;
    this.pendingResumeMs = 0;
    if (resume > 0) {
      player.seek(resume, media.SeekMode.SEEK_PREV_SYNC);
    }
    if (!this.isCurrent(player, token)) {
      return;
    }
    await this.withTimeout(player.play(), '开始播放超时');
  }

  private subscribe(player: media.AVPlayer, token: number): void {
    const listeners: PlayerListeners = {
      player: player,
      stateChange: (state: media.AVPlayerState, _reason: media.StateChangeReason): void => {
        this.onStateChange(player, token, state);
      },
      timeUpdate: (positionMs: number): void => {
        this.onTimeUpdate(player, token, positionMs);
      },
      durationUpdate: (durationMs: number): void => {
        this.onDurationUpdate(player, token, durationMs);
      },
      videoSizeChange: (width: number, height: number): void => {
        this.onVideoSizeChange(player, token, width, height);
      },
      bufferingUpdate: (infoType: media.BufferingInfoType, _value: number): void => {
        if (!this.isCurrent(player, token)) {
          return;
        }
        if (infoType === media.BufferingInfoType.BUFFERING_START) {
          try {
            this.callbacks.onBufferingChange(true, token);
          } catch (_e) {
          }
        } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
          try {
            this.callbacks.onBufferingChange(false, token);
          } catch (_e) {
          }
        }
      },
      error: (error: BusinessError): void => {
        this.onPlayerError(player, token, error);
      }
    };
    this.listeners = listeners;
    try {
      player.on('stateChange', listeners.stateChange);
      player.on('timeUpdate', listeners.timeUpdate);
      player.on('durationUpdate', listeners.durationUpdate);
      player.on('videoSizeChange', listeners.videoSizeChange);
      player.on('bufferingUpdate', listeners.bufferingUpdate);
      player.on('error', listeners.error);
    } catch (error) {
      this.unsubscribe(player);
      throw this.toError(error);
    }
  }

  private onStateChange(player: media.AVPlayer, token: number, state: media.AVPlayerState): void {
    if (!this.isCurrent(player, token)) {
      return;
    }
    this.stateValue = state;
    if (state === 'initialized') {
      this.queuePrepare(player, token);
    } else if (state === 'prepared') {
      this.startPrepared(player, token).catch((error: Object): void => {
        this.reportError(error, player, token);
      });
    }
    this.applyPreferredScaleType();
    this.applyPreferredSpeed();
    try {
      this.callbacks.onStateChange(state, token);
    } catch (_error) {
    }
  }

  private onTimeUpdate(player: media.AVPlayer, token: number, positionMs: number): void {
    if (!this.isCurrent(player, token)) {
      return;
    }
    this.positionValue = positionMs;
    try {
      this.callbacks.onTimeUpdate(positionMs, token);
    } catch (_error) {
    }
  }

  private onDurationUpdate(player: media.AVPlayer, token: number, durationMs: number): void {
    if (!this.isCurrent(player, token)) {
      return;
    }
    this.durationValue = durationMs;
    try {
      this.callbacks.onDurationUpdate(durationMs, token);
    } catch (_error) {
    }
  }

  /** 只上报平台真实给出的尺寸；0 表示无效值，页面据此回退到默认比例。 */
  private onVideoSizeChange(player: media.AVPlayer, token: number, width: number, height: number): void {
    if (!this.isCurrent(player, token)) {
      return;
    }
    const safeWidth: number = Number.isFinite(width) && width > 0 ? Math.round(width) : 0;
    const safeHeight: number = Number.isFinite(height) && height > 0 ? Math.round(height) : 0;
    this.videoWidthValue = safeWidth;
    this.videoHeightValue = safeHeight;
    try {
      this.callbacks.onVideoSizeChange(safeWidth, safeHeight, token);
    } catch (_error) {
    }
  }

  private applyPreferredScaleType(): void {
    const player: media.AVPlayer | null = this.player;
    const token: number = this.sourceGeneration;
    if (player === null || !this.isCurrent(player, token)) {
      return;
    }
    if (player.state !== 'prepared' && player.state !== 'playing' &&
      player.state !== 'paused' && player.state !== 'completed') {
      return;
    }
    try {
      player.videoScaleType = this.preferredScaleType;
    } catch (_error) {
    }
  }

  private onPlayerError(player: media.AVPlayer, token: number, error: BusinessError): void {
    if (!this.isCurrent(player, token)) {
      return;
    }
    try {
      this.callbacks.onError(this.normalizeError(error), token);
    } catch (_callbackError) {
    }
  }

  private reportError(error: Object, player: media.AVPlayer, token: number): void {
    if (!this.isCurrent(player, token)) {
      return;
    }
    try {
      this.callbacks.onError(this.normalizeError(error), token);
    } catch (_callbackError) {
    }
  }

  private normalizeError(error: Object): BusinessError {
    const message: string = error instanceof Error ? error.message : `${error}`;
    const name: string = error instanceof Error && error.name.length > 0 ? error.name : 'PlaybackError';
    return {
      code: this.errorCode(error),
      message: message,
      name: name
    } as BusinessError;
  }

  private toError(value: Object): Error {
    return value instanceof Error ? value as Error : new Error(`${value}`);
  }

  private errorCode(error: Object): number {
    const candidate: ErrorWithCode = error as ErrorWithCode;
    return typeof candidate.code === 'number' ? candidate.code : -1;
  }

  private withTimeout(operation: Promise<void>, message: string): Promise<void> {
    return this.withValueTimeout<void>(operation, message);
  }

  private withValueTimeout<T>(operation: Promise<T>, message: string,
    onLateResolve: (value: T) => void = (_value: T): void => {}): Promise<T> {
    return new Promise<T>((resolve: (value: T) => void,
      reject: (reason: Object) => void): void => {
      let settled: boolean = false;
      const timer: number = setTimeout((): void => {
        if (!settled) {
          settled = true;
          reject(new Error(message));
        }
      }, PLAYER_OPERATION_TIMEOUT_MS);
      operation.then((value: T): void => {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          resolve(value);
        } else {
          try {
            onLateResolve(value);
          } catch (_cleanupError) {
          }
        }
      }).catch((error: Object): void => {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          reject(this.toError(error));
        }
      });
    });
  }

  /**
   * 摘掉当前播放器并归还资源。返回的 Promise 在原生 release 落定或超时后完成，
   * 这样 reset()/teardown() 的等待才有意义，保留的 fd 也能等到播放器真正释放后再关。
   */
  private detachCurrentPlayer(): Promise<void> {
    const player: media.AVPlayer | null = this.player;
    const retained: fileIo.File | null = this.retainedFile;
    this.player = null;
    this.retainedFile = null;
    this.sourceGeneration = -1;
    this.preparingGeneration = -1;
    this.pendingResumeMs = 0;
    this.videoWidthValue = 0;
    this.videoHeightValue = 0;
    if (player === null) {
      this.listeners = null;
      if (retained !== null) {
        this.closeFile(retained);
      }
      return Promise.resolve();
    }
    this.unsubscribe(player);
    return this.releasePlayerOnce(player).then((): void => {
      if (retained !== null) {
        this.closeFile(retained);
      }
    });
  }

  /** 幂等释放：同一实例只调用一次 release()，并在有界等待后归还槽位。 */
  private releasePlayerOnce(player: media.AVPlayer): Promise<void> {
    if (this.releasingPlayers.includes(player) || this.releasedPlayers.has(player)) {
      return Promise.resolve();
    }
    this.releasingPlayers.push(player);
    return new Promise<void>((resolve: () => void): void => {
      let settled: boolean = false;
      let timer: number = -1;
      const finish = (): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer >= 0) {
          clearTimeout(timer);
        }
        this.markPlayerReleased(player);
        resolve();
      };
      timer = setTimeout(finish, PLAYER_RELEASE_WAIT_MS);
      player.release().then(finish).catch(finish);
    });
  }

  /** 只记弱引用：历史播放器不能因为「作为墓碑」而活到控制器生命周期的末尾。 */
  private markPlayerReleased(player: media.AVPlayer): void {
    this.removeReleasingPlayer(player);
    this.releasedPlayers.add(player);
  }

  private removeReleasingPlayer(player: media.AVPlayer): void {
    const index: number = this.releasingPlayers.indexOf(player);
    if (index >= 0) {
      this.releasingPlayers.splice(index, 1);
    }
  }

  private unsubscribe(player: media.AVPlayer): void {
    const stored: PlayerListeners | null = this.listeners;
    const listeners: PlayerListeners | null = stored !== null && stored.player === player ? stored : null;
    if (listeners !== null) {
      this.listeners = null;
    }
    try {
      player.off('stateChange');
      player.off('timeUpdate');
      player.off('durationUpdate');
      player.off('videoSizeChange');
      player.off('bufferingUpdate');
      player.off('error');
    } catch (_error) {
    }
  }

  private closeFile(file: fileIo.File): void {
    fileIo.close(file).catch((_error: Object): void => {
    });
  }
}
