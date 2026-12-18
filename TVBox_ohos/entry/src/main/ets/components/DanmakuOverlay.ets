import { displaySync } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DanmakuItem, DanmakuService } from '../services/DanmakuService';

const MAX_ACTIVE_DANMAKU: number = 100;
const MAX_TRACKS: number = 16;
const HORIZONTAL_GAP_VP: number = 28;

interface RasterizedDanmaku {
  width: number;
  height: number;
  bitmap: ImageBitmap | null;
}

class ActiveDanmaku {
  text: string;
  color: string;
  x: number;
  y: number;
  width: number;
  height: number;
  speedVpPerSec: number;
  mode: number;
  lifeSec: number;
  track: number;
  bitmap: ImageBitmap | null;

  constructor(text: string, color: string, x: number, y: number, width: number, height: number,
    speedVpPerSec: number, mode: number, track: number, bitmap: ImageBitmap | null) {
    this.text = text;
    this.color = color;
    this.x = x;
    this.y = y;
    this.width = width;
    this.height = height;
    this.speedVpPerSec = speedVpPerSec;
    this.mode = mode;
    this.lifeSec = 0;
    this.track = track;
    this.bitmap = bitmap;
  }

  dispose(): void {
    if (this.bitmap !== null) {
      try {
        this.bitmap.close();
      } catch (_e) {
      }
      this.bitmap = null;
    }
  }
}

/**
 * 高性能 VSync + 离屏位图缓存弹幕引擎：
 * - 通过 `@kit.ArkGraphics2D` `DisplaySync` 对齐系统 VSync（60fps），消除 `setInterval` 帧率抖动；
 * - 每条弹幕入场时通过 `OffscreenCanvas` 预渲染为 `ImageBitmap`，滚动帧仅执行 `drawImage` 纹理合成，
 *   避免海量弹幕下每帧重复矢量 `strokeText/fillText` 导致的掉帧卡顿；
 * - 物理防追尾轨道调度：海量并发时自动选空轨或优雅限流，杜绝重叠与追尾；
 * - 支持滚动（mode=1）、底部固定（mode=4）、顶部固定（mode=5），以及倍速/暂停/进度条跳转同步。
 */
@Component
export struct DanmakuOverlay {
  @Prop @Watch('onItemsChange') items: DanmakuItem[] = [];
  @Prop @Watch('onTimeChange') currentTimeSec: number = 0;
  @Prop durationSec: number = 0;
  @Prop danmakuEnabled: boolean = true;
  @Prop playing: boolean = true;
  @Prop playbackRate: number = 1.0;
  @Prop @Watch('onSettingsChange') settingsVersion: number = 0;

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private activeList: ActiveDanmaku[] = [];
  private cursorIndex: number = 0;
  private lastTimeSec: number = -1;
  private localClockSec: number = 0;
  private useRelativeClock: boolean = false;
  private canvasWidth: number = 0;
  private canvasHeight: number = 0;
  private syncObj: displaySync.DisplaySync | null = null;
  private fallbackTimerId: number = -1;
  private lastTimestampNs: number = 0;
  private lastFallbackMs: number = 0;
  private mounted: boolean = false;
  private canvasDirty: boolean = false;
  private lastRenderedFontSize: number = -1;
  private trackTails: (ActiveDanmaku | null)[] = [];
  private topTrackOccupiedUntil: number[] = [];
  private bottomTrackOccupiedUntil: number[] = [];

  // 性能统计（每秒打一次日志，便于压测观察海量弹幕帧率）
  private perfFrameCount: number = 0;
  private perfWindowStartMs: number = 0;

  aboutToAppear(): void {
    this.mounted = true;
    this.resetTrackArrays();
    this.lastRenderedFontSize = DanmakuService.fontSize;
    this.startFrameLoop();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.stopFrameLoop();
    this.clearActiveList();
  }

  private resetTrackArrays(): void {
    this.trackTails = [];
    this.topTrackOccupiedUntil = [];
    this.bottomTrackOccupiedUntil = [];
    for (let i: number = 0; i < MAX_TRACKS; i++) {
      this.trackTails.push(null);
      this.topTrackOccupiedUntil.push(0);
      this.bottomTrackOccupiedUntil.push(0);
    }
  }

  private clearActiveList(): void {
    for (let i: number = 0; i < this.activeList.length; i++) {
      this.activeList[i].dispose();
    }
    this.activeList = [];
    this.resetTrackArrays();
  }

  private onItemsChange(): void {
    this.clearActiveList();
    this.localClockSec = 0;
    this.lastTimeSec = -1;
    this.useRelativeClock = this.shouldUseRelativeClock(this.currentTimeSec);
    const effectiveSec: number = this.useRelativeClock ? this.localClockSec : this.currentTimeSec;
    this.cursorIndex = this.findStartIndex(Math.max(0, effectiveSec - 0.5));
    if (this.danmakuEnabled && this.items.length > 0 && this.canvasWidth > 0) {
      this.spawnDueItems(effectiveSec);
    }
  }

  private onSettingsChange(): void {
    if (!this.danmakuEnabled) {
      this.clearActiveList();
      this.clearCanvas();
      return;
    }
    const newFontSize: number = DanmakuService.fontSize;
    if (newFontSize !== this.lastRenderedFontSize) {
      this.lastRenderedFontSize = newFontSize;
      // 字号变化时重新生成当前屏幕弹幕的离屏位图，即时生效
      for (let i: number = 0; i < this.activeList.length; i++) {
        const d: ActiveDanmaku = this.activeList[i];
        d.dispose();
        const built = this.rasterizeDanmaku(d.text, d.color, newFontSize);
        d.width = built.width;
        d.height = built.height;
        d.bitmap = built.bitmap;
      }
      this.canvasDirty = true;
    }
  }

  private shouldUseRelativeClock(nowSec: number): boolean {
    if (this.items.length === 0) {
      return false;
    }
    const maxItemSec: number = this.items[this.items.length - 1].timeSec;
    return this.durationSec <= 0 && nowSec > maxItemSec + 30;
  }

  private onTimeChange(): void {
    if (!this.danmakuEnabled || this.items.length === 0) {
      return;
    }
    const nowSec: number = this.currentTimeSec;
    this.useRelativeClock = this.shouldUseRelativeClock(nowSec);
    if (this.useRelativeClock) {
      return;
    }
    if (this.lastTimeSec < 0 || Math.abs(nowSec - this.lastTimeSec) > 2.5) {
      this.clearActiveList();
      this.cursorIndex = this.findStartIndex(Math.max(0, nowSec - 0.5));
      this.lastTimeSec = nowSec;
      this.spawnDueItems(nowSec);
      return;
    }
    this.lastTimeSec = nowSec;
    this.spawnDueItems(nowSec);
  }

  private findStartIndex(sec: number): number {
    let lo: number = 0;
    let hi: number = this.items.length;
    while (lo < hi) {
      const mid: number = (lo + hi) >> 1;
      if (this.items[mid].timeSec < sec) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  private rasterizeDanmaku(text: string, color: string, fontSize: number): RasterizedDanmaku {
    const padX: number = 6;
    const padY: number = 4;
    const lineH: number = Math.ceil(fontSize * 1.35) + padY * 2;
    let textW: number = Math.max(40, text.length * fontSize * 0.95);
    try {
      this.ctx.font = `bold ${fontSize}vp sans-serif`;
      const measured = this.ctx.measureText(text);
      if (measured && Number.isFinite(measured.width) && measured.width > 0) {
        textW = Math.ceil(measured.width);
      }
    } catch (_e) {
    }
    const bmpW: number = Math.max(16, Math.min(2048, textW + padX * 2));
    const bmpH: number = Math.max(16, lineH);
    try {
      const off: OffscreenCanvas = new OffscreenCanvas(bmpW, bmpH);
      const offCtx: OffscreenCanvasRenderingContext2D = off.getContext('2d', this.settings);
      offCtx.font = `bold ${fontSize}vp sans-serif`;
      offCtx.textBaseline = 'middle';
      offCtx.lineJoin = 'round';
      offCtx.lineWidth = 3;
      offCtx.strokeStyle = '#CC000000';
      offCtx.fillStyle = color;
      const midY: number = bmpH / 2;
      offCtx.strokeText(text, padX, midY);
      offCtx.fillText(text, padX, midY);
      const bmp: ImageBitmap = off.transferToImageBitmap();
      return { width: bmpW, height: bmpH, bitmap: bmp };
    } catch (_e) {
      return { width: bmpW, height: bmpH, bitmap: null };
    }
  }

  private findScrollTrack(trackCount: number, newWidth: number, newSpeed: number): number {
    const cw: number = this.canvasWidth;
    for (let t: number = 0; t < trackCount; t++) {
      const tail: ActiveDanmaku | null = this.trackTails[t];
      if (tail === null) {
        return t;
      }
      const tailRight: number = tail.x + tail.width;
      // 1. 尾部必须完全进入屏幕并留出间距
      if (tailRight + HORIZONTAL_GAP_VP > cw) {
        continue;
      }
      // 2. 物理防追尾：新弹幕左缘到达屏幕左侧前不能追上旧弹幕右缘
      if (newSpeed > tail.speedVpPerSec && tail.speedVpPerSec > 0) {
        const tailTimeToClear: number = Math.max(0, tailRight) / tail.speedVpPerSec;
        const newTimeToLeft: number = cw / newSpeed;
        if (tailTimeToClear > newTimeToLeft) {
          continue;
        }
      }
      return t;
    }
    return -1;
  }

  private spawnDueItems(nowSec: number): void {
    if (this.canvasWidth <= 0 || this.canvasHeight <= 0 || !this.danmakuEnabled) {
      return;
    }
    const fontSize: number = DanmakuService.fontSize;
    const rowHeight: number = Math.ceil(fontSize * 1.4) + 10;
    const maxAreaHeight: number = Math.max(rowHeight, (this.canvasHeight - 48) * DanmakuService.areaRatio);
    const trackCount: number = Math.max(1, Math.min(MAX_TRACKS, Math.floor(maxAreaHeight / rowHeight)));
    const rate: number = Math.max(0.5, Math.min(2.0, this.playbackRate));
    const baseSpeed: number = (135 + this.canvasWidth * 0.115) * DanmakuService.speed * rate;
    const nowWallMs: number = Date.now();

    let spawnedInTick: number = 0;
    // 单帧最多光栅化 6 条新弹幕，避免突发大量弹幕时尖峰卡顿
    while (this.cursorIndex < this.items.length && spawnedInTick < 6) {
      const it: DanmakuItem = this.items[this.cursorIndex];
      if (it.timeSec > nowSec + 0.15) {
        break;
      }
      this.cursorIndex = this.cursorIndex + 1;
      if (nowSec - it.timeSec > 1.8) {
        continue;
      }
      if (this.activeList.length >= MAX_ACTIVE_DANMAKU) {
        continue;
      }

      const isStatic: boolean = it.mode === 4 || it.mode === 5;
      const speed: number = isStatic ? 0 : baseSpeed * (0.94 + (it.text.length % 4) * 0.04);
      const approxWidth: number = Math.max(40, it.text.length * fontSize * 0.95) + 12;

      let chosenTrack: number = -1;
      if (it.mode === 5) {
        const limit: number = Math.min(3, trackCount);
        for (let t: number = 0; t < limit; t++) {
          if (this.topTrackOccupiedUntil[t] <= nowWallMs) {
            chosenTrack = t;
            this.topTrackOccupiedUntil[t] = nowWallMs + 3600;
            break;
          }
        }
      } else if (it.mode === 4) {
        const limit: number = Math.min(3, trackCount);
        for (let t: number = 0; t < limit; t++) {
          if (this.bottomTrackOccupiedUntil[t] <= nowWallMs) {
            chosenTrack = t;
            this.bottomTrackOccupiedUntil[t] = nowWallMs + 3600;
            break;
          }
        }
      } else {
        chosenTrack = this.findScrollTrack(trackCount, approxWidth, speed);
      }

      if (chosenTrack < 0) {
        // 轨道全满：优雅丢弃以保 60fps 与画面整洁
        continue;
      }

      const built = this.rasterizeDanmaku(it.text, it.color, fontSize);
      let y: number = 34 + chosenTrack * rowHeight;
      if (it.mode === 4) {
        y = Math.max(34, this.canvasHeight - 92 - chosenTrack * rowHeight - built.height);
      } else if (it.mode === 5) {
        y = 34 + Math.min(trackCount - 1, chosenTrack) * rowHeight;
      }
      const startX: number = isStatic
        ? Math.max(12, (this.canvasWidth - built.width) / 2)
        : this.canvasWidth + 8;

      const node: ActiveDanmaku = new ActiveDanmaku(
        it.text, it.color, startX, y, built.width, built.height, speed, it.mode, chosenTrack, built.bitmap
      );
      this.activeList.push(node);
      if (!isStatic) {
        this.trackTails[chosenTrack] = node;
      }
      spawnedInTick = spawnedInTick + 1;
    }
  }

  private startFrameLoop(): void {
    this.stopFrameLoop();
    try {
      const sync: displaySync.DisplaySync = displaySync.create();
      const range: ExpectedFrameRateRange = {
        expected: 60,
        min: 30,
        max: 60
      };
      sync.setExpectedFrameRateRange(range);
      sync.on('frame', (info: displaySync.IntervalInfo): void => {
        if (!this.mounted) {
          return;
        }
        let dtSec: number = 1 / 60;
        if (this.lastTimestampNs > 0 && info.timestamp > this.lastTimestampNs) {
          dtSec = Math.min(0.05, Math.max(0.004, (info.timestamp - this.lastTimestampNs) / 1000000000));
        }
        this.lastTimestampNs = info.timestamp;
        this.onFrameTick(dtSec);
      });
      sync.start();
      this.syncObj = sync;
      hilog.info(0x0000, 'TVBoxDanmaku', 'DisplaySync 60fps started');
    } catch (err) {
      hilog.warn(0x0000, 'TVBoxDanmaku', 'DisplaySync unavailable, fallback to 16ms timer: %{public}s', `${err}`);
      this.lastFallbackMs = Date.now();
      this.fallbackTimerId = setInterval((): void => {
        if (!this.mounted) {
          return;
        }
        const now: number = Date.now();
        const dtSec: number = Math.min(0.05, Math.max(0.008, (now - this.lastFallbackMs) / 1000));
        this.lastFallbackMs = now;
        this.onFrameTick(dtSec);
      }, 16);
    }
  }

  private stopFrameLoop(): void {
    if (this.syncObj !== null) {
      try {
        this.syncObj.stop();
        this.syncObj.off('frame');
      } catch (_e) {
      }
      this.syncObj = null;
    }
    if (this.fallbackTimerId >= 0) {
      clearInterval(this.fallbackTimerId);
      this.fallbackTimerId = -1;
    }
    this.lastTimestampNs = 0;
  }

  private onFrameTick(dtSec: number): void {
    if (this.canvasWidth <= 0 || this.canvasHeight <= 0) {
      return;
    }
    if (this.danmakuEnabled && this.playing && this.items.length > 0 && this.useRelativeClock) {
      this.localClockSec = this.localClockSec + dtSec * Math.max(0.5, Math.min(2.0, this.playbackRate));
      const maxItemSec: number = this.items[this.items.length - 1].timeSec;
      if (maxItemSec > 0 && this.localClockSec > maxItemSec + 3) {
        this.localClockSec = 0;
        this.cursorIndex = 0;
      }
      this.spawnDueItems(this.localClockSec);
    }

    if (!this.danmakuEnabled || this.activeList.length === 0) {
      if (this.canvasDirty) {
        this.clearCanvas();
        this.canvasDirty = false;
      }
      return;
    }

    if (!this.playing && !this.canvasDirty) {
      return;
    }

    this.stepAndRender(dtSec);
    this.recordPerfTick();
  }

  private recordPerfTick(): void {
    const now: number = Date.now();
    if (this.perfWindowStartMs === 0) {
      this.perfWindowStartMs = now;
      this.perfFrameCount = 0;
    }
    this.perfFrameCount += 1;
    if (now - this.perfWindowStartMs >= 2000) {
      const fps: number = Math.round(this.perfFrameCount * 1000 / Math.max(1, now - this.perfWindowStartMs));
      hilog.info(0x0000, 'TVBoxDanmaku', 'render fps=%{public}d active=%{public}d total=%{public}d',
        fps, this.activeList.length, this.items.length);
      this.perfWindowStartMs = now;
      this.perfFrameCount = 0;
    }
  }

  private clearCanvas(): void {
    if (this.canvasWidth > 0 && this.canvasHeight > 0) {
      this.ctx.clearRect(0, 0, this.canvasWidth, this.canvasHeight);
    }
  }

  private stepAndRender(dtSec: number): void {
    const ctx: CanvasRenderingContext2D = this.ctx;
    ctx.clearRect(0, 0, this.canvasWidth, this.canvasHeight);
    ctx.globalAlpha = DanmakuService.alpha;
    this.canvasDirty = true;

    const rate: number = Math.max(0.5, Math.min(2.0, this.playbackRate));
    const speedScale: number = DanmakuService.speed * rate;
    const staticLifetime: number = 3.6 / Math.max(0.6, speedScale);
    const fontSize: number = DanmakuService.fontSize;
    let fallbackFontApplied: boolean = false;

    let writeIdx: number = 0;
    const len: number = this.activeList.length;
    for (let i: number = 0; i < len; i++) {
      const d: ActiveDanmaku = this.activeList[i];
      const isStatic: boolean = d.mode === 4 || d.mode === 5;
      if (this.playing) {
        d.lifeSec = d.lifeSec + dtSec;
        if (!isStatic) {
          d.x = d.x - d.speedVpPerSec * dtSec;
        }
      }
      const alive: boolean = isStatic
        ? d.lifeSec < staticLifetime
        : (d.x + d.width > -16);

      if (alive) {
        if (d.bitmap !== null) {
          ctx.drawImage(d.bitmap, Math.round(d.x), Math.round(d.y));
        } else {
          if (!fallbackFontApplied) {
            ctx.font = `bold ${fontSize}vp sans-serif`;
            ctx.textBaseline = 'top';
            fallbackFontApplied = true;
          }
          ctx.fillStyle = d.color;
          ctx.fillText(d.text, Math.round(d.x), Math.round(d.y));
        }
        this.activeList[writeIdx] = d;
        writeIdx += 1;
      } else {
        if (!isStatic && d.track >= 0 && d.track < this.trackTails.length && this.trackTails[d.track] === d) {
          this.trackTails[d.track] = null;
        }
        d.dispose();
      }
    }
    this.activeList.length = writeIdx;
  }

  build() {
    Canvas(this.ctx)
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .onReady((): void => {
        this.canvasWidth = this.ctx.width;
        this.canvasHeight = this.ctx.height;
        if (this.danmakuEnabled && this.items.length > 0) {
          const effectiveSec: number = this.useRelativeClock ? this.localClockSec : this.currentTimeSec;
          this.spawnDueItems(effectiveSec);
        }
      })
      .onAreaChange((_old: Area, now: Area): void => {
        const w: number = Number(now.width);
        const h: number = Number(now.height);
        if (!isNaN(w) && w > 0) {
          this.canvasWidth = w;
        }
        if (!isNaN(h) && h > 0) {
          this.canvasHeight = h;
        }
      })
  }
}
