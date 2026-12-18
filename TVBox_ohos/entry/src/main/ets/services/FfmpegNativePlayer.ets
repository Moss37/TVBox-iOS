import { BusinessError } from '@kit.BasicServicesKit';
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import tvboxFfmpegPlayer, { NativePlayerEvent } from 'libtvbox_ffmpeg_player.so';

const DEFAULT_TIMEOUT_MS: number = 15000;
const PROGRESS_POLL_MS: number = 500;

export interface FfmpegPlayerCallbacks {
  onStateChange: (state: media.AVPlayerState, sourceToken: number) => void;
  onTimeUpdate: (positionMs: number, sourceToken: number) => void;
  onDurationUpdate: (durationMs: number, sourceToken: number) => void;
  onVideoSizeChange: (width: number, height: number, sourceToken: number) => void;
  onBufferingChange: (buffering: boolean, sourceToken: number) => void;
  onError: (error: BusinessError, sourceToken: number) => void;
}

let activeNativeOwner: FfmpegNativePlayer | null = null;
let nativeGenerationSeq: number = 100;

/**
 * 基于 m3utv_ohos FFmpeg + GLES3 + OHAudio 原生内核的第二播放器封装。
 * 对外输出与 AVPlayer 一致的状态机与回调，供 PlaybackController 无缝切换。
 */
export class FfmpegNativePlayer {
  private callbacks: FfmpegPlayerCallbacks;
  private surfaceId: string = '';
  private scaleMode: number = 0; // 0=FIT, 1=FILL, 2=ZOOM
  private currentToken: number = 0;
  private nativeGen: number = 0;
  private stateValue: media.AVPlayerState = 'idle';
  private positionValue: number = 0;
  private durationValue: number = 0;
  private videoWidthValue: number = 0;
  private videoHeightValue: number = 0;
  private fpsValue: number = 0;
  private pendingResumeMs: number = 0;
  private pollTimer: number = -1;
  private playingUrl: string = '';
  private playingHeaders: Record<string, string> = {};
  private startedForCurrentSource: boolean = false;

  constructor(callbacks: FfmpegPlayerCallbacks) {
    this.callbacks = callbacks;
  }

  setCallbacks(callbacks: FfmpegPlayerCallbacks): void {
    this.callbacks = callbacks;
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

  get videoWidth(): number {
    return this.videoWidthValue;
  }

  get videoHeight(): number {
    return this.videoHeightValue;
  }

  get currentFps(): number {
    return this.fpsValue;
  }

  getBytesRead(): number {
    if (activeNativeOwner !== this) {
      return 0;
    }
    try {
      return tvboxFfmpegPlayer.getBytesRead();
    } catch (_e) {
      return 0;
    }
  }

  setSurfaceId(surfaceId: string): void {
    this.surfaceId = surfaceId.trim();
    if (this.surfaceId.length > 0 && activeNativeOwner === this) {
      try {
        tvboxFfmpegPlayer.setSurfaceId(this.surfaceId);
      } catch (_e) {
      }
      if (!this.startedForCurrentSource && this.playingUrl.length > 0) {
        this.launchNativePlay();
      }
    }
  }

  setVideoScaleType(type: media.VideoScaleType): void {
    this.scaleMode = type === media.VideoScaleType.VIDEO_SCALE_TYPE_FIT_CROP ? 2 : 0;
    if (activeNativeOwner === this) {
      try {
        tvboxFfmpegPlayer.setScaleMode(this.scaleMode);
      } catch (_e) {
      }
    }
  }

  load(token: number, rawUrl: string, headers: Record<string, string>, resumeMs: number): void {
    const url: string = rawUrl.trim();
    if (url.length === 0) {
      throw new Error('播放地址为空');
    }
    this.stopInternal(false);
    activeNativeOwner = this;
    this.currentToken = token;
    this.playingUrl = url;
    this.playingHeaders = headers;
    this.pendingResumeMs = Math.max(0, Math.round(resumeMs));
    this.positionValue = 0;
    this.durationValue = 0;
    this.videoWidthValue = 0;
    this.videoHeightValue = 0;
    this.fpsValue = 0;
    this.startedForCurrentSource = false;
    this.stateValue = 'initialized';

    try {
      hilog.info(0x0000, 'TVBoxFFmpeg', 'load token=%{public}d surface=%{public}s url=%{public}s', token, this.surfaceId, url);
      tvboxFfmpegPlayer.setEventCallback((event: NativePlayerEvent): void => {
        this.handleNativeEvent(event);
      });
      tvboxFfmpegPlayer.setScaleMode(this.scaleMode);
      if (this.surfaceId.length > 0) {
        tvboxFfmpegPlayer.setSurfaceId(this.surfaceId);
        this.launchNativePlay();
      }
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : `${e}`;
      hilog.error(0x0000, 'TVBoxFFmpeg', 'load exception: %{public}s', msg);
      this.emitError(-1, msg);
    }
  }

  private launchNativePlay(): void {
    if (this.playingUrl.length === 0 || activeNativeOwner !== this) {
      return;
    }
    this.startedForCurrentSource = true;
    nativeGenerationSeq += 1;
    const gen: number = nativeGenerationSeq;
    this.nativeGen = gen;

    let userAgent: string = '';
    const headerLines: string[] = [];
    const keys: string[] = Object.keys(this.playingHeaders);
    for (let i: number = 0; i < keys.length; i++) {
      const k: string = keys[i];
      const v: string = this.playingHeaders[k] ?? '';
      if (v.length === 0) {
        continue;
      }
      if (k.toLowerCase() === 'user-agent') {
        userAgent = v;
      } else {
        headerLines.push(`${k}: ${v}`);
      }
    }
    const headersCrLf: string = headerLines.length > 0 ? `${headerLines.join('\r\n')}\r\n` : '';
    let playUrl: string = this.playingUrl;
    if (playUrl.toLowerCase().startsWith('file://')) {
      playUrl = this.decodeFileUrl(playUrl);
    }

    try {
      hilog.info(0x0000, 'TVBoxFFmpeg', 'play gen=%{public}d ua=%{public}s headersLen=%{public}d url=%{public}s',
        gen, userAgent, headersCrLf.length, playUrl);
      tvboxFfmpegPlayer.setHeaders(headersCrLf);
      tvboxFfmpegPlayer.play(playUrl, userAgent, '', gen, DEFAULT_TIMEOUT_MS);
      this.startProgressPoll();
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : `${e}`;
      hilog.error(0x0000, 'TVBoxFFmpeg', 'play exception: %{public}s', msg);
      this.emitError(-1, msg);
    }
  }

  play(): void {
    if (activeNativeOwner !== this) {
      return;
    }
    try {
      tvboxFfmpegPlayer.resume();
    } catch (_e) {
    }
  }

  pause(): void {
    if (activeNativeOwner !== this) {
      return;
    }
    try {
      tvboxFfmpegPlayer.pause();
    } catch (_e) {
    }
  }

  seek(positionMs: number): void {
    const target: number = Math.max(0, Math.round(positionMs));
    if (activeNativeOwner !== this || !this.startedForCurrentSource) {
      this.pendingResumeMs = target;
      return;
    }
    try {
      tvboxFfmpegPlayer.seek(target);
      this.positionValue = target;
      this.callbacks.onTimeUpdate(target, this.currentToken);
    } catch (_e) {
    }
  }

  stop(released: boolean): void {
    this.stopInternal(released);
    this.stateValue = released ? 'released' : 'idle';
    this.positionValue = 0;
    this.durationValue = 0;
    this.videoWidthValue = 0;
    this.videoHeightValue = 0;
    this.fpsValue = 0;
  }

  private stopInternal(released: boolean): void {
    this.stopProgressPoll();
    this.playingUrl = '';
    this.startedForCurrentSource = false;
    this.nativeGen = 0;
    if (activeNativeOwner === this) {
      try {
        tvboxFfmpegPlayer.stop(released);
        if (released && this.surfaceId.length > 0) {
          tvboxFfmpegPlayer.clearSurfaceId(this.surfaceId);
        }
      } catch (_e) {
      }
      if (released) {
        activeNativeOwner = null;
      }
    }
  }

  private startProgressPoll(): void {
    this.stopProgressPoll();
    this.pollTimer = setInterval((): void => {
      if (activeNativeOwner !== this || this.nativeGen <= 0) {
        return;
      }
      if (this.stateValue !== 'playing' && this.stateValue !== 'paused' && this.stateValue !== 'prepared') {
        return;
      }
      try {
        const dur: number = tvboxFfmpegPlayer.getDurationMs();
        if (dur > 0 && dur !== this.durationValue) {
          this.durationValue = dur;
          this.callbacks.onDurationUpdate(dur, this.currentToken);
        }
        const pos: number = tvboxFfmpegPlayer.getPositionMs();
        if (pos >= 0 && pos !== this.positionValue) {
          this.positionValue = pos;
          this.callbacks.onTimeUpdate(pos, this.currentToken);
        }
      } catch (_e) {
      }
    }, PROGRESS_POLL_MS);
  }

  private stopProgressPoll(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private handleNativeEvent(event: NativePlayerEvent): void {
    if (activeNativeOwner !== this) {
      return;
    }
    if (event.state === 'fps') {
      const sampled: number = event.fps ?? 0;
      if (Number.isFinite(sampled) && sampled >= 0) {
        this.fpsValue = Math.round(sampled);
      }
      return;
    }
    hilog.info(0x0000, 'TVBoxFFmpeg', 'event gen=%{public}d/%{public}d state=%{public}s size=%{public}dx%{public}d err=%{public}d:%{public}s',
      event.generation, this.nativeGen, event.state, event.videoWidth, event.videoHeight, event.errorCode, event.errorMessage);
    if (event.generation !== this.nativeGen) {
      return;
    }
    const token: number = this.currentToken;
    if (event.videoWidth > 0 && event.videoHeight > 0 &&
      (event.videoWidth !== this.videoWidthValue || event.videoHeight !== this.videoHeightValue)) {
      this.videoWidthValue = event.videoWidth;
      this.videoHeightValue = event.videoHeight;
      try {
        this.callbacks.onVideoSizeChange(event.videoWidth, event.videoHeight, token);
      } catch (_e) {
      }
    }

    if (event.state === 'buffering') {
      try {
        this.callbacks.onBufferingChange(true, token);
      } catch (_e) {
      }
      return;
    }

    if (event.state === 'error') {
      this.stateValue = 'error';
      this.emitError(event.errorCode || -1, event.errorMessage || 'FFmpeg 播放失败');
      return;
    }

    const mapped: media.AVPlayerState | null = this.mapState(event.state);
    if (mapped === null) {
      return;
    }
    this.stateValue = mapped;
    if (mapped === 'prepared') {
      try {
        const dur: number = tvboxFfmpegPlayer.getDurationMs();
        if (dur > 0) {
          this.durationValue = dur;
          this.callbacks.onDurationUpdate(dur, token);
        }
      } catch (_e) {
      }
      if (this.pendingResumeMs > 0) {
        const target: number = this.pendingResumeMs;
        this.pendingResumeMs = 0;
        try {
          tvboxFfmpegPlayer.seek(target);
        } catch (_e) {
        }
      }
    } else if (mapped === 'playing') {
      try {
        this.callbacks.onBufferingChange(false, token);
      } catch (_e) {
      }
    }
    try {
      this.callbacks.onStateChange(mapped, token);
    } catch (_e) {
    }
  }

  private mapState(nativeState: string): media.AVPlayerState | null {
    switch (nativeState) {
      case 'ready': return 'prepared';
      case 'playing': return 'playing';
      case 'paused': return 'paused';
      case 'completed': return 'completed';
      case 'released': return 'released';
      case 'idle': return 'idle';
      default: return null;
    }
  }

  private emitError(code: number, message: string): void {
    const err: BusinessError = {
      code: code,
      message: message,
      name: 'FfmpegPlaybackError'
    } as BusinessError;
    try {
      this.callbacks.onError(err, this.currentToken);
    } catch (_e) {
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
    } catch (_e) {
      return encodedPath;
    }
  }
}
