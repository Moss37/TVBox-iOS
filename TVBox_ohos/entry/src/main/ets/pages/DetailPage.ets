import { promptAction } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { media } from '@kit.MediaKit';
import { ApiConfig, SourceNameCache } from '../services/ApiConfig';
import { DataStore, VodPlaybackState } from '../services/DataStore';
import { describeError } from '../services/Http';
import { Episode, MovieVideo, SourceBean, VodInfo } from '../services/Models';
import { PlaybackCallbacks, PlaybackController } from '../services/PlaybackController';
import { PlayQualityOption, PlayResult, SourceService } from '../services/SourceService';
import { AppTheme } from '../common/Theme';
import { DetailRouteParam, PlayerRouteParam, SearchRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { EmptyState } from '../components/EmptyState';
import { LoadingOverlay } from '../components/LoadingOverlay';
import { WallpaperBackground } from '../components/WallpaperBackground';

/**
 * 影视仓 2.0 详情页，完全对齐 iOS 2.0 `DetailViewController.swift`：
 * - 底层挂载全局 `WallpaperBackground`；
 * - 左侧 16:9 纯黑底内嵌实时小窗播放器（`XComponent` + `PlaybackController`），加载详情后自动起播；
 *   播放中点击小窗直接无缝进入全屏（携带已解析流与当前进度，不重播）；
 * - 右侧信息栏（片名/来源/元数据/简介）+ 4 彩色胶囊按钮（快速搜索 / 倒序 / 收藏 / 简介）；
 * - 支持多画质切换栏、线路条、剧集分组与剧集网格（长剧集名启用 `TextOverflow.MARQUEE` 跑马灯）；
 * - 无效源自动 Toast「当前源失效」并返回上一页。
 */
@Component
struct DetailPage {
  @Prop video: MovieVideo = new MovieVideo();
  @State private info: VodInfo | null = null;
  @State private selectedFlag: string = '';
  @State private selectedEpisodeIndex: number = 0;
  @State private reversed: boolean = false;
  @State private collected: boolean = false;
  @State private loading: boolean = false;
  @State private sourceName: string = '';
  @State private contentWidth: number = 0;
  @State private currentGroup: number = 0;
  @State private descDialogVisible: boolean = false;

  // 内嵌小窗播放状态
  @State private hasLoadedMedia: boolean = false;
  @State private resolvingPlay: boolean = false;
  @State private buffering: boolean = false;
  @State private previewPlaying: boolean = false;
  @State private previewError: string = '';
  @State private qualities: PlayQualityOption[] = [];
  @State private selectedQualityIndex: number = 0;

  private resolvedUrl: string = '';
  private resolvedHeaders: Record<string, string> = {};
  private resolvedDanmakuUrl: string = '';
  private xComponentController: XComponentController = new XComponentController();
  private playback: PlaybackController = new PlaybackController();
  private active: boolean = false;
  private loadEpoch: number = 0;
  private playEpoch: number = 0;
  private pausedByHide: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.collected = DataStore.isCollected(this.video.id, this.video.sourceKey);
    this.bindPlaybackCallbacks();
    this.loadDetail();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadEpoch = this.loadEpoch + 1;
    this.playEpoch = this.playEpoch + 1;
    this.saveProgressSnapshot();
    this.playback.teardown().catch((): void => {});
  }

  private bindPlaybackCallbacks(): void {
    const cb: PlaybackCallbacks = new PlaybackCallbacks();
    cb.onStateChange = (state: media.AVPlayerState, _token: number): void => {
      if (!this.active) {
        return;
      }
      this.previewPlaying = state === 'playing';
      if (state === 'playing') {
        this.hasLoadedMedia = true;
        this.buffering = false;
        this.previewError = '';
      } else if (state === 'completed') {
        this.playNextEpisode();
      }
    };
    cb.onBufferingChange = (isBuffering: boolean, _token: number): void => {
      if (this.active) {
        this.buffering = isBuffering;
      }
    };
    cb.onError = (err: BusinessError, _token: number): void => {
      if (!this.active) {
        return;
      }
      this.buffering = false;
      this.previewPlaying = false;
      this.previewError = err.message || '播放失败，可切换线路或点击重试';
    };
    this.playback.setCallbacks(cb);
  }

  private resolveExactSource(): SourceBean | null {
    if (this.video.sourceKey.length === 0) {
      return ApiConfig.homeSourceBean;
    }
    return ApiConfig.getSource(this.video.sourceKey);
  }

  private toastAndPopInvalid(msg: string = '当前源失效'): void {
    try {
      promptAction.showToast({ message: msg });
    } catch (_e) {
      // ignore
    }
    RouterModule.pop();
  }

  private loadDetail(): void {
    if (this.loading) {
      return;
    }
    // 支持推送直链模式
    if (this.video.sourceKey === 'push_agent' &&
      (this.video.id.startsWith('http://') || this.video.id.startsWith('https://'))) {
      const fake: VodInfo = new VodInfo();
      fake.id = this.video.id;
      fake.name = this.video.name || '推送播放';
      fake.sourceKey = 'push_agent';
      fake.playFlags = ['直链播放'];
      fake.playFlag = '直链播放';
      fake.playUrlMap.set('直链播放', [new Episode('第1集', this.video.id)]);
      this.info = fake;
      this.sourceName = '直链推送';
      this.selectedFlag = '直链播放';
      this.selectedEpisodeIndex = 0;
      this.startPreviewEpisode(0);
      return;
    }

    const source: SourceBean | null = this.resolveExactSource();
    if (source === null) {
      this.toastAndPopInvalid('当前源失效');
      return;
    }
    this.sourceName = SourceNameCache.get(source.key) ?? source.name;
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.loading = true;
    SourceService.getDetail(source, this.video.id).then((value: VodInfo | null): void => {
      if (!this.active || epoch !== this.loadEpoch) {
        return;
      }
      this.loading = false;
      if (value === null || this.nonemptyFlags(value).length === 0) {
        this.toastAndPopInvalid('当前源失效');
        return;
      }
      this.info = value;
      this.reversed = false;
      this.selectedFlag = this.initialFlag(value);
      this.selectedEpisodeIndex = Math.max(0, value.playIndex);
      this.currentGroup = 0;
      this.restoreHistory(value);
      this.ensureEpisodeSelection();
      this.syncGroupToSelection();
      // 详情就绪后自动在内嵌小窗起播当前集
      const saved: VodPlaybackState | null = DataStore.getPlaybackState(this.video.id, this.video.sourceKey);
      const resumeMs: number = (saved !== null && saved.flag === this.selectedFlag &&
        saved.episodeIndex === this.selectedEpisodeIndex && saved.progressSeconds > 3)
        ? Math.round(saved.progressSeconds * 1000) : 0;
      this.startPreviewEpisode(resumeMs);
    }).catch((_err: Object): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.loading = false;
        this.toastAndPopInvalid('当前源失效');
      }
    });
  }

  private startPreviewEpisode(resumeMs: number = 0): void {
    const ep: Episode | null = this.currentEpisode();
    if (ep === null) {
      return;
    }
    const epoch: number = this.playEpoch + 1;
    this.playEpoch = epoch;
    this.resolvingPlay = true;
    this.buffering = false;
    this.hasLoadedMedia = false;
    this.previewPlaying = false;
    this.previewError = '';
    this.qualities = [];
    this.selectedQualityIndex = 0;
    this.resolvedUrl = '';
    this.resolvedHeaders = {};
    this.resolvedDanmakuUrl = '';

    // 推送直链无需调 SourceService
    if (this.video.sourceKey === 'push_agent') {
      this.resolvingPlay = false;
      this.resolvedUrl = ep.url;
      this.hasLoadedMedia = true;
      this.playback.load(ep.url, {}, resumeMs).catch((err: Object): void => {
        if (this.active && epoch === this.playEpoch) {
          this.previewError = describeError(err);
        }
      });
      return;
    }

    const source: SourceBean | null = this.resolveExactSource();
    if (source === null) {
      this.resolvingPlay = false;
      this.previewError = '播放源不可用';
      return;
    }

    SourceService.resolvePlay(source, this.selectedFlag, ep.url).then((result: PlayResult): void => {
      if (!this.active || epoch !== this.playEpoch) {
        return;
      }
      this.resolvingPlay = false;
      this.resolvedUrl = result.url;
      this.resolvedHeaders = result.headers;
      this.qualities = result.qualities;
      this.selectedQualityIndex = 0;
      this.resolvedDanmakuUrl = result.danmakuUrl;
      if (result.url.trim().length === 0) {
        this.previewError = '未解析到可播放地址';
        return;
      }
      this.hasLoadedMedia = true;
      this.recordHistory(ep, resumeMs);
      this.playback.load(result.url, result.headers, resumeMs).catch((err: Object): void => {
        if (this.active && epoch === this.playEpoch) {
          this.previewError = describeError(err);
        }
      });
    }).catch((err: Object): void => {
      if (this.active && epoch === this.playEpoch) {
        this.resolvingPlay = false;
        this.previewError = `解析失败：${describeError(err)}`;
      }
    });
  }

  private switchQuality(index: number): void {
    if (index < 0 || index >= this.qualities.length || index === this.selectedQualityIndex) {
      return;
    }
    this.selectedQualityIndex = index;
    const target: PlayQualityOption = this.qualities[index];
    this.resolvedUrl = target.url;
    const resumeMs: number = this.playback.currentTimeMs;
    this.buffering = true;
    this.playback.load(target.url, this.resolvedHeaders, resumeMs).catch((err: Object): void => {
      if (this.active) {
        this.buffering = false;
        this.previewError = describeError(err);
      }
    });
  }

  private tapPreviewArea(): void {
    const ep: Episode | null = this.currentEpisode();
    if (ep === null) {
      return;
    }
    // 关键修复（对齐 iOS 2.0）：已加载媒体时点击小窗直接无缝全屏，绝不重新解析/重播
    if (this.hasLoadedMedia && this.resolvedUrl.length > 0) {
      const currentMs: number = this.playback.currentTimeMs;
      this.saveProgressSnapshot();
      this.pausedByHide = true;
      this.playback.pause().catch((): void => {});
      RouterModule.push(RouteName.PLAYER, new PlayerRouteParam(
        this.video,
        this.selectedFlag,
        ep,
        this.selectedEpisodeIndex,
        this.currentEpisodes().slice(),
        this.resolvedUrl,
        this.resolvedHeaders,
        this.qualities.slice(),
        this.resolvedDanmakuUrl,
        currentMs
      ));
      return;
    }
    this.startPreviewEpisode(0);
  }

  private resumePreviewOnShown(): void {
    if (!this.active || !this.pausedByHide || !this.hasLoadedMedia) {
      return;
    }
    this.pausedByHide = false;
    const saved: VodPlaybackState | null = DataStore.getPlaybackState(this.video.sourceKey, this.video.id);
    if (saved !== null) {
      const flagChanged: boolean = saved.flag.length > 0 && saved.flag !== this.selectedFlag &&
        this.info !== null && this.info.playUrlMap.has(saved.flag);
      const episodeChanged: boolean = saved.episodeIndex >= 0 && saved.episodeIndex !== this.selectedEpisodeIndex;
      if (flagChanged || episodeChanged) {
        if (flagChanged) {
          this.selectedFlag = saved.flag;
        }
        const eps: Episode[] = this.currentEpisodes();
        if (saved.episodeIndex >= 0 && saved.episodeIndex < eps.length) {
          this.selectedEpisodeIndex = saved.episodeIndex;
          this.syncGroupToSelection();
        }
        const resumeMs: number = saved.progressSeconds > 1 ? Math.round(saved.progressSeconds * 1000) : 0;
        this.startPreviewEpisode(resumeMs);
        return;
      }
    }
    if (this.resolvedUrl.length > 0) {
      const surfaceId: string = this.xComponentController.getXComponentSurfaceId();
      if (surfaceId.length > 0) {
        this.playback.setSurfaceId(surfaceId);
      }
      const resumeMs: number = saved !== null && saved.progressSeconds > 1
        ? Math.round(saved.progressSeconds * 1000)
        : this.playback.currentTimeMs;
      const epoch: number = this.playEpoch + 1;
      this.playEpoch = epoch;
      this.buffering = true;
      this.previewError = '';
      this.playback.load(this.resolvedUrl, this.resolvedHeaders, resumeMs).catch((err: Object): void => {
        if (this.active && epoch === this.playEpoch) {
          this.buffering = false;
          this.previewError = describeError(err);
        }
      });
    }
  }

  private playNextEpisode(): void {
    const eps: Episode[] = this.currentEpisodes();
    const nextIdx: number = this.selectedEpisodeIndex + 1;
    if (nextIdx >= 0 && nextIdx < eps.length) {
      this.selectedEpisodeIndex = nextIdx;
      this.syncGroupToSelection();
      this.startPreviewEpisode(0);
    }
  }

  private recordHistory(ep: Episode, positionMs: number): void {
    const state: VodPlaybackState = new VodPlaybackState(
      this.selectedFlag,
      this.selectedEpisodeIndex,
      Math.max(0, positionMs / 1000)
    );
    DataStore.addRecord(this.video, ep.name, state);
  }

  private saveProgressSnapshot(): void {
    const ep: Episode | null = this.currentEpisode();
    if (ep === null || !this.hasLoadedMedia) {
      return;
    }
    const pos: number = this.playback.currentTimeMs;
    if (pos > 1000) {
      this.recordHistory(ep, pos);
    }
  }

  private nonemptyFlags(info: VodInfo): string[] {
    return info.playFlags.filter((flag: string): boolean => {
      const episodes: Episode[] | undefined = info.playUrlMap.get(flag);
      return flag.trim().length > 0 && episodes !== undefined && episodes.length > 0;
    });
  }

  private currentFlags(): string[] {
    return this.info === null ? [] : this.nonemptyFlags(this.info as VodInfo);
  }

  private initialFlag(info: VodInfo): string {
    const flags: string[] = this.nonemptyFlags(info);
    return flags.indexOf(info.playFlag) >= 0 ? info.playFlag : (flags.length > 0 ? flags[0] : '');
  }

  private restoreHistory(info: VodInfo): void {
    const state: VodPlaybackState | null = DataStore.getPlaybackState(this.video.id, this.video.sourceKey);
    const flags: string[] = this.nonemptyFlags(info);
    if (state === null || flags.indexOf(state.flag) < 0) {
      return;
    }
    const episodes: Episode[] | undefined = info.playUrlMap.get(state.flag);
    if (episodes === undefined || state.episodeIndex < 0 || state.episodeIndex >= episodes.length) {
      return;
    }
    this.selectedFlag = state.flag;
    this.selectedEpisodeIndex = state.episodeIndex;
  }

  private currentEpisodes(): Episode[] {
    if (this.info === null) {
      return [];
    }
    const episodes: Episode[] | undefined = (this.info as VodInfo).playUrlMap.get(this.selectedFlag);
    return episodes === undefined ? [] : episodes;
  }

  private ensureEpisodeSelection(): void {
    const count: number = this.currentEpisodes().length;
    if (count === 0) {
      this.selectedEpisodeIndex = 0;
    } else if (this.selectedEpisodeIndex < 0 || this.selectedEpisodeIndex >= count) {
      this.selectedEpisodeIndex = 0;
    }
  }

  private displayedEpisodes(): Episode[] {
    const episodes: Episode[] = this.currentEpisodes();
    return this.reversed ? episodes.slice().reverse() : episodes;
  }

  private selectedDisplayIndex(): number {
    const count: number = this.currentEpisodes().length;
    return this.reversed ? count - 1 - this.selectedEpisodeIndex : this.selectedEpisodeIndex;
  }

  private episodeGroupSize(): number {
    const count: number = this.currentEpisodes().length;
    if (count > 200) {
      return 60;
    }
    return 20;
  }

  private groupCount(): number {
    const size: number = this.episodeGroupSize();
    const count: number = this.currentEpisodes().length;
    return count === 0 ? 0 : Math.ceil(count / size);
  }

  private groupIndexes(): number[] {
    const out: number[] = [];
    for (let i: number = 0; i < this.groupCount(); i++) {
      out.push(i);
    }
    return out;
  }

  private groupTitle(groupIndex: number): string {
    const count: number = this.currentEpisodes().length;
    const size: number = this.episodeGroupSize();
    const start: number = groupIndex * size;
    const end: number = Math.min(start + size, count);
    return this.reversed ? `${count - start}-${count - end + 1}` : `${start + 1}-${end}`;
  }

  private groupedEpisodes(): Episode[] {
    const displayed: Episode[] = this.displayedEpisodes();
    if (this.groupCount() <= 1) {
      return displayed;
    }
    const start: number = this.currentGroup * this.episodeGroupSize();
    return displayed.slice(start, Math.min(start + this.episodeGroupSize(), displayed.length));
  }

  private syncGroupToSelection(): void {
    const size: number = this.episodeGroupSize();
    if (size <= 0 || this.currentEpisodes().length === 0) {
      this.currentGroup = 0;
      return;
    }
    const selectedDisplay: number = Math.max(0, this.selectedDisplayIndex());
    this.currentGroup = Math.min(Math.floor(selectedDisplay / size), Math.max(0, this.groupCount() - 1));
  }

  private selectFlag(flag: string): void {
    if (flag === this.selectedFlag) {
      return;
    }
    this.selectedFlag = flag;
    const count: number = this.currentEpisodes().length;
    this.selectedEpisodeIndex = this.reversed ? Math.max(0, count - 1) : 0;
    this.currentGroup = 0;
    this.startPreviewEpisode(0);
  }

  private selectEpisode(itemIndex: number): void {
    const displayIndex: number = this.groupCount() > 1
      ? this.currentGroup * this.episodeGroupSize() + itemIndex
      : itemIndex;
    const count: number = this.currentEpisodes().length;
    const realIndex: number = this.reversed ? count - 1 - displayIndex : displayIndex;
    if (realIndex === this.selectedEpisodeIndex && this.hasLoadedMedia) {
      this.tapPreviewArea();
      return;
    }
    this.selectedEpisodeIndex = realIndex;
    this.startPreviewEpisode(0);
  }

  private toggleSort(): void {
    if (this.currentEpisodes().length === 0) {
      return;
    }
    this.reversed = !this.reversed;
    this.syncGroupToSelection();
  }

  private currentEpisode(): Episode | null {
    const episodes: Episode[] = this.currentEpisodes();
    if (this.selectedEpisodeIndex < 0 || this.selectedEpisodeIndex >= episodes.length) {
      return null;
    }
    return episodes[this.selectedEpisodeIndex];
  }

  private toggleCollect(): void {
    if (this.collected) {
      DataStore.removeCollect(this.video.id, this.video.sourceKey);
    } else {
      DataStore.addCollect(this.video);
    }
    this.collected = !this.collected;
    try {
      promptAction.showToast({ message: this.collected ? '已加入收藏' : '已取消收藏' });
    } catch (_e) {
      // ignore
    }
  }

  private quickSearch(): void {
    const keyword: string = this.detailName().trim();
    if (keyword.length > 0) {
      RouterModule.push(RouteName.SEARCH, new SearchRouteParam(keyword));
    }
  }

  private detailName(): string {
    return this.info !== null && this.info.name.trim().length > 0 ? this.info.name : this.video.name;
  }

  private detailMetaLine(): string {
    const parts: string[] = [];
    const y: string = this.info !== null && this.info.year.trim().length > 0 ? this.info.year.trim() : this.video.year.trim();
    const a: string = this.info !== null && this.info.area.trim().length > 0 ? this.info.area.trim() : this.video.area.trim();
    const t: string = this.info !== null && this.info.typeName.trim().length > 0 ? this.info.typeName.trim() : this.video.type.trim();
    if (y.length > 0) { parts.push(y); }
    if (a.length > 0) { parts.push(a); }
    if (t.length > 0) { parts.push(t); }
    return parts.join(' · ');
  }

  private detailActor(): string {
    return this.info !== null && this.info.actor.trim().length > 0 ? this.info.actor.trim() : this.video.actor.trim();
  }

  private detailDirector(): string {
    return this.info !== null && this.info.director.trim().length > 0 ? this.info.director.trim() : this.video.director.trim();
  }

  private detailDescription(): string {
    const raw: string = this.info !== null && this.info.des.trim().length > 0 ? this.info.des : this.video.des;
    return raw.replace(/<[^>]+>/g, '').trim();
  }

  private episodeColumnsTemplate(): string {
    // 若存在较长剧集名（如网盘文件名），自动减少列数并开启跑马灯
    const list: Episode[] = this.groupedEpisodes();
    let maxLen: number = 0;
    for (const ep of list) {
      if (ep.name.length > maxLen) {
        maxLen = ep.name.length;
      }
    }
    if (maxLen > 16) {
      return '1fr 1fr';
    }
    if (maxLen > 10) {
      return '1fr 1fr 1fr';
    }
    return this.contentWidth >= 900 ? '1fr 1fr 1fr 1fr 1fr 1fr' : '1fr 1fr 1fr 1fr 1fr';
  }

  @Builder
  private previewPlayerBox() {
    Stack({ alignContent: Alignment.Center }) {
      // 纯黑底 16:9 实时播放窗口
      XComponent({
        id: 'detail_preview_xcomponent',
        type: XComponentType.SURFACE,
        controller: this.xComponentController
      })
        .width('100%')
        .height('100%')
        .onLoad((): void => {
          this.playback.setSurfaceId(this.xComponentController.getXComponentSurfaceId());
        })

      if (this.resolvingPlay || this.buffering) {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(34)
            .height(34)
            .color('#FFFFFF')
          Text(this.resolvingPlay ? '正在解析播放地址…' : '正在缓冲…')
            .fontSize(12)
            .fontColor('#E6FFFFFF')
        }
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        .backgroundColor('#99000000')
        .borderRadius(10)
      } else if (this.previewError.length > 0) {
        Column({ space: 6 }) {
          Text(this.previewError)
            .fontSize(12)
            .fontColor('#FFCCC7')
            .textAlign(TextAlign.Center)
            .maxLines(2)
          Text('点击重试')
            .fontSize(12)
            .fontColor('#91CAFF')
        }
        .padding(12)
        .backgroundColor('#B3000000')
        .borderRadius(8)
      }

      // 右下角「全屏观看」轻提示胶囊
      Row({ space: 4 }) {
        Text(this.hasLoadedMedia ? '⛶ 点击全屏观看' : '▶ 点击播放')
          .fontSize(11)
          .fontColor('#FFFFFF')
      }
      .padding({ left: 9, right: 9, top: 4, bottom: 4 })
      .backgroundColor('#99000000')
      .borderRadius(12)
      .align(Alignment.BottomEnd)
      .position({ right: 10, bottom: 10 })
    }
    .width('42%')
    .constraintSize({ minWidth: 280, maxWidth: 460 })
    .aspectRatio(16 / 9)
    .backgroundColor('#000000')
    .borderRadius(10)
    .clip(true)
    .border({ width: 1, color: '#33FFFFFF' })
    .focusable(true)
    .onClick((): void => this.tapPreviewArea())
  }

  @Builder
  private capsuleAction(title: string, bgColor: string, onTap: () => void) {
    Button(title)
      .height(34)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .backgroundColor(bgColor)
      .borderRadius(17)
      .padding({ left: 16, right: 16 })
      .focusable(true)
      .onClick((): void => onTap())
  }

  @Builder
  private descModal() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick((): void => {
          this.descDialogVisible = false;
        })

      Column({ space: 12 }) {
        Row() {
          Text(this.detailName())
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#1A1D24')
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Button('关闭')
            .height(30)
            .fontSize(12)
            .fontColor('#555B68')
            .backgroundColor('#F0F2F5')
            .borderRadius(15)
            .onClick((): void => {
              this.descDialogVisible = false;
            })
        }
        .width('100%')

        Scroll() {
          Text(this.detailDescription() || '暂无剧情简介')
            .fontSize(14)
            .lineHeight(22)
            .fontColor('#333842')
            .width('100%')
        }
        .constraintSize({ maxHeight: 280 })
      }
      .width('56%')
      .constraintSize({ minWidth: 340, maxWidth: 560 })
      .padding(20)
      .backgroundColor('#FFFFFF')
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperBackground()

        Column({ space: 0 }) {
          // 顶部返回栏
          Row({ space: 12 }) {
            Button('‹ 返回')
              .height(34)
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor('#29FFFFFF')
              .borderRadius(17)
              .padding({ left: 14, right: 14 })
              .onClick((): void => {
                RouterModule.pop();
              })

            Text(this.detailName())
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            if (this.sourceName.length > 0) {
              Text(this.sourceName)
                .fontSize(12)
                .fontColor('#91CAFF')
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .backgroundColor('#2E1890FF')
                .borderRadius(12)
            }
          }
          .width('100%')
          .height(50)
          .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })

          Scroll() {
            Column({ space: 14 }) {
              // 上部：左 16:9 实时播放小窗 + 右侧信息与 4 彩色胶囊按钮
              Row({ space: 18 }) {
                this.previewPlayerBox()

                Column({ space: 8 }) {
                  Text(this.detailName())
                    .fontSize(20)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })

                  if (this.detailMetaLine().length > 0) {
                    Text(this.detailMetaLine())
                      .fontSize(12)
                      .fontColor('#B8C0D0')
                      .maxLines(1)
                  }

                  if (this.detailDirector().length > 0) {
                    Text(`导演：${this.detailDirector()}`)
                      .fontSize(12)
                      .fontColor('#CBD2DF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }

                  if (this.detailActor().length > 0) {
                    Text(`主演：${this.detailActor()}`)
                      .fontSize(12)
                      .fontColor('#CBD2DF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }

                  if (this.detailDescription().length > 0) {
                    Text(`简介：${this.detailDescription()}`)
                      .fontSize(12)
                      .fontColor('#A7ADC2')
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .onClick((): void => {
                        this.descDialogVisible = true;
                      })
                  }

                  Blank()

                  // 4 彩色胶囊按钮：快速搜索 / 倒序 / 收藏 / 简介
                  Row({ space: 10 }) {
                    this.capsuleAction('快速搜索', '#1890FF', (): void => this.quickSearch())
                    this.capsuleAction(this.reversed ? '正序' : '倒序', '#722ED1', (): void => this.toggleSort())
                    this.capsuleAction(this.collected ? '已收藏' : '收藏', '#FA8C16', (): void => this.toggleCollect())
                    this.capsuleAction('简介', '#3A4050', (): void => {
                      this.descDialogVisible = true;
                    })
                  }
                  .width('100%')
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)

              // 多画质切换栏（若有多个清晰度）
              if (this.qualities.length > 1) {
                Row({ space: 8 }) {
                  Text('清晰度')
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#A7ADC2')
                  List({ space: 8 }) {
                    ForEach(this.qualities, (q: PlayQualityOption, qIdx: number) => {
                      ListItem() {
                        Button(q.label)
                          .height(30)
                          .fontSize(12)
                          .fontColor('#FFFFFF')
                          .backgroundColor(qIdx === this.selectedQualityIndex ? '#1890FF' : '#26FFFFFF')
                          .borderRadius(15)
                          .padding({ left: 12, right: 12 })
                          .onClick((): void => this.switchQuality(qIdx))
                      }
                    }, (q: PlayQualityOption, qIdx: number): string => `${qIdx}_${q.label}`)
                  }
                  .listDirection(Axis.Horizontal)
                  .height(32)
                  .layoutWeight(1)
                  .scrollBar(BarState.Off)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
              }

              // 线路切换条
              if (this.currentFlags().length > 0) {
                Row({ space: 8 }) {
                  Text('线路')
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#A7ADC2')
                  List({ space: 8 }) {
                    ForEach(this.currentFlags(), (flag: string) => {
                      ListItem() {
                        Button(flag)
                          .height(32)
                          .fontSize(13)
                          .fontWeight(flag === this.selectedFlag ? FontWeight.Bold : FontWeight.Normal)
                          .fontColor('#FFFFFF')
                          .backgroundColor(flag === this.selectedFlag ? '#1890FF' : '#26FFFFFF')
                          .borderRadius(8)
                          .padding({ left: 14, right: 14 })
                          .focusable(true)
                          .onClick((): void => this.selectFlag(flag))
                      }
                    }, (flag: string): string => flag)
                  }
                  .listDirection(Axis.Horizontal)
                  .height(34)
                  .layoutWeight(1)
                  .scrollBar(BarState.Off)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
              }

              // 选集分组条
              if (this.groupCount() > 1) {
                List({ space: 8 }) {
                  ForEach(this.groupIndexes(), (gIdx: number) => {
                    ListItem() {
                      Button(this.groupTitle(gIdx))
                        .height(28)
                        .fontSize(12)
                        .fontColor(gIdx === this.currentGroup ? '#FFFFFF' : '#B8C0D0')
                        .backgroundColor(gIdx === this.currentGroup ? '#4D1890FF' : '#1EFFFFFF')
                        .borderRadius(6)
                        .padding({ left: 12, right: 12 })
                        .onClick((): void => {
                          this.currentGroup = gIdx;
                        })
                    }
                  }, (gIdx: number): string => `g_${gIdx}`)
                }
                .listDirection(Axis.Horizontal)
                .width('100%')
                .height(30)
                .scrollBar(BarState.Off)
              }

              // 剧集网格（长剧集名启用 MARQUEE 跑马灯）
              if (this.groupedEpisodes().length > 0) {
                Grid() {
                  ForEach(this.groupedEpisodes(), (ep: Episode, idx: number) => {
                    GridItem() {
                      Row() {
                        Text(ep.name)
                          .fontSize(13)
                          .fontWeight(this.isEpisodeSelected(idx) ? FontWeight.Bold : FontWeight.Normal)
                          .fontColor('#FFFFFF')
                          .maxLines(1)
                          .textOverflow({
                            overflow: ep.name.length > 8 ? TextOverflow.MARQUEE : TextOverflow.Ellipsis
                          })
                          .textAlign(TextAlign.Center)
                          .width('100%')
                      }
                      .width('100%')
                      .height(38)
                      .padding({ left: 10, right: 10 })
                      .backgroundColor(this.isEpisodeSelected(idx) ? '#1890FF' : '#24FFFFFF')
                      .borderRadius(8)
                      .border({
                        width: this.isEpisodeSelected(idx) ? 1 : 0.5,
                        color: this.isEpisodeSelected(idx) ? '#91CAFF' : '#2EFFFFFF'
                      })
                      .focusable(true)
                      .onClick((): void => this.selectEpisode(idx))
                    }
                  }, (ep: Episode, idx: number): string => `${this.selectedFlag}_${this.currentGroup}_${idx}_${ep.name}`)
                }
                .columnsTemplate(this.episodeColumnsTemplate())
                .columnsGap(10)
                .rowsGap(10)
                .width('100%')
              }
            }
            .width('100%')
            .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING, bottom: AppTheme.PAGE_PADDING })
          }
          .layoutWeight(1)
          .onAreaChange((_old: Area, now: Area): void => {
            const w: number = Number(now.width);
            if (!isNaN(w) && w > 0) {
              this.contentWidth = w;
            }
          })
        }
        .width('100%')
        .height('100%')

        if (this.loading) {
          LoadingOverlay({ message: '正在加载详情…' })
        }

        if (this.descDialogVisible) {
          this.descModal()
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
    .onShown((): void => {
      this.resumePreviewOnShown();
    })
    .onHidden((): void => {
      this.pausedByHide = true;
      this.saveProgressSnapshot();
      this.playback.pause().catch((): void => {});
    })
  }

  private isEpisodeSelected(itemIndex: number): boolean {
    const displayIndex: number = this.groupCount() > 1
      ? this.currentGroup * this.episodeGroupSize() + itemIndex
      : itemIndex;
    const count: number = this.currentEpisodes().length;
    const realIndex: number = this.reversed ? count - 1 - displayIndex : displayIndex;
    return realIndex === this.selectedEpisodeIndex;
  }
}

@Component
struct DetailPageHost {
  @Prop param: Object = new Object();

  private routeParam(): DetailRouteParam | null {
    return DetailRouteParam.from(this.param);
  }

  build() {
    if (this.routeParam() !== null) {
      DetailPage({ video: (this.routeParam() as DetailRouteParam).video })
    } else {
      NavDestination() {
        Column({ space: 14 }) {
          EmptyState({ title: '页面参数无效', detail: '无法打开该详情，请返回后重试' })
          Button('返回')
            .fontColor('#FFFFFF')
            .backgroundColor(AppTheme.ACCENT)
            .focusable(true)
            .onClick((): void => {
              RouterModule.pop();
            })
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor(AppTheme.BG)
      }
      .hideTitleBar(true)
      .backgroundColor(AppTheme.BG)
    }
  }
}

@Builder
export function detailPage(param: Object) {
  DetailPageHost({ param: param })
}
