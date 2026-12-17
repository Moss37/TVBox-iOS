/**
 * pages/LivePage.ets — 直播页（对齐 iOS LiveViewController / 安卓 LivePlayActivity 的核心行为）。
 *
 * 分工：
 *   - LivePlaybackCoordinator 独占频道/分组/线路选择、恢复、持久化、守卫与换源重试；
 *   - PlaybackController 独占 media.AVPlayer 生命周期（本页只给 surfaceId、只读状态）；
 *   - EpgService 独立拉取节目单，本页用 request token 拒收过期结果；
 *   - 本页只负责渲染、输入（遥控器/键盘/触摸）与面板互斥，不直接碰播放器。
 *
 * 刻意的取舍：
 *   - 不显示网速。HarmonyOS 的 AVPlayer 不对外暴露流吞吐量，拿不到真实字节数就只能编，
 *     宁可整块不显示，也不放一个假数字。
 *   - 分辨率只显示播放器真实上报的 videoSizeChange；未上报（0）时显示占位符，不做猜测。
 *   - 只暴露系统播放器。VLC/IJK 引擎在本仓没有真实实现，不伪装成可选。
 *   - 遥控器/键盘输入集中在单一全屏可聚焦层处理；面板内容全部 focusable(false)。
 *     焦点因此始终留在那一层，方向键继续驱动面板光标，不必和系统的焦点移动逻辑抢按键。
 *     注意：本页必须在按键回调里对已处理的键返回 true；一旦返回 false，
 *     ArkUI 就会自行做方向焦点移动，焦点可能离开输入层，之后按键就不再送到这里。
 *   - 面板列表不是焦点节点，列表不会跟着光标滚，故显式 scrollToIndex 把光标滚进视口。
 */

import { display } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, EventToken, LIVE_CHANNELS_DID_LOAD } from '../services/AppEvents';
import { EpgInfo } from '../services/Models';
import { EpgService, EpgSnapshot } from '../services/EpgService';
import { HawkConfig, LiveChannelGroup, LiveChannelItem, PlayerEngine,
  playerEngineTitle } from '../services/Models';
import { copyLiveGroups, LiveFavoriteStore } from '../services/LiveData';
import { LivePlaybackCallbacks, LivePlaybackCoordinator, LIVE_SCALE_MODE_COUNT,
  liveScaleModeTitle } from '../services/LivePlaybackCoordinator';
import { Prefs } from '../services/Preferences';
import { AppTheme } from '../common/Theme';

/** 面板无操作自动隐藏时长。 */
const PANEL_AUTO_HIDE_MS: number = 6000;
/** EPG 会话刷新周期（节目单本身按 30 分钟缓存，这里只负责推进「当前/下一」）。 */
const EPG_REFRESH_MS: number = 60000;
/** 时钟刷新周期。 */
const CLOCK_REFRESH_MS: number = 20000;
/** 触摸滑动判定阈值（vp）。 */
const SWIPE_THRESHOLD: number = 36;

const PANEL_NONE: number = 0;
const PANEL_CHANNELS: number = 1;
const PANEL_SETTINGS: number = 2;

/** 频道面板内的焦点区。 */
const SECTION_GROUPS: number = 0;
const SECTION_CHANNELS: number = 1;

/** 设置面板内的焦点区。 */
const SECTION_SCALE: number = 0;
const SECTION_LINES: number = 1;
const SECTION_ACTIONS: number = 2;

const ACTION_FAVORITE: number = 0;
const ACTION_RETRY: number = 1;

/** 画面比例网格列数：与方向键 ±3（上下）/ ±1（左右）的判定保持一致。 */
const SCALE_COLUMNS: number = 3;

const INPUT_FOCUS_ID: string = 'live-input-root';

@Component
struct LivePage {
  @State private groups: LiveChannelGroup[] = [];
  @State private selectedGroupIndex: number = -1;
  @State private playbackGroupIndex: number = -1;
  @State private channelIndex: number = -1;
  @State private lineIndex: number = -1;
  @State private statusText: string = '正在准备直播…';
  @State private loading: boolean = true;
  @State private playing: boolean = false;
  @State private errorMessage: string = '';
  @State private panel: number = PANEL_NONE;
  @State private scaleMode: number = 0;
  @State private videoWidth: number = 0;
  @State private videoHeight: number = 0;
  @State private favoriteKeys: string[] = [];
  @State private epgNow: string = '';
  @State private epgNext: string = '';
  @State private clockText: string = '';
  @State private areaWidth: number = 0;
  @State private areaHeight: number = 0;
  /** 面板光标也要驱动重绘（高亮/选中态直接渲染它们），因此必须是 @State。 */
  @State private channelSection: number = SECTION_CHANNELS;
  @State private channelCursor: number = 0;
  @State private groupCursor: number = 0;
  @State private settingsSection: number = SECTION_SCALE;
  @State private lineCursor: number = 0;
  @State private actionCursor: number = ACTION_FAVORITE;

  private readonly surfaceController: XComponentController = new XComponentController();
  private readonly coordinator: LivePlaybackCoordinator = new LivePlaybackCoordinator();
  private active: boolean = false;
  private surfaceReady: boolean = false;
  private started: boolean = false;
  private lastSignature: string = '';
  private liveToken: EventToken = 0;
  private epgToken: number = 0;
  private epgChannelKey: string = '';
  private panelTimer: number = -1;
  private clockTimer: number = -1;
  private epgTimer: number = -1;
  /** 当前视频身份（分组/频道/线路）：变了就说明画面换源，已上报的分辨率随即作废。 */
  private videoIdentity: string = '';
  private readonly groupScroller: Scroller = new Scroller();
  private readonly channelScroller: Scroller = new Scroller();
  private readonly lineScroller: Scroller = new Scroller();

  // MARK: - 生命周期

  aboutToAppear(): void {
    this.active = true;
    this.configureCallbacks();
    this.scaleMode = this.coordinator.scaleMode;
    this.favoriteKeys = LiveFavoriteStore.all();
    this.updateClock();
    this.clockTimer = setInterval((): void => {
      this.updateClock();
    }, CLOCK_REFRESH_MS);
    this.liveToken = AppEvents.on(LIVE_CHANNELS_DID_LOAD, (): void => {
      this.syncChannels();
    });
    this.syncChannels();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.clearPanelTimer();
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.stopEpgTimer();
    AppEvents.off(LIVE_CHANNELS_DID_LOAD, this.liveToken);
    this.liveToken = 0;
    // 先摘掉 UI 回调再去拆协调器：拆解过程中残留的状态推送不该再写 @State。
    this.coordinator.setCallbacks(new LivePlaybackCallbacks());
    this.coordinator.teardown().catch((error: Object): void => {
      console.error(`[LivePage] teardown failed: ${error}`);
    });
  }

  private configureCallbacks(): void {
    const callbacks: LivePlaybackCallbacks = new LivePlaybackCallbacks();
    callbacks.onGroupsChange = (groups: LiveChannelGroup[]): void => {
      if (!this.active) {
        return;
      }
      this.groups = groups;
    };
    callbacks.onSelectionChange = (groupIndex: number, playbackGroupIndex: number,
      channelIndex: number, lineIndex: number): void => {
      if (!this.active) {
        return;
      }
      this.selectedGroupIndex = groupIndex;
      this.playbackGroupIndex = playbackGroupIndex;
      this.channelIndex = channelIndex;
      this.lineIndex = lineIndex;
      // 换频道/换线路就是换了一路流：上一路的分辨率立刻作废，等播放器重新上报。
      this.invalidateResolution(`${playbackGroupIndex}/${channelIndex}/${lineIndex}`);
      this.refreshChannelMeta();
    };
    callbacks.onStateChange = (status: string, loading: boolean, playing: boolean,
      error: string): void => {
      if (!this.active) {
        return;
      }
      this.statusText = status;
      this.loading = loading;
      this.playing = playing;
      this.errorMessage = error;
    };
    callbacks.onVideoSizeChange = (width: number, height: number): void => {
      if (!this.active) {
        return;
      }
      this.videoWidth = width;
      this.videoHeight = height;
    };
    this.coordinator.setCallbacks(callbacks);
  }

  /**
   * 播放器换源时会把自己的 width/height 清零，但不会回调通知；
   * 页面必须自己判断「这已经是另一路流了」，否则会一直显示上一个频道分辨率，
   * 并让「原始」档按错误尺寸算容器。
   */
  private invalidateResolution(identity: string): void {
    if (identity === this.videoIdentity) {
      return;
    }
    this.videoIdentity = identity;
    this.videoWidth = 0;
    this.videoHeight = 0;
  }

  /** surface 就绪与频道列表都到位后才启动播放，避免在无 surface 时 prepared 失败。 */
  private startIfPossible(): void {
    if (this.started || !this.surfaceReady) {
      return;
    }
    const snapshot: LiveChannelGroup[] = copyLiveGroups(ApiConfig.liveChannelGroupList);
    if (snapshot.length === 0) {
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
    // 列表内容没变就不要 replaceGroups：那会打断正在播的频道。
    const signature: string = this.signatureOf(snapshot);
    if (signature === this.lastSignature) {
      return;
    }
    this.lastSignature = signature;
    this.coordinator.replaceGroups(snapshot);
  }

  /**
   * 内容指纹。做全量累积而不是只看「分组数 + 首组名」：
   * 后者会把「某分组新增了几个频道」「末组改名」这类增量更新误判成无变化，
   * 也会把完全相同的内容误判成有变化而白白重启一次播放。
   */
  private signatureOf(groups: LiveChannelGroup[]): string {
    let channels: number = 0;
    let lines: number = 0;
    let fingerprint: string = '';
    for (const group of groups) {
      channels += group.channels.length;
      for (const channel of group.channels) {
        lines += channel.channelUrls.length;
      }
      fingerprint += `${group.groupName}:${group.channels.length};`;
    }
    return `${groups.length}/${channels}/${lines}/${fingerprint}`;
  }

  // MARK: - 元数据（EPG / 收藏 / 时钟）

  private currentChannel(): LiveChannelItem | null {
    if (this.playbackGroupIndex < 0 || this.playbackGroupIndex >= this.groups.length) {
      return null;
    }
    const group: LiveChannelGroup = this.groups[this.playbackGroupIndex];
    if (this.channelIndex < 0 || this.channelIndex >= group.channels.length) {
      return null;
    }
    return group.channels[this.channelIndex];
  }

  private currentGroupName(): string {
    if (this.playbackGroupIndex < 0 || this.playbackGroupIndex >= this.groups.length) {
      return '';
    }
    return this.groups[this.playbackGroupIndex].groupName;
  }

  private favoriteSourceName(): string {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel !== null) {
      const own: string = channel.currentSourceName.trim();
      if (own.length > 0) {
        return own;
      }
    }
    return ApiConfig.selectedLiveSource().name;
  }

  private isFavorite(): boolean {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      return false;
    }
    return this.favoriteKeys.includes(
      LiveFavoriteStore.key(this.favoriteSourceName(), channel.channelName));
  }

  private toggleFavorite(): void {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      return;
    }
    LiveFavoriteStore.toggle(this.favoriteSourceName(), channel.channelName);
    this.favoriteKeys = LiveFavoriteStore.all();
  }

  /** 切台后刷新 EPG 与收藏态；只有频道真的换了才重新拉节目单。 */
  private refreshChannelMeta(): void {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      this.stopEpgTimer();
      this.epgChannelKey = '';
      this.epgNow = '';
      this.epgNext = '';
      return;
    }
    // 线路也算身份的一部分：每条线路可以带自己的 EPG 地址，换线要重新取节目单。
    const key: string = `${this.playbackGroupIndex}/${this.channelIndex}/${this.lineIndex}/` +
      `${channel.channelName}`;
    if (key === this.epgChannelKey) {
      return;
    }
    this.epgChannelKey = key;
    this.epgNow = '';
    this.epgNext = '';
    this.loadEpg(channel, key);
  }

  private loadEpg(channel: LiveChannelItem, key: string): void {
    this.stopEpgTimer();
    const token: number = EpgService.nextRequestToken();
    this.epgToken = token;
    // EPG 失败不影响播放：任何异常都只是让节目单留空。
    EpgService.load(channel.channelName, channel.currentEpgUrl).then((snapshot: EpgSnapshot): void => {
      if (!this.active || token !== this.epgToken || this.epgChannelKey !== key) {
        return;
      }
      this.epgNow = this.programText(snapshot.current);
      this.epgNext = this.programText(snapshot.next);
      this.startEpgTimer(key);
    }).catch((): void => {
      if (!this.active || token !== this.epgToken || this.epgChannelKey !== key) {
        return;
      }
      this.epgNow = '';
      this.epgNext = '';
      // 单次失败不该让节目单停摆：安排下一轮，下个周期要么命中缓存要么重试成功。
      this.startEpgTimer(key);
    });
  }

  private startEpgTimer(key: string): void {
    this.stopEpgTimer();
    this.epgTimer = setInterval((): void => {
      if (!this.active || this.epgChannelKey !== key) {
        return;
      }
      // 定时器闭包里的旧快照可能属于上一路流，必须重新解析当前频道。
      const channel: LiveChannelItem | null = this.currentChannel();
      if (channel === null) {
        return;
      }
      this.loadEpg(channel, key);
    }, EPG_REFRESH_MS);
  }

  private stopEpgTimer(): void {
    if (this.epgTimer >= 0) {
      clearInterval(this.epgTimer);
      this.epgTimer = -1;
    }
  }

  private programText(info: EpgInfo | null): string {
    if (info === null) {
      return '';
    }
    const start: string = this.clockOfSource(info.startTime);
    const end: string = this.clockOfSource(info.endTime);
    if (start.length === 0 || end.length === 0) {
      return info.title;
    }
    return `${info.title}  ${start}-${end}`;
  }

  private clockOfSource(value: string): string {
    const parts: string[] = value.split(' ');
    if (parts.length < 2) {
      return '';
    }
    const time: string[] = parts[1].split(':');
    return time.length >= 2 ? `${time[0]}:${time[1]}` : '';
  }

  private updateClock(): void {
    const now: Date = new Date();
    this.clockText = `${this.two(now.getMonth() + 1)}-${this.two(now.getDate())} ` +
      `${this.two(now.getHours())}:${this.two(now.getMinutes())}`;
  }

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  // MARK: - 画面比例

  /** 当前档位下视频容器的宽（vp）。16:9 / 4:3 / 原始 收缩容器后交给 FIT，其余铺满。 */
  private frameWidth(): number {
    const areaW: number = this.safeWidth();
    const areaH: number = this.safeHeight();
    switch (this.scaleMode) {
      case 1:
        return Math.max(1, Math.min(areaW, areaH * 16 / 9));
      case 2:
        return Math.max(1, Math.min(areaW, areaH * 4 / 3));
      case 4:
        return this.originalSize(areaW, areaH)[0];
      default:
        return areaW;
    }
  }

  private frameHeight(): number {
    const areaW: number = this.safeWidth();
    const areaH: number = this.safeHeight();
    switch (this.scaleMode) {
      case 1:
        return this.frameWidth() * 9 / 16;
      case 2:
        return this.frameWidth() * 3 / 4;
      case 4:
        return this.originalSize(areaW, areaH)[1];
      default:
        return areaH;
    }
  }

  /**
   * 「原始」档：按播放器真实上报的像素尺寸（除以屏幕密度换算成 vp）等比放入可用区域。
   * 尺寸未上报时退回铺满 + FIT —— 这是唯一诚实的选择，不按 16:9 猜。
   */
  private originalSize(areaW: number, areaH: number): number[] {
    const density: number = this.density();
    if (this.videoWidth <= 0 || this.videoHeight <= 0 || density <= 0) {
      return [areaW, areaH];
    }
    const rawW: number = this.videoWidth / density;
    const rawH: number = this.videoHeight / density;
    const scale: number = Math.min(1, areaW / rawW, areaH / rawH);
    return [Math.max(1, rawW * scale), Math.max(1, rawH * scale)];
  }

  /**
   * 可用区域未知（首帧 onAreaChange 尚未触发）时返回 0，由调用方退回百分比布局。
   * 这里刻意不给 1920×1080 之类的兜底值：vp 不是像素，猜出来的尺寸只会把画面摆错。
   */
  private safeWidth(): number {
    return this.areaWidth;
  }

  private safeHeight(): number {
    return this.areaHeight;
  }

  private frameWidthAttr(): Length {
    return this.areaWidth > 0 ? this.frameWidth() : '100%';
  }

  private frameHeightAttr(): Length {
    return this.areaHeight > 0 ? this.frameHeight() : '100%';
  }

  private density(): number {
    try {
      const value: number = display.getDefaultDisplaySync().densityPixels;
      return Number.isFinite(value) && value > 0 ? value : 0;
    } catch (error) {
      console.error(`[LivePage] density unavailable: ${error}`);
      return 0;
    }
  }

  private setScaleMode(mode: number): void {
    if (mode < 0 || mode >= LIVE_SCALE_MODE_COUNT) {
      return;
    }
    this.coordinator.setScaleMode(mode);
    this.scaleMode = this.coordinator.scaleMode;
  }

  private resolutionText(): string {
    if (this.videoWidth > 0 && this.videoHeight > 0) {
      return `${this.videoWidth}×${this.videoHeight}`;
    }
    return '—';
  }

  // MARK: - 面板

  private openPanel(panel: number): void {
    this.panel = panel;
    if (panel === PANEL_CHANNELS) {
      this.groupCursor = this.selectedGroupIndex >= 0 ? this.selectedGroupIndex : 0;
      this.channelSection = SECTION_CHANNELS;
      this.channelCursor = this.channelIndex >= 0 ? this.channelIndex : 0;
    } else {
      this.settingsSection = SECTION_SCALE;
      this.lineCursor = this.lineIndex >= 0 ? this.lineIndex : 0;
      this.actionCursor = ACTION_FAVORITE;
    }
    this.schedulePanelHide();
    this.restoreInputFocus();
  }

  private closePanels(): boolean {
    if (this.panel === PANEL_NONE) {
      return false;
    }
    this.panel = PANEL_NONE;
    this.clearPanelTimer();
    this.restoreInputFocus();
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

  private restoreInputFocus(): void {
    try {
      this.getUIContext().getFocusController().requestFocus(INPUT_FOCUS_ID);
    } catch (error) {
      console.error(`[LivePage] requestFocus failed: ${error}`);
    }
  }

  private visibleChannels(): LiveChannelItem[] {
    const index: number = this.groupCursor >= 0 ? this.groupCursor : this.selectedGroupIndex;
    if (index < 0 || index >= this.groups.length) {
      return [];
    }
    return this.groups[index].channels;
  }

  private clampCursor(value: number, length: number): number {
    if (length <= 0) {
      return 0;
    }
    if (value < 0) {
      return 0;
    }
    return value >= length ? length - 1 : value;
  }

  /**
   * 面板列表项不是焦点节点（键盘/遥控器由本页统一处理），所以列表不会自己跟着光标滚。
   * 必须显式把光标滚进视口，否则长分组里光标会跑出屏幕、按键看起来「没反应」。
   */
  private scrollIntoView(scroller: Scroller, index: number): void {
    if (index < 0) {
      return;
    }
    try {
      scroller.scrollToIndex(index, true, ScrollAlign.CENTER);
    } catch (error) {
      console.error(`[LivePage] scrollToIndex failed: ${error}`);
    }
  }

  private scrollChannelCursor(): void {
    this.scrollIntoView(this.channelScroller, this.channelCursor);
  }

  private scrollGroupCursor(): void {
    this.scrollIntoView(this.groupScroller, this.groupCursor);
  }

  private scrollLineCursor(): void {
    this.scrollIntoView(this.lineScroller, this.lineCursor);
  }

  // MARK: - 输入：遥控器 / 键盘

  private handleKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    // 遥控器菜单键开关直播设置：这是设置面板在纯遥控器环境下的唯一入口。
    if (event.keyCode === KeyCode.KEYCODE_MENU) {
      if (this.panel === PANEL_SETTINGS) {
        this.closePanels();
      } else {
        this.openPanel(PANEL_SETTINGS);
      }
      return true;
    }
    // 字母快捷键先于面板分发：键盘上没有菜单键，面板打开时也要能用。
    if (this.handleShortcut(event.keyText)) {
      return true;
    }
    if (this.panel !== PANEL_NONE) {
      return this.handlePanelKey(event.keyCode);
    }
    switch (event.keyCode) {
      case KeyCode.KEYCODE_DPAD_UP:
        this.coordinator.switchChannel(-1);
        return true;
      case KeyCode.KEYCODE_DPAD_DOWN:
        this.coordinator.switchChannel(1);
        return true;
      case KeyCode.KEYCODE_DPAD_LEFT:
        this.openPanel(PANEL_CHANNELS);
        return true;
      case KeyCode.KEYCODE_DPAD_RIGHT:
        this.coordinator.switchLine(1);
        return true;
      case KeyCode.KEYCODE_DPAD_CENTER:
      case KeyCode.KEYCODE_ENTER:
        this.primaryAction();
        return true;
      case KeyCode.KEYCODE_MEDIA_PLAY_PAUSE:
      case KeyCode.KEYCODE_SPACE:
        this.coordinator.togglePlayback();
        return true;
      case KeyCode.KEYCODE_ESCAPE:
        this.closePanels();
        return true;
      default:
        // 除返回键（交给系统走 onBackPressed）外，未识别的按键也一律吃掉：
        // 一旦返回 false，ArkUI 会自行做方向焦点移动，焦点可能离开输入层，
        // 之后方向键就再也送不到本页，遥控器等于失灵。
        return event.keyCode !== KeyCode.KEYCODE_BACK;
    }
  }

  /** 确定键的语义随状态变化：出错先重试，否则打开频道列表。 */
  private primaryAction(): void {
    if (this.errorMessage.length > 0) {
      this.coordinator.retry();
      return;
    }
    this.openPanel(PANEL_CHANNELS);
  }

  /** 键盘字母快捷键：遥控器与触摸之外的第三条输入通道。 */
  private handleShortcut(keyText: string): boolean {
    // 只认单字符字母：方向键/确定键的 keyText 可能是 "DPAD_UP" 之类的名字，不能误判成快捷键。
    if (keyText.length !== 1) {
      return false;
    }
    switch (keyText.toLowerCase()) {
      case 's':
        this.openPanel(PANEL_SETTINGS);
        return true;
      case 'c':
        this.openPanel(PANEL_CHANNELS);
        return true;
      case 'f':
        this.toggleFavorite();
        return true;
      case 'r':
        this.coordinator.retry();
        return true;
      default:
        return false;
    }
  }

  private handlePanelKey(keyCode: number): boolean {
    if (this.panel === PANEL_CHANNELS) {
      return this.handleChannelPanelKey(keyCode);
    }
    return this.handleSettingsPanelKey(keyCode);
  }

  private handleChannelPanelKey(keyCode: number): boolean {
    const channels: LiveChannelItem[] = this.visibleChannels();
    switch (keyCode) {
      case KeyCode.KEYCODE_DPAD_UP:
        if (this.channelSection === SECTION_GROUPS) {
          this.schedulePanelHide();
          return true;
        }
        if (this.channelCursor <= 0) {
          this.channelSection = SECTION_GROUPS;
        } else {
          this.channelCursor = this.channelCursor - 1;
          this.scrollChannelCursor();
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_DOWN:
        if (this.channelSection === SECTION_GROUPS) {
          this.channelSection = SECTION_CHANNELS;
          this.channelCursor = this.clampCursor(this.channelCursor, channels.length);
          this.scrollChannelCursor();
        } else if (channels.length > 0) {
          this.channelCursor = this.clampCursor(this.channelCursor + 1, channels.length);
          this.scrollChannelCursor();
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_LEFT:
        if (this.channelSection === SECTION_GROUPS) {
          const previous: number = this.clampCursor(this.groupCursor - 1, this.groups.length);
          if (previous !== this.groupCursor) {
            this.groupCursor = previous;
            this.channelCursor = 0;
            this.scrollGroupCursor();
            this.scrollChannelCursor();
          }
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_RIGHT:
        if (this.channelSection === SECTION_GROUPS) {
          const next: number = this.clampCursor(this.groupCursor + 1, this.groups.length);
          if (next !== this.groupCursor) {
            this.groupCursor = next;
            this.channelCursor = 0;
            this.scrollGroupCursor();
            this.scrollChannelCursor();
          }
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_CENTER:
      case KeyCode.KEYCODE_ENTER:
        if (this.channelSection === SECTION_GROUPS) {
          this.coordinator.selectGroup(this.groupCursor);
          this.channelSection = SECTION_CHANNELS;
          this.channelCursor = 0;
          this.scrollChannelCursor();
          this.schedulePanelHide();
        } else if (this.channelCursor >= 0 && this.channelCursor < channels.length) {
          this.coordinator.selectChannel(this.channelCursor, this.groupCursor);
          // 选台即关面板，不要再武装自动隐藏定时器。
          this.closePanels();
          return true;
        }
        return true;
      default:
        return keyCode !== KeyCode.KEYCODE_BACK;
    }
  }

  private handleSettingsPanelKey(keyCode: number): boolean {
    const lineCount: number = this.lineCount();
    switch (keyCode) {
      case KeyCode.KEYCODE_DPAD_UP:
        if (this.settingsSection === SECTION_SCALE) {
          if (this.scaleMode >= SCALE_COLUMNS) {
            this.setScaleMode(this.scaleMode - SCALE_COLUMNS);
          }
        } else if (this.settingsSection === SECTION_LINES) {
          if (this.lineCursor <= 0) {
            this.settingsSection = SECTION_SCALE;
          } else {
            this.lineCursor = this.lineCursor - 1;
            this.scrollLineCursor();
          }
        } else {
          this.settingsSection = SECTION_LINES;
          this.lineCursor = this.clampCursor(lineCount - 1, lineCount);
          this.scrollLineCursor();
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_DOWN:
        if (this.settingsSection === SECTION_SCALE) {
          if (this.scaleMode + SCALE_COLUMNS < LIVE_SCALE_MODE_COUNT) {
            this.setScaleMode(this.scaleMode + SCALE_COLUMNS);
          } else {
            this.settingsSection = SECTION_LINES;
            this.lineCursor = 0;
          }
        } else if (this.settingsSection === SECTION_LINES) {
          if (this.lineCursor + 1 < lineCount) {
            this.lineCursor = this.lineCursor + 1;
            this.scrollLineCursor();
          } else {
            this.settingsSection = SECTION_ACTIONS;
          }
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_LEFT:
        if (this.settingsSection === SECTION_SCALE) {
          if (this.scaleMode % SCALE_COLUMNS > 0) {
            this.setScaleMode(this.scaleMode - 1);
          }
        } else if (this.settingsSection === SECTION_ACTIONS) {
          this.actionCursor = ACTION_FAVORITE;
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_RIGHT:
        if (this.settingsSection === SECTION_SCALE) {
          if (this.scaleMode % SCALE_COLUMNS < SCALE_COLUMNS - 1 &&
            this.scaleMode + 1 < LIVE_SCALE_MODE_COUNT) {
            this.setScaleMode(this.scaleMode + 1);
          }
        } else if (this.settingsSection === SECTION_ACTIONS) {
          this.actionCursor = ACTION_RETRY;
        }
        this.schedulePanelHide();
        return true;
      case KeyCode.KEYCODE_DPAD_CENTER:
      case KeyCode.KEYCODE_ENTER:
        this.activateSettingsItem();
        this.schedulePanelHide();
        return true;
      default:
        return keyCode !== KeyCode.KEYCODE_BACK;
    }
  }

  private activateSettingsItem(): void {
    if (this.settingsSection === SECTION_SCALE) {
      this.setScaleMode(this.scaleMode);
      return;
    }
    if (this.settingsSection === SECTION_LINES) {
      this.coordinator.selectLine(this.lineCursor);
      return;
    }
    if (this.actionCursor === ACTION_FAVORITE) {
      this.toggleFavorite();
    } else {
      this.coordinator.retry();
    }
  }

  private lineCount(): number {
    const channel: LiveChannelItem | null = this.currentChannel();
    return channel === null ? 0 : channel.channelUrls.length;
  }

  // MARK: - 输入：触摸

  private handleSwipe(dx: number, dy: number): void {
    if (Math.abs(dx) < SWIPE_THRESHOLD && Math.abs(dy) < SWIPE_THRESHOLD) {
      return;
    }
    if (Math.abs(dy) >= Math.abs(dx)) {
      this.coordinator.switchChannel(dy > 0 ? -1 : 1);
    } else {
      this.coordinator.switchLine(dx > 0 ? -1 : 1);
    }
  }

  private handleTap(): void {
    if (this.panel !== PANEL_NONE) {
      this.closePanels();
      return;
    }
    this.primaryAction();
  }

  // MARK: - 渲染

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#000000')
        this.videoLayer()
        this.hudLayer()
        this.inputLayer()
        if (this.panel === PANEL_CHANNELS) {
          this.channelPanel()
        }
        if (this.panel === PANEL_SETTINGS) {
          this.settingsPanel()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        const width: number = Number(newArea.width);
        const height: number = Number(newArea.height);
        if (Number.isFinite(width) && width > 0 && Math.abs(width - this.areaWidth) > 0.5) {
          this.areaWidth = width;
        }
        if (Number.isFinite(height) && height > 0 && Math.abs(height - this.areaHeight) > 0.5) {
          this.areaHeight = height;
        }
      })
    }
    .hideTitleBar(true)
    .backgroundColor('#000000')
    // 返回键先关最上层面板，面板全关时才真的退出直播路由。
    .onBackPressed((): boolean => this.closePanels())
  }

  /**
   * 视频层。XComponentType.SURFACE 自带独立合成层，父节点 clip 对 surface 不生效，
   * 所以「裁剪」档靠 AVPlayer 的 FIT_CROP，这里只负责把容器摆成正确尺寸。
   */
  @Builder
  private videoLayer() {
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
  }

  /** 顶部信息 + 底部节目单。整层不吃事件，触摸/按键统一交给下面那层输入层。 */
  @Builder
  private hudLayer() {
    Column() {
      Row() {
        Column({ space: 3 }) {
          Text(this.channelTitle())
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.TEXT)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subTitle())
            .fontSize(12)
            .fontColor(AppTheme.TEXT_MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row({ space: 10 }) {
          Text(this.resolutionText())
            .fontSize(12)
            .fontColor(AppTheme.TEXT_MUTED)
          Text(this.clockText)
            .fontSize(15)
            .fontColor(AppTheme.ACCENT)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Blank()

      Column({ space: 3 }) {
        if (this.epgNow.length > 0) {
          Text(`正在播出  ${this.epgNow}`)
            .fontSize(13)
            .fontColor(AppTheme.TEXT)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.epgNext.length > 0) {
          Text(`接下来  ${this.epgNext}`)
            .fontSize(12)
            .fontColor(AppTheme.TEXT_MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.loading || this.errorMessage.length > 0) {
          Text(this.errorMessage.length > 0 ? this.errorMessage : this.statusText)
            .fontSize(13)
            .fontColor(this.errorMessage.length > 0 ? AppTheme.DANGER : AppTheme.WARM)
            .maxLines(2)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      Text('↑↓ 换台　← 频道列表　→ 换线路　确定 打开列表')
        .fontSize(11)
        .fontColor(AppTheme.TEXT_MUTED)
        .opacity(0.75)
        .maxLines(1)
        .margin({ top: 8 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 28, right: 28, top: 22, bottom: 20 })
    .alignItems(HorizontalAlign.Start)
    .hitTestBehavior(HitTestMode.None)
  }

  /** 全屏输入层：唯一的可聚焦节点，把遥控器/键盘/触摸手势收在一处。 */
  @Builder
  private inputLayer() {
    Column()
      .width('100%')
      .height('100%')
      .focusable(true)
      .id(INPUT_FOCUS_ID)
      .defaultFocus(true)
      .onKeyEvent((event: KeyEvent): boolean => this.handleKey(event))
      .gesture(
        GestureGroup(GestureMode.Parallel,
          TapGesture({ count: 1 })
            .onAction((): void => {
              this.handleTap();
            }),
          PanGesture({ fingers: 1, direction: PanDirection.All, distance: SWIPE_THRESHOLD })
            .onActionEnd((event: GestureEvent): void => {
              this.handleSwipe(event.offsetX, event.offsetY);
            })
        )
      )
  }

  // MARK: - 频道面板

  /**
   * 左面板。用 alignContent 定位面板体、而不是再用一个满屏 Row 包一层：
   * 满屏 Row 会盖住下面的遮罩，点面板外的区域就永远关不掉面板。
   * 面板体自己只占 330 宽，右边剩下的区域由遮罩接收点击。
   */
  @Builder
  private channelPanel() {
    Stack({ alignContent: Alignment.Start }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .focusable(false)
        .onClick((): void => {
          this.closePanels();
        })
      this.channelPanelBody()
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private channelPanelBody() {
    Column({ space: 10 }) {
      Row() {
        Text('频道')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
        Blank()
        Text('直播设置')
          .fontSize(13)
          .fontColor(AppTheme.ACCENT)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.openPanel(PANEL_SETTINGS);
          })
      }
      .width('100%')

      List({ space: 8, scroller: this.groupScroller }) {
        ForEach(this.groups, (group: LiveChannelGroup, index: number) => {
          ListItem() {
            Text(group.groupName.length > 0 ? group.groupName : `分组 ${index + 1}`)
              .fontSize(13)
              .fontColor(index === this.groupCursor ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 12, right: 12, top: 7, bottom: 7 })
              .backgroundColor(index === this.groupCursor ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
              .borderRadius(16)
              .onClick((): void => {
                this.groupCursor = index;
                this.channelCursor = 0;
                this.channelSection = SECTION_CHANNELS;
                this.coordinator.selectGroup(index);
                this.scrollGroupCursor();
                this.scrollChannelCursor();
                this.schedulePanelHide();
              })
          }
        }, (group: LiveChannelGroup, index: number): string => `g${index}_${group.groupName}`)
      }
      .listDirection(Axis.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .height(40)

      List({ space: 4, scroller: this.channelScroller }) {
        ForEach(this.visibleChannels(), (channel: LiveChannelItem, index: number) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(channel.channelName.length > 0 ? channel.channelName : `频道 ${index + 1}`)
                .fontSize(14)
                .fontColor(index === this.channelIndex && this.groupCursor === this.playbackGroupIndex
                  ? AppTheme.ACCENT : AppTheme.TEXT)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (channel.channelUrls.length > 1) {
                Text(`${channel.channelUrls.length}`)
                  .fontSize(11)
                  .fontColor(AppTheme.TEXT_MUTED)
              }
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 9, bottom: 9 })
            .backgroundColor(index === this.channelCursor && this.channelSection === SECTION_CHANNELS
              ? AppTheme.SURFACE_RAISED : Color.Transparent)
            .borderRadius(AppTheme.CARD_RADIUS)
            .onClick((): void => {
              this.channelCursor = index;
              this.channelSection = SECTION_CHANNELS;
              this.coordinator.selectChannel(index, this.groupCursor);
              this.closePanels();
            })
          }
        }, (channel: LiveChannelItem, index: number): string => `c${index}_${channel.channelName}`)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Auto)
    }
    .width(330)
    .height('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: 20 })
    .backgroundColor(AppTheme.SURFACE)
    // 面板内不注册焦点节点：方向键统一由 inputLayer 处理，不让焦点系统抢走按键。
    .focusable(false)
  }

  // MARK: - 设置面板

  @Builder
  private settingsPanel() {
    Stack({ alignContent: Alignment.End }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .focusable(false)
        .onClick((): void => {
          this.closePanels();
        })
      this.settingsPanelBody()
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private settingsPanelBody() {
    Column({ space: 12 }) {
      Row() {
        Text('直播设置')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
        Blank()
        Text('关闭')
          .fontSize(13)
          .fontColor(AppTheme.TEXT_MUTED)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.closePanels();
          })
      }
      .width('100%')

      Text('画面比例')
        .fontSize(12)
        .fontColor(AppTheme.TEXT_MUTED)
        .width('100%')
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          this.scaleModeCell(0)
          this.scaleModeCell(1)
          this.scaleModeCell(2)
        }
        .width('100%')
        Row({ space: 8 }) {
          this.scaleModeCell(3)
          this.scaleModeCell(4)
          this.scaleModeCell(5)
        }
        .width('100%')
      }
      .width('100%')

      Text(`线路（${this.lineCount()} 条）`)
        .fontSize(12)
        .fontColor(AppTheme.TEXT_MUTED)
        .width('100%')
      List({ space: 4, scroller: this.lineScroller }) {
        ForEach(this.lineEntries(), (entry: string, index: number) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(entry)
                .fontSize(13)
                .fontColor(index === this.lineIndex ? AppTheme.ACCENT : AppTheme.TEXT)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (index === this.lineIndex) {
                Text('播放中')
                  .fontSize(11)
                  .fontColor(AppTheme.ACCENT)
              }
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .backgroundColor(index === this.lineCursor && this.settingsSection === SECTION_LINES
              ? AppTheme.SURFACE_RAISED : Color.Transparent)
            .borderRadius(AppTheme.CARD_RADIUS)
            .onClick((): void => {
              this.lineCursor = index;
              this.settingsSection = SECTION_LINES;
              this.coordinator.selectLine(index);
              this.scrollLineCursor();
              this.schedulePanelHide();
            })
          }
        }, (entry: string, index: number): string => `l${index}_${entry}`)
      }
      .width('100%')
      .height(140)
      .scrollBar(BarState.Auto)

      Row({ space: 10 }) {
        this.actionButton(this.isFavorite() ? '取消收藏' : '收藏频道',
          this.actionCursor === ACTION_FAVORITE,
          (): void => {
            this.actionCursor = ACTION_FAVORITE;
            this.toggleFavorite();
          })
        this.actionButton('重试播放', this.actionCursor === ACTION_RETRY, (): void => {
          this.actionCursor = ACTION_RETRY;
          this.coordinator.retry();
        })
      }
      .width('100%')

      Column({ space: 4 }) {
        Text(`状态  ${this.errorMessage.length > 0 ? this.errorMessage : this.statusText}`)
          .fontSize(12)
          .fontColor(this.errorMessage.length > 0 ? AppTheme.DANGER : AppTheme.TEXT_MUTED)
          .maxLines(2)
          .width('100%')
        Text(`分辨率  ${this.resolutionText()}　播放器  ${playerEngineTitle(
          this.currentPlayerType())}`)
          .fontSize(12)
          .fontColor(AppTheme.TEXT_MUTED)
          .width('100%')
        Text('网速  该平台无可靠数据，未显示')
          .fontSize(12)
          .fontColor(AppTheme.TEXT_MUTED)
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width(360)
    .height('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: 20 })
    .backgroundColor(AppTheme.SURFACE)
    .focusable(false)
  }

  @Builder
  private scaleModeCell(mode: number) {
    Text(liveScaleModeTitle(mode))
      .fontSize(13)
      .fontColor(mode === this.scaleMode ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .layoutWeight(1)
      .padding({ top: 8, bottom: 8 })
      .backgroundColor(mode === this.scaleMode ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
      .borderRadius(AppTheme.CARD_RADIUS)
      .onClick((): void => {
        this.settingsSection = SECTION_SCALE;
        this.setScaleMode(mode);
        this.schedulePanelHide();
      })
  }

  @Builder
  private actionButton(title: string, selected: boolean, action: () => void) {
    Text(title)
      .fontSize(13)
      .fontColor(selected ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .layoutWeight(1)
      .padding({ top: 9, bottom: 9 })
      .backgroundColor(selected ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
      .borderRadius(AppTheme.CARD_RADIUS)
      .onClick(action)
  }

  private currentPlayerType(): PlayerEngine {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      return PlayerEngine.System;
    }
    const raw: number = channel.currentPlayerType;
    // 解析层已知的引擎原始值只有 0/10/20，其余一律按系统播放器呈现（本端只实现系统播放器）。
    if (raw === PlayerEngine.VLC) {
      return PlayerEngine.VLC;
    }
    if (raw === PlayerEngine.IJK) {
      return PlayerEngine.IJK;
    }
    return PlayerEngine.System;
  }

  private lineEntries(): string[] {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      return [];
    }
    const entries: string[] = [];
    for (let index: number = 0; index < channel.channelUrls.length; index++) {
      const name: string = index < channel.lineSourceNames.length
        ? channel.lineSourceNames[index].trim() : '';
      const label: string = name.length > 0 ? name : `线路 ${index + 1}`;
      const hasAgent: boolean = index < channel.lineUserAgents.length &&
        channel.lineUserAgents[index].trim().length > 0;
      const hasEpg: boolean = index < channel.lineEpgUrls.length &&
        channel.lineEpgUrls[index].trim().length > 0;
      let suffix: string = '';
      if (hasAgent) {
        suffix += '  UA';
      }
      if (hasEpg) {
        suffix += '  EPG';
      }
      entries.push(`${label}${suffix}`);
    }
    return entries;
  }

  private channelTitle(): string {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      return this.groups.length > 0 ? '未选择频道' : '暂无直播源';
    }
    return channel.channelName;
  }

  private subTitle(): string {
    const channel: LiveChannelItem | null = this.currentChannel();
    if (channel === null) {
      return this.groups.length > 0 ? '按确定键打开频道列表' : '请先在设置中配置直播源';
    }
    const parts: string[] = [];
    const group: string = this.currentGroupName();
    if (group.length > 0) {
      parts.push(group);
    }
    parts.push(`线路 ${channel.sourceIndex + 1}/${channel.channelUrls.length}`);
    const source: string = this.favoriteSourceName();
    if (source.length > 0) {
      parts.push(source);
    }
    if (Prefs.getBool(HawkConfig.LIVE_CHANNEL_REVERSE, false)) {
      parts.push('反向');
    }
    return parts.join('　');
  }
}

@Builder
export function livePage(_param: Object) {
  LivePage()
}
