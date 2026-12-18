import { DanmakuItem, DanmakuService } from '../services/DanmakuService';

class ActiveDanmaku {
  text: string;
  color: string;
  x: number;
  y: number;
  width: number;
  speedVpPerSec: number;
  mode: number;
  lifeSec: number;
  track: number;

  constructor(text: string, color: string, x: number, y: number, width: number,
    speedVpPerSec: number, mode: number, track: number) {
    this.text = text;
    this.color = color;
    this.x = x;
    this.y = y;
    this.width = width;
    this.speedVpPerSec = speedVpPerSec;
    this.mode = mode;
    this.lifeSec = 0;
    this.track = track;
  }
}

/**
 * Canvas 弹幕覆盖层，对齐 iOS 2.0 `DanmakuOverlayView`：
 * - 支持滚动（mode=1）、底部固定（mode=4）、顶部固定（mode=5）三种弹幕；
 * - 使用 `vp` 字体单位，4K/高 DPI 屏下字号与描边清晰锐利；
 * - 响应 `DanmakuService` 的开关、字号、速度、透明度、显示区域占比与播放器倍速；
 * - 支持异步加载弹幕到达后自动重定位、拖动进度条清空重排，以及无总时长流相对时钟兜底；
 * - `HitTestMode.None` 不拦截播放器点击与手势。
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
  private timerId: number = -1;
  private lastTickMs: number = 0;
  private mounted: boolean = false;
  private trackLastRight: number[] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

  aboutToAppear(): void {
    this.mounted = true;
    this.lastTickMs = Date.now();
    this.startLoop();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    this.activeList = [];
  }

  private onItemsChange(): void {
    this.activeList = [];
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
      this.activeList = [];
      this.clearCanvas();
    }
  }

  private shouldUseRelativeClock(nowSec: number): boolean {
    if (this.items.length === 0) {
      return false;
    }
    const maxItemSec: number = this.items[this.items.length - 1].timeSec;
    // 无总时长流（如 HLS 直播/测试流）PTS 可能从数小时起步，改用相对播放时长循环驱动弹幕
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
    // 检测用户拖动进度条（回跳或前跳超过 2.5s）
    if (this.lastTimeSec < 0 || Math.abs(nowSec - this.lastTimeSec) > 2.5) {
      this.activeList = [];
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

  private measureDanmakuWidth(text: string, fontSize: number): number {
    try {
      this.ctx.font = `bold ${fontSize}vp sans-serif`;
      const m = this.ctx.measureText(text);
      if (m && Number.isFinite(m.width) && m.width > 0) {
        return m.width;
      }
    } catch (_e) {
    }
    return Math.max(40, text.length * fontSize * 0.95);
  }

  private spawnDueItems(nowSec: number): void {
    if (this.canvasWidth <= 0 || this.canvasHeight <= 0 || !this.danmakuEnabled) {
      return;
    }
    const fontSize: number = DanmakuService.fontSize;
    const rowHeight: number = fontSize + 12;
    const maxAreaHeight: number = Math.max(rowHeight, this.canvasHeight * DanmakuService.areaRatio);
    const trackCount: number = Math.max(1, Math.min(this.trackLastRight.length, Math.floor(maxAreaHeight / rowHeight)));
    const rate: number = Math.max(0.5, Math.min(2.0, this.playbackRate));
    const baseSpeed: number = (130 + this.canvasWidth * 0.11) * DanmakuService.speed * rate;

    let spawnedInTick: number = 0;
    while (this.cursorIndex < this.items.length && spawnedInTick < 8) {
      const it: DanmakuItem = this.items[this.cursorIndex];
      if (it.timeSec > nowSec + 0.2) {
        break;
      }
      this.cursorIndex = this.cursorIndex + 1;
      if (nowSec - it.timeSec > 2.0) {
        continue;
      }
      if (this.activeList.length >= 64) {
        break;
      }
      const textWidth: number = this.measureDanmakuWidth(it.text, fontSize);
      const isStatic: boolean = it.mode === 4 || it.mode === 5;
      let bestTrack: number = spawnedInTick % trackCount;
      if (!isStatic) {
        for (let t: number = 0; t < trackCount; t++) {
          if (this.trackLastRight[t] < this.canvasWidth - 36) {
            bestTrack = t;
            break;
          }
        }
      }
      let y: number = 36 + bestTrack * rowHeight + fontSize;
      if (it.mode === 4) {
        // 底部固定弹幕
        const bottomTrack: number = spawnedInTick % Math.min(3, trackCount);
        y = Math.max(fontSize + 36, this.canvasHeight - 86 - bottomTrack * rowHeight);
      } else if (it.mode === 5) {
        // 顶部固定弹幕：避开滚动弹幕首行
        const topTrack: number = Math.min(trackCount - 1, 1 + (spawnedInTick % Math.min(2, trackCount)));
        y = 36 + topTrack * rowHeight + fontSize;
      }
      const startX: number = isStatic
        ? Math.max(12, (this.canvasWidth - textWidth) / 2)
        : this.canvasWidth + 12;
      const speed: number = isStatic ? 0 : baseSpeed * (0.92 + (it.text.length % 5) * 0.04);
      this.activeList.push(new ActiveDanmaku(it.text, it.color, startX, y, textWidth, speed, it.mode, bestTrack));
      if (!isStatic) {
        this.trackLastRight[bestTrack] = startX + textWidth;
      }
      spawnedInTick = spawnedInTick + 1;
    }
  }

  private startLoop(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
    }
    this.timerId = setInterval((): void => {
      if (!this.mounted) {
        return;
      }
      const now: number = Date.now();
      const dtSec: number = Math.min(0.1, Math.max(0.01, (now - this.lastTickMs) / 1000));
      this.lastTickMs = now;
      if (this.danmakuEnabled && this.playing && this.items.length > 0 && this.useRelativeClock) {
        this.localClockSec = this.localClockSec + dtSec * Math.max(0.5, Math.min(2.0, this.playbackRate));
        const maxItemSec: number = this.items[this.items.length - 1].timeSec;
        if (maxItemSec > 0 && this.localClockSec > maxItemSec + 4) {
          this.localClockSec = 0;
          this.cursorIndex = 0;
        }
        this.spawnDueItems(this.localClockSec);
      }
      this.stepAndRender(dtSec);
    }, 33);
  }

  private clearCanvas(): void {
    if (this.canvasWidth > 0 && this.canvasHeight > 0) {
      this.ctx.clearRect(0, 0, this.canvasWidth, this.canvasHeight);
    }
  }

  private stepAndRender(dtSec: number): void {
    if (this.canvasWidth <= 0 || this.canvasHeight <= 0) {
      return;
    }
    this.ctx.clearRect(0, 0, this.canvasWidth, this.canvasHeight);
    if (!this.danmakuEnabled || this.activeList.length === 0) {
      return;
    }
    const fontSize: number = DanmakuService.fontSize;
    const alpha: number = DanmakuService.alpha;
    const speedScale: number = DanmakuService.speed * Math.max(0.5, Math.min(2.0, this.playbackRate));
    this.ctx.font = `bold ${fontSize}vp sans-serif`;
    this.ctx.globalAlpha = alpha;
    this.ctx.lineWidth = 3;
    this.ctx.strokeStyle = '#CC000000';

    for (let t: number = 0; t < this.trackLastRight.length; t++) {
      this.trackLastRight[t] = 0;
    }

    const kept: ActiveDanmaku[] = [];
    for (const d of this.activeList) {
      const isStatic: boolean = d.mode === 4 || d.mode === 5;
      if (this.playing) {
        d.lifeSec = d.lifeSec + dtSec;
        if (!isStatic) {
          d.x = d.x - d.speedVpPerSec * dtSec;
        }
      }
      const alive: boolean = isStatic
        ? d.lifeSec < (3.8 / Math.max(0.6, speedScale))
        : (d.x + d.width > -24);
      if (alive) {
        this.ctx.fillStyle = d.color;
        this.ctx.strokeText(d.text, d.x, d.y);
        this.ctx.fillText(d.text, d.x, d.y);
        if (!isStatic && d.track >= 0 && d.track < this.trackLastRight.length) {
          const rightEdge: number = d.x + d.width;
          if (rightEdge > this.trackLastRight[d.track]) {
            this.trackLastRight[d.track] = rightEdge;
          }
        }
        kept.push(d);
      }
    }
    this.activeList = kept;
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
