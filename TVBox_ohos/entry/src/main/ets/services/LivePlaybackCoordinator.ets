import { BusinessError } from '@kit.BasicServicesKit';
import { media } from '@kit.MediaKit';
import { copyLiveChannel, copyLiveGroups } from './LiveData';
import { HawkConfig, LiveChannelGroup, LiveChannelItem } from './Models';
import { PlaybackCallbacks, PlaybackController, PlaybackResourceBusyError } from './PlaybackController';
import { Prefs } from './Preferences';

const DEFAULT_CONNECT_TIMEOUT_SECONDS: number = 10;
/** 连接超时上限：配置里填了极大值也不能让一次换台永远挂着。 */
const MAX_CONNECT_TIMEOUT_SECONDS: number = 120;
const STABLE_PLAYING_MS: number = 5000;
/** 单次恢复会话内的总尝试次数上限，避免超长列表被逐条试探到天荒地老。 */
const MAX_RECOVERY_ATTEMPTS: number = 40;
/** 原生播放器槽位耗尽是瞬时的，稍等后重试同一线路。 */
const BUSY_RETRY_DELAY_MS: number = 1500;
const MAX_BUSY_RETRIES: number = 3;
const CHANNEL_ID_SEPARATOR: string = String.fromCharCode(31);

/** 直播画面比例档位（与 HawkConfig.LIVE_SCALE 的索引一致）。 */
export const LIVE_SCALE_MODE_COUNT: number = 6;

export function liveScaleModeTitle(mode: number): string {
  switch (mode) {
    case 0: return '默认';
    case 1: return '16:9';
    case 2: return '4:3';
    case 3: return '填充';
    case 4: return '原始';
    case 5: return '裁剪';
    default: return '默认';
  }
}

/**
 * 档位 → AVPlayer 缩放方式。容器尺寸由页面负责：
 *   16:9 / 4:3 / 原始 三种档位把容器收成精确比例再 FIT，等价于「按比例铺满容器」；
 *   默认/填充用整块画面区域，区别只在 SCALED_ASPECT（留黑边）与 FIT（拉伸）。
 */
export function liveScaleTypeForMode(mode: number): media.VideoScaleType {
  switch (mode) {
    case 0: return media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
    case 5: return media.VideoScaleType.VIDEO_SCALE_TYPE_FIT_CROP;
    default: return media.VideoScaleType.VIDEO_SCALE_TYPE_FIT;
  }
}

class ChannelPosition {
  readonly groupIndex: number;
  readonly channelIndex: number;

  constructor(groupIndex: number, channelIndex: number) {
    this.groupIndex = groupIndex;
    this.channelIndex = channelIndex;
  }
}

/** ArkUI 页面可将这些强类型回调直接写入自己的 @State。 */
export class LivePlaybackCallbacks {
  onGroupsChange: (groups: LiveChannelGroup[]) => void =
    (_groups: LiveChannelGroup[]): void => {};
  onSelectionChange: (groupIndex: number, playbackGroupIndex: number,
    channelIndex: number, lineIndex: number) => void =
    (_groupIndex: number, _playbackGroupIndex: number,
      _channelIndex: number, _lineIndex: number): void => {};
  onStateChange: (status: string, loading: boolean, playing: boolean, error: string) => void =
    (_status: string, _loading: boolean, _playing: boolean, _error: string): void => {};
  /** 平台真实上报的视频尺寸（px）；0 表示无效值，页面必须据此回退而不得猜测。 */
  onVideoSizeChange: (width: number, height: number) => void =
    (_width: number, _height: number): void => {};
}

/**
 * 直播选择与故障恢复状态机。AVPlayer 的创建、换源和释放始终只由 PlaybackController 负责。
 * 输入和所有对外模型都深复制，页面无法改写协调器持有的会话快照。
 */
export class LivePlaybackCoordinator {
  private readonly playback: PlaybackController = new PlaybackController();
  private callbacks: LivePlaybackCallbacks;
  private groupsValue: LiveChannelGroup[] = [];
  private selectedGroupIndexValue: number = -1;
  private playbackGroupIndexValue: number = -1;
  private channelIndexValue: number = -1;
  private lineIndexValue: number = -1;
  private nextLineIndexValue: number = 0;
  private statusValue: string = '';
  private loadingValue: boolean = false;
  private playingValue: boolean = false;
  private errorValue: string = '';
  private epochValue: number = 0;
  private activePlaybackToken: number = -1;
  private connectionTimer: number = -1;
  private stablePlayingTimer: number = -1;
  private attemptedLines: Set<number> = new Set<number>();
  private recoveryChannels: Set<string> = new Set<string>();
  private recoveryAttempts: number = 0;
  private busyRetries: number = 0;
  private scaleModeValue: number = 0;
  private tornDown: boolean = false;

  constructor(callbacks: LivePlaybackCallbacks = new LivePlaybackCallbacks()) {
    this.callbacks = callbacks;
    const playbackCallbacks: PlaybackCallbacks = new PlaybackCallbacks();
    playbackCallbacks.onStateChange = (state: media.AVPlayerState, sourceToken: number): void => {
      this.handlePlayerState(state, sourceToken);
    };
    playbackCallbacks.onVideoSizeChange = (width: number, height: number, sourceToken: number): void => {
      if (this.accepts(this.epochValue, sourceToken)) {
        this.publishVideoSize(width, height);
      }
    };
    playbackCallbacks.onError = (error: BusinessError, sourceToken: number): void => {
      const message: string = error.message.trim().length > 0 ? error.message : '播放器发生错误';
      this.handleAttemptFailure(message, sourceToken, this.epochValue);
    };
    this.playback.setCallbacks(playbackCallbacks);
    this.scaleModeValue = this.normalizeScaleMode(Prefs.getInt(HawkConfig.LIVE_SCALE, 0));
    this.playback.setVideoScaleType(liveScaleTypeForMode(this.scaleModeValue));
  }

  setCallbacks(callbacks: LivePlaybackCallbacks): void {
    this.callbacks = callbacks;
    this.publishAll();
  }

  setSurfaceId(surfaceId: string): void {
    this.playback.setSurfaceId(surfaceId);
  }

  get groups(): LiveChannelGroup[] {
    return copyLiveGroups(this.groupsValue);
  }

  get selectedGroupIndex(): number {
    return this.selectedGroupIndexValue;
  }

  get playbackGroupIndex(): number {
    return this.playbackGroupIndexValue;
  }

  get currentGroup(): LiveChannelGroup | null {
    const group: LiveChannelGroup | null = this.groupAt(this.selectedGroupIndexValue);
    return group === null ? null : this.copyGroup(group);
  }

  get currentChannel(): LiveChannelItem | null {
    const channel: LiveChannelItem | null = this.activeChannel();
    return channel === null ? null : copyLiveChannel(channel);
  }

  get currentLine(): number {
    return this.lineIndexValue;
  }

  get status(): string {
    return this.statusValue;
  }

  get loading(): boolean {
    return this.loadingValue;
  }

  get playing(): boolean {
    return this.playingValue;
  }

  get error(): string {
    return this.errorValue;
  }

  get scaleMode(): number {
    return this.scaleModeValue;
  }

  get videoWidth(): number {
    return this.playback.videoWidth;
  }

  get videoHeight(): number {
    return this.playback.videoHeight;
  }

  get currentFps(): number {
    return this.playback.currentFps;
  }

  getBytesRead(): number {
    return this.playback.getBytesRead();
  }

  /** 切换播放器内核后，按当前频道和线路重新加载。 */
  reloadCurrentLine(): void {
    if (this.playbackGroupIndexValue >= 0 && this.channelIndexValue >= 0) {
      this.selectLine(Math.max(0, this.lineIndexValue));
    }
  }

  /** 切换画面比例：立即落盘并套用到当前播放器（未 prepared 时会在就绪后自动补上）。 */
  setScaleMode(mode: number): void {
    const normalized: number = this.normalizeScaleMode(mode);
    if (normalized === this.scaleModeValue) {
      return;
    }
    this.scaleModeValue = normalized;
    Prefs.setInt(HawkConfig.LIVE_SCALE, normalized);
    this.playback.setVideoScaleType(liveScaleTypeForMode(normalized));
    this.publishVideoSize(this.playback.videoWidth, this.playback.videoHeight);
  }

  private normalizeScaleMode(mode: number): number {
    const normalized: number = this.validIndex(mode);
    if (normalized < 0) {
      return 0;
    }
    return Math.min(normalized, LIVE_SCALE_MODE_COUNT - 1);
  }

  start(groups: LiveChannelGroup[]): void {
    this.tornDown = false;
    this.replaceSnapshot(groups);
    const restored: ChannelPosition | null = this.restoredPosition();
    const initial: ChannelPosition | null = restored !== null ? restored : this.firstPlayablePosition();
    if (initial === null) {
      this.clearPlaybackSelection();
      this.updateState('没有可播放的直播频道', false, false, '没有可播放的直播频道');
      this.invalidateAndResetPlayback();
      return;
    }
    this.beginManualSelection(initial.groupIndex, initial.channelIndex);
  }

  replaceGroups(groups: LiveChannelGroup[]): void {
    const oldKey: string = this.activeChannelKey();
    const oldGroupName: string = this.activeGroupName();
    const oldChannelName: string = this.activeChannelName();
    const oldLineIndex: number = this.lineIndexValue;
    this.replaceSnapshot(groups);
    const retained: ChannelPosition | null = oldKey.length > 0 ? this.findChannelById(oldKey) : null;
    const legacyRetained: ChannelPosition | null = retained === null && oldChannelName.length > 0 ?
      this.findChannel(oldGroupName, oldChannelName) : null;
    const next: ChannelPosition | null = retained !== null ? retained :
      (legacyRetained !== null ? legacyRetained : this.firstPlayablePosition());
    if (next === null) {
      this.clearPlaybackSelection();
      this.updateState('没有可播放的直播频道', false, false, '没有可播放的直播频道');
      this.invalidateAndResetPlayback();
      return;
    }
    const sameChannel: boolean = this.channelKey(next.groupIndex, next.channelIndex) === oldKey;
    if (!this.isPlayablePosition(next.groupIndex, next.channelIndex)) {
      const fallback: ChannelPosition | null = this.firstPlayablePosition();
      if (fallback === null) {
        this.clearPlaybackSelection();
        this.updateState('没有可播放的直播频道', false, false, '没有可播放的直播频道');
        this.invalidateAndResetPlayback();
        return;
      }
      this.beginManualSelection(fallback.groupIndex, fallback.channelIndex);
      return;
    }
    this.selectedGroupIndexValue = next.groupIndex;
    this.playbackGroupIndexValue = next.groupIndex;
    this.channelIndexValue = next.channelIndex;
    const channel: LiveChannelItem = this.groupsValue[next.groupIndex].channels[next.channelIndex];
    channel.sourceIndex = sameChannel ? this.firstPlayableLineAtOrAfter(channel, oldLineIndex) :
      this.firstPlayableLineAtOrAfter(channel, 0);
    this.lineIndexValue = channel.sourceIndex;
    this.resetRecoveryForManualAction();
    this.persistChannel(next.groupIndex, next.channelIndex);
    const epoch: number = this.epochValue;
    this.publishGroups();
    this.publishSelection();
    if (this.epochValue !== epoch) {
      return;
    }
    this.startPlaybackCycle(this.lineIndexValue);
  }

  selectGroup(groupIndex: number): void {
    const normalized: number = this.validIndex(groupIndex);
    if (normalized < 0 || this.groupAt(normalized) === null) {
      return;
    }
    this.selectedGroupIndexValue = normalized;
    this.publishSelection();
  }

  selectChannel(channelIndex: number, groupIndex: number = this.selectedGroupIndexValue): void {
    const normalizedGroup: number = this.validIndex(groupIndex);
    const normalizedChannel: number = this.validIndex(channelIndex);
    if (normalizedGroup < 0 || normalizedChannel < 0 ||
      !this.isPlayablePosition(normalizedGroup, normalizedChannel)) {
      return;
    }
    this.beginManualSelection(normalizedGroup, normalizedChannel);
  }

  switchChannel(delta: number, reverse: boolean = Prefs.getBool(HawkConfig.LIVE_CHANNEL_REVERSE, false),
    crossGroup: boolean = Prefs.getBool(HawkConfig.LIVE_CROSS_GROUP, false)): void {
    if (!Number.isFinite(delta) || delta === 0) {
      return;
    }
    const direction: number = (delta > 0 ? 1 : -1) * (reverse ? -1 : 1);
    const target: ChannelPosition | null = this.adjacentPosition(
      this.playbackGroupIndexValue, this.channelIndexValue, direction, crossGroup, true);
    if (target !== null) {
      this.beginManualSelection(target.groupIndex, target.channelIndex);
    }
  }

  selectLine(lineIndex: number): void {
    const normalized: number = this.validIndex(lineIndex);
    const channel: LiveChannelItem | null = this.activeChannel();
    if (channel === null || normalized < 0 || normalized >= channel.channelUrls.length ||
      channel.channelUrls[normalized].trim().length === 0) {
      return;
    }
    channel.sourceIndex = normalized;
    this.lineIndexValue = normalized;
    this.resetRecoveryForManualAction();
    this.publishGroups();
    this.publishSelection();
    this.startPlaybackCycle(normalized);
  }

  switchLine(delta: number): void {
    const channel: LiveChannelItem | null = this.activeChannel();
    if (channel === null || channel.channelUrls.length === 0 || !Number.isFinite(delta) || delta === 0) {
      return;
    }
    const target: number = this.wrappedPlayableLine(channel, this.lineIndexValue, delta > 0 ? 1 : -1);
    if (target >= 0 && target !== this.lineIndexValue) {
      this.selectLine(target);
    }
  }

  togglePlayback(): void {
    const epoch: number = this.epochValue;
    const token: number = this.activePlaybackToken;
    const wasPlaying: boolean = this.playback.isPlaying;
    if (!wasPlaying && token >= 0) {
      this.assignState('正在恢复播放…', true, false, '');
      this.startConnectionTimer(epoch, token);
    }
    const toggle: Promise<void> = this.playback.toggle();
    if (!wasPlaying && token >= 0) {
      this.publishState();
    }
    toggle.catch((error: Object): void => {
      if (this.accepts(epoch, token)) {
        if (wasPlaying) {
          this.cancelConnectionTimer();
          this.updateState(this.statusValue, false, this.playback.isPlaying, this.errorMessage(error));
        } else {
          this.handleAttemptFailure(this.errorMessage(error), token, epoch);
        }
      }
    });
  }

  retry(): void {
    const channel: LiveChannelItem | null = this.activeChannel();
    if (channel === null || channel.channelUrls.length === 0) {
      return;
    }
    this.resetRecoveryForManualAction();
    const selected: number = this.clampLine(this.lineIndexValue, channel.channelUrls.length);
    this.startPlaybackCycle(selected);
  }

  teardown(): Promise<void> {
    this.tornDown = true;
    this.epochValue = this.epochValue + 1;
    this.activePlaybackToken = -1;
    this.cancelConnectionTimer();
    this.cancelStablePlayingTimer();
    this.attemptedLines.clear();
    this.recoveryChannels.clear();
    this.recoveryAttempts = 0;
    this.busyRetries = 0;
    this.assignState('已停止', false, false, '');
    const teardown: Promise<void> = this.playback.teardown();
    this.publishState();
    return teardown;
  }

  private replaceSnapshot(groups: LiveChannelGroup[]): void {
    this.groupsValue = copyLiveGroups(groups);
    for (const group of this.groupsValue) {
      for (const channel of group.channels) {
        channel.sourceIndex = this.clampLine(channel.sourceIndex, channel.channelUrls.length);
      }
    }
  }

  private beginManualSelection(groupIndex: number, channelIndex: number): void {
    if (!this.isPlayablePosition(groupIndex, channelIndex)) {
      return;
    }
    this.tornDown = false;
    this.selectedGroupIndexValue = groupIndex;
    this.playbackGroupIndexValue = groupIndex;
    this.channelIndexValue = channelIndex;
    const channel: LiveChannelItem = this.groupsValue[groupIndex].channels[channelIndex];
    channel.sourceIndex = this.firstPlayableLineAtOrAfter(channel, channel.sourceIndex);
    this.lineIndexValue = channel.sourceIndex;
    this.resetRecoveryForManualAction();
    this.persistChannel(groupIndex, channelIndex);
    const epoch: number = this.epochValue;
    this.publishGroups();
    this.publishSelection();
    // 回调可能同步又切了一次台；那一轮已经自己启动了播放周期，这里再启动会把它的 epoch 顶掉。
    if (this.epochValue !== epoch) {
      return;
    }
    this.startPlaybackCycle(this.lineIndexValue);
  }

  private selectRecoveredChannel(position: ChannelPosition): void {
    if (!this.isPlayablePosition(position.groupIndex, position.channelIndex)) {
      this.finishRecovery('所有直播频道均无法连接');
      return;
    }
    this.selectedGroupIndexValue = position.groupIndex;
    this.playbackGroupIndexValue = position.groupIndex;
    this.channelIndexValue = position.channelIndex;
    const channel: LiveChannelItem = this.groupsValue[position.groupIndex].channels[position.channelIndex];
    channel.sourceIndex = this.firstPlayableLineAtOrAfter(channel, 0);
    this.lineIndexValue = channel.sourceIndex;
    this.recoveryChannels.add(this.channelKey(position.groupIndex, position.channelIndex));
    this.persistChannel(position.groupIndex, position.channelIndex);
    const epoch: number = this.epochValue;
    this.publishGroups();
    this.publishSelection();
    if (this.epochValue !== epoch) {
      return;
    }
    this.startPlaybackCycle(this.lineIndexValue);
  }

  private resetRecoveryForManualAction(): void {
    this.cancelStablePlayingTimer();
    this.recoveryChannels.clear();
    this.recoveryAttempts = 0;
    this.busyRetries = 0;
    const key: string = this.activeChannelKey();
    if (key.length > 0) {
      this.recoveryChannels.add(key);
    }
  }

  private startPlaybackCycle(startLine: number): void {
    const channel: LiveChannelItem | null = this.activeChannel();
    if (channel === null || channel.channelUrls.length === 0) {
      this.finishRecovery('当前频道没有播放线路');
      return;
    }
    this.attemptedLines.clear();
    this.nextLineIndexValue = this.clampLine(startLine, channel.channelUrls.length);
    this.attemptNextLine();
  }

  private attemptNextLine(): void {
    const channel: LiveChannelItem | null = this.activeChannel();
    if (channel === null) {
      this.finishRecovery('当前频道不可用');
      return;
    }
    if (this.recoveryAttempts >= MAX_RECOVERY_ATTEMPTS) {
      this.finishRecovery('试遍了线路与频道仍无法播放');
      return;
    }
    const lineIndex: number = this.nextUnattemptedLine(channel);
    if (lineIndex < 0) {
      // 对齐 iOS 2.0：当前频道所有线路均失败时停留在当前频道，绝不跨频道自动乱跳
      this.finishRecovery('当前频道播放失败，可尝试切换其他频道');
      return;
    }
    this.recoveryAttempts = this.recoveryAttempts + 1;
    this.attemptedLines.add(lineIndex);
    this.nextLineIndexValue = (lineIndex + 1) % channel.channelUrls.length;
    this.lineIndexValue = lineIndex;
    channel.sourceIndex = lineIndex;
    const epoch: number = this.epochValue + 1;
    this.epochValue = epoch;
    this.activePlaybackToken = -1;
    this.cancelConnectionTimer();
    this.cancelStablePlayingTimer();
    this.assignState(`正在连接线路 ${lineIndex + 1}…`, true, false, '');
    const load: Promise<number> = this.playback.load(channel.channelUrls[lineIndex],
      channel.playbackHeaders());
    const token: number = this.playback.sourceToken;
    if (epoch !== this.epochValue || this.tornDown) {
      return;
    }
    this.activePlaybackToken = token;
    this.startConnectionTimer(epoch, token);
    this.publishGroups();
    this.publishSelection();
    this.publishState();
    load.then((loadedToken: number): void => {
      if (loadedToken !== token || !this.accepts(epoch, token)) {
        return;
      }
    }).catch((error: Object): void => {
      if (error instanceof PlaybackResourceBusyError) {
        this.scheduleBusyRetry(lineIndex, epoch, token);
        return;
      }
      this.handleAttemptFailure(this.errorMessage(error), token, epoch);
    });
  }

  /**
   * 播放器槽位耗尽是控制器内部的瞬时限流，不代表这条线路有问题：
   * 归还已尝试标记并原样重试同一条线路，绝不能因此把频道/线路判死。
   */
  private scheduleBusyRetry(lineIndex: number, epoch: number, sourceToken: number): void {
    if (!this.accepts(epoch, sourceToken)) {
      return;
    }
    if (this.busyRetries >= MAX_BUSY_RETRIES) {
      this.handleAttemptFailure('播放器资源繁忙', sourceToken, epoch);
      return;
    }
    this.busyRetries = this.busyRetries + 1;
    this.attemptedLines.delete(lineIndex);
    this.nextLineIndexValue = lineIndex;
    this.activePlaybackToken = -1;
    this.cancelConnectionTimer();
    this.cancelStablePlayingTimer();
    this.assignState('播放器资源繁忙，正在重试…', true, false, '');
    this.publishState();
    const expectedEpoch: number = epoch;
    setTimeout((): void => {
      if (this.tornDown || expectedEpoch !== this.epochValue) {
        return;
      }
      this.attemptNextLine();
    }, BUSY_RETRY_DELAY_MS);
  }

  private nextUnattemptedLine(channel: LiveChannelItem): number {
    const count: number = channel.channelUrls.length;
    for (let offset: number = 0; offset < count; offset++) {
      const index: number = (this.nextLineIndexValue + offset) % count;
      if (!this.attemptedLines.has(index) && channel.channelUrls[index].trim().length > 0) {
        return index;
      }
      this.attemptedLines.add(index);
    }
    return -1;
  }

  private handlePlayerState(state: media.AVPlayerState, sourceToken: number): void {
    const epoch: number = this.epochValue;
    if (!this.accepts(epoch, sourceToken)) {
      return;
    }
    if (state === 'playing') {
      this.cancelConnectionTimer();
      this.startStablePlayingTimer(epoch, sourceToken);
      const channel: LiveChannelItem | null = this.activeChannel();
      if (channel !== null) {
        channel.sourceIndex = this.lineIndexValue;
      }
      this.publishGroups();
      this.publishSelection();
      // 回调里可能已经切到别的频道，此时不能再把「播放中」写回去。
      if (!this.accepts(epoch, sourceToken)) {
        return;
      }
      this.updateState('播放中', false, true, '');
    } else if (state === 'prepared') {
      this.updateState('已就绪', true, false, '');
    } else if (state === 'paused') {
      this.cancelConnectionTimer();
      this.cancelStablePlayingTimer();
      this.updateState('已暂停', false, false, '');
    } else if (state === 'completed') {
      this.handleAttemptFailure('直播线路已结束', sourceToken, epoch);
    } else if (state === 'error') {
      this.handleAttemptFailure('播放器无法播放当前线路', sourceToken, epoch);
    }
  }

  private handleAttemptFailure(message: string, sourceToken: number, epoch: number): void {
    if (!this.accepts(epoch, sourceToken)) {
      return;
    }
    this.activePlaybackToken = -1;
    this.cancelConnectionTimer();
    this.cancelStablePlayingTimer();
    this.assignState(message, true, false, '');
    this.continueAfterFailure(epoch);
    this.publishState();
  }

  private continueAfterFailure(failedEpoch: number): void {
    this.playback.reset().then((): void => {
      if (!this.tornDown && failedEpoch === this.epochValue && this.activePlaybackToken < 0) {
        this.attemptNextLine();
      }
    }).catch((error: Object): void => {
      if (!this.tornDown && failedEpoch === this.epochValue && this.activePlaybackToken < 0) {
        this.finishRecovery(this.errorMessage(error));
      }
    });
  }

  private recoverAdjacentChannel(): void {
    const playableCount: number = this.playableChannelCount();
    if (playableCount === 0 || this.recoveryChannels.size >= playableCount) {
      this.finishRecovery('所有直播频道均无法连接');
      return;
    }
    let cursorGroup: number = this.playbackGroupIndexValue;
    let cursorChannel: number = this.channelIndexValue;
    for (let step: number = 0; step < playableCount; step++) {
      const next: ChannelPosition | null = this.adjacentPosition(cursorGroup, cursorChannel, 1, true, false);
      if (next === null) {
        break;
      }
      const key: string = this.channelKey(next.groupIndex, next.channelIndex);
      if (!this.recoveryChannels.has(key)) {
        this.selectRecoveredChannel(next);
        return;
      }
      cursorGroup = next.groupIndex;
      cursorChannel = next.channelIndex;
    }
    this.finishRecovery('所有直播频道均无法连接');
  }

  private finishRecovery(message: string): void {
    this.epochValue = this.epochValue + 1;
    this.activePlaybackToken = -1;
    this.cancelConnectionTimer();
    this.cancelStablePlayingTimer();
    this.assignState('播放失败', false, false, message);
    this.playback.reset().catch((_error: Object): void => {});
    this.publishState();
  }

  private startStablePlayingTimer(epoch: number, sourceToken: number): void {
    this.cancelStablePlayingTimer();
    this.stablePlayingTimer = setTimeout((): void => {
      this.stablePlayingTimer = -1;
      if (!this.accepts(epoch, sourceToken) || !this.playback.isPlaying) {
        return;
      }
      this.attemptedLines.clear();
      this.recoveryChannels.clear();
      this.recoveryAttempts = 0;
      this.busyRetries = 0;
      const key: string = this.activeChannelKey();
      if (key.length > 0) {
        this.recoveryChannels.add(key);
      }
    }, STABLE_PLAYING_MS);
  }

  private cancelStablePlayingTimer(): void {
    if (this.stablePlayingTimer >= 0) {
      clearTimeout(this.stablePlayingTimer);
      this.stablePlayingTimer = -1;
    }
  }

  private startConnectionTimer(epoch: number, sourceToken: number): void {
    this.cancelConnectionTimer();
    const configured: number = Prefs.getInt(HawkConfig.LIVE_CONNECT_TIMEOUT, DEFAULT_CONNECT_TIMEOUT_SECONDS);
    const seconds: number = Math.min(MAX_CONNECT_TIMEOUT_SECONDS, Math.max(1, configured));
    this.connectionTimer = setTimeout((): void => {
      this.connectionTimer = -1;
      this.handleAttemptFailure('连接超时', sourceToken, epoch);
    }, seconds * 1000);
  }

  private cancelConnectionTimer(): void {
    if (this.connectionTimer >= 0) {
      clearTimeout(this.connectionTimer);
      this.connectionTimer = -1;
    }
  }

  private accepts(epoch: number, sourceToken: number): boolean {
    return !this.tornDown && epoch === this.epochValue && sourceToken >= 0 &&
      sourceToken === this.activePlaybackToken && sourceToken === this.playback.sourceToken;
  }

  private adjacentPosition(groupIndex: number, channelIndex: number, direction: number,
    crossGroup: boolean, wrapWithinGroup: boolean): ChannelPosition | null {
    if (this.groupsValue.length === 0 || direction === 0) {
      return null;
    }
    const group: LiveChannelGroup | null = this.groupAt(groupIndex);
    if (group !== null && !group.isPassword && group.channels.length > 0) {
      const candidate: number = channelIndex + direction;
      if (candidate >= 0 && candidate < group.channels.length) {
        const inGroup: ChannelPosition | null = this.findPlayableInGroup(groupIndex, candidate, direction);
        if (inGroup !== null) {
          return inGroup;
        }
      }
      if (!crossGroup) {
        if (!wrapWithinGroup) {
          return null;
        }
        const wrappedStart: number = direction > 0 ? 0 : group.channels.length - 1;
        return this.findPlayableInGroup(groupIndex, wrappedStart, direction);
      }
    } else if (!crossGroup) {
      return null;
    }
    let nextGroup: number = groupIndex;
    for (let step: number = 0; step < this.groupsValue.length; step++) {
      nextGroup = this.wrapIndex(nextGroup + direction, this.groupsValue.length);
      const candidateGroup: LiveChannelGroup = this.groupsValue[nextGroup];
      if (candidateGroup.isPassword) {
        continue;
      }
      for (let channelOffset: number = 0; channelOffset < candidateGroup.channels.length; channelOffset++) {
        const candidateChannel: number = direction > 0 ? channelOffset :
          candidateGroup.channels.length - 1 - channelOffset;
        if (this.isPlayablePosition(nextGroup, candidateChannel)) {
          return new ChannelPosition(nextGroup, candidateChannel);
        }
      }
    }
    return null;
  }

  private findPlayableInGroup(groupIndex: number, startIndex: number, direction: number): ChannelPosition | null {
    const group: LiveChannelGroup | null = this.groupAt(groupIndex);
    if (group === null || group.isPassword) {
      return null;
    }
    for (let index: number = startIndex; index >= 0 && index < group.channels.length; index = index + direction) {
      if (this.isPlayablePosition(groupIndex, index)) {
        return new ChannelPosition(groupIndex, index);
      }
    }
    return null;
  }

  private restoredPosition(): ChannelPosition | null {
    const stableId: string = Prefs.getString(HawkConfig.LIVE_CHANNEL_ID).trim();
    if (stableId.length > 0) {
      const stable: ChannelPosition | null = this.findChannelById(stableId);
      if (stable !== null && this.isPlayablePosition(stable.groupIndex, stable.channelIndex)) {
        return stable;
      }
    }
    const oldName: string = Prefs.getString(HawkConfig.LIVE_CHANNEL).trim();
    if (oldName.length > 0) {
      for (let groupIndex: number = 0; groupIndex < this.groupsValue.length; groupIndex++) {
        const group: LiveChannelGroup = this.groupsValue[groupIndex];
        if (group.isPassword) {
          continue;
        }
        for (let channelIndex: number = 0; channelIndex < group.channels.length; channelIndex++) {
          if (group.channels[channelIndex].channelName.trim() === oldName &&
            this.isPlayablePosition(groupIndex, channelIndex)) {
            return new ChannelPosition(groupIndex, channelIndex);
          }
        }
      }
    }
    return null;
  }

  private findChannelById(id: string): ChannelPosition | null {
    for (let groupIndex: number = 0; groupIndex < this.groupsValue.length; groupIndex++) {
      const group: LiveChannelGroup = this.groupsValue[groupIndex];
      for (let channelIndex: number = 0; channelIndex < group.channels.length; channelIndex++) {
        if (this.channelKey(groupIndex, channelIndex) === id) {
          return new ChannelPosition(groupIndex, channelIndex);
        }
      }
    }
    return null;
  }

  private findChannel(groupName: string, channelName: string): ChannelPosition | null {
    for (let groupIndex: number = 0; groupIndex < this.groupsValue.length; groupIndex++) {
      const group: LiveChannelGroup = this.groupsValue[groupIndex];
      if (group.groupName.trim() !== groupName) {
        continue;
      }
      for (let channelIndex: number = 0; channelIndex < group.channels.length; channelIndex++) {
        if (group.channels[channelIndex].channelName.trim() === channelName) {
          return new ChannelPosition(groupIndex, channelIndex);
        }
      }
    }
    return null;
  }

  private firstPlayablePosition(): ChannelPosition | null {
    for (let groupIndex: number = 0; groupIndex < this.groupsValue.length; groupIndex++) {
      const group: LiveChannelGroup = this.groupsValue[groupIndex];
      if (group.isPassword) {
        continue;
      }
      for (let channelIndex: number = 0; channelIndex < group.channels.length; channelIndex++) {
        if (this.isPlayablePosition(groupIndex, channelIndex)) {
          return new ChannelPosition(groupIndex, channelIndex);
        }
      }
    }
    return null;
  }

  private isPlayablePosition(groupIndex: number, channelIndex: number): boolean {
    const group: LiveChannelGroup | null = this.groupAt(groupIndex);
    if (group === null || group.isPassword || channelIndex < 0 || channelIndex >= group.channels.length) {
      return false;
    }
    return group.channels[channelIndex].channelUrls.some((url: string): boolean => url.trim().length > 0);
  }

  private playableChannelCount(): number {
    let count: number = 0;
    for (let groupIndex: number = 0; groupIndex < this.groupsValue.length; groupIndex++) {
      const group: LiveChannelGroup = this.groupsValue[groupIndex];
      if (group.isPassword) {
        continue;
      }
      for (let channelIndex: number = 0; channelIndex < group.channels.length; channelIndex++) {
        if (this.isPlayablePosition(groupIndex, channelIndex)) {
          count = count + 1;
        }
      }
    }
    return count;
  }

  private activeChannel(): LiveChannelItem | null {
    const group: LiveChannelGroup | null = this.groupAt(this.playbackGroupIndexValue);
    if (group === null || this.channelIndexValue < 0 || this.channelIndexValue >= group.channels.length) {
      return null;
    }
    return group.channels[this.channelIndexValue];
  }

  private groupAt(index: number): LiveChannelGroup | null {
    return index >= 0 && index < this.groupsValue.length ? this.groupsValue[index] : null;
  }

  private channelKey(groupIndex: number, channelIndex: number): string {
    const group: LiveChannelGroup | null = this.groupAt(groupIndex);
    if (group === null || channelIndex < 0 || channelIndex >= group.channels.length) {
      return '';
    }
    return `${group.groupName.trim()}${CHANNEL_ID_SEPARATOR}${group.channels[channelIndex].channelName.trim()}`;
  }

  private activeChannelKey(): string {
    return this.channelKey(this.playbackGroupIndexValue, this.channelIndexValue);
  }

  private activeGroupName(): string {
    const group: LiveChannelGroup | null = this.groupAt(this.playbackGroupIndexValue);
    return group === null ? '' : group.groupName.trim();
  }

  private activeChannelName(): string {
    const channel: LiveChannelItem | null = this.activeChannel();
    return channel === null ? '' : channel.channelName.trim();
  }

  private persistChannel(groupIndex: number, channelIndex: number): void {
    const group: LiveChannelGroup | null = this.groupAt(groupIndex);
    if (group === null || channelIndex < 0 || channelIndex >= group.channels.length) {
      return;
    }
    Prefs.setString(HawkConfig.LIVE_CHANNEL_ID, this.channelKey(groupIndex, channelIndex));
    Prefs.setString(HawkConfig.LIVE_CHANNEL, group.channels[channelIndex].channelName);
  }

  private wrappedPlayableLine(channel: LiveChannelItem, from: number, direction: number): number {
    const count: number = channel.channelUrls.length;
    for (let step: number = 1; step <= count; step++) {
      const index: number = this.wrapIndex(from + direction * step, count);
      if (channel.channelUrls[index].trim().length > 0) {
        return index;
      }
    }
    return -1;
  }

  private firstPlayableLineAtOrAfter(channel: LiveChannelItem, preferred: number): number {
    const count: number = channel.channelUrls.length;
    if (count <= 0) {
      return 0;
    }
    const start: number = this.clampLine(preferred, count);
    if (channel.channelUrls[start].trim().length > 0) {
      return start;
    }
    const next: number = this.wrappedPlayableLine(channel, start, 1);
    return next >= 0 ? next : 0;
  }

  private validIndex(value: number): number {
    return Number.isFinite(value) && Math.floor(value) === value ? value : -1;
  }

  private clampLine(index: number, count: number): number {
    const normalized: number = this.validIndex(index);
    return count <= 0 ? 0 : Math.max(0, Math.min(normalized < 0 ? 0 : normalized, count - 1));
  }

  private wrapIndex(index: number, count: number): number {
    if (count <= 0) {
      return 0;
    }
    const value: number = index % count;
    return value < 0 ? value + count : value;
  }

  private copyGroup(group: LiveChannelGroup): LiveChannelGroup {
    const copied: LiveChannelGroup[] = copyLiveGroups([group]);
    return copied[0];
  }

  private clearPlaybackSelection(): void {
    this.selectedGroupIndexValue = -1;
    this.playbackGroupIndexValue = -1;
    this.channelIndexValue = -1;
    this.lineIndexValue = -1;
    this.publishSelection();
  }

  private invalidateAndResetPlayback(): void {
    this.epochValue = this.epochValue + 1;
    this.activePlaybackToken = -1;
    this.cancelConnectionTimer();
    this.cancelStablePlayingTimer();
    this.playback.reset().catch((_error: Object): void => {});
  }

  private assignState(status: string, loading: boolean, playing: boolean, error: string): void {
    this.statusValue = status;
    this.loadingValue = loading;
    this.playingValue = playing;
    this.errorValue = error;
  }

  private publishState(): void {
    try {
      this.callbacks.onStateChange(this.statusValue, this.loadingValue, this.playingValue, this.errorValue);
    } catch (_error) {
    }
  }

  private publishVideoSize(width: number, height: number): void {
    try {
      this.callbacks.onVideoSizeChange(width, height);
    } catch (_error) {
    }
  }

  private updateState(status: string, loading: boolean, playing: boolean, error: string): void {
    this.assignState(status, loading, playing, error);
    this.publishState();
  }

  private publishAll(): void {
    this.publishGroups();
    this.publishSelection();
    this.publishState();
  }

  private publishGroups(): void {
    // 先做快照再回调：回调里可能立刻切台，直接暴露内部数组会让页面拿到半更新的状态。
    const snapshot: LiveChannelGroup[] = copyLiveGroups(this.groupsValue);
    try {
      this.callbacks.onGroupsChange(snapshot);
    } catch (_error) {
    }
  }

  private publishSelection(): void {
    try {
      this.callbacks.onSelectionChange(this.selectedGroupIndexValue, this.playbackGroupIndexValue,
        this.channelIndexValue, this.lineIndexValue);
    } catch (_error) {
    }
  }

  private errorMessage(error: Object): string {
    const message: string = error instanceof Error ? (error as Error).message : `${error}`;
    return message.trim().length > 0 ? message : '播放器发生错误';
  }
}

