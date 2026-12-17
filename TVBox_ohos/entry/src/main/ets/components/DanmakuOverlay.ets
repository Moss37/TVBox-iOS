import { DanmakuItem, DanmakuService } from '../services/DanmakuService';

class ActiveDanmaku {
  text: string;
  color: string;
  x: number;
  y: number;
  width: number;
  speedPxPerSec: number;
  mode: number;
  lifeSec: number;

  constructor(text: string, color: string, x: number, y: number, width: number,
    speedPxPerSec: number, mode: number) {
    this.text = text;
    this.color = color;
    this.x = x;
    this.y = y;
    this.width = width;
    this.speedPxPerSec = speedPxPerSec;
    this.mode = mode;
    this.lifeSec = 0;
  }
}

/**
 * 轻量 Canvas 弹幕覆盖层，对齐 iOS 2.0 `DanmakuOverlayView`：
 * - 响应 `DanmakuService` 的开关、字号、速度、透明度、显示区域占比；
 * - 随 `currentTimeSec` 增量发射弹幕，拖动进度条自动清空并重定位游标；
 * - `HitTestMode.None` 不拦截播放器点击与手势。
 */
@Component
export struct DanmakuOverlay {
  @Prop items: DanmakuItem[] = [];
  @Prop @Watch('onTimeChange') currentTimeSec: number = 0;
  @Prop danmakuEnabled: boolean = true;
  @Prop playing: boolean = true;
  @Prop @Watch('onSettingsChange') settingsVersion: number = 0;

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private activeList: ActiveDanmaku[] = [];
  private cursorIndex: number = 0;
  private lastTimeSec: number = -1;
  private canvasWidth: number = 0;
  private canvasHeight: number = 0;
  private timerId: number = -1;
  private lastTickMs: number = 0;
  private mounted: boolean = false;
  private trackLastRight: number[] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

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

  private onSettingsChange(): void {
    if (!this.danmakuEnabled) {
      this.activeList = [];
      this.clearCanvas();
    }
  }

  private onTimeChange(): void {
    if (!this.danmakuEnabled || this.items.length === 0) {
      return;
    }
    const nowSec: number = this.currentTimeSec;
    // 检测用户拖动进度条（回跳或前跳超过 2.5s）
    if (this.lastTimeSec < 0 || Math.abs(nowSec - this.lastTimeSec) > 2.5) {
      this.activeList = [];
      this.cursorIndex = this.findStartIndex(nowSec);
      this.lastTimeSec = nowSec;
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

  private spawnDueItems(nowSec: number): void {
    if (this.canvasWidth <= 0 || this.canvasHeight <= 0) {
      return;
    }
    const fontSize: number = DanmakuService.fontSize;
    const rowHeight: number = fontSize + 10;
    const maxAreaHeight: number = Math.max(rowHeight, this.canvasHeight * DanmakuService.areaRatio);
    const trackCount: number = Math.max(1, Math.min(10, Math.floor(maxAreaHeight / rowHeight)));
    const baseSpeed: number = (130 + this.canvasWidth * 0.08) * DanmakuService.speed;

    let spawnedInTick: number = 0;
    while (this.cursorIndex < this.items.length && spawnedInTick < 6) {
      const it: DanmakuItem = this.items[this.cursorIndex];
      if (it.timeSec > nowSec + 0.15) {
        break;
      }
      this.cursorIndex = this.cursorIndex + 1;
      if (nowSec - it.timeSec > 1.5) {
        continue;
      }
      if (this.activeList.length >= 60) {
        break;
      }
      const textWidth: number = Math.max(40, it.text.length * fontSize * 0.95);
      // 选最不拥挤的轨道
      let bestTrack: number = spawnedInTick % trackCount;
      for (let t: number = 0; t < trackCount; t++) {
        if (this.trackLastRight[t] < this.canvasWidth - 24) {
          bestTrack = t;
          break;
        }
      }
      const y: number = 14 + bestTrack * rowHeight + fontSize;
      const startX: number = it.mode === 4 || it.mode === 5
        ? Math.max(12, (this.canvasWidth - textWidth) / 2)
        : this.canvasWidth + 10;
      const speed: number = it.mode === 4 || it.mode === 5 ? 0 : baseSpeed * (0.9 + (it.text.length % 5) * 0.05);
      this.activeList.push(new ActiveDanmaku(it.text, it.color, startX, y, textWidth, speed, it.mode));
      this.trackLastRight[bestTrack] = startX + textWidth;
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
    this.ctx.font = `bold ${fontSize}px sans-serif`;
    this.ctx.globalAlpha = alpha;
    this.ctx.lineWidth = 2.5;
    this.ctx.strokeStyle = '#CC000000';

    for (let t: number = 0; t < this.trackLastRight.length; t++) {
      this.trackLastRight[t] = 0;
    }

    const kept: ActiveDanmaku[] = [];
    const rowHeight: number = fontSize + 10;
    for (const d of this.activeList) {
      if (this.playing) {
        d.lifeSec = d.lifeSec + dtSec;
        if (d.mode !== 4 && d.mode !== 5) {
          d.x = d.x - d.speedPxPerSec * dtSec;
        }
      }
      const alive: boolean = d.mode === 4 || d.mode === 5
        ? d.lifeSec < 3.5
        : (d.x + d.width > -20);
      if (alive) {
        this.ctx.fillStyle = d.color;
        this.ctx.strokeText(d.text, d.x, d.y);
        this.ctx.fillText(d.text, d.x, d.y);
        const trackIdx: number = Math.max(0, Math.min(9, Math.floor((d.y - fontSize - 14) / rowHeight)));
        const rightEdge: number = d.x + d.width;
        if (rightEdge > this.trackLastRight[trackIdx]) {
          this.trackLastRight[trackIdx] = rightEdge;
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
