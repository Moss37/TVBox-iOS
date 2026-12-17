import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, HOME_RECOMMENDATION_DID_CHANGE, EventToken } from '../services/AppEvents';
import { DataStore, VodRecord } from '../services/DataStore';
import { describeError } from '../services/Http';
import { HawkConfig, MovieVideo, SortData, SourceBean } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { CategoryResult, SortResult, SourceService } from '../services/SourceService';
import { CategoryRouteParam, DetailRouteParam, SearchRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { EmptyState } from '../components/EmptyState';
import { LoadingOverlay } from '../components/LoadingOverlay';
import { PosterCard } from '../components/PosterCard';

const HOME_LOAD_BUDGET_MS: number = 30000;

/** 首页内容区。服务单例的数组均复制成 @State 快照，所有异步结果用 epoch 拒绝过期写入。 */
@Component
export struct HomePage {
  @Prop @Watch('onSourceVersionChanged') sourceVersion: number = 0;
  @State private source: SourceBean | null = null;
  @State private sorts: SortData[] = [new SortData('home', '主页', '1')];
  @State private selectedSortId: string = 'home';
  @State private homeVideos: MovieVideo[] = [];
  @State private categoryVideos: MovieVideo[] = [];
  @State private loading: boolean = false;
  @State private errorTitle: string = '';
  @State private errorDetail: string = '';
  @State private cancelled: boolean = false;
  private configEventToken: EventToken = 0;
  private recommendationEventToken: EventToken = 0;
  private active: boolean = false;
  private loadEpoch: number = 0;
  private timeoutTimer: number = -1;

  aboutToAppear(): void {
    this.active = true;
    this.configEventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => {
      if (!this.cancelled) {
        this.reload(true);
      }
    });
    this.recommendationEventToken = AppEvents.on(HOME_RECOMMENDATION_DID_CHANGE, (): void => {
      if (!this.cancelled) {
        this.reload(true);
      }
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

  onSourceVersionChanged(): void {
    this.cancelled = false;
    const mode: number = Prefs.getInt(HawkConfig.HOME_REC, 0);
    if (mode === 1) {
      this.homeVideos = [];
    }
    this.reload(mode === 1);
  }

  private invalidateLoad(): void {
    this.loadEpoch = this.loadEpoch + 1;
    if (this.timeoutTimer >= 0) {
      clearTimeout(this.timeoutTimer);
      this.timeoutTimer = -1;
    }
  }

  private beginLoad(): number {
    this.invalidateLoad();
    const epoch: number = this.loadEpoch;
    this.loading = true;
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
      this.errorDetail = '已超过 30 秒仍未加载完成，已停止本次加载。\n请检查网络或配置地址后重试。';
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
    const epoch: number = this.beginLoad();
    this.source = ApiConfig.homeSourceBean;
    this.loadSorts(epoch, reloadRecommendation).catch((err: Object): void => {
      this.fail(epoch, '首页加载失败', describeError(err));
    });
  }

  private normalizeSorts(raw: SortData[]): SortData[] {
    const result: SortData[] = raw.slice();
    let homeIndex: number = result.findIndex((sort: SortData): boolean => sort.id === 'home');
    if (homeIndex < 0) {
      result.unshift(new SortData('home', '主页', '1'));
      return result;
    }
    result[homeIndex].name = '主页';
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
      this.sorts = [new SortData('home', '主页', '1')];
      this.selectedSortId = 'home';
      this.categoryVideos = [];
      if (reloadRecommendation) {
        await this.loadRecommendation([], epoch);
      }
      this.finishLoad(epoch);
      return;
    }

    let result: SortResult;
    try {
      result = await SourceService.getSort(source);
    } catch (sortError) {
      if (!this.isCurrent(epoch)) {
        return;
      }
      this.sorts = [new SortData('home', '主页', '1')];
      this.selectedSortId = 'home';
      this.categoryVideos = [];
      if (reloadRecommendation) {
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
    if (reloadRecommendation) {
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
    if (sort.id === this.selectedSortId || this.loading) {
      return;
    }
    this.selectedSortId = sort.id;
    this.errorTitle = '';
    this.errorDetail = '';
    if (sort.id === 'home') {
      return;
    }
    const source: SourceBean | null = this.source;
    if (source === null) {
      this.categoryVideos = [];
      return;
    }
    const epoch: number = this.beginLoad();
    SourceService.getCategoryList(source, sort, 1).then((result: CategoryResult): void => {
      if (!this.isCurrent(epoch)) {
        return;
      }
      this.categoryVideos = result.videos.slice();
      this.finishLoad(epoch);
    }).catch((err: Object): void => {
      this.fail(epoch, '分类加载失败', describeError(err));
    });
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
      return '当前分类暂无内容';
    }
    const configuredUrl: string = Prefs.getString(HawkConfig.API_URL);
    return configuredUrl.length === 0 ? '请先在设置中配置接口地址' : '配置未加载成功，可换源或进入设置重试';
  }

  @Builder
  private primaryBar() {
    Row() {
      Button('主页')
        .height(36)
        .fontSize(14)
        .fontColor(AppTheme.ACCENT_DARK)
        .backgroundColor(AppTheme.ACCENT)
        .focusable(true)
    }
    .width('100%')
    .height(52)
    .justifyContent(FlexAlign.Start)
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
    .backgroundColor(AppTheme.BG)
  }

  @Builder
  private secondaryNavButton(title: string, route: string, icon: Resource) {
    Button() {
      Row({ space: 8 }) {
        Image(icon)
          .width(20)
          .height(20)
          .objectFit(ImageFit.Contain)
          .opacity(0.8)
        Text(title)
          .fontSize(14)
          .fontColor(AppTheme.TEXT)
      }
      .alignItems(VerticalAlign.Center)
    }
    .height(36)
    // 每个按钮左右各 40vp 内边距（用户明确要求「每个按钮增加20左右内边距」后再「再增加20」）。
    .padding({ left: 40, right: 40 })
    .backgroundColor(AppTheme.SURFACE_RAISED)
    .focusable(true)
    .onClick((): void => RouterModule.push(route))
  }

  @Builder
  private secondaryBar() {
    List({ space: 8 }) {
      ListItem() {
        this.secondaryNavButton('历史', RouteName.HISTORY, $r('app.media.nav_history'))
      }
      ListItem() {
        this.secondaryNavButton('直播', RouteName.LIVE, $r('app.media.nav_live'))
      }
      ListItem() {
        this.secondaryNavButton('搜索', RouteName.SEARCH, $r('app.media.nav_search'))
      }
      ListItem() {
        this.secondaryNavButton('收藏', RouteName.COLLECT, $r('app.media.nav_collect'))
      }
      ListItem() {
        this.secondaryNavButton('线路', RouteName.REPO, $r('app.media.nav_route'))
      }
      ListItem() {
        this.secondaryNavButton('设置', RouteName.SETTINGS, $r('app.media.nav_setting'))
      }
      ListItem() {
        this.secondaryNavButton('日志', RouteName.LOG, $r('app.media.nav_log'))
      }
    }
    .listDirection(Axis.Horizontal)
    .width('100%')
    .height(52)
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
    .scrollBar(BarState.Off)
    .backgroundColor(AppTheme.BG)
  }

  @Builder
  private content() {
    if (this.visibleVideos().length > 0) {
      Grid() {
        ForEach(this.visibleVideos(), (video: MovieVideo) => {
          GridItem() {
            PosterCard({
              imageUrl: video.pic,
              title: video.name,
              note: video.note,
              badge: this.selectedSortId === 'home' && video.tag === 'douban_hot' ? '豆瓣热播' : '',
              onActivate: (): void => this.openVideo(video)
            })
          }
        }, (video: MovieVideo): string =>
          `${video.sourceKey}::${video.id}::${video.name}::${video.pic}`)
      }
      .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
      .columnsGap(14)
      .rowsGap(16)
      .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING, bottom: AppTheme.PAGE_PADDING })
      .layoutWeight(1)
    } else {
      EmptyState({ title: '暂无数据', detail: this.emptyDetail() })
        .layoutWeight(1)
    }
  }

  build() {
    Stack() {
      Column() {
        this.primaryBar()
        this.secondaryBar()
        this.content()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.BG)

      if (this.loading) {
        LoadingOverlay({ message: this.source === null ? '正在加载首页…' : `正在加载 ${this.source.name}…` })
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
    }
    .width('100%')
    .height('100%')
  }
}
