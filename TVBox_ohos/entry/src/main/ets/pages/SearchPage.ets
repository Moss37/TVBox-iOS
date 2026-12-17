import { ApiConfig, SourceNameCache } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken } from '../services/AppEvents';
import { NetworkManager } from '../services/Http';
import { parseObject, getArray, getString, JsonObject } from '../services/Json';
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
import { WallpaperBackground } from '../components/WallpaperBackground';

/**
 * 影视仓 2.0 搜索页，对齐 iOS 2.0 `SearchViewController.swift`：
 * - 底层挂载全局 `WallpaperBackground`；
 * - 顶部紧凑搜索栏：输入框、搜索、指定搜索源、缩略图/列表视图切换；
 * - 输入内容时实时防抖拉取热门联想词（腾讯视频 Smartbox + 豆瓣热词本地过滤兜底）；
 * - 影视仓双栏布局：左侧「搜索联想 / 豆瓣热搜 / 搜索历史」，右侧「多源并发搜索结果网格/列表」。
 */
@Component
struct SearchPage {
  @Prop initialKeyword: string = '';
  @State private keyword: string = '';
  @State private activeKeyword: string = '';
  @State private sources: SourceBean[] = [];
  @State private selectedKeys: string[] = [];
  @State private hotTerms: MovieVideo[] = [];
  @State private suggestions: string[] = [];
  @State private history: string[] = [];
  @State private results: MovieVideo[] = [];
  @State private loading: boolean = false;
  @State private searched: boolean = false;
  @State private viewMode: number = 0; // 0=缩略图, 1=文字列表
  @State private pickerVisible: boolean = false;
  private active: boolean = false;
  private searchEpoch: number = 0;
  private hotEpoch: number = 0;
  private suggestEpoch: number = 0;
  private suggestTimer: number = -1;
  private handle: SearchAllHandle | null = null;
  private eventToken: EventToken = 0;

  aboutToAppear(): void {
    this.active = true;
    this.viewMode = Prefs.getInt(HawkConfig.SEARCH_VIEW, 0);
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
    this.suggestEpoch = this.suggestEpoch + 1;
    if (this.suggestTimer >= 0) {
      clearTimeout(this.suggestTimer);
      this.suggestTimer = -1;
    }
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
        this.hotTerms = videos.slice(0, 20);
      }
    }).catch((): void => {
      if (this.active && epoch === this.hotEpoch) {
        this.hotTerms = [];
      }
    });
  }

  private scheduleSuggest(raw: string): void {
    if (this.suggestTimer >= 0) {
      clearTimeout(this.suggestTimer);
      this.suggestTimer = -1;
    }
    const q: string = raw.trim();
    if (q.length === 0) {
      this.suggestions = [];
      return;
    }
    const epoch: number = this.suggestEpoch + 1;
    this.suggestEpoch = epoch;
    this.suggestTimer = setTimeout((): void => {
      this.fetchSuggestions(q, epoch);
    }, 260);
  }

  private async fetchSuggestions(q: string, epoch: number): Promise<void> {
    const localHits: string[] = [];
    const lower: string = q.toLowerCase();
    for (const h of this.hotTerms) {
      if (h.name.toLowerCase().includes(lower) && localHits.indexOf(h.name) < 0) {
        localHits.push(h.name);
      }
    }
    try {
      const url: string = `https://pbaccess.video.qq.com/trpc.videosearch.smartboxServer.HttpRss/Smartbox?query=${encodeURIComponent(q)}&isneedqc=true&plat=2&ver=0`;
      const text: string = await NetworkManager.getString(url, { timeoutMs: 4000, retries: 0 });
      if (!this.active || epoch !== this.suggestEpoch) {
        return;
      }
      const root: JsonObject | null = parseObject(text);
      const out: string[] = [];
      if (root !== null) {
        const list: Object[] = getArray(root, 'smartboxItemList');
        for (const item of list) {
          if (typeof item === 'object' && item !== null) {
            const title: string = getString(item as JsonObject, 'basicDoc.title').trim() ||
              getString(item as JsonObject, 'title').trim();
            if (title.length > 0 && out.indexOf(title) < 0) {
              out.push(title);
            }
          }
          if (out.length >= 12) {
            break;
          }
        }
      }
      this.suggestions = out.length > 0 ? out : localHits.slice(0, 10);
    } catch (_e) {
      if (this.active && epoch === this.suggestEpoch) {
        this.suggestions = localHits.slice(0, 10);
      }
    }
  }

  private cancelHandle(): void {
    if (this.handle !== null) {
      this.handle.cancel();
      this.handle = null;
    }
  }

  private startSearch(raw: string): void {
    const q: string = raw.trim();
    if (q.length === 0) {
      return;
    }
    this.keyword = q;
    this.activeKeyword = q;
    this.suggestions = [];
    this.history = SearchSpec.addHistory(q);
    this.cancelHandle();
    const epoch: number = this.searchEpoch + 1;
    this.searchEpoch = epoch;
    this.results = [];
    this.searched = true;
    this.loading = true;

    const keys: string[] = this.selectedKeys.slice();
    if (keys.length === 0) {
      this.loading = false;
      return;
    }

    const h: SearchAllHandle = SourceService.searchAllStream(
      q,
      (batch: MovieVideo[]): void => {
        if (!this.active || epoch !== this.searchEpoch || batch.length === 0) {
          return;
        }
        const merged: MovieVideo[] = this.results.slice();
        for (const item of batch) {
          merged.push(item);
        }
        this.results = merged;
      },
      keys
    );
    this.handle = h;
    h.done.then((): void => {
      if (this.active && epoch === this.searchEpoch) {
        this.loading = false;
        this.handle = null;
      }
    }).catch((): void => {
      if (this.active && epoch === this.searchEpoch) {
        this.loading = false;
        this.handle = null;
      }
    });
  }

  private openResult(video: MovieVideo): void {
    RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video));
  }

  private pickerChanged(keys: string[]): void {
    const available: string[] = this.sources.map((s: SourceBean): string => s.key);
    this.selectedKeys = SearchSpec.saveSelection(keys, available);
  }

  private sourceLabel(key: string): string {
    return SourceNameCache.get(key) ?? key;
  }

  private concurrencyValue(): number {
    const v: number = Prefs.getInt(HawkConfig.SEARCH_CONCURRENCY, 16);
    return Math.max(1, Math.min(32, v));
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperBackground()

        Column({ space: 12 }) {
          // 顶部搜索栏
          Row({ space: 10 }) {
            Button('‹ 返回')
              .height(38)
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor('#29FFFFFF')
              .borderRadius(19)
              .padding({ left: 14, right: 14 })
              .onClick((): void => {
                RouterModule.pop();
              })

            TextInput({ placeholder: '输入片名、演员或关键词搜索…', text: this.keyword })
              .layoutWeight(1)
              .height(38)
              .fontSize(14)
              .fontColor('#FFFFFF')
              .placeholderColor('#9AA0AE')
              .backgroundColor('#26FFFFFF')
              .borderRadius(19)
              .padding({ left: 16, right: 16 })
              .onChange((val: string): void => {
                this.keyword = val;
                this.scheduleSuggest(val);
              })
              .onSubmit((): void => {
                this.startSearch(this.keyword);
              })

            Button('搜索')
              .height(38)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor('#1890FF')
              .borderRadius(19)
              .padding({ left: 18, right: 18 })
              .onClick((): void => this.startSearch(this.keyword))

            Button(`搜索源 (${this.selectedKeys.length}/${this.sources.length})`)
              .height(38)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .backgroundColor('#29FFFFFF')
              .borderRadius(19)
              .padding({ left: 14, right: 14 })
              .onClick((): void => {
                this.pickerVisible = true;
              })

            Button(this.viewMode === 0 ? '缩略图' : '文字列表')
              .height(38)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .backgroundColor('#29FFFFFF')
              .borderRadius(19)
              .padding({ left: 14, right: 14 })
              .onClick((): void => {
                this.viewMode = this.viewMode === 0 ? 1 : 0;
                Prefs.setInt(HawkConfig.SEARCH_VIEW, this.viewMode);
              })
          }
          .width('100%')

          // 双栏主体：左侧联想/热搜/历史 + 右侧结果
          Row({ space: 16 }) {
            // 左侧栏
            Column({ space: 10 }) {
              if (this.suggestions.length > 0) {
                Text('搜索联想')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#91CAFF')
                  .width('100%')
                List({ space: 6 }) {
                  ForEach(this.suggestions, (s: string) => {
                    ListItem() {
                      Text(s)
                        .fontSize(13)
                        .fontColor('#FFFFFF')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                        .backgroundColor('#261890FF')
                        .borderRadius(8)
                        .onClick((): void => this.startSearch(s))
                    }
                  }, (s: string): string => `sug_${s}`)
                }
                .layoutWeight(1)
                .scrollBar(BarState.Off)
              } else {
                if (this.history.length > 0) {
                  Row() {
                    Text('搜索历史')
                      .fontSize(14)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#FFFFFF')
                      .layoutWeight(1)
                    Text('清空')
                      .fontSize(12)
                      .fontColor('#FF7875')
                      .onClick((): void => {
                        SearchSpec.clearHistory();
                        this.history = [];
                      })
                  }
                  .width('100%')

                  List({ space: 6 }) {
                    ForEach(this.history.slice(0, 8), (item: string) => {
                      ListItem() {
                        Text(item)
                          .fontSize(13)
                          .fontColor('#E6FFFFFF')
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width('100%')
                          .padding({ left: 10, right: 10, top: 7, bottom: 7 })
                          .backgroundColor('#24FFFFFF')
                          .borderRadius(8)
                          .onClick((): void => this.startSearch(item))
                      }
                    }, (item: string): string => `his_${item}`)
                  }
                  .constraintSize({ maxHeight: 150 })
                  .scrollBar(BarState.Off)
                }

                Text('豆瓣热搜')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .width('100%')

                List({ space: 6 }) {
                  ForEach(this.hotTerms, (hot: MovieVideo, idx: number) => {
                    ListItem() {
                      Row({ space: 8 }) {
                        Text(`${idx + 1}`)
                          .fontSize(12)
                          .fontWeight(FontWeight.Bold)
                          .fontColor(idx < 3 ? '#FAAD14' : '#9AA0AE')
                          .width(18)
                        Text(hot.name)
                          .fontSize(13)
                          .fontColor('#F5F7FA')
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                      .width('100%')
                      .padding({ left: 8, right: 8, top: 7, bottom: 7 })
                      .backgroundColor('#1EFFFFFF')
                      .borderRadius(8)
                      .onClick((): void => this.startSearch(hot.name))
                    }
                  }, (hot: MovieVideo, idx: number): string => `hot_${idx}_${hot.name}`)
                }
                .layoutWeight(1)
                .scrollBar(BarState.Off)
              }
            }
            .width('27%')
            .constraintSize({ minWidth: 200, maxWidth: 280 })
            .height('100%')
            .padding(14)
            .backgroundColor('#26141820')
            .borderRadius(12)
            .border({ width: 0.5, color: '#26FFFFFF' })

            // 右侧结果区
            Column({ space: 10 }) {
              Row({ space: 10 }) {
                Text(this.searched ? `“${this.activeKeyword}” 共 ${this.results.length} 条结果` : '搜索结果')
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .layoutWeight(1)

                if (this.loading) {
                  Row({ space: 6 }) {
                    LoadingProgress().width(18).height(18).color('#1890FF')
                    Text(`正在并发搜索 (${this.concurrencyValue()} 并发)…`)
                      .fontSize(12)
                      .fontColor('#91CAFF')
                  }
                }
              }
              .width('100%')

              if (this.results.length > 0) {
                if (this.viewMode === 0) {
                  Grid() {
                    ForEach(this.results, (video: MovieVideo, idx: number) => {
                      GridItem() {
                        PosterCard({
                          imageUrl: video.pic,
                          title: video.name,
                          note: video.note,
                          badge: this.sourceLabel(video.sourceKey),
                          onActivate: (): void => this.openResult(video)
                        })
                      }
                    }, (video: MovieVideo, idx: number): string => `${idx}::${video.sourceKey}::${video.id}`)
                  }
                  .columnsTemplate('1fr 1fr 1fr 1fr')
                  .columnsGap(12)
                  .rowsGap(14)
                  .layoutWeight(1)
                } else {
                  List({ space: 8 }) {
                    ForEach(this.results, (video: MovieVideo, idx: number) => {
                      ListItem() {
                        Row({ space: 12 }) {
                          Text(video.name)
                            .fontSize(14)
                            .fontWeight(FontWeight.Medium)
                            .fontColor('#FFFFFF')
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .layoutWeight(1)
                          if (video.note.length > 0) {
                            Text(video.note)
                              .fontSize(12)
                              .fontColor('#91CAFF')
                              .maxLines(1)
                          }
                          Text(this.sourceLabel(video.sourceKey))
                            .fontSize(11)
                            .fontColor('#CBD2DF')
                            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                            .backgroundColor('#2EFFFFFF')
                            .borderRadius(6)
                        }
                        .width('100%')
                        .padding({ left: 14, right: 14, top: 11, bottom: 11 })
                        .backgroundColor('#24FFFFFF')
                        .borderRadius(8)
                        .onClick((): void => this.openResult(video))
                      }
                    }, (video: MovieVideo, idx: number): string => `l_${idx}::${video.sourceKey}::${video.id}`)
                  }
                  .layoutWeight(1)
                }
              } else if (this.searched && !this.loading) {
                EmptyState({ title: '未找到相关片源', detail: `没有找到“${this.activeKeyword}”的搜索结果，可尝试调整搜索源` })
                  .layoutWeight(1)
              } else if (!this.searched) {
                EmptyState({ title: '全网聚合搜索', detail: '输入片名或点击左侧热搜/历史立即开始多源并发搜索' })
                  .layoutWeight(1)
              }
            }
            .layoutWeight(1)
            .height('100%')
            .padding(14)
            .backgroundColor('#26141820')
            .borderRadius(12)
            .border({ width: 0.5, color: '#26FFFFFF' })
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)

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
