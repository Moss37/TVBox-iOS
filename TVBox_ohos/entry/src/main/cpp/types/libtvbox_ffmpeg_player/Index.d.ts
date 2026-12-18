export interface NativePlayerEvent {
  readonly generation: number;
  readonly state: string;
  readonly videoWidth: number;
  readonly videoHeight: number;
  readonly errorCode: number;
  readonly errorMessage: string;
  readonly fps?: number;
  readonly droppedFps?: number;
}

export type NativePlayerEventCallback = (event: NativePlayerEvent) => void;

export interface TvboxFfmpegPlayerModule {
  setEventCallback(callback: NativePlayerEventCallback): void;
  setSurfaceId(surfaceId: string): void;
  clearSurfaceId(surfaceId?: string): void;
  setScaleMode(mode: number): void;
  setHeaders(headersCrLf: string): void;
  play(url: string, userAgent: string, proxyUrl: string, generation: number, timeoutMs: number): void;
  pause(): void;
  resume(): void;
  seek(positionMs: number): void;
  stop(released?: boolean): void;
  getPositionMs(): number;
  getDurationMs(): number;
  getBytesRead(): number;
  shutdown(): void;
}

declare const tvboxFfmpegPlayer: TvboxFfmpegPlayerModule;
export default tvboxFfmpegPlayer;
