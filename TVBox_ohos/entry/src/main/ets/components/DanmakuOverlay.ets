import { hilog } from '@kit.PerformanceAnalysisKit';
import { DanmakuItem, DanmakuService } from '../services/DanmakuService';

const MAX_ACTIVE_DANMAKU: number = 64;
const MAX_TRACKS: number = 14;
const HORIZONTAL_GAP_VP: number = 28;
const SCHEDULER_INTERVAL_MS: number = 180;

class ActiveDanmakuModel {
  uid: string;
  text: string;
  color: string;
  fontSize: number;
  y: number;
  width: number;
  startX: number;
  endX: number;
  speedVpPerSec: number;
  durationMs: number;
  isStatic: boolean;
  track: number;
  spawnWallMs: number;
  expireWallMs: number;
  elapsedBeforePauseMs: number;

  constructor(
    uid: string,
    text: string,
    color: string,
    fontSize: number,
    y: number,
    width: number,
    startX: number,
    endX: number,
    speedVpPerSec: number,
    durationMs: number,
    isStatic: boolean,
    track: number,
    spawnWallMs: number
  ) {
    this.uid = uid;
    this.text = text;
    this.color = color;
    this.fontSize = fontSize;
    this.y = y;
    this.width = width;
    this.startX = startX;
    this.endX = endX;
    this.speedVpPerSec = speedVpPerSec;
    this.durationMs = durationMs;
    this.isStatic = isStatic;
    this.track = track;
    this.spawnWallMs = spawnWallMs;
    this.expireWallMs = spawnWallMs + durationMs + 150;
    this.elapsedBeforePauseMs = 0;
  }

  currentX(nowWallMs: number, isPlaying: boolean): number {
    if (this.isStatic) {
      return this.startX;
    }
    const elapsedMs: number = isPlaying
      ? (this.elapsedBeforePauseMs + Math.max(0, nowWallMs - this.spawnWallMs))
      : this.elapsedBeforePauseMs;
    return this.startX - (this.speedVpPerSec * elapsedMs) / 1000;
  }
}

/**
 * 单条弹幕 GPU 硬件属性动画节点：
 * - 入场时通过 `animateTo(Curve.Linear)` 将平移交给 `render_service` GPU 合成器独立执行；
 * - 开启 `renderGroup(true)` 让系统将文字与阴影缓存为单张离屏纹理，滚动全程 0 JS 回调、0 Canvas 重绘、0 IPC 纹理上传；
 * - 支持播放暂停时定格在当前精确位置，恢复后按剩余距离无缝续跑。
 */
@Component
struct DanmakuItemView {
  item: ActiveDanmakuModel = new ActiveDanmakuModel('', '', '#FFFFFF', 20, 0, 100, 0, 0, 100, 5000, false, 0, 0);
  @Prop @Watch('onPlayingChange') playing: boolean = true;
  @Prop alpha: number = 0.88;

  @State private tx: number = 0;
  private started: boolean = false;
  private resumeStartMs: number = 0;
  private accumulatedMs: number = 0;

  aboutToAppear(): void {
    this.tx = this.item.startX;
    this.accumulatedMs = 0;
    this.resumeStartMs = Date.now();
  }

  private runLinearMotion(remainingMs: number): void {
    if (this.item.isStatic || remainingMs <= 16) {
      return;
    }
    try {
      this.getUIContext().animateTo({
        duration: Math.max(16, Math.round(remainingMs)),
        curve: Curve.Linear,
        iterations: 1
      }, (): void => {
        this.tx = this.item.endX;
      });
    } catch (_e) {
      this.tx = this.item.endX;
    }
  }

  private onPlayingChange(): void {
    if (!this.started || this.item.isStatic) {
      return;
    }
    const now: number = Date.now();
    if (!this.playing) {
      this.accumulatedMs = Math.min(this.item.durationMs, this.accumulatedMs + Math.max(0, now - this.resumeStartMs));
      const frozenX: number = this.item.startX - (this.item.speedVpPerSec * this.accumulatedMs) / 1000;
      try {
        this.getUIContext().animateTo({ duration: 0 }, (): void => {
          this.tx = frozenX;
        });
      } catch (_e) {
        this.tx = frozenX;
      }
    } else {
      this.resumeStartMs = now;
      const remainingMs: number = Math.max(16, this.item.durationMs - this.accumulatedMs);
      this.runLinearMotion(remainingMs);
    }
  }

  build() {
    Text(this.item.text)
      .fontSize(this.item.fontSize)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.item.color)
      .maxLines(1)
      .textShadow({ radius: 3, color: '#CC000000', offsetX: 1, offsetY: 1 })
      .opacity(this.alpha)
      .position({ x: 0, y: this.item.y })
      .translate({ x: this.tx, y: 0 })
      .renderGroup(true)
      .hitTestBehavior(HitTestMode.None)
      .onAppear((): void => {
        this.started = true;
        this.resumeStartMs = Date.now();
        if (this.playing && !this.item.isStatic) {
          this.runLinearMotion(this.item.durationMs);
        }
      })
  }
}

/**
 * 鸿蒙原生 GPU 硬件合成弹幕引擎（零 Canvas 重绘 / 零 render_service 阻塞）：
 * - 通过 180ms 轻量调度器批量分发与回收弹幕，滚动动画完全下沉到 ArkUI `animateTo(Curve.Linear)` + `renderGroup(true)`；
 * - 物理防追尾轨道算法 O(1) 实时计算前车位置，海量弹幕下自动分配空轨或优雅限流；
 * - 支持滚动（mode=1）、底部固定（mode=4）、顶部固定（mode=5），以及倍速/暂停/进度跳转/直播相对时钟同步。
 */
@Component
export struct DanmakuOverlay {
  @Prop @Watch('onItemsChange') items: DanmakuItem[] = [];
  @Prop @Watch('onTimeChange') currentTimeSec: number = 0;
  @Prop durationSec: number = 0;
  @Prop danmakuEnabled: boolean = true;
  @Prop @Watch('onPlayingToggle') playing: boolean = true;
  @Prop playbackRate: number = 1.0;
  @Prop @Watch('onSettingsChange') settingsVersion: number = 0;

  @State private activeItems: ActiveDanmakuModel[] = [];
  @State private danmakuAlpha: number = 0.88;

  private containerWidth: number = 0;
  private containerHeight: number = 0;
  private cursorIndex: number = 0;
  private lastTimeSec: number = -1;
  private localClockSec: number = 0;
  private useRelativeClock: boolean = false;
  private schedulerId: number = -1;
  private lastTickWallMs: number = 0;
  private seqCounter: number = 0;
  private trackTails: (ActiveDanmakuModel | null)[] = [];
  private topTrackOccupiedUntil: number[] = [];
  private bottomTrackOccupiedUntil: number[] = [];
  private lastPerfLogMs: number = 0;

  aboutToAppear(): void {
    this.danmakuAlpha = DanmakuService.alpha;
    this.resetTrackArrays();
    this.startScheduler();
  }

  aboutToDisappear(): void {
    this.stopScheduler();
    this.clearActive();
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

  private clearActive(): void {
    if (this.activeItems.length > 0) {
      this.activeItems = [];
    }
    this.resetTrackArrays();
  }

  private startScheduler(): void {
    this.stopScheduler();
    this.lastTickWallMs = Date.now();
    this.schedulerId = setInterval((): void => {
      this.onSchedulerTick();
    }, SCHEDULER_INTERVAL_MS);
  }

  private stopScheduler(): void {
    if (this.schedulerId >= 0) {
      clearInterval(this.schedulerId);
      this.schedulerId = -1;
    }
  }

  private onPlayingToggle(): void {
    const now: number = Date.now();
    if (!this.playing) {
      for (let i: number = 0; i < this.activeItems.length; i++) {
        const item: ActiveDanmakuModel = this.activeItems[i];
        item.elapsedBeforePauseMs = Math.min(
          item.durationMs,
          item.elapsedBeforePauseMs + Math.max(0, now - item.spawnWallMs)
        );
      }
    } else {
      for (let i: number = 0; i < this.activeItems.length; i++) {
        const item: ActiveDanmakuModel = this.activeItems[i];
        const remainingMs: number = Math.max(100, item.durationMs - item.elapsedBeforePauseMs);
        item.spawnWallMs = now;
        item.expireWallMs = now + remainingMs + 150;
      }
      this.lastTickWallMs = now;
    }
  }

  private onItemsChange(): void {
    this.clearActive();
    this.localClockSec = 0;
    this.lastTimeSec = -1;
    this.useRelativeClock = this.shouldUseRelativeClock(this.currentTimeSec);
    const effectiveSec: number = this.useRelativeClock ? this.localClockSec : this.currentTimeSec;
    this.cursorIndex = this.findStartIndex(Math.max(0, effectiveSec - 0.5));
    if (this.danmakuEnabled && this.items.length > 0 && this.containerWidth > 0) {
      this.spawnDueItems(effectiveSec, Date.now());
    }
  }

  private onSettingsChange(): void {
    this.danmakuAlpha = DanmakuService.alpha;
    if (!this.danmakuEnabled) {
      this.clearActive();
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
      this.clearActive();
      this.cursorIndex = this.findStartIndex(Math.max(0, nowSec - 0.5));
      this.lastTimeSec = nowSec;
      this.spawnDueItems(nowSec, Date.now());
      return;
    }
    this.lastTimeSec = nowSec;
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

  private estimateTextWidth(text: string, fontSize: number): number {
    let units: number = 0;
    for (let i: number = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      units += code > 0x7f ? 1.05 : 0.62;
    }
    return Math.ceil(Math.max(40, units * fontSize) + 16);
  }

  private findScrollTrack(trackCount: number, newSpeed: number, nowWallMs: number): number {
    const cw: number = this.containerWidth;
    for (let t: number = 0; t < trackCount; t++) {
      const tail: ActiveDanmakuModel | null = this.trackTails[t];
      if (tail === null || tail.expireWallMs <= nowWallMs) {
        this.trackTails[t] = null;
        return t;
      }
      const tailX: number = tail.currentX(nowWallMs, this.playing);
      const tailRight: number = tailX + tail.width;
      if (tailRight + HORIZONTAL_GAP_VP > cw) {
        continue;
      }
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

  private onSchedulerTick(): void {
    const nowWallMs: number = Date.now();
    const dtSec: number = Math.min(0.5, Math.max(0.01, (nowWallMs - this.lastTickWallMs) / 1000));
    this.lastTickWallMs = nowWallMs;

    if (!this.danmakuEnabled) {
      if (this.activeItems.length > 0) {
        this.clearActive();
      }
      return;
    }
    if (!this.playing || this.containerWidth <= 0 || this.containerHeight <= 0 || this.items.length === 0) {
      return;
    }

    let effectiveSec: number = this.currentTimeSec;
    if (this.useRelativeClock) {
      this.localClockSec = this.localClockSec + dtSec * Math.max(0.5, Math.min(2.0, this.playbackRate));
      const maxItemSec: number = this.items[this.items.length - 1].timeSec;
      if (maxItemSec > 0 && this.localClockSec > maxItemSec + 3) {
        this.localClockSec = 0;
        this.cursorIndex = 0;
      }
      effectiveSec = this.localClockSec;
    }

    this.spawnDueItems(effectiveSec, nowWallMs);

    if (nowWallMs - this.lastPerfLogMs >= 3000) {
      this.lastPerfLogMs = nowWallMs;
      hilog.info(0x0000, 'TVBoxDanmaku', 'hw-anim active=%{public}d total=%{public}d clock=%{public}s',
        this.activeItems.length, this.items.length, effectiveSec.toFixed(1));
    }
  }

  private spawnDueItems(nowSec: number, nowWallMs: number): void {
    if (this.containerWidth <= 0 || this.containerHeight <= 0 || !this.danmakuEnabled) {
      return;
    }

    // 1. 先清理已移出屏幕或到期的弹幕
    const nextList: ActiveDanmakuModel[] = [];
    let changed: boolean = false;
    for (let i: number = 0; i < this.activeItems.length; i++) {
      const node: ActiveDanmakuModel = this.activeItems[i];
      if (node.expireWallMs > nowWallMs) {
        nextList.push(node);
      } else {
        if (!node.isStatic && node.track >= 0 && node.track < this.trackTails.length && this.trackTails[node.track] === node) {
          this.trackTails[node.track] = null;
        }
        changed = true;
      }
    }

    // 2. 批量发射当前时间窗口内的新弹幕
    const fontSize: number = DanmakuService.fontSize;
    const rowHeight: number = Math.ceil(fontSize * 1.45) + 10;
    const maxAreaHeight: number = Math.max(rowHeight, (this.containerHeight - 48) * DanmakuService.areaRatio);
    const trackCount: number = Math.max(1, Math.min(MAX_TRACKS, Math.floor(maxAreaHeight / rowHeight)));
    const rate: number = Math.max(0.5, Math.min(2.0, this.playbackRate));
    const baseSpeed: number = (135 + this.containerWidth * 0.115) * DanmakuService.speed * rate;
    const staticDurationMs: number = Math.round((3.6 / Math.max(0.6, DanmakuService.speed * rate)) * 1000);

    let spawnedInTick: number = 0;
    while (this.cursorIndex < this.items.length && spawnedInTick < 8) {
      const it: DanmakuItem = this.items[this.cursorIndex];
      if (it.timeSec > nowSec + 0.2) {
        break;
      }
      this.cursorIndex = this.cursorIndex + 1;
      if (nowSec - it.timeSec > 1.8) {
        continue;
      }
      if (nextList.length >= MAX_ACTIVE_DANMAKU) {
        continue;
      }

      const isStatic: boolean = it.mode === 4 || it.mode === 5;
      const speed: number = isStatic ? 0 : baseSpeed * (0.94 + (it.text.length % 4) * 0.04);
      const width: number = this.estimateTextWidth(it.text, fontSize);

      let chosenTrack: number = -1;
      if (it.mode === 5) {
        const limit: number = Math.min(3, trackCount);
        for (let t: number = 0; t < limit; t++) {
          if (this.topTrackOccupiedUntil[t] <= nowWallMs) {
            chosenTrack = t;
            this.topTrackOccupiedUntil[t] = nowWallMs + staticDurationMs;
            break;
          }
        }
      } else if (it.mode === 4) {
        const limit: number = Math.min(3, trackCount);
        for (let t: number = 0; t < limit; t++) {
          if (this.bottomTrackOccupiedUntil[t] <= nowWallMs) {
            chosenTrack = t;
            this.bottomTrackOccupiedUntil[t] = nowWallMs + staticDurationMs;
            break;
          }
        }
      } else {
        chosenTrack = this.findScrollTrack(trackCount, speed, nowWallMs);
      }

      if (chosenTrack < 0) {
        continue;
      }

      let y: number = 34 + chosenTrack * rowHeight;
      if (it.mode === 4) {
        y = Math.max(34, this.containerHeight - 92 - chosenTrack * rowHeight - rowHeight);
      }
      const startX: number = isStatic
        ? Math.max(12, (this.containerWidth - width) / 2)
        : this.containerWidth + 12;
      const endX: number = isStatic ? startX : -(width + 24);
      const durationMs: number = isStatic
        ? staticDurationMs
        : Math.max(1500, Math.round(((startX - endX) / Math.max(40, speed)) * 1000));

      this.seqCounter += 1;
      const node: ActiveDanmakuModel = new ActiveDanmakuModel(
        `dm_${this.seqCounter}`,
        it.text,
        it.color,
        fontSize,
        y,
        width,
        startX,
        endX,
        speed,
        durationMs,
        isStatic,
        chosenTrack,
        nowWallMs
      );
      nextList.push(node);
      if (!isStatic) {
        this.trackTails[chosenTrack] = node;
      }
      spawnedInTick += 1;
      changed = true;
    }

    if (changed) {
      this.activeItems = nextList;
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach(this.activeItems, (item: ActiveDanmakuModel) => {
        DanmakuItemView({
          item: item,
          playing: this.playing,
          alpha: this.danmakuAlpha
        })
      }, (item: ActiveDanmakuModel): string => item.uid)
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .hitTestBehavior(HitTestMode.None)
    .onAreaChange((_old: Area, now: Area): void => {
      const w: number = Number(now.width);
      const h: number = Number(now.height);
      const sizeChanged: boolean = (w > 0 && w !== this.containerWidth) || (h > 0 && h !== this.containerHeight);
      if (!isNaN(w) && w > 0) {
        this.containerWidth = w;
      }
      if (!isNaN(h) && h > 0) {
        this.containerHeight = h;
      }
      if (sizeChanged && this.danmakuEnabled && this.items.length > 0 && this.activeItems.length === 0) {
        const effectiveSec: number = this.useRelativeClock ? this.localClockSec : this.currentTimeSec;
        this.spawnDueItems(effectiveSec, Date.now());
      }
    })
  }
}
