import { promptAction } from '@kit.ArkUI';
import { ApiConfig, STORAGE_KEY_SWITCHING_REPO } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, HOME_RECOMMENDATION_DID_CHANGE, EventToken } from '../services/AppEvents';
import { DataStore, VodRecord } from '../services/DataStore';
import { describeError } from '../services/Http';
import { HawkConfig, MovieVideo, SortData, SourceBean } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { CategoryResult, SortResult, SourceService } from '../services/SourceService';
import { LocalSpider } from '../services/LocalSpider';
import { CategoryRouteParam, DetailRouteParam, SearchRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { EmptyState } from '../components/EmptyState';
import { LoadingOverlay } from '../components/LoadingOverlay';
import { PosterCard } from '../components/PosterCard';
import { ConfigManageDialog } from '../components/ConfigManageDialog';

const HOME_LOAD_BUDGET_MS: number = 30000;

/**
 * 影视仓 2.0 首页内容区，完全对齐 iOS 2.0 `HomeViewController.swift`：
 * - 分类条：横向滚动显示「首页」+ 全部分类标签；在首页状态再次点击「首页」弹「我的云盘┃配置」面板；
 * - 9 按钮圆角导航行：历史、直播、搜索、配置、线路、本地、收藏、推送、设置；
 * - 海报网格：5 列 `PosterCard`，分类页支持滚动触底分页加载更多；
 * - 分阶段 Loading 文案，切线路/配置重载强制复位 `cancelled = false`。
 */
@Component
export struct HomePage {
  @Prop @Watch('onSourceVersionChanged') sourceVersion: number = 0;
  @StorageLink(STORAGE_KEY_SWITCHING_REPO) @Watch('onSwitchingRepoChanged') switchingRepo: boolean = false;
  onOpenRoutePicker: () => void = (): void => {};
  onOpenSourcePicker: () => void = (): void => {};

  @State private source: SourceBean | null = null;
  @State private sorts: SortData[] = [new SortData('home', '首页', '1')];
  @State private selectedSortId: string = 'home';
  @State private homeVideos: MovieVideo[] = [];
  @State private categoryVideos: MovieVideo[] = [];
  @State private categoryPage: number = 1;
  @State private categoryPageCount: number = 1;
  @State private loadingMore: boolean = false;
  @State private loading: boolean = false;
  @State private loadingStage: string = '正在加载首页…';
  @State private errorTitle: string = '';
  @State private errorDetail: string = '';
  @State private cancelled: boolean = false;
  @State private quickMenuVisible: boolean = false;
  @State private configDialogVisible: boolean = false;
  @State private pushDialogVisible: boolean = false;
  @State private pushInputText: string = '';

  private configEventToken: EventToken = 0;
  private recommendationEventToken: EventToken = 0;
  private active: boolean = false;
  private loadEpoch: number = 0;
  private timeoutTimer: number = -1;

  aboutToAppear(): void {
    this.active = true;
    this.configEventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => {
      // 切线路或新配置加载完成必须复位取消态，防止首页停在旧数据
      this.cancelled = false;
      this.reload(true);
    });
    this.recommendationEventToken = AppEvents.on(HOME_RECOMMENDATION_DID_CHANGE, (): void => {
      this.cancelled = false;
      this.reload(true);
    });
    this.reload(true);
  }

  aboutToDisappear(): void {
    this.active = false;
    this.invalidateLoad();
    if (this.configEventToken !== 0) {
      AppEvents.off(CONFIG_DID_RELOAD, this.configEventToken);
      this.configEventToken = 0;
    }
    if (this.recommendationEventToken !== 0) {
      AppEvents.off(HOME_RECOMMENDATION_DID_CHANGE, this.recommendationEventToken);
      this.recommendationEventToken = 0;
    }
  }

  onSwitchingRepoChanged(): void {
    if (this.switchingRepo) {
      this.cancelled = false;
      this.loading = true;
      this.loadingStage = '正在拉取线路配置…';
      this.errorTitle = '';
      this.errorDetail = '';
    }
  }

  onSourceVersionChanged(): void {
    this.cancelled = false;
    const mode: number = Prefs.getInt(HawkConfig.HOME_REC, 0);
    if (mode === 1) {
      this.homeVideos = [];
    }
    this.reload(true);
  }

  private invalidateLoad(): void {
    this.loadEpoch = this.loadEpoch + 1;
    if (this.timeoutTimer >= 0) {
      clearTimeout(this.timeoutTimer);
      this.timeoutTimer = -1;
    }
  }

  private beginLoad(stage: string): number {
    this.invalidateLoad();
    const epoch: number = this.loadEpoch;
    this.loading = true;
    this.loadingStage = stage;
    this.errorTitle = '';
    this.errorDetail = '';
    this.timeoutTimer = setTimeout((): void => {
      if (!this.active || epoch !== this.loadEpoch || !this.loading) {
        return;
      }
      this.loadEpoch = this.loadEpoch + 1;
      this.timeoutTimer = -1;
      this.loading = false;
      this.cancelled = true;
      this.errorTitle = '首页加载超时';
      this.errorDetail = '已超过 30 秒仍未加载完成，已停止本次加载。\n请检查网络、线路或配置地址后重试。';
    }, HOME_LOAD_BUDGET_MS);
    return epoch;
  }

  private finishLoad(epoch: number): void {
    if (epoch !== this.loadEpoch) {
      return;
    }
    if (this.timeoutTimer >= 0) {
      clearTimeout(this.timeoutTimer);
      this.timeoutTimer = -1;
    }
    this.loading = false;
  }

  private reload(reloadRecommendation: boolean): void {
    this.cancelled = false;
    const src: SourceBean | null = ApiConfig.homeSourceBean;
    this.source = src;
    const stage: string = !ApiConfig.configDidLoad
      ? '正在拉取配置与站点列表…'
      : (src === null ? '正在加载推荐片单…' : `正在加载 ${src.name} 分类…`);
    const epoch: number = this.beginLoad(stage);
    this.loadSorts(epoch, reloadRecommendation).catch((err: Object): void => {
      this.fail(epoch, '首页加载失败', describeError(err));
    });
  }

  private normalizeSorts(raw: SortData[]): SortData[] {
    const result: SortData[] = raw.slice();
    const homeIndex: number = result.findIndex((sort: SortData): boolean => sort.id === 'home');
    if (homeIndex < 0) {
      result.unshift(new SortData('home', '首页', '1'));
      return result;
    }
    result[homeIndex].name = '首页';
    if (homeIndex > 0) {
      const home: SortData = result[homeIndex];
      result.splice(homeIndex, 1);
      result.unshift(home);
    }
    return result;
  }

  private async loadSorts(epoch: number, reloadRecommendation: boolean): Promise<void> {
    const source: SourceBean | null = this.source;
    if (source === null) {
      this.sorts = [new SortData('home', '首页', '1')];
      this.selectedSortId = 'home';
      this.categoryVideos = [];
      if (reloadRecommendation) {
        this.loadingStage = '正在加载推荐片单…';
        await this.loadRecommendation([], epoch);
      }
      this.finishLoad(epoch);
      return;
    }

    let result: SortResult;
    try {
      result = await SourceService.getSort(source);
    } catch (_sortError) {
      if (!this.isCurrent(epoch)) {
        return;
      }
      this.sorts = [new SortData('home', '首页', '1')];
      this.selectedSortId = 'home';
      this.categoryVideos = [];
      if (reloadRecommendation) {
        this.loadingStage = '正在加载推荐片单…';
        await this.loadRecommendation([], epoch);
      }
      this.finishLoad(epoch);
      return;
    }
    if (!this.isCurrent(epoch)) {
      return;
    }
    this.sorts = this.normalizeSorts(result.sorts);
    this.selectedSortId = 'home';
    this.categoryVideos = [];
    this.categoryPage = 1;
    this.categoryPageCount = 1;
    if (reloadRecommendation) {
      this.loadingStage = '正在加载首页推荐…';
      await this.loadRecommendation(result.homeVideos, epoch);
    }
    this.finishLoad(epoch);
  }

  private async loadRecommendation(sourceHome: MovieVideo[], epoch: number): Promise<void> {
    const mode: number = Prefs.getInt(HawkConfig.HOME_REC, 0);
    if (mode === 1) {
      if (this.isCurrent(epoch)) {
        this.homeVideos = sourceHome.slice();
      }
      return;
    }
    if (mode === 2) {
      const records: VodRecord[] = DataStore.allRecords();
      const mapped: MovieVideo[] = [];
      for (const record of records) {
        const video: MovieVideo = new MovieVideo(record.vodId, record.vodName, record.vodPic, record.sourceKey);
        video.note = record.playNote;
        mapped.push(video);
      }
      if (this.isCurrent(epoch)) {
        this.homeVideos = mapped;
      }
      return;
    }
    const hot: MovieVideo[] = await SourceService.getDoubanHot();
    if (this.isCurrent(epoch)) {
      this.homeVideos = hot.slice();
    }
  }

  private isCurrent(epoch: number): boolean {
    return this.active && epoch === this.loadEpoch;
  }

  private fail(epoch: number, title: string, detail: string): void {
    if (!this.isCurrent(epoch)) {
      return;
    }
    this.finishLoad(epoch);
    this.errorTitle = title;
    this.errorDetail = detail;
  }

  private cancelFailure(): void {
    this.cancelled = true;
    this.invalidateLoad();
    this.loading = false;
    this.errorTitle = '';
    this.errorDetail = '';
  }

  private selectSort(sort: SortData): void {
    if (sort.id === 'home' && this.selectedSortId === 'home') {
      // 对齐 iOS 2.0：在首页态再次点击「首页」弹出「我的云盘┃配置」快捷菜单
      this.quickMenuVisible = true;
      return;
    }
    if (sort.id === this.selectedSortId || this.loading) {
      return;
    }
    this.selectedSortId = sort.id;
    this.errorTitle = '';
    this.errorDetail = '';
    this.categoryPage = 1;
    this.categoryPageCount = 1;
    if (sort.id === 'home') {
      return;
    }
    const source: SourceBean | null = this.source;
    if (source === null) {
      this.categoryVideos = [];
      return;
    }
    const epoch: number = this.beginLoad(`正在加载「${sort.name}」…`);
    SourceService.getCategoryList(source, sort, 1).then((result: CategoryResult): void => {
      if (!this.isCurrent(epoch)) {
        return;
      }
      this.categoryVideos = result.videos.slice();
      this.categoryPage = 1;
      this.categoryPageCount = Math.max(1, result.pagecount);
      this.finishLoad(epoch);
    }).catch((err: Object): void => {
      this.fail(epoch, '分类加载失败', describeError(err));
    });
  }

  private loadNextCategoryPage(): void {
    if (this.selectedSortId === 'home' || this.loading || this.loadingMore) {
      return;
    }
    if (this.categoryPage >= this.categoryPageCount) {
      return;
    }
    const source: SourceBean | null = this.source;
    const sort: SortData | undefined = this.sorts.find((s: SortData): boolean => s.id === this.selectedSortId);
    if (source === null || sort === undefined) {
      return;
    }
    const nextPage: number = this.categoryPage + 1;
    this.loadingMore = true;
    const epoch: number = this.loadEpoch;
    SourceService.getCategoryList(source, sort, nextPage).then((result: CategoryResult): void => {
      this.loadingMore = false;
      if (!this.isCurrent(epoch)) {
        return;
      }
      this.categoryPage = nextPage;
      this.categoryPageCount = Math.max(nextPage, result.pagecount);
      if (result.videos.length > 0) {
        const merged: MovieVideo[] = this.categoryVideos.slice();
        for (const v of result.videos) {
          merged.push(v);
        }
        this.categoryVideos = merged;
      }
    }).catch((_err: Object): void => {
      this.loadingMore = false;
    });
  }

  private openLocalStorage(): void {
    const localSource: SourceBean | undefined = ApiConfig.sourceBeanList.find(
      (s: SourceBean): boolean => LocalSpider.isLocalSource(s)
    );
    const target: SourceBean = localSource !== undefined
      ? localSource
      : new SourceBean('csp_Local', '本地文件', 'csp_Local', 0, 0, 0, 0, 3);
    RouterModule.push(RouteName.CATEGORY, new CategoryRouteParam(target, new SortData('', '本地文件'), '本地文件'));
  }

  private submitPush(): void {
    const raw: string = this.pushInputText.trim();
    this.pushDialogVisible = false;
    this.pushInputText = '';
    if (raw.length === 0) {
      return;
    }
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      const video: MovieVideo = new MovieVideo(raw, '推送播放', '', 'push_agent');
      video.note = '推送直链';
      RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video));
    } else {
      RouterModule.push(RouteName.SEARCH, new SearchRouteParam(raw));
    }
  }

  private openVideo(video: MovieVideo): void {
    if (video.isDirectoryItem) {
      const source: SourceBean | null = this.source;
      if (source !== null) {
        RouterModule.push(RouteName.CATEGORY,
          new CategoryRouteParam(source, new SortData(video.id, video.name), video.name));
      }
      return;
    }
    if (video.id.length === 0 || video.id.startsWith('msearch:') || video.sourceKey === 'csp_douban') {
      RouterModule.push(RouteName.SEARCH, new SearchRouteParam(video.name));
      return;
    }
    RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video));
  }

  private visibleVideos(): MovieVideo[] {
    return this.selectedSortId === 'home' ? this.homeVideos : this.categoryVideos;
  }

  private emptyDetail(): string {
    if (this.source !== null) {
      return '当前分类暂无内容，可尝试切换其他分类或首页数据源';
    }
    const configuredUrl: string = Prefs.getString(HawkConfig.API_URL);
    return configuredUrl.length === 0 ? '请点击上方「配置」或「设置」输入接口地址' : '配置未加载成功，可点「线路」切换或重试';
  }

  @Builder
  private categoryBar() {
    List({ space: 6 }) {
      ForEach(this.sorts, (sort: SortData) => {
        ListItem() {
          Column({ space: 4 }) {
            Row({ space: 3 }) {
              Text(sort.name)
                .fontSize(sort.id === this.selectedSortId ? 16 : 15)
                .fontWeight(sort.id === this.selectedSortId ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(sort.id === this.selectedSortId ? '#FFFFFF' : '#B8C0D0')
                .maxLines(1)
              if (sort.id === 'home' && this.selectedSortId === 'home') {
                Text('▾')
                  .fontSize(11)
                  .fontColor('#91CAFF')
              }
            }
            .padding({ left: 10, right: 10, top: 4, bottom: 2 })

            Column()
              .width(sort.id === this.selectedSortId ? 22 : 0)
              .height(3)
              .borderRadius(2)
              .backgroundColor(AppTheme.ACCENT)
          }
          .alignItems(HorizontalAlign.Center)
          .focusable(true)
          .onClick((): void => this.selectSort(sort))
        }
      }, (sort: SortData): string => `${sort.id}_${sort.name}`)
    }
    .listDirection(Axis.Horizontal)
    .width('100%')
    .height(42)
    .padding({ left: AppTheme.PAGE_PADDING - 6, right: AppTheme.PAGE_PADDING })
    .scrollBar(BarState.Off)
  }

  @Builder
  private navTile(title: string, glyph: string, icon: Resource | null, onTap: () => void) {
    Row({ space: 5 }) {
      if (icon !== null) {
        Image(icon)
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
      } else {
        Text(glyph)
          .fontSize(14)
          .fontColor('#E6FFFFFF')
      }
      Text(title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#F5F7FA')
        .maxLines(1)
    }
    .height(38)
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor('#24FFFFFF')
    .borderRadius(10)
    .border({ width: 0.5, color: '#2EFFFFFF' })
    .focusable(true)
    .onClick((): void => onTap())
  }

  /** 影视仓 2.0 九按钮圆角导航行：历史、直播、搜索、配置、线路、本地、收藏、推送、设置 */
  @Builder
  private navActionRow() {
    Row({ space: 8 }) {
      this.navTile('历史', '⏱', $r('app.media.nav_history'), (): void => RouterModule.push(RouteName.HISTORY))
      this.navTile('直播', '📺', $r('app.media.nav_live'), (): void => RouterModule.push(RouteName.LIVE))
      this.navTile('搜索', '🔍', $r('app.media.nav_search'), (): void => RouterModule.push(RouteName.SEARCH))
      this.navTile('配置', '⚙', null, (): void => {
        this.configDialogVisible = true;
      })
      this.navTile('线路', '⇄', $r('app.media.nav_route'), (): void => this.onOpenRoutePicker())
      this.navTile('本地', '📁', null, (): void => this.openLocalStorage())
      this.navTile('收藏', '★', $r('app.media.nav_collect'), (): void => RouterModule.push(RouteName.COLLECT))
      this.navTile('推送', '↗', null, (): void => {
        this.pushInputText = '';
        this.pushDialogVisible = true;
      })
      this.navTile('设置', '☰', $r('app.media.nav_setting'), (): void => RouterModule.push(RouteName.SETTINGS))
    }
    .width('100%')
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING, top: 4, bottom: 10 })
  }

  @Builder
  private content() {
    if (this.visibleVideos().length > 0) {
      Grid() {
        ForEach(this.visibleVideos(), (video: MovieVideo, index: number) => {
          GridItem() {
            PosterCard({
              imageUrl: video.pic,
              title: video.name,
              note: video.note,
              badge: this.selectedSortId === 'home' && video.tag === 'douban_hot'
                ? '豆瓣热播'
                : (video.tag.length > 0 && video.tag !== 'douban_hot' ? video.tag : ''),
              badgeHighlight: this.selectedSortId === 'home' && video.tag === 'douban_hot',
              onActivate: (): void => this.openVideo(video)
            })
          }
        }, (video: MovieVideo, index: number): string =>
          `${index}::${video.sourceKey}::${video.id}::${video.name}`)
      }
      .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
      .columnsGap(12)
      .rowsGap(14)
      .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING, bottom: AppTheme.PAGE_PADDING })
      .layoutWeight(1)
      .onReachEnd((): void => this.loadNextCategoryPage())
    } else if (!this.loading) {
      EmptyState({ title: '暂无数据', detail: this.emptyDetail() })
        .layoutWeight(1)
    } else {
      Blank().layoutWeight(1)
    }
  }

  @Builder
  private quickCloudConfigDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick((): void => {
          this.quickMenuVisible = false;
        })

      Column({ space: 14 }) {
        Text('我的云盘 ┃ 配置')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1A1D24')

        Row({ space: 10 }) {
          Button('配置地址')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor('#1890FF')
            .borderRadius(10)
            .onClick((): void => {
              this.quickMenuVisible = false;
              this.configDialogVisible = true;
            })

          Button('线路切换')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontColor('#1890FF')
            .backgroundColor('#EBF5FF')
            .borderRadius(10)
            .onClick((): void => {
              this.quickMenuVisible = false;
              this.onOpenRoutePicker();
            })
        }
        .width('100%')

        Row({ space: 10 }) {
          Button('首页数据源')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontColor('#1F2329')
            .backgroundColor('#F2F4F7')
            .borderRadius(10)
            .onClick((): void => {
              this.quickMenuVisible = false;
              this.onOpenSourcePicker();
            })

          Button('本地存储')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontColor('#1F2329')
            .backgroundColor('#F2F4F7')
            .borderRadius(10)
            .onClick((): void => {
              this.quickMenuVisible = false;
              this.openLocalStorage();
            })
        }
        .width('100%')

        Button('关闭')
          .width('100%')
          .height(38)
          .fontSize(13)
          .fontColor('#6E7585')
          .backgroundColor('#F7F8FA')
          .borderRadius(10)
          .onClick((): void => {
            this.quickMenuVisible = false;
          })
      }
      .width('44%')
      .constraintSize({ minWidth: 320, maxWidth: 440 })
      .padding(20)
      .backgroundColor('#FFFFFF')
      .borderRadius(16)
      .shadow({ radius: 24, color: '#55000000', offsetX: 0, offsetY: 8 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private pushDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick((): void => {
          this.pushDialogVisible = false;
        })

      Column({ space: 14 }) {
        Text('推送链接或搜索片名')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1A1D24')

        TextInput({ placeholder: '输入视频直链（http/https）或片名关键词', text: this.pushInputText })
          .width('100%')
          .height(42)
          .fontSize(14)
          .fontColor('#1F2329')
          .placeholderColor('#9AA0AE')
          .backgroundColor('#F2F4F7')
          .borderRadius(10)
          .padding({ left: 12, right: 12 })
          .onChange((val: string): void => {
            this.pushInputText = val;
          })

        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .height(40)
            .fontSize(14)
            .fontColor('#555B68')
            .backgroundColor('#F0F2F5')
            .borderRadius(10)
            .onClick((): void => {
              this.pushDialogVisible = false;
            })

          Button('确定')
            .layoutWeight(1)
            .height(40)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor('#1890FF')
            .borderRadius(10)
            .onClick((): void => this.submitPush())
        }
        .width('100%')
      }
      .width('48%')
      .constraintSize({ minWidth: 340, maxWidth: 480 })
      .padding(20)
      .backgroundColor('#FFFFFF')
      .borderRadius(16)
      .shadow({ radius: 24, color: '#55000000', offsetX: 0, offsetY: 8 })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack() {
      Column() {
        this.categoryBar()
        if (this.selectedSortId === 'home') {
          this.navActionRow()
        }
        this.content()
      }
      .width('100%')
      .height('100%')

      if (this.loading) {
        LoadingOverlay({ message: this.loadingStage })
      }

      if (this.errorTitle.length > 0) {
        Stack({ alignContent: Alignment.Center }) {
          EmptyState({
            title: this.errorTitle,
            detail: this.errorDetail,
            showAction: true,
            actionText: '重新加载',
            showSecondary: true,
            secondaryText: '取消',
            onAction: (): void => this.reload(true),
            onSecondary: (): void => this.cancelFailure()
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor(AppTheme.SCRIM)
      }

      if (this.quickMenuVisible) {
        this.quickCloudConfigDialog()
      }

      if (this.configDialogVisible) {
        ConfigManageDialog({
          onDismiss: (): void => {
            this.configDialogVisible = false;
          },
          onApplied: (): void => {
            this.cancelled = false;
          }
        })
      }

      if (this.pushDialogVisible) {
        this.pushDialog()
      }
    }
    .width('100%')
    .height('100%')
  }
}
