import { display, promptAction } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { ApiConfig, LiveSourceOption } from '../services/ApiConfig';
import { AppEvents, EventToken, LIVE_CHANNELS_DID_LOAD } from '../services/AppEvents';
import { EpgInfo, HawkConfig, LiveChannelGroup, LiveChannelItem, PlayerEngine, playerEngineFromRaw, playerEngineTitle } from '../services/Models';
import { EpgService, EpgSnapshot } from '../services/EpgService';
import { copyLiveGroups, LiveFavoriteStore } from '../services/LiveData';
import { LivePlaybackCallbacks, LivePlaybackCoordinator, LIVE_SCALE_MODE_COUNT,
  liveScaleModeTitle } from '../services/LivePlaybackCoordinator';
import { Prefs } from '../services/Preferences';
import { RouteName, RouterModule } from '../common/RouterModule';

const PANEL_AUTO_HIDE_MS: number = 6000;
const BANNER_AUTO_HIDE_MS: number = 3800;
const EPG_REFRESH_MS: number = 60000;
const SWIPE_THRESHOLD: number = 36;

const PANEL_NONE: number = 0;
const PANEL_LEFT_CHANNELS: number = 1;
const PANEL_RIGHT_SETTINGS: number = 2;

const RIGHT_GROUPS: string[] = [
  '线路选择',
  '画面比例',
  '播放解码',
  '超时换源',
  '偏好设置',
  '直播地址',
  '退出直播'
];

const TIMEOUT_VALUES: number[] = [5, 10, 15, 20, 30];
const INPUT_FOCUS_ID: string = 'live-input-root';

/**
 * 影视仓 2.0 直播页，像素级对齐 iOS 2.0 `LiveViewController.swift`（`live_real_play/drawer/menu.png`）：
 * - 全屏无遮挡视频画面 + 底部悬浮深黑半透明圆角频道信息条（序号|频道名、当前/下档 EPG、线路胶囊）；
 * - 屏幕分左/中/右三区：
 *     左区（< 35%）→ 唤出左侧双列频道抽屉（左列分类 + 中列带序号频道 + 最右竖排「节目»信息」）；
 *     右区（> 65%）→ 唤出右侧双列设置抽屉（左列二级取值 + 右列一级设置组，末项「退出直播」）；
 *     中区（35%~65%）→ 有面板则收起，无面板则展示底部频道信息条；
 * - 键盘 ESC / 返回键：先关面板，面板已关则 `RouterModule.pop()` 退出直播；
 * - 空直播源时居中显示「配置地址」与「退出直播」按钮，绝不卡死在黑屏页。
 */
@Component
struct LivePage {
  @State private groups: LiveChannelGroup[] = [];
  @State private selectedGroupIndex: number = 0;
  @State private playbackGroupIndex: number = -1;
  @State private channelIndex: number = -1;
  @State private lineIndex: number = 0;
  @State private statusText: string = '正在准备直播…';
  @State private loading: boolean = true;
  @State private playing: boolean = false;
  @State private errorMessage: string = '';

  @State private panel: number = PANEL_NONE;
  @State private bannerVisible: boolean = true;
  @State private epgDrawerMode: boolean = false;
  @State private rightGroupIndex: number = 0;

  @State private scaleMode: number = 0;
  @State private playerEngine: PlayerEngine = PlayerEngine.System;
  @State private timeoutSec: number = 10;
  @State private reverseSwitch: boolean = false;
  @State private crossGroup: boolean = true;
  @State private showResolution: boolean = false;
  @State private showTime: boolean = false;
  @State private showFps: boolean = false;
  @State private showNetSpeed: boolean = false;

  @State private videoWidth: number = 0;
  @State private videoHeight: number = 0;
  @State private currentFps: number = 0;
  @State private netSpeedText: string = '';
  @State private favoriteKeys: string[] = [];
  @State private epgNow: string = '';
  @State private epgNext: string = '';
  @State private clockText: string = '';
  @State private areaWidth: number = 0;
  @State private areaHeight: number = 0;

  private readonly surfaceController: XComponentController = new XComponentController();
  private readonly coordinator: LivePlaybackCoordinator = new LivePlaybackCoordinator();
  private readonly groupScroller: Scroller = new Scroller();
  private readonly channelScroller: Scroller = new Scroller();

  private active: boolean = false;
  private surfaceReady: boolean = false;
  private started: boolean = false;
  private triggeredLiveFetch: boolean = false;
  private lastSignature: string = '';
  private liveToken: EventToken = 0;
  private epgToken: number = 0;
  private epgChannelKey: string = '';
  private videoIdentity: string = '';
  private panelTimer: number = -1;
  private bannerTimer: number = -1;
  private clockTimer: number = -1;
  private epgTimer: number = -1;
  private lastSampleBytes: number = 0;
  private lastSampleTimeMs: number = 0;

  aboutToAppear(): void {
    this.active = true;
    this.configureCallbacks();
    this.scaleMode = this.coordinator.scaleMode;
    this.playerEngine = playerEngineFromRaw(Prefs.getInt(HawkConfig.PLAY_TYPE, PlayerEngine.System), PlayerEngine.System);
    this.timeoutSec = Prefs.getInt(HawkConfig.LIVE_CONNECT_TIMEOUT, 10);
    this.reverseSwitch = Prefs.getBool(HawkConfig.LIVE_CHANNEL_REVERSE, false);
    this.crossGroup = Prefs.getBool(HawkConfig.LIVE_CROSS_GROUP, true);
    this.showResolution = Prefs.getBool(HawkConfig.LIVE_SHOW_RESOLUTION, false);
    this.showTime = Prefs.getBool(HawkConfig.LIVE_SHOW_TIME, false);
    this.showFps = Prefs.getBool(HawkConfig.LIVE_SHOW_FPS, false);
    this.showNetSpeed = Prefs.getBool(HawkConfig.LIVE_SHOW_NET_SPEED, false);
    this.favoriteKeys = LiveFavoriteStore.all();
    this.updateClock();
    this.clockTimer = setInterval((): void => {
      if (this.active) {
        this.updateClock();
        this.sampleOverlayMetrics();
      }
    }, 1000);
    this.liveToken = AppEvents.on(LIVE_CHANNELS_DID_LOAD, (): void => {
      this.syncChannels();
    });
    this.syncChannels();
    this.showBannerTemporarily();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.clearPanelTimer();
    this.clearBannerTimer();
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.stopEpgTimer();
    if (this.liveToken !== 0) {
      AppEvents.off(LIVE_CHANNELS_DID_LOAD, this.liveToken);
      this.liveToken = 0;
    }
    this.coordinator.setCallbacks(new LivePlaybackCallbacks());
    this.coordinator.teardown().catch((): void => {});
  }

  private configureCallbacks(): void {
    const cb: LivePlaybackCallbacks = new LivePlaybackCallbacks();
    cb.onGroupsChange = (groups: LiveChannelGroup[]): void => {
      if (this.active) {
        this.groups = groups;
      }
    };
    cb.onSelectionChange = (groupIndex: number, playbackGroupIndex: number,
      channelIndex: number, lineIndex: number): void => {
      if (!this.active) {
        return;
      }
      this.selectedGroupIndex = groupIndex >= 0 ? groupIndex : 0;
      this.playbackGroupIndex = playbackGroupIndex;
      this.channelIndex = channelIndex;
      this.lineIndex = Math.max(0, lineIndex);
      this.invalidateResolution(`${playbackGroupIndex}/${channelIndex}/${lineIndex}`);
      this.refreshChannelMeta();
      this.showBannerTemporarily();
    };
    cb.onStateChange = (status: string, loading: boolean, playing: boolean, error: string): void => {
      if (!this.active) {
        return;
      }
      this.statusText = status;
      this.loading = loading;
      this.playing = playing;
      this.errorMessage = error;
    };
    cb.onVideoSizeChange = (width: number, height: number): void => {
      if (this.active) {
        this.videoWidth = width;
        this.videoHeight = height;
      }
    };
    this.coordinator.setCallbacks(cb);
  }

  private invalidateResolution(identity: string): void {
    if (identity === this.videoIdentity) {
      return;
    }
    this.videoIdentity = identity;
    this.videoWidth = 0;
    this.videoHeight = 0;
  }

  private startIfPossible(): void {
    if (this.started || !this.surfaceReady) {
      return;
    }
    const snapshot: LiveChannelGroup[] = copyLiveGroups(ApiConfig.liveChannelGroupList);
    if (snapshot.length === 0) {
      const savedLive: string = Prefs.getString(HawkConfig.LIVE_API_URL).trim();
      if (savedLive.length > 0 && !this.triggeredLiveFetch) {
        this.triggeredLiveFetch = true;
        this.loading = true;
        this.statusText = '正在加载直播频道…';
        ApiConfig.applyLiveUrl(savedLive);
        return;
      }
      this.loading = false;
      this.statusText = '暂无直播源';
      return;
    }
    this.started = true;
    this.lastSignature = this.signatureOf(snapshot);
    this.coordinator.start(snapshot);
  }

  private syncChannels(): void {
    if (!this.active) {
      return;
    }
    if (!this.started) {
      this.startIfPossible();
      return;
    }
    const snapshot: LiveChannelGroup[] = copyLiveGroups(ApiConfig.liveChannelGroupList);
    if (snapshot.length === 0) {
      return;
    }
    const sig: string = this.signatureOf(snapshot);
    if (sig === this.lastSignature) {
      return;
    }
    this.lastSignature = sig;
    this.coordinator.replaceGroups(snapshot);
  }

  private signatureOf(groups: LiveChannelGroup[]): string {
    let channels: number = 0;
    let fp: string = '';
    for (const g of groups) {
      channels += g.channels.length;
      fp += `${g.groupName}:${g.channels.length};`;
    }
    return `${groups.length}/${channels}/${fp}`;
  }

  private currentChannel(): LiveChannelItem | null {
    if (this.playbackGroupIndex < 0 || this.playbackGroupIndex >= this.groups.length) {
      return null;
    }
    const g: LiveChannelGroup = this.groups[this.playbackGroupIndex];
    if (this.channelIndex < 0 || this.channelIndex >= g.channels.length) {
      return null;
    }
    return g.channels[this.channelIndex];
  }

  private visibleChannels(): LiveChannelItem[] {
    if (this.selectedGroupIndex < 0 || this.selectedGroupIndex >= this.groups.length) {
      return [];
    }
    return this.groups[this.selectedGroupIndex].channels;
  }

  private refreshChannelMeta(): void {
    const ch: LiveChannelItem | null = this.currentChannel();
    if (ch === null) {
      this.stopEpgTimer();
      this.epgChannelKey = '';
      this.epgNow = '';
      this.epgNext = '';
      return;
    }
    const key: string = `${this.playbackGroupIndex}/${this.channelIndex}/${this.lineIndex}/${ch.channelName}`;
    if (key === this.epgChannelKey) {
      return;
    }
    this.epgChannelKey = key;
    this.epgNow = '';
    this.epgNext = '';
    this.loadEpg(ch, key);
  }

  private loadEpg(channel: LiveChannelItem, key: string): void {
    this.stopEpgTimer();
    const token: number = EpgService.nextRequestToken();
    this.epgToken = token;
    EpgService.load(channel.channelName, channel.currentEpgUrl).then((snap: EpgSnapshot): void => {
      if (!this.active || token !== this.epgToken || this.epgChannelKey !== key) {
        return;
      }
      this.epgNow = this.formatEpgLine(snap.current);
      this.epgNext = this.formatEpgLine(snap.next);
      this.startEpgTimer(key);
    }).catch((): void => {
      if (this.active && token === this.epgToken && this.epgChannelKey === key) {
        this.epgNow = '';
        this.epgNext = '';
        this.startEpgTimer(key);
      }
    });
  }

  private startEpgTimer(key: string): void {
    this.stopEpgTimer();
    this.epgTimer = setInterval((): void => {
      if (!this.active || this.epgChannelKey !== key) {
        return;
      }
      const ch: LiveChannelItem | null = this.currentChannel();
      if (ch !== null) {
        this.loadEpg(ch, key);
      }
    }, EPG_REFRESH_MS);
  }

  private stopEpgTimer(): void {
    if (this.epgTimer >= 0) {
      clearInterval(this.epgTimer);
      this.epgTimer = -1;
    }
  }

  private formatEpgLine(info: EpgInfo | null): string {
    if (info === null) {
      return '';
    }
    const sParts: string[] = info.startTime.split(' ');
    const eParts: string[] = info.endTime.split(' ');
    const st: string = sParts.length >= 2 ? sParts[1].substring(0, 5) : '';
    const et: string = eParts.length >= 2 ? eParts[1].substring(0, 5) : '';
    if (st.length > 0 && et.length > 0) {
      return `${st} - ${et}  ${info.title}`;
    }
    return info.title;
  }

  private sampleOverlayMetrics(): void {
    if (this.showFps) {
      this.currentFps = this.coordinator.currentFps;
    }
    if (this.showNetSpeed) {
      const now: number = Date.now();
      const totalBytes: number = this.coordinator.getBytesRead();
      if (this.lastSampleTimeMs > 0 && now > this.lastSampleTimeMs && totalBytes >= this.lastSampleBytes) {
        const deltaBytes: number = totalBytes - this.lastSampleBytes;
        const deltaSec: number = (now - this.lastSampleTimeMs) / 1000;
        const bps: number = deltaSec > 0 ? deltaBytes / deltaSec : 0;
        this.netSpeedText = this.formatSpeed(bps);
      } else if (totalBytes === 0) {
        this.netSpeedText = '0 KB/s';
      }
      this.lastSampleBytes = totalBytes;
      this.lastSampleTimeMs = now;
    }
  }

  private fpsColor(): string {
    if (this.currentFps >= 48) {
      return '#00E5FF';
    }
    if (this.currentFps >= 24) {
      return '#34C759';
    }
    if (this.currentFps >= 15) {
      return '#FFD60A';
    }
    return '#FF453A';
  }

  private formatSpeed(bytesPerSec: number): string {
    if (!Number.isFinite(bytesPerSec) || bytesPerSec <= 0) {
      return '0 KB/s';
    }
    if (bytesPerSec >= 1024 * 1024) {
      return `${(bytesPerSec / (1024 * 1024)).toFixed(2)} MB/s`;
    }
    return `${Math.round(bytesPerSec / 1024)} KB/s`;
  }

  private updateClock(): void {
    const now: Date = new Date();
    const h: string = now.getHours() < 10 ? `0${now.getHours()}` : `${now.getHours()}`;
    const m: string = now.getMinutes() < 10 ? `0${now.getMinutes()}` : `${now.getMinutes()}`;
    const s: string = now.getSeconds() < 10 ? `0${now.getSeconds()}` : `${now.getSeconds()}`;
    this.clockText = `${h}:${m}:${s}`;
  }

  // MARK: - 面板与信息条计时器

  private showBannerTemporarily(): void {
    this.bannerVisible = true;
    this.clearBannerTimer();
    this.bannerTimer = setTimeout((): void => {
      this.bannerTimer = -1;
      if (this.active) {
        this.bannerVisible = false;
      }
    }, BANNER_AUTO_HIDE_MS);
  }

  private clearBannerTimer(): void {
    if (this.bannerTimer >= 0) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
  }

  private openPanel(target: number): void {
    this.panel = target;
    this.bannerVisible = false;
    this.clearBannerTimer();
    if (target === PANEL_LEFT_CHANNELS) {
      this.epgDrawerMode = false;
      if (this.playbackGroupIndex >= 0 && this.playbackGroupIndex < this.groups.length) {
        this.selectedGroupIndex = this.playbackGroupIndex;
      }
    }
    this.schedulePanelHide();
  }

  private closePanels(): boolean {
    if (this.panel === PANEL_NONE) {
      return false;
    }
    this.panel = PANEL_NONE;
    this.clearPanelTimer();
    return true;
  }

  private schedulePanelHide(): void {
    this.clearPanelTimer();
    this.panelTimer = setTimeout((): void => {
      this.panelTimer = -1;
      if (this.active && this.panel !== PANEL_NONE) {
        this.panel = PANEL_NONE;
      }
    }, PANEL_AUTO_HIDE_MS);
  }

  private clearPanelTimer(): void {
    if (this.panelTimer >= 0) {
      clearTimeout(this.panelTimer);
      this.panelTimer = -1;
    }
  }

  // MARK: - 画面比例

  private frameWidthAttr(): Length {
    if (this.areaWidth <= 0 || this.areaHeight <= 0) {
      return '100%';
    }
    if (this.scaleMode === 1) {
      return Math.max(1, Math.min(this.areaWidth, this.areaHeight * 16 / 9));
    }
    if (this.scaleMode === 2) {
      return Math.max(1, Math.min(this.areaWidth, this.areaHeight * 4 / 3));
    }
    if (this.scaleMode === 4 && this.videoWidth > 0 && this.videoHeight > 0) {
      try {
        const d: number = display.getDefaultDisplaySync().densityPixels;
        if (d > 0) {
          const rw: number = this.videoWidth / d;
          const rh: number = this.videoHeight / d;
          const s: number = Math.min(1, this.areaWidth / rw, this.areaHeight / rh);
          return Math.max(1, rw * s);
        }
      } catch (_e) {
      }
    }
    return '100%';
  }

  private frameHeightAttr(): Length {
    if (this.areaWidth <= 0 || this.areaHeight <= 0) {
      return '100%';
    }
    if (this.scaleMode === 1) {
      const w: number = Math.max(1, Math.min(this.areaWidth, this.areaHeight * 16 / 9));
      return w * 9 / 16;
    }
    if (this.scaleMode === 2) {
      const w: number = Math.max(1, Math.min(this.areaWidth, this.areaHeight * 4 / 3));
      return w * 3 / 4;
    }
    if (this.scaleMode === 4 && this.videoWidth > 0 && this.videoHeight > 0) {
      try {
        const d: number = display.getDefaultDisplaySync().densityPixels;
        if (d > 0) {
          const rw: number = this.videoWidth / d;
          const rh: number = this.videoHeight / d;
          const s: number = Math.min(1, this.areaWidth / rw, this.areaHeight / rh);
          return Math.max(1, rh * s);
        }
      } catch (_e) {
      }
    }
    return '100%';
  }

  // MARK: - 交互（左/中/右三区点击 + 上下左右滑动 + 键盘/遥控器）

  private handleTap(tapX: number): void {
    if (this.panel !== PANEL_NONE) {
      this.closePanels();
      return;
    }
    if (this.areaWidth > 0) {
      if (tapX < this.areaWidth * 0.35) {
        this.openPanel(PANEL_LEFT_CHANNELS);
        return;
      }
      if (tapX > this.areaWidth * 0.65) {
        this.openPanel(PANEL_RIGHT_SETTINGS);
        return;
      }
    }
    // 中间区域点击：显示底部频道信息条
    this.showBannerTemporarily();
  }

  private handleSwipe(dx: number, dy: number): void {
    if (this.panel !== PANEL_NONE) {
      return;
    }
    if (Math.abs(dx) < SWIPE_THRESHOLD && Math.abs(dy) < SWIPE_THRESHOLD) {
      return;
    }
    if (Math.abs(dy) >= Math.abs(dx)) {
      this.coordinator.switchChannel(dy > 0 ? -1 : 1);
    } else {
      this.coordinator.switchLine(dx > 0 ? -1 : 1);
    }
  }

  private handleKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE || event.keyCode === KeyCode.KEYCODE_BACK) {
      if (!this.closePanels()) {
        RouterModule.pop();
      }
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_MENU) {
      if (this.panel === PANEL_RIGHT_SETTINGS) {
        this.closePanels();
      } else {
        this.openPanel(PANEL_RIGHT_SETTINGS);
      }
      return true;
    }
    if (this.panel === PANEL_NONE) {
      if (event.keyCode === KeyCode.KEYCODE_DPAD_UP) {
        this.coordinator.switchChannel(-1);
        return true;
      }
      if (event.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
        this.coordinator.switchChannel(1);
        return true;
      }
      if (event.keyCode === KeyCode.KEYCODE_DPAD_LEFT) {
        this.openPanel(PANEL_LEFT_CHANNELS);
        return true;
      }
      if (event.keyCode === KeyCode.KEYCODE_DPAD_RIGHT) {
        this.openPanel(PANEL_RIGHT_SETTINGS);
        return true;
      }
      if (event.keyCode === KeyCode.KEYCODE_DPAD_CENTER || event.keyCode === KeyCode.KEYCODE_ENTER) {
        this.openPanel(PANEL_LEFT_CHANNELS);
        return true;
      }
    }
    return false;
  }

  // MARK: - 右侧面板二级取值列表构造（像素级对齐 `live_real_menu.png`）

  private rightSecondaryItems(): string[] {
    const ch: LiveChannelItem | null = this.currentChannel();
    if (this.rightGroupIndex === 0) {
      // 线路选择：源1 / 源2 / ...
      const count: number = ch !== null ? ch.channelUrls.length : 0;
      const out: string[] = [];
      for (let i: number = 0; i < count; i++) {
        out.push(`源 ${i + 1}`);
      }
      return out.length > 0 ? out : ['暂无可用线路'];
    }
    if (this.rightGroupIndex === 1) {
      // 画面比例
      const out: string[] = [];
      for (let i: number = 0; i < LIVE_SCALE_MODE_COUNT; i++) {
        out.push(liveScaleModeTitle(i));
      }
      return out;
    }
    if (this.rightGroupIndex === 2) {
      // 播放解码（双播放器切换）
      return ['系统播放器', 'FFmpeg播放器'];
    }
    if (this.rightGroupIndex === 3) {
      // 超时换源
      return TIMEOUT_VALUES.map((v: number): string => `${v} 秒`);
    }
    if (this.rightGroupIndex === 4) {
      // 偏好设置（6 项顺序与文案完全对齐 iOS 2.0 LiveViewController.swift：亮蓝字开启 / 白字关闭）
      return ['显示时间', '显示网速', '分辨率显示', 'FPS显示', '换台反转', '跨选分类'];
    }
    if (this.rightGroupIndex === 5) {
      // 直播地址
      const liveOpts: LiveSourceOption[] = ApiConfig.liveSourceOptions;
      if (liveOpts.length > 0) {
        return liveOpts.map((o: LiveSourceOption): string => o.name || o.url);
      }
      return ['前往设置配置'];
    }
    return [];
  }

  private isRightSecondaryActive(idx: number): boolean {
    if (this.rightGroupIndex === 0) {
      return idx === this.lineIndex;
    }
    if (this.rightGroupIndex === 1) {
      return idx === this.scaleMode;
    }
    if (this.rightGroupIndex === 2) {
      return idx === (this.playerEngine === PlayerEngine.FFmpeg ? 1 : 0);
    }
    if (this.rightGroupIndex === 3) {
      return TIMEOUT_VALUES[idx] === this.timeoutSec;
    }
    if (this.rightGroupIndex === 4) {
      if (idx === 0) { return this.showTime; }
      if (idx === 1) { return this.showNetSpeed; }
      if (idx === 2) { return this.showResolution; }
      if (idx === 3) { return this.showFps; }
      if (idx === 4) { return this.reverseSwitch; }
      if (idx === 5) { return this.crossGroup; }
    }
    if (this.rightGroupIndex === 5) {
      const liveOpts: LiveSourceOption[] = ApiConfig.liveSourceOptions;
      const sel: LiveSourceOption = ApiConfig.selectedLiveSource();
      return idx < liveOpts.length && liveOpts[idx].url === sel.url;
    }
    return false;
  }

  private tapRightSecondaryItem(idx: number): void {
    this.schedulePanelHide();
    if (this.rightGroupIndex === 0) {
      const ch: LiveChannelItem | null = this.currentChannel();
      if (ch !== null && idx >= 0 && idx < ch.channelUrls.length) {
        this.coordinator.selectLine(idx);
      }
      return;
    }
    if (this.rightGroupIndex === 1) {
      this.coordinator.setScaleMode(idx);
      this.scaleMode = this.coordinator.scaleMode;
      return;
    }
    if (this.rightGroupIndex === 2) {
      const nextEngine: PlayerEngine = idx === 1 ? PlayerEngine.FFmpeg : PlayerEngine.System;
      if (this.playerEngine !== nextEngine) {
        this.playerEngine = nextEngine;
        Prefs.setInt(HawkConfig.PLAY_TYPE, nextEngine);
        this.coordinator.reloadCurrentLine();
        this.toast(`已切换为${playerEngineTitle(nextEngine)}`);
      }
      return;
    }
    if (this.rightGroupIndex === 3) {
      const val: number = TIMEOUT_VALUES[idx] ?? 10;
      this.timeoutSec = val;
      Prefs.setInt(HawkConfig.LIVE_CONNECT_TIMEOUT, val);
      this.toast(`超时换源已设为 ${val} 秒`);
      return;
    }
    if (this.rightGroupIndex === 4) {
      if (idx === 0) {
        this.showTime = !this.showTime;
        Prefs.setBool(HawkConfig.LIVE_SHOW_TIME, this.showTime);
      } else if (idx === 1) {
        this.showNetSpeed = !this.showNetSpeed;
        Prefs.setBool(HawkConfig.LIVE_SHOW_NET_SPEED, this.showNetSpeed);
        if (!this.showNetSpeed) {
          this.netSpeedText = '';
          this.lastSampleBytes = 0;
          this.lastSampleTimeMs = 0;
        }
      } else if (idx === 2) {
        this.showResolution = !this.showResolution;
        Prefs.setBool(HawkConfig.LIVE_SHOW_RESOLUTION, this.showResolution);
      } else if (idx === 3) {
        this.showFps = !this.showFps;
        Prefs.setBool(HawkConfig.LIVE_SHOW_FPS, this.showFps);
      } else if (idx === 4) {
        this.reverseSwitch = !this.reverseSwitch;
        Prefs.setBool(HawkConfig.LIVE_CHANNEL_REVERSE, this.reverseSwitch);
      } else if (idx === 5) {
        this.crossGroup = !this.crossGroup;
        Prefs.setBool(HawkConfig.LIVE_CROSS_GROUP, this.crossGroup);
      }
      return;
    }
    if (this.rightGroupIndex === 5) {
      const liveOpts: LiveSourceOption[] = ApiConfig.liveSourceOptions;
      if (idx >= 0 && idx < liveOpts.length) {
        ApiConfig.applyLiveUrl(liveOpts[idx].url);
        this.toast(`正在切换直播源：${liveOpts[idx].name || liveOpts[idx].url}`);
      } else {
        this.closePanels();
        RouterModule.push(RouteName.SETTINGS);
      }
    }
  }

  private tapRightGroupItem(idx: number): void {
    if (idx === RIGHT_GROUPS.length - 1) {
      // 「退出直播」直接退出直播页
      RouterModule.pop();
      return;
    }
    this.rightGroupIndex = idx;
    this.schedulePanelHide();
  }

  private toast(msg: string): void {
    try {
      promptAction.showToast({ message: msg });
    } catch (_e) {
    }
  }

  // MARK: - 视图构建

  /** 底部悬浮频道信息条（像素级对齐 `live_real_play.png`） */
  @Builder
  private channelBannerOverlay() {
    Row({ space: 14 }) {
      // 左侧深黑圆角台标块
      Column() {
        Text(this.currentChannel() !== null ? (this.currentChannel() as LiveChannelItem).channelName : 'TV')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width(68)
      .height(54)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor('#CC0B0D11')
      .borderRadius(8)

      // 中间：橙色序号 | 白色频道名 + 当前/下档 EPG
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(`${this.channelIndex >= 0 ? this.channelIndex + 1 : 1}`)
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FA8C16')
          Text('|')
            .fontSize(15)
            .fontColor('#66FFFFFF')
          Text(this.currentChannel() !== null ? (this.currentChannel() as LiveChannelItem).channelName : '未选择频道')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        Text(this.epgNow.length > 0 ? this.epgNow : '精彩节目 - 暂未提供节目预告信息')
          .fontSize(12)
          .fontColor('#E6FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if (this.epgNext.length > 0) {
          Text(this.epgNext)
            .fontSize(11)
            .fontColor('#99FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      // 右侧两个细白框胶囊
      Row({ space: 8 }) {
        Text(`线路 ${this.lineIndex + 1}/${Math.max(1, this.currentChannel() !== null ? (this.currentChannel() as LiveChannelItem).channelUrls.length : 1)}`)
          .fontSize(12)
          .fontColor('#FFFFFF')
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .border({ width: 0.8, color: '#80FFFFFF' })
          .borderRadius(6)

        Text('上下换台 · 左右换源')
          .fontSize(12)
          .fontColor('#E6FFFFFF')
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .border({ width: 0.8, color: '#66FFFFFF' })
          .borderRadius(6)
      }
    }
    .width('68%')
    .constraintSize({ minWidth: 440, maxWidth: 820 })
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor('#D914161B')
    .border({ width: 0.8, color: '#2EFFFFFF' })
    .borderRadius(12)
    .margin({ bottom: 26 })
    .hitTestBehavior(HitTestMode.None)
  }

  /** 左侧双列频道抽屉（像素级对齐 `live_real_drawer.png`） */
  @Builder
  private leftChannelDrawer() {
    Stack({ alignContent: Alignment.Start }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#33000000')
        .onClick((): void => {
          this.closePanels();
        })

      Row({ space: 0 }) {
        // 1. 左列：分类列表
        List({ space: 6, scroller: this.groupScroller }) {
          ForEach(this.groups, (group: LiveChannelGroup, idx: number) => {
            ListItem() {
              Text(group.groupName.length > 0 ? group.groupName : `分组 ${idx + 1}`)
                .fontSize(15)
                .fontWeight(idx === this.selectedGroupIndex ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(idx === this.selectedGroupIndex ? '#1890FF' : '#E6FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textAlign(TextAlign.Center)
                .width('100%')
                .padding({ left: 10, right: 10, top: 12, bottom: 12 })
                .onClick((): void => {
                  this.selectedGroupIndex = idx;
                  this.coordinator.selectGroup(idx);
                  this.schedulePanelHide();
                })
            }
          }, (group: LiveChannelGroup, idx: number): string => `lg_${idx}_${group.groupName}`)
        }
        .width('34%')
        .height('100%')
        .padding({ top: 16, bottom: 16 })
        .scrollBar(BarState.Off)

        // 细竖分隔线
        Column().width(1).height('100%').backgroundColor('#22FFFFFF')

        // 2. 中列：带序号频道列表（或 EPG 节目单）
        if (this.epgDrawerMode) {
          Column({ space: 10 }) {
            Text('节目信息')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#1890FF')
              .width('100%')
            Text(this.epgNow.length > 0 ? `正在播出\n${this.epgNow}` : '暂无正在播出的节目单')
              .fontSize(13)
              .fontColor('#FFFFFF')
              .width('100%')
            if (this.epgNext.length > 0) {
              Text(`即将播出\n${this.epgNext}`)
                .fontSize(13)
                .fontColor('#B8C0D0')
                .width('100%')
            }
          }
          .layoutWeight(1)
          .height('100%')
          .padding(16)
          .alignItems(HorizontalAlign.Start)
        } else {
          List({ space: 6, scroller: this.channelScroller }) {
            ForEach(this.visibleChannels(), (ch: LiveChannelItem, idx: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  Text(`${idx + 1}`)
                    .fontSize(14)
                    .fontWeight(idx === this.channelIndex && this.selectedGroupIndex === this.playbackGroupIndex
                      ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor('#FFFFFF')
                    .width(26)
                  Text(ch.channelName)
                    .fontSize(15)
                    .fontWeight(idx === this.channelIndex && this.selectedGroupIndex === this.playbackGroupIndex
                      ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                }
                .width('100%')
                .height(44)
                .padding({ left: 14, right: 12 })
                .backgroundColor(idx === this.channelIndex && this.selectedGroupIndex === this.playbackGroupIndex
                  ? '#1890FF' : Color.Transparent)
                .borderRadius(10)
                .onClick((): void => {
                  this.coordinator.selectChannel(idx, this.selectedGroupIndex);
                  this.closePanels();
                })
              }
            }, (ch: LiveChannelItem, idx: number): string => `lc_${this.selectedGroupIndex}_${idx}_${ch.channelName}`)
          }
          .layoutWeight(1)
          .height('100%')
          .padding({ left: 10, right: 10, top: 14, bottom: 14 })
          .scrollBar(BarState.Off)
        }

        // 3. 最右竖排「节目 » 信息」切换条
        Column() {
          Text('节\n目\n»\n信\n息')
            .fontSize(11)
            .lineHeight(16)
            .fontColor('#B8C0D0')
            .textAlign(TextAlign.Center)
        }
        .width(26)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('#14FFFFFF')
        .onClick((): void => {
          this.epgDrawerMode = !this.epgDrawerMode;
          this.schedulePanelHide();
        })
      }
      .width('42%')
      .constraintSize({ minWidth: 340, maxWidth: 480 })
      .height('100%')
      .backgroundColor('#EB12161E')
      .borderRadius({ topRight: 14, bottomRight: 14 })
      .clip(true)
    }
    .width('100%')
    .height('100%')
  }

  /** 右侧双列设置面板（像素级对齐 `live_real_menu.png`：左列二级取值 + 右列一级设置组） */
  @Builder
  private rightSettingsDrawer() {
    Stack({ alignContent: Alignment.End }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#33000000')
        .onClick((): void => {
          this.closePanels();
        })

      Row({ space: 0 }) {
        // 1. 左列：二级取值列表（选中项蓝字 `#1890FF`）
        List({ space: 6 }) {
          ForEach(this.rightSecondaryItems(), (item: string, idx: number) => {
            ListItem() {
              Text(item)
                .fontSize(14)
                .fontWeight(this.isRightSecondaryActive(idx) ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.isRightSecondaryActive(idx) ? '#1890FF' : '#E6FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textAlign(TextAlign.Center)
                .width('100%')
                .padding({ left: 10, right: 10, top: 12, bottom: 12 })
                .onClick((): void => this.tapRightSecondaryItem(idx))
            }
          }, (item: string, idx: number): string => `rs_${this.rightGroupIndex}_${idx}_${item}`)
        }
        .width('46%')
        .height('100%')
        .padding({ top: 16, bottom: 16 })
        .scrollBar(BarState.Off)

        // 细竖分隔线
        Column().width(1).height('100%').backgroundColor('#22FFFFFF')

        // 2. 右列：一级设置组（当前选中亮蓝圆角胶囊 `#1890FF`，末项「退出直播」）
        List({ space: 8 }) {
          ForEach(RIGHT_GROUPS, (groupLabel: string, idx: number) => {
            ListItem() {
              Text(groupLabel)
                .fontSize(15)
                .fontWeight(idx === this.rightGroupIndex ? FontWeight.Bold : FontWeight.Normal)
                .fontColor('#FFFFFF')
                .textAlign(TextAlign.Center)
                .width('100%')
                .height(42)
                .backgroundColor(idx === this.rightGroupIndex ? '#1890FF' : Color.Transparent)
                .borderRadius(10)
                .onClick((): void => this.tapRightGroupItem(idx))
            }
          }, (groupLabel: string, idx: number): string => `rg_${idx}_${groupLabel}`)
        }
        .width('54%')
        .height('100%')
        .padding({ left: 10, right: 12, top: 14, bottom: 14 })
        .scrollBar(BarState.Off)
      }
      .width('34%')
      .constraintSize({ minWidth: 280, maxWidth: 400 })
      .height('100%')
      .backgroundColor('#EB12161E')
      .borderRadius({ topLeft: 14, bottomLeft: 14 })
      .clip(true)
    }
    .width('100%')
    .height('100%')
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Center }) {
        // 1. 纯黑底 + 全屏视频层
        Column() {
          XComponent({
            id: 'live-player-surface',
            type: XComponentType.SURFACE,
            controller: this.surfaceController
          })
            .width('100%')
            .height('100%')
            .onLoad((): void => {
              this.surfaceReady = true;
              this.coordinator.setSurfaceId(this.surfaceController.getXComponentSurfaceId());
              this.startIfPossible();
            })
        }
        .width(this.frameWidthAttr())
        .height(this.frameHeightAttr())
        .backgroundColor('#000000')

        // 2. 四角悬浮信息（像素级对齐 iOS 2.0 LiveViewController.swift：无背景大号白字+轻阴影）
        //    左上角：分辨率 / 左下角：FPS / 右上角：时间 / 右下角：网速
        if (this.showResolution && this.videoWidth > 0 && this.videoHeight > 0) {
          Text(`${this.videoWidth}x${this.videoHeight}`)
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .textShadow({ radius: 2, color: '#BF000000', offsetX: 0, offsetY: 1 })
            .position({ left: 20, top: 16 })
            .hitTestBehavior(HitTestMode.None)
        }
        if (this.showFps && this.currentFps > 0) {
          Text() {
            Span(`${this.currentFps}`)
              .fontColor(this.fpsColor())
            Span(' FPS')
              .fontColor('#E6FFFFFF')
          }
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .textShadow({ radius: 2, color: '#BF000000', offsetX: 0, offsetY: 1 })
          .position({ left: 20, bottom: 16 })
          .hitTestBehavior(HitTestMode.None)
        }
        if (this.showTime) {
          Text(this.clockText)
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .textShadow({ radius: 2, color: '#BF000000', offsetX: 0, offsetY: 1 })
            .position({ right: 20, top: 16 })
            .hitTestBehavior(HitTestMode.None)
        }
        if (this.showNetSpeed && this.netSpeedText.length > 0) {
          Text(this.netSpeedText)
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .textShadow({ radius: 2, color: '#BF000000', offsetX: 0, offsetY: 1 })
            .position({ right: 20, bottom: 16 })
            .hitTestBehavior(HitTestMode.None)
        }

        // 3. 无遮罩缓冲 Loading
        if (this.loading && this.groups.length > 0) {
          LoadingProgress()
            .width(42)
            .height(42)
            .color('#FFFFFF')
            .hitTestBehavior(HitTestMode.None)
        }

        // 4. 全屏三区输入层（左开频道 / 右开设置 / 中显信息条 + 上下换台 / 左右换源）
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(Color.Transparent)
          .focusable(true)
          .id(INPUT_FOCUS_ID)
          .defaultFocus(true)
          .onKeyEvent((event: KeyEvent): boolean => this.handleKey(event))
          .onClick((event: ClickEvent): void => {
            this.handleTap(event.x);
          })
          .gesture(
            PanGesture({ fingers: 1, direction: PanDirection.All, distance: SWIPE_THRESHOLD })
              .onActionEnd((event: GestureEvent): void => {
                this.handleSwipe(event.offsetX, event.offsetY);
              })
          )

        // 5. 空直播源引导（含直接退出按钮，绝不卡死黑屏）
        if (this.groups.length === 0 && !this.loading) {
          Column({ space: 14 }) {
            Text('暂无可用直播源')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Text('点击屏幕右侧打开菜单，或前往设置配置直播地址')
              .fontSize(13)
              .fontColor('#9AA0AE')
            Row({ space: 12 }) {
              Button('退出直播')
                .height(38)
                .fontSize(14)
                .fontColor('#FFFFFF')
                .backgroundColor('#6C717A')
                .borderRadius(8)
                .padding({ left: 20, right: 20 })
                .onClick((): void => {
                  RouterModule.pop();
                })
              Button('配置地址')
                .height(38)
                .fontSize(14)
                .fontColor('#FFFFFF')
                .backgroundColor('#1890FF')
                .borderRadius(8)
                .padding({ left: 20, right: 20 })
                .onClick((): void => {
                  RouterModule.push(RouteName.SETTINGS);
                })
            }
          }
          .padding(24)
          .backgroundColor('#CC14161B')
          .borderRadius(14)
          .border({ width: 0.8, color: '#2EFFFFFF' })
        }

        // 6. 底部悬浮频道信息条
        if (this.bannerVisible && this.panel === PANEL_NONE && this.groups.length > 0) {
          Column() {
            Blank()
            this.channelBannerOverlay()
          }
          .width('100%')
          .height('100%')
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)
        }

        // 7. 左侧双列频道抽屉
        if (this.panel === PANEL_LEFT_CHANNELS) {
          this.leftChannelDrawer()
        }

        // 8. 右侧双列设置抽屉（含「退出直播」）
        if (this.panel === PANEL_RIGHT_SETTINGS) {
          this.rightSettingsDrawer()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        const w: number = Number(newArea.width);
        const h: number = Number(newArea.height);
        if (Number.isFinite(w) && w > 0) {
          this.areaWidth = w;
        }
        if (Number.isFinite(h) && h > 0) {
          this.areaHeight = h;
        }
      })
    }
    .hideTitleBar(true)
    .backgroundColor('#000000')
    .onBackPressed((): boolean => this.closePanels())
  }
}

@Builder
export function livePage(_param: Object) {
  LivePage()
}
