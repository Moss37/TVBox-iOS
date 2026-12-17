import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken } from '../services/AppEvents';
import { HawkConfig, MovieVideo, SourceBean } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { SearchAllHandle, SourceService } from '../services/SourceService';
import { AppTheme } from '../common/Theme';
import { DetailRouteParam, SearchRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { SearchSpec } from '../common/SearchSpec';
import { EmptyState } from '../components/EmptyState';
import { PosterCard } from '../components/PosterCard';
import { SearchSourcePicker } from '../components/SearchSourcePicker';

@Component
struct SearchPage {
  @Prop initialKeyword: string = '';
  @State private keyword: string = '';
  @State private activeKeyword: string = '';
  @State private sources: SourceBean[] = [];
  @State private selectedKeys: string[] = [];
  @State private hotTerms: MovieVideo[] = [];
  @State private history: string[] = [];
  @State private results: MovieVideo[] = [];
  @State private loading: boolean = false;
  @State private searched: boolean = false;
  @State private message: string = '';
  @State private pickerVisible: boolean = false;
  private active: boolean = false;
  private searchEpoch: number = 0;
  private hotEpoch: number = 0;
  private handle: SearchAllHandle | null = null;
  private eventToken: EventToken = 0;

  aboutToAppear(): void {
    this.active = true;
    this.keyword = this.initialKeyword;
    this.history = SearchSpec.history();
    this.reloadSources();
    this.loadHotTerms();
    this.eventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => this.configurationReloaded());
    if (this.keyword.trim().length > 0) {
      this.startSearch(this.keyword);
    }
  }

  aboutToDisappear(): void {
    this.active = false;
    this.searchEpoch = this.searchEpoch + 1;
    this.hotEpoch = this.hotEpoch + 1;
    this.cancelHandle();
    if (this.eventToken !== 0) {
      AppEvents.off(CONFIG_DID_RELOAD, this.eventToken);
      this.eventToken = 0;
    }
  }

  private configurationReloaded(): void {
    this.cancelHandle();
    this.searchEpoch = this.searchEpoch + 1;
    this.loading = false;
    this.reloadSources();
  }

  private reloadSources(): void {
    const candidates: SourceBean[] = ApiConfig.sourceBeanList.filter(
      (source: SourceBean): boolean => source.isSupported && source.isSearchable &&
        (source.type === 3 || source.isHttpApi));
    this.sources = candidates.slice();
    const available: string[] = candidates.map((source: SourceBean): string => source.key);
    this.selectedKeys = SearchSpec.reconcileSelection(available);
  }

  private loadHotTerms(): void {
    const epoch: number = this.hotEpoch + 1;
    this.hotEpoch = epoch;
    SourceService.getDoubanHot().then((videos: MovieVideo[]): void => {
      if (this.active && epoch === this.hotEpoch) {
        this.hotTerms = videos.slice();
      }
    }).catch((_err: Object): void => {
      if (this.active && epoch === this.hotEpoch) {
        this.hotTerms = [];
      }
    });
  }

  private cancelHandle(): void {
    if (this.handle !== null) {
      this.handle.cancel();
      this.handle = null;
    }
  }

  private sourceName(key: string): string {
    const source: SourceBean | undefined = this.sources.find(
      (item: SourceBean): boolean => item.key === key);
    return source === undefined ? key : source.name;
  }

  private pickerChanged(keys: string[]): void {
    const available: string[] = this.sources.map((source: SourceBean): string => source.key);
    this.selectedKeys = SearchSpec.saveSelection(keys, available);
  }

  private startSearch(raw: string): void {
    // 每一次明确提交都终止上一代，包括空关键词/全不选等校验失败，旧结果不能继续回写。
    this.cancelHandle();
    this.searchEpoch = this.searchEpoch + 1;
    this.loading = false;
    const value: string = raw.trim();
    if (value.length === 0) {
      this.message = '请输入要搜索的内容';
      return;
    }
    if (this.selectedKeys.length === 0) {
      this.message = SearchSpec.NO_SOURCE_MESSAGE;
      return;
    }
    const epoch: number = this.searchEpoch;
    this.keyword = value;
    this.activeKeyword = value;
    this.results = [];
    this.searched = true;
    this.loading = true;
    this.message = '';
    this.history = SearchSpec.addHistory(value);
    const whitelist: string[] = this.selectedKeys.slice();
    const handle: SearchAllHandle = SourceService.searchAllStream(
      value,
      (batch: MovieVideo[]): void => {
        if (!this.active || epoch !== this.searchEpoch) {
          return;
        }
        this.results = this.mergeResults(this.results, batch);
      },
      whitelist);
    this.handle = handle;
    handle.done.then((): void => {
      if (!this.active || epoch !== this.searchEpoch) {
        return;
      }
      this.loading = false;
      if (this.handle === handle) {
        this.handle = null;
      }
    }).catch((_err: Object): void => {
      if (this.active && epoch === this.searchEpoch) {
        this.loading = false;
        this.message = '搜索失败，请稍后重试';
      }
    });
  }

  private mergeResults(current: MovieVideo[], batch: MovieVideo[]): MovieVideo[] {
    const out: MovieVideo[] = current.slice();
    for (const video of batch) {
      const exists: boolean = out.some((item: MovieVideo): boolean =>
        item.sourceKey === video.sourceKey && item.id === video.id && item.name === video.name);
      if (!exists) {
        out.push(video);
      }
    }
    return out;
  }

  private useTerm(term: string): void {
    this.keyword = term;
    this.startSearch(term);
  }

  private openResult(video: MovieVideo): void {
    const id: string = video.id.trim();
    if (id.length === 0 || id.toLowerCase().startsWith('msearch:')) {
      RouterModule.push(RouteName.SEARCH, new SearchRouteParam(video.name));
      return;
    }
    RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video));
  }

  private clearHistory(): void {
    SearchSpec.clearHistory();
    this.history = [];
  }

  private sourceButtonTitle(): string {
    const available: string[] = this.sources.map((source: SourceBean): string => source.key);
    return SearchSpec.sourceButtonTitle(
      this.selectedKeys, available, (key: string): string => this.sourceName(key));
  }

  @Builder
  private searchControls() {
    Column({ space: 12 }) {
      TextInput({ text: this.keyword, placeholder: '请输入要搜索的内容' })
        .fontColor(AppTheme.TEXT)
        .placeholderColor(AppTheme.TEXT_MUTED)
        .backgroundColor(AppTheme.SURFACE_RAISED)
        .onChange((value: string): void => {
          this.keyword = value;
        })
      Row({ space: 8 }) {
        Button('搜索')
          .fontColor(AppTheme.ACCENT_DARK)
          .backgroundColor(AppTheme.ACCENT)
          .layoutWeight(1)
          .onClick((): void => this.startSearch(this.keyword))
        Button(this.sourceButtonTitle())
          .fontColor(this.selectedKeys.length === 0 ? AppTheme.DANGER : AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .layoutWeight(1)
          .onClick((): void => {
            this.pickerVisible = true;
          })
      }
      Grid() {
        ForEach(SearchSpec.KEYS, (key: string) => {
          GridItem() {
            Button(key)
              .width('100%')
              .height(36)
              .fontSize(13)
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onClick((): void => {
                this.keyword = `${this.keyword}${key}`;
              })
          }
        }, (key: string): string => key)
      }
      .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
      .columnsGap(5)
      .rowsGap(5)
    }
    .width('100%')
  }

  @Builder
  private hotColumn() {
    Column({ space: 10 }) {
      Text('热门搜索')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppTheme.TEXT)
        .width('100%')
      Scroll() {
        Column({ space: 7 }) {
          ForEach(this.hotTerms, (video: MovieVideo, index: number) => {
            Row({ space: 10 }) {
              Text(`${index + 1}`)
                .fontSize(12)
                .fontColor(index < 3 ? AppTheme.ACCENT_DARK : AppTheme.TEXT_MUTED)
                .width(24)
                .height(24)
                .textAlign(TextAlign.Center)
                .backgroundColor(index < 3 ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
                .borderRadius(5)
              Text(video.name)
                .fontSize(14)
                .fontColor(AppTheme.TEXT)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .padding({ top: 9, bottom: 9 })
            .focusable(true)
            .onClick((): void => this.useTerm(video.name))
          }, (video: MovieVideo, index: number): string => `${index}::${video.name}`)
        }
        .width('100%')
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private historyOrResults() {
    Column({ space: 10 }) {
      Row() {
        Text(this.searched ? `搜索结果${this.loading ? '（搜索中…）' : ''}` : '搜索历史')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
          .layoutWeight(1)
        if (!this.searched && this.history.length > 0) {
          Button('清空')
            .fontSize(12)
            .fontColor(AppTheme.TEXT_MUTED)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => this.clearHistory())
        }
      }
      .width('100%')

      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(13)
          .fontColor(AppTheme.DANGER)
          .maxLines(4)
          .width('100%')
      }

      if (this.searched) {
        if (this.results.length > 0) {
          if (Prefs.getInt(HawkConfig.SEARCH_VIEW, 0) === 1) {
            Grid() {
              ForEach(this.results, (video: MovieVideo) => {
                GridItem() {
                  PosterCard({
                    imageUrl: video.pic,
                    title: video.name,
                    note: video.note,
                    badge: this.sourceName(video.sourceKey),
                    onActivate: (): void => this.openResult(video)
                  })
                }
              }, (video: MovieVideo): string =>
                `${video.sourceKey}::${video.id}::${video.name}::${video.pic}`)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
            .columnsGap(10)
            .rowsGap(12)
            .layoutWeight(1)
          } else {
            Scroll() {
              Column({ space: 4 }) {
                ForEach(this.results, (video: MovieVideo) => {
                  Row({ space: 12 }) {
                    Text(this.sourceName(video.sourceKey))
                      .fontSize(12)
                      .fontColor(AppTheme.ACCENT)
                      .width('22%')
                      .maxLines(1)
                    Text(video.name)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(AppTheme.TEXT)
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(video.note)
                      .fontSize(12)
                      .fontColor(AppTheme.TEXT_MUTED)
                      .maxLines(1)
                  }
                  .width('100%')
                  .padding({ top: 11, bottom: 11, left: 8, right: 8 })
                  .backgroundColor(AppTheme.SURFACE_RAISED)
                  .borderRadius(6)
                  .focusable(true)
                  .onClick((): void => this.openResult(video))
                }, (video: MovieVideo): string =>
                  `${video.sourceKey}::${video.id}::${video.name}`)
              }
              .width('100%')
            }
            .layoutWeight(1)
          }
        } else if (!this.loading) {
          EmptyState({ title: '未找到结果', detail: `没有找到“${this.activeKeyword}”的相关内容` })
            .layoutWeight(1)
        }
      } else if (this.history.length > 0) {
        Scroll() {
          Column({ space: 6 }) {
            ForEach(this.history, (item: string) => {
              Text(item)
                .fontSize(14)
                .fontColor(AppTheme.TEXT)
                .width('100%')
                .padding({ top: 11, bottom: 11, left: 8, right: 8 })
                .backgroundColor(AppTheme.SURFACE_RAISED)
                .borderRadius(7)
                .focusable(true)
                .onClick((): void => this.useTerm(item))
            }, (item: string): string => item)
          }
          .width('100%')
        }
        .layoutWeight(1)
      } else {
        EmptyState({ title: '暂无搜索历史', detail: '可从热门搜索或左侧键盘开始' })
          .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    NavDestination() {
      Stack() {
        Column({ space: 14 }) {
          Row({ space: 14 }) {
            Button('返回')
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onClick((): void => {
                RouterModule.pop();
              })
            Text('搜索')
              .fontSize(25)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
          }
          .width('100%')

          Row({ space: 18 }) {
            Column() {
              this.searchControls()
            }
            .width('27%')
            .height('100%')
            .padding(14)
            .backgroundColor(AppTheme.SURFACE)
            .borderRadius(10)

            Column() {
              this.hotColumn()
            }
            .width('24%')
            .height('100%')
            .padding(14)
            .backgroundColor(AppTheme.SURFACE)
            .borderRadius(10)

            Column() {
              this.historyOrResults()
            }
            .layoutWeight(1)
            .height('100%')
            .padding(14)
            .backgroundColor(AppTheme.SURFACE)
            .borderRadius(10)
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .backgroundColor(AppTheme.BG)

        if (this.pickerVisible) {
          SearchSourcePicker({
            sources: this.sources,
            selectedKeys: this.selectedKeys,
            onChange: (keys: string[]): void => this.pickerChanged(keys),
            onDismiss: (): void => {
              this.pickerVisible = false;
            }
          })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Builder
export function searchPage(param: Object) {
  SearchPage({ initialKeyword: SearchRouteParam.from(param).keyword })
}
