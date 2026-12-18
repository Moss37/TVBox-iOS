import { promptAction } from '@kit.ArkUI';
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

const KEYBOARD_KEYS: string[] = [
  'A', 'B', 'C', 'D', 'E', 'F',
  'G', 'H', 'I', 'J', 'K', 'L',
  'M', 'N', 'O', 'P', 'Q', 'R',
  'S', 'T', 'U', 'V', 'W', 'X',
  'Y', 'Z', '1', '2', '3', '4',
  '5', '6', '7', '8', '9', '0'
];

/**
 * 影视仓 2.0 三栏搜索页，像素级对齐 iOS 2.0 `SearchViewController.swift`（`compare_ios_search.png`）：
 * - 左栏（22%）：顶部 `[搜索历史]` `[清空]` 等宽深灰按钮，下方流式自动换行胶囊标签；
 * - 中栏（31%）：`[指定搜索源]` → 细白框输入框 → `[搜索] [清空]` → `[远程搜索] [删除]` → 6×6 A-Z/1-9/0 屏幕全键盘；
 * - 右栏（47%）：居中「热门搜索」标题 + 最右纯白 `✕` 关闭按钮；下方黄绿色 `#A8D830` 分榜单「电视榜」「电影榜」流式标签；
 *   输入文字时实时展示搜索联想词；发起搜索后切入独立聚合搜索结果视图（支持源过滤与返回三栏键盘）。
 */
@Component
struct SearchPage {
  @Prop initialKeyword: string = '';
  @State private keyword: string = '';
  @State private activeKeyword: string = '';
  @State private sources: SourceBean[] = [];
  @State private selectedKeys: string[] = [];
  @State private tvHotList: string[] = [];
  @State private movieHotList: string[] = [];
  @State private suggestions: string[] = [];
  @State private history: string[] = [];
  @State private results: MovieVideo[] = [];
  @State private filterSourceKey: string = '';
  @State private loading: boolean = false;
  @State private showingResults: boolean = false;
  @State private viewMode: number = 0;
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
    this.loadHotBoards();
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

  private loadHotBoards(): void {
    const epoch: number = this.hotEpoch + 1;
    this.hotEpoch = epoch;
    SourceService.getDoubanHot().then((videos: MovieVideo[]): void => {
      if (!this.active || epoch !== this.hotEpoch) {
        return;
      }
      const tv: string[] = [];
      const mv: string[] = [];
      for (let i: number = 0; i < videos.length; i++) {
        const name: string = videos[i].name.trim();
        if (name.length === 0) {
          continue;
        }
        if (i < 10) {
          tv.push(name);
        } else if (mv.length < 10) {
          mv.push(name);
        }
      }
      this.tvHotList = tv;
      this.movieHotList = mv;
    }).catch((): void => {
      if (this.active && epoch === this.hotEpoch) {
        this.tvHotList = [];
        this.movieHotList = [];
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
    }, 240);
  }

  private async fetchSuggestions(q: string, epoch: number): Promise<void> {
    const localHits: string[] = [];
    const lower: string = q.toLowerCase();
    for (const n of this.tvHotList) {
      if (n.toLowerCase().includes(lower) && localHits.indexOf(n) < 0) {
        localHits.push(n);
      }
    }
    for (const n of this.movieHotList) {
      if (n.toLowerCase().includes(lower) && localHits.indexOf(n) < 0) {
        localHits.push(n);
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
          if (out.length >= 16) {
            break;
          }
        }
      }
      this.suggestions = out.length > 0 ? out : localHits.slice(0, 12);
    } catch (_e) {
      if (this.active && epoch === this.suggestEpoch) {
        this.suggestions = localHits.slice(0, 12);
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
    this.filterSourceKey = '';
    this.showingResults = true;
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

  private appendKey(ch: string): void {
    this.keyword = `${this.keyword}${ch}`;
    this.scheduleSuggest(this.keyword);
  }

  private backspaceKey(): void {
    if (this.keyword.length > 0) {
      this.keyword = this.keyword.substring(0, this.keyword.length - 1);
      this.scheduleSuggest(this.keyword);
    }
  }

  private pickerChanged(keys: string[]): void {
    const available: string[] = this.sources.map((s: SourceBean): string => s.key);
    this.selectedKeys = SearchSpec.saveSelection(keys, available);
  }

  private sourceButtonLabel(): string {
    if (this.sources.length === 0 || this.selectedKeys.length === this.sources.length) {
      return '指定搜索源';
    }
    return `指定搜索源 (${this.selectedKeys.length}/${this.sources.length})`;
  }

  private sourceLabel(key: string): string {
    return SourceNameCache.get(key) ?? key;
  }

  private resultSourceKeys(): string[] {
    const seen: string[] = [];
    for (const v of this.results) {
      if (seen.indexOf(v.sourceKey) < 0) {
        seen.push(v.sourceKey);
      }
    }
    return seen;
  }

  private filteredResults(): MovieVideo[] {
    if (this.filterSourceKey.length === 0) {
      return this.results;
    }
    return this.results.filter((v: MovieVideo): boolean => v.sourceKey === this.filterSourceKey);
  }

  @Builder
  private darkBtn(title: string, onTap: () => void) {
    Button(title)
      .layoutWeight(1)
      .height(38)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .backgroundColor('#1C1D22')
      .borderRadius(6)
      .focusable(true)
      .onClick(() => onTap())
  }

  @Builder
  private tagChip(text: string, onTap: () => void) {
    Text(text)
      .fontSize(13)
      .fontColor('#E6E8EE')
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .margin({ right: 8, bottom: 8 })
      .backgroundColor('#1C1D22')
      .borderRadius(6)
      .focusable(true)
      .onClick(() => onTap())
  }

  /** 三栏经典影视仓搜索界面（像素级对齐 `compare_ios_search.png`） */
  @Builder
  private threeColumnSearchView() {
    Row({ space: 16 }) {
      // 左栏（22%）：搜索历史
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          this.darkBtn('搜索历史', () => {})
          this.darkBtn('清空', () => {
            SearchSpec.clearHistory();
            this.history = [];
          })
        }
        .width('100%')

        Scroll() {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
            ForEach(this.history, (item: string) => {
              this.tagChip(item, () => this.startSearch(item))
            }, (item: string): string => `h_${item}`)
          }
          .width('100%')
        }
        .layoutWeight(1)
        .align(Alignment.TopStart)
        .scrollBar(BarState.Off)
      }
      .width('22%')
      .height('100%')

      // 中栏（31%）：指定搜索源 + 输入框 + 操作按钮 + 6×6 全键盘
      Column({ space: 8 }) {
        Button(this.sourceButtonLabel())
          .width('100%')
          .height(38)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .backgroundColor('#1C1D22')
          .borderRadius(6)
          .focusable(true)
          .onClick((): void => {
            this.pickerVisible = true;
          })

        TextInput({ placeholder: '请输入要搜索的内容', text: this.keyword })
          .width('100%')
          .height(40)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .placeholderColor('#7A808E')
          .backgroundColor('#0A0B0E')
          .border({ width: 1, color: '#99FFFFFF' })
          .borderRadius(6)
          .padding({ left: 12, right: 12 })
          .onChange((val: string): void => {
            this.keyword = val;
            this.scheduleSuggest(val);
          })
          .onSubmit((): void => this.startSearch(this.keyword))

        Row({ space: 8 }) {
          this.darkBtn('搜索', () => this.startSearch(this.keyword))
          this.darkBtn('清空', () => {
            this.keyword = '';
            this.suggestions = [];
          })
        }
        .width('100%')

        Row({ space: 8 }) {
          this.darkBtn('远程搜索', () => {
            try {
              promptAction.showToast({ message: '请在局域网浏览器访问推送地址发送关键词' });
            } catch (_e) {
            }
          })
          this.darkBtn('删除', () => this.backspaceKey())
        }
        .width('100%')

        // 6×6 屏幕字母数字键盘（A-Z, 1-9, 0）
        Grid() {
          ForEach(KEYBOARD_KEYS, (key: string) => {
            GridItem() {
              Button(key)
                .width('100%')
                .height(40)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
                .backgroundColor('#1C1D22')
                .borderRadius(6)
                .padding(0)
                .focusable(true)
                .onClick((): void => this.appendKey(key))
            }
          }, (key: string): string => `k_${key}`)
        }
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
        .columnsGap(6)
        .rowsGap(6)
        .width('100%')
        .layoutWeight(1)
      }
      .width('31%')
      .height('100%')

      // 右栏（47%）：热门搜索（电视榜 / 电影榜）或实时搜索联想 + 右上角 ✕
      Column({ space: 10 }) {
        Row() {
          Blank().width(32)
          Text(this.suggestions.length > 0 ? '搜索联想' : '热门搜索')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
          Button('✕')
            .width(34)
            .height(34)
            .fontSize(18)
            .fontColor('#B8C0D0')
            .backgroundColor(Color.Transparent)
            .padding(0)
            .onClick((): void => {
              RouterModule.pop();
            })
        }
        .width('100%')
        .height(36)

        Scroll() {
          Column({ space: 10 }) {
            if (this.suggestions.length > 0) {
              Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                ForEach(this.suggestions, (s: string) => {
                  this.tagChip(s, () => this.startSearch(s))
                }, (s: string): string => `sug_${s}`)
              }
              .width('100%')
            } else {
              if (this.tvHotList.length > 0) {
                Text('电视榜')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#A8D830')
                  .width('100%')
                Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                  ForEach(this.tvHotList, (name: string) => {
                    this.tagChip(name, () => this.startSearch(name))
                  }, (name: string): string => `tv_${name}`)
                }
                .width('100%')
              }

              if (this.movieHotList.length > 0) {
                Text('电影榜')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#A8D830')
                  .width('100%')
                  .margin({ top: 4 })
                Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                  ForEach(this.movieHotList, (name: string) => {
                    this.tagChip(name, () => this.startSearch(name))
                  }, (name: string): string => `mv_${name}`)
                }
                .width('100%')
              }
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .align(Alignment.TopStart)
        .scrollBar(BarState.Off)
      }
      .layoutWeight(1)
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 14, bottom: 14 })
  }

  /** 聚合搜索结果视图（对应 iOS `FastSearchViewController`） */
  @Builder
  private searchResultsView() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Button('‹ 返回搜索')
          .height(34)
          .fontSize(13)
          .fontColor('#FFFFFF')
          .backgroundColor('#24FFFFFF')
          .borderRadius(17)
          .padding({ left: 14, right: 14 })
          .onClick((): void => {
            this.cancelHandle();
            this.loading = false;
            this.showingResults = false;
          })

        Text(`“${this.activeKeyword}” 共 ${this.filteredResults().length} 条结果`)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .layoutWeight(1)

        if (this.loading) {
          Row({ space: 6 }) {
            LoadingProgress().width(18).height(18).color('#1890FF')
            Text(`并发搜索中 (${Prefs.getInt(HawkConfig.SEARCH_CONCURRENCY, 16)})…`)
              .fontSize(12)
              .fontColor('#91CAFF')
          }
        }

        Button(this.viewMode === 0 ? '缩略图' : '文字列表')
          .height(34)
          .fontSize(12)
          .fontColor('#FFFFFF')
          .backgroundColor('#24FFFFFF')
          .borderRadius(17)
          .padding({ left: 12, right: 12 })
          .onClick((): void => {
            this.viewMode = this.viewMode === 0 ? 1 : 0;
            Prefs.setInt(HawkConfig.SEARCH_VIEW, this.viewMode);
          })
      }
      .width('100%')

      Row({ space: 14 }) {
        // 左侧来源筛选栏
        List({ space: 6 }) {
          ListItem() {
            Text(`全部 (${this.results.length})`)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .backgroundColor(this.filterSourceKey.length === 0 ? '#1890FF' : '#1C1D22')
              .borderRadius(6)
              .onClick((): void => {
                this.filterSourceKey = '';
              })
          }
          ForEach(this.resultSourceKeys(), (key: string) => {
            ListItem() {
              Text(this.sourceLabel(key))
                .fontSize(13)
                .fontColor('#FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .backgroundColor(this.filterSourceKey === key ? '#1890FF' : '#1C1D22')
                .borderRadius(6)
                .onClick((): void => {
                  this.filterSourceKey = key;
                })
            }
          }, (key: string): string => `src_${key}`)
        }
        .width('20%')
        .constraintSize({ minWidth: 150, maxWidth: 220 })
        .height('100%')
        .scrollBar(BarState.Off)

        // 右侧结果网格/列表
        Column() {
          if (this.filteredResults().length > 0) {
            if (this.viewMode === 0) {
              Grid() {
                ForEach(this.filteredResults(), (video: MovieVideo, idx: number) => {
                  GridItem() {
                    PosterCard({
                      imageUrl: video.pic,
                      title: video.name,
                      note: video.note,
                      badge: this.sourceLabel(video.sourceKey),
                      onActivate: (): void => RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video))
                    })
                  }
                }, (video: MovieVideo, idx: number): string => `${idx}::${video.sourceKey}::${video.id}`)
              }
              .columnsTemplate('1fr 1fr 1fr 1fr')
              .columnsGap(12)
              .rowsGap(14)
              .width('100%')
              .height('100%')
            } else {
              List({ space: 8 }) {
                ForEach(this.filteredResults(), (video: MovieVideo, idx: number) => {
                  ListItem() {
                    Row({ space: 12 }) {
                      Text(video.name)
                        .fontSize(14)
                        .fontColor('#FFFFFF')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      if (video.note.length > 0) {
                        Text(video.note).fontSize(12).fontColor('#91CAFF').maxLines(1)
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
                    .backgroundColor('#1C1D22')
                    .borderRadius(6)
                    .onClick((): void => RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video)))
                  }
                }, (video: MovieVideo, idx: number): string => `rl_${idx}::${video.sourceKey}::${video.id}`)
              }
              .width('100%')
              .height('100%')
            }
          } else if (!this.loading) {
            EmptyState({ title: '未找到结果', detail: `没有找到“${this.activeKeyword}”的相关片源` })
          }
        }
        .layoutWeight(1)
        .height('100%')
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .padding(20)
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperBackground()

        if (this.showingResults) {
          this.searchResultsView()
        } else {
          this.threeColumnSearchView()
        }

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
      .backgroundColor('#000000')
    }
    .hideTitleBar(true)
    .backgroundColor('#000000')
  }
}

@Builder
export function searchPage(param: Object) {
  SearchPage({ initialKeyword: SearchRouteParam.from(param).keyword })
}
