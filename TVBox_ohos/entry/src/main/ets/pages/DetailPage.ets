import { image } from '@kit.ImageKit';
import { ApiConfig, SourceNameCache } from '../services/ApiConfig';
import { DataStore, VodPlaybackState } from '../services/DataStore';
import { Episode, MovieVideo, SourceBean, VodInfo } from '../services/Models';
import { ImageLoader } from '../services/ImageLoader';
import { SourceService } from '../services/SourceService';
import { AppTheme } from '../common/Theme';
import { DetailRouteParam, PlayerRouteParam, SearchRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { EmptyState } from '../components/EmptyState';
import { LoadingOverlay } from '../components/LoadingOverlay';

const DETAIL_WIDE_MIN: number = 700;
const PLAYER_WIDTH_RATIO: number = 0.4;
const PLAYER_MIN_WIDTH: number = 300;
const PLAYER_MAX_WIDTH: number = 720;
const CHIP_BACKGROUND: string = '#6C3D3D3D';
const SELECTED_CYAN: string = '#02F8E1';
const FLAG_BLUE: string = '#1890FF';

@Component
struct DetailPage {
  @Prop video: MovieVideo = new MovieVideo();
  @State private info: VodInfo | null = null;
  @State private selectedFlag: string = '';
  @State private selectedEpisodeIndex: number = 0;
  @State private reversed: boolean = false;
  @State private collected: boolean = false;
  @State private loading: boolean = false;
  @State private errorMessage: string = '';
  @State private coverUrl: string = '';
  @State private coverPixelMap: image.PixelMap | null = null;
  @State private contentWidth: number = 0;
  @State private episodeWidth: number = 0;
  @State private currentGroup: number = 0;
  private active: boolean = false;
  private loadEpoch: number = 0;
  private imageEpoch: number = 0;
  private sourceName: string = '';

  aboutToAppear(): void {
    this.active = true;
    this.collected = DataStore.isCollected(this.video.id, this.video.sourceKey);
    this.beginImageLoad(this.video.pic);
    this.loadDetail();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadEpoch = this.loadEpoch + 1;
    this.imageEpoch = this.imageEpoch + 1;
  }

  private beginImageLoad(rawValue: string): void {
    const raw: string = rawValue.trim();
    this.coverUrl = raw;
    const epoch: number = this.imageEpoch + 1;
    this.imageEpoch = epoch;
    this.coverPixelMap = raw.length === 0 ? null : ImageLoader.cached(raw, 1280);
    if (raw.length === 0 || this.coverPixelMap !== null) {
      return;
    }
    ImageLoader.load(raw, 1280).then((pm: image.PixelMap | null): void => {
      if (!this.active || epoch !== this.imageEpoch || raw !== this.coverUrl) {
        return;
      }
      this.coverPixelMap = pm;
    }).catch((_error: Object): void => {
      // ImageLoader keeps failures contained; the player panel keeps its placeholder.
    });
  }

  private preferredCover(info: VodInfo | null): string {
    return info !== null && info.pic.trim().length > 0 ? info.pic : this.video.pic;
  }

  /** A nonempty source key belongs only to that exact provider; fallback is valid only for legacy empty keys. */
  private resolveExactSource(): SourceBean | null {
    if (this.video.sourceKey.length === 0) {
      return ApiConfig.homeSourceBean;
    }
    return ApiConfig.getSource(this.video.sourceKey);
  }

  private loadDetail(): void {
    if (this.loading) {
      return;
    }
    const source: SourceBean | null = this.resolveExactSource();
    if (source === null) {
      this.loadEpoch = this.loadEpoch + 1;
      this.beginImageLoad(this.video.pic);
      this.info = null;
      this.loading = false;
      this.errorMessage = this.video.sourceKey.length > 0 ?
        '找不到该内容指定的播放源' : '当前没有可用的首页播放源';
      return;
    }
    this.sourceName = SourceNameCache.get(source.key) ?? source.name;
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.info = null;
    this.beginImageLoad(this.video.pic);
    this.reversed = false;
    this.selectedFlag = '';
    this.selectedEpisodeIndex = 0;
    this.currentGroup = 0;
    this.loading = true;
    this.errorMessage = '';
    SourceService.getDetail(source, this.video.id).then((value: VodInfo | null): void => {
      if (!this.active || epoch !== this.loadEpoch) {
        return;
      }
      this.loading = false;
      if (value === null) {
        this.info = null;
        this.errorMessage = '详情内容为空，请稍后重试';
        return;
      }
      if (value.msg.trim().length > 0 && value.msg !== '数据列表') {
        this.info = null;
        this.errorMessage = value.msg;
        return;
      }
      this.info = value;
      this.beginImageLoad(this.preferredCover(value));
      this.reversed = false;
      this.selectedFlag = this.initialFlag(value);
      this.selectedEpisodeIndex = Math.max(0, value.playIndex);
      this.currentGroup = 0;
      this.restoreHistory(value);
      this.ensureEpisodeSelection();
      this.syncGroupToSelection();
    }).catch((_error: Object): void => {
      if (this.active && epoch === this.loadEpoch) {
        this.loading = false;
        this.info = null;
        this.errorMessage = '详情加载失败，请检查网络或内容源后重试';
      }
    });
  }

  private nonemptyFlags(info: VodInfo): string[] {
    return info.playFlags.filter((flag: string): boolean => {
      const episodes: Episode[] | undefined = info.playUrlMap.get(flag);
      return flag.trim().length > 0 && episodes !== undefined && episodes.length > 0;
    });
  }

  private currentFlags(): string[] {
    if (this.info === null) {
      return [];
    }
    return this.nonemptyFlags(this.info as VodInfo);
  }

  private initialFlag(info: VodInfo): string {
    const flags: string[] = this.nonemptyFlags(info);
    return flags.indexOf(info.playFlag) >= 0 ? info.playFlag : (flags.length > 0 ? flags[0] : '');
  }

  private restoreHistory(info: VodInfo): void {
    const state: VodPlaybackState | null = DataStore.getPlaybackState(
      this.video.id, this.video.sourceKey);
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

  /** Display order is reversed without mutating the service model; all taps map back to the original index. */
  private displayedEpisodes(): Episode[] {
    const episodes: Episode[] = this.currentEpisodes();
    return this.reversed ? episodes.slice().reverse() : episodes;
  }

  private selectedDisplayIndex(): number {
    const count: number = this.currentEpisodes().length;
    return this.reversed ? count - 1 - this.selectedEpisodeIndex : this.selectedEpisodeIndex;
  }

  private episodeColumns(): number {
    const width: number = Math.max(0, this.episodeWidth > 0 ? this.episodeWidth : this.contentWidth);
    if (width >= 1400) {
      return 8;
    }
    if (width >= 860) {
      return 6;
    }
    if (width >= 560) {
      return 5;
    }
    if (width >= 300) {
      return 4;
    }
    return 3;
  }

  private episodeColumnsTemplate(): string {
    const columns: number = this.episodeColumns();
    let template: string = '1fr';
    for (let index: number = 1; index < columns; index++) {
      template = `${template} 1fr`;
    }
    return template;
  }

  private episodeGroupSize(): number {
    const count: number = this.currentEpisodes().length;
    const columns: number = this.episodeColumns();
    if (count > 400) {
      return 120;
    }
    if (count > 100) {
      return 60;
    }
    return columns === 3 || columns === 6 ? 30 : 20;
  }

  private groupCount(): number {
    const size: number = this.episodeGroupSize();
    const count: number = this.currentEpisodes().length;
    return count === 0 || size <= 0 ? 0 : Math.ceil(count / size);
  }

  private groupIndexes(): number[] {
    const out: number[] = [];
    for (let index: number = 0; index < this.groupCount(); index++) {
      out.push(index);
    }
    return out;
  }

  private groupTitle(groupIndex: number): string {
    const count: number = this.currentEpisodes().length;
    const size: number = this.episodeGroupSize();
    const start: number = groupIndex * size;
    const end: number = Math.min(start + size, count);
    return this.reversed ? `${count - start} - ${count - end + 1}` : `${start + 1} - ${end}`;
  }

  private showGroups(): boolean {
    return this.currentEpisodes().length > this.episodeGroupSize() && this.groupCount() > 1;
  }

  private groupedEpisodes(): Episode[] {
    const displayed: Episode[] = this.displayedEpisodes();
    if (!this.showGroups()) {
      return displayed;
    }
    const start: number = this.currentGroup * this.episodeGroupSize();
    return displayed.slice(start, Math.min(start + this.episodeGroupSize(), displayed.length));
  }

  private displayIndexForGroupItem(itemIndex: number): number {
    return this.showGroups() ? this.currentGroup * this.episodeGroupSize() + itemIndex : itemIndex;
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
  }

  private selectEpisode(itemIndex: number): void {
    const displayIndex: number = this.displayIndexForGroupItem(itemIndex);
    const count: number = this.currentEpisodes().length;
    this.selectedEpisodeIndex = this.reversed ? count - 1 - displayIndex : displayIndex;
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

  private currentPlayUrl(): string {
    const episode: Episode | null = this.currentEpisode();
    return episode === null ? '' : episode.url.trim();
  }

  private openPlayer(): void {
    const episode: Episode | null = this.currentEpisode();
    if (episode === null) {
      this.errorMessage = '当前线路没有可播放的剧集';
      return;
    }
    RouterModule.push(RouteName.PLAYER, new PlayerRouteParam(
      this.video, this.selectedFlag, episode, this.selectedEpisodeIndex));
  }

  private quickSearch(): void {
    const keyword: string = this.video.name.trim();
    if (keyword.length === 0) {
      this.errorMessage = '片名为空，无法快速搜索';
      return;
    }
    RouterModule.push(RouteName.SEARCH, new SearchRouteParam(keyword));
  }

  private toggleCollect(): void {
    if (this.collected) {
      DataStore.removeCollect(this.video.id, this.video.sourceKey);
    } else {
      DataStore.addCollect(this.video);
    }
    this.collected = !this.collected;
  }

  private isWide(): boolean {
    return this.contentWidth >= DETAIL_WIDE_MIN;
  }

  private playerWidth(): number {
    const proposed: number = this.contentWidth * PLAYER_WIDTH_RATIO;
    return Math.min(Math.max(proposed, Math.min(PLAYER_MIN_WIDTH, this.contentWidth)), PLAYER_MAX_WIDTH);
  }

  private detailName(): string {
    return this.info !== null && this.info.name.trim().length > 0 ? this.info.name : this.video.name;
  }

  private detailYear(): string {
    return this.info !== null && this.info.year.trim().length > 0 ? this.info.year : this.video.year;
  }

  private detailArea(): string {
    return this.info !== null && this.info.area.trim().length > 0 ? this.info.area : this.video.area;
  }

  private detailType(): string {
    return this.info !== null && this.info.typeName.trim().length > 0 ? this.info.typeName : this.video.type;
  }

  private detailActor(): string {
    return this.info !== null && this.info.actor.trim().length > 0 ? this.info.actor : this.video.actor;
  }

  private detailDirector(): string {
    return this.info !== null && this.info.director.trim().length > 0 ? this.info.director : this.video.director;
  }

  private detailDescription(): string {
    const raw: string = this.info !== null && this.info.des.trim().length > 0 ? this.info.des : this.video.des;
    return raw.replace(/<[^>]+>/g, '').trim();
  }

  @Builder
  private actionButton(title: string, background: string, action: () => void) {
    GridItem() {
      Button(title)
        .width('100%')
        .height(42)
        .fontSize(14)
        .fontColor('#FFFFFF')
        .backgroundColor(background)
        .focusable(true)
        .onClick(action)
    }
  }

  /** Focus and click live on the same component so keyboard/remote activation is identical to pointer taps. */
  @Builder
  private playerPanel(width: string | number) {
    Stack({ alignContent: Alignment.Center }) {
      if (this.coverPixelMap !== null) {
        Image(this.coverPixelMap as image.PixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
      } else {
        Column({ space: 8 }) {
          Text('TV')
            .fontSize(38)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.LINE)
          Text('暂无封面')
            .fontSize(12)
            .fontColor(AppTheme.TEXT_MUTED)
        }
      }
      Column({ space: 10 }) {
        Text('▶')
          .fontSize(42)
          .fontColor(AppTheme.ACCENT)
        Text('选择剧集后播放')
          .fontSize(14)
          .fontColor(AppTheme.TEXT)
      }
      .padding(18)
      .backgroundColor('#B0000000')
      .borderRadius(10)
    }
    .width(width)
    .aspectRatio(16 / 9)
    .backgroundColor('#000000')
    .borderRadius(10)
    .clip(true)
    .focusable(true)
    .onClick((): void => this.openPlayer())
  }

  @Builder
  private infoLine(label: string, value: string) {
    if (value.trim().length > 0) {
      Text(`${label}：${value.trim()}`)
        .fontSize(13)
        .fontColor(AppTheme.TEXT_MUTED)
        .maxLines(label === '内容简介' ? 5 : 2)
        .lineHeight(20)
        .width('100%')
    }
  }

  @Builder
  private headlineField(label: string, value: string) {
    if (value.trim().length > 0) {
      Text(`${label}：${value.trim()}`)
        .fontSize(13)
        .fontColor(AppTheme.ACCENT)
        .maxLines(1)
    }
  }

  @Builder
  private infoPanel(fillHeight: boolean) {
    if (fillHeight) {
      Column({ space: 9 }) {
        Text(this.detailName())
          .fontSize(25)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
          .maxLines(2)
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
          this.headlineField('来源', this.sourceName)
          this.headlineField('年份', this.detailYear())
          this.headlineField('地区', this.detailArea())
          this.headlineField('类型', this.detailType())
        }
        .width('100%')
        this.infoLine('演员', this.detailActor())
        this.infoLine('导演', this.detailDirector())
        this.infoLine('播放地址', this.currentPlayUrl())
        Scroll() {
          this.infoLine('内容简介', this.detailDescription())
        }
        .layoutWeight(1)
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .height('100%')
      .padding(18)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(10)
    } else {
      Column({ space: 9 }) {
        Text(this.detailName())
          .fontSize(25)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
          .maxLines(2)
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
          this.headlineField('来源', this.sourceName)
          this.headlineField('年份', this.detailYear())
          this.headlineField('地区', this.detailArea())
          this.headlineField('类型', this.detailType())
        }
        .width('100%')
        this.infoLine('演员', this.detailActor())
        this.infoLine('导演', this.detailDirector())
        this.infoLine('播放地址', this.currentPlayUrl())
        this.infoLine('内容简介', this.detailDescription())
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding(18)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(10)
    }
  }

  @Builder
  private detailHeader() {
    if (this.isWide()) {
      Row({ space: 16 }) {
        this.playerPanel(this.playerWidth())
        this.infoPanel(true)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    } else {
      Column({ space: 14 }) {
        this.playerPanel('100%')
        this.infoPanel(false)
      }
      .width('100%')
    }
  }

  @Builder
  private actionBar() {
    Grid() {
      this.actionButton('全屏', '#FF5F00', (): void => this.openPlayer())
      this.actionButton('快速搜索', '#1890FF', (): void => this.quickSearch())
      this.actionButton(this.reversed ? '正序' : '倒序', '#90CA09', (): void => this.toggleSort())
      this.actionButton(this.collected ? '取消收藏' : '加入收藏', '#FF0057', (): void => this.toggleCollect())
    }
    .columnsTemplate(this.isWide() ? '1fr 1fr 1fr 1fr' : '1fr 1fr')
    .columnsGap(10)
    .rowsGap(10)
    .width('100%')
  }

  @Builder
  private flagSelector() {
    if (this.currentFlags().length > 1) {
      Column({ space: 9 }) {
        Text('播放线路')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
          .width('100%')
        Scroll() {
          Row({ space: 14 }) {
            ForEach(this.currentFlags(), (flag: string) => {
              Column({ space: 4 }) {
                Text(flag)
                  .fontSize(13)
                  .fontColor(flag === this.selectedFlag ? FLAG_BLUE : AppTheme.TEXT)
                  .padding({ left: 10, right: 10, top: 7, bottom: 3 })
                Divider()
                  .height(2)
                  .color(flag === this.selectedFlag ? FLAG_BLUE : '#00000000')
              }
              .backgroundColor('#00000000')
              .focusable(true)
              .onClick((): void => this.selectFlag(flag))
            }, (flag: string): string => flag)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }
      .width('100%')
    }
  }

  @Builder
  private groupSelector() {
    if (this.showGroups()) {
      Scroll() {
        Row({ space: 8 }) {
          ForEach(this.groupIndexes(), (groupIndex: number) => {
            Button(this.groupTitle(groupIndex))
              .height(28)
              .fontSize(12)
              .fontColor(groupIndex === this.currentGroup ? SELECTED_CYAN : AppTheme.TEXT_MUTED)
              .backgroundColor(CHIP_BACKGROUND)
              .borderRadius(6)
              .focusable(true)
              .onClick((): void => {
                this.currentGroup = groupIndex;
              })
          }, (groupIndex: number): string => groupIndex.toString())
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
  }

  @Builder
  private episodeGrid() {
    if (this.currentEpisodes().length > 0) {
      Column({ space: 9 }) {
        Text(`剧集 · ${this.currentEpisodes().length}`)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
          .width('100%')
        this.groupSelector()
        Grid() {
          ForEach(this.groupedEpisodes(), (episode: Episode, itemIndex: number) => {
            GridItem() {
              Button(episode.name)
                .width('100%')
                .height(42)
                .fontSize(13)
                .fontColor(this.displayIndexForGroupItem(itemIndex) === this.selectedDisplayIndex() ?
                  SELECTED_CYAN : AppTheme.TEXT)
                .backgroundColor(CHIP_BACKGROUND)
                .borderRadius(6)
                .focusable(true)
                .onClick((): void => this.selectEpisode(itemIndex))
            }
          }, (episode: Episode, itemIndex: number): string =>
            `${this.displayIndexForGroupItem(itemIndex)}::${episode.name}::${episode.url}`)
        }
        .columnsTemplate(this.episodeColumnsTemplate())
        .columnsGap(6)
        .rowsGap(6)
        .width('100%')
      }
      .width('100%')
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        const width: number = Number(newArea.width);
        if (width > 0 && Math.abs(width - this.episodeWidth) > 0.5) {
          this.episodeWidth = width;
          this.syncGroupToSelection();
        }
      })
    }
  }

  build() {
    NavDestination() {
      Stack() {
        Column({ space: 12 }) {
          Row({ space: 14 }) {
            Button('返回')
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onClick((): void => {
                RouterModule.pop();
              })
            Text(this.video.name)
              .fontSize(21)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')

          if (this.errorMessage.length > 0 && this.info === null) {
            EmptyState({
              title: '详情加载失败',
              detail: this.errorMessage,
              showAction: true,
              actionText: this.loading ? '加载中…' : '重试',
              showSecondary: true,
              secondaryText: '返回',
              onAction: (): void => this.loadDetail(),
              onSecondary: (): void => {
                RouterModule.pop();
              }
            })
            .layoutWeight(1)
          } else {
            Scroll() {
              Column({ space: 14 }) {
                this.detailHeader()
                this.actionBar()
                if (this.info !== null) {
                  this.flagSelector()
                  this.episodeGrid()
                  if (this.currentEpisodes().length === 0) {
                    EmptyState({ title: '暂无可播放剧集', detail: '播放源没有返回有效线路或剧集' })
                  }
                }
                if (this.errorMessage.length > 0) {
                  Text(this.errorMessage)
                    .fontSize(13)
                    .fontColor(AppTheme.DANGER)
                    .width('100%')
                    .textAlign(TextAlign.Center)
                }
              }
              .width('100%')
              .onAreaChange((_oldArea: Area, newArea: Area): void => {
                const width: number = Number(newArea.width);
                if (width > 0 && Math.abs(width - this.contentWidth) > 0.5) {
                  this.contentWidth = width;
                }
              })
            }
            .layoutWeight(1)
            .scrollBar(BarState.Auto)
          }
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .backgroundColor(AppTheme.BG)

        if (this.loading) {
          LoadingOverlay({ message: '正在加载详情…' })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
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
            .fontColor(AppTheme.ACCENT_DARK)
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

