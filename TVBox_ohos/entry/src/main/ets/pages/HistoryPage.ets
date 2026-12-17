import { SourceNameCache } from '../services/ApiConfig';
import { DataStore, VodRecord } from '../services/DataStore';
import { MovieVideo } from '../services/Models';
import { DetailRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { EmptyState } from '../components/EmptyState';
import { PosterCard } from '../components/PosterCard';

@Component
struct HistoryGridCard {
  @Prop item: VodRecord = new VodRecord();
  onOpen: () => void = (): void => {};
  onRemove: () => void = (): void => {};

  private sourceName(): string {
    const cached: string | null = SourceNameCache.get(this.item.sourceKey);
    return cached === null || cached.length === 0 ? this.item.sourceKey : cached;
  }

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private timeText(): string {
    if (this.item.updateTime <= 0) {
      return '观看时间未知';
    }
    const value: Date = new Date(this.item.updateTime);
    return `${value.getFullYear()}-${this.two(value.getMonth() + 1)}-${this.two(value.getDate())} ` +
      `${this.two(value.getHours())}:${this.two(value.getMinutes())}`;
  }

  @Builder
  private itemMenu() {
    Column({ space: 7 }) {
      Text(this.item.vodName).fontSize(14).fontColor(AppTheme.TEXT).maxLines(1).width('100%')
      Text(this.timeText()).fontSize(12).fontColor(AppTheme.TEXT_MUTED).width('100%')
      Button('删除该条').width('100%').fontColor(AppTheme.DANGER)
        .backgroundColor(AppTheme.SURFACE_RAISED).onClick((): void => this.onRemove())
    }
    .width(230).padding(12).backgroundColor(AppTheme.SURFACE).borderRadius(9)
  }

  build() {
    Column() {
      PosterCard({ imageUrl: this.item.vodPic, title: this.item.vodName, note: this.item.playNote,
        badge: this.sourceName(), onActivate: (): void => this.onOpen() })
    }
    .width('100%')
    .bindContextMenu(this.itemMenu, ResponseType.LongPress)
  }
}

/** 播放历史：固定五列海报；卡片显示进度，长按查看时间或删除。 */
@Component
struct HistoryPage {
  @State private records: VodRecord[] = [];
  @State private clearConfirmVisible: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    this.records = DataStore.allRecords();
  }

  private videoOf(item: VodRecord): MovieVideo {
    const video: MovieVideo = new MovieVideo(item.vodId, item.vodName, item.vodPic, item.sourceKey);
    video.note = item.playNote;
    return video;
  }

  private open(item: VodRecord): void {
    RouterModule.push(RouteName.DETAIL, new DetailRouteParam(this.videoOf(item)));
  }

  private remove(item: VodRecord): void {
    DataStore.removeRecord(item.vodId, item.sourceKey);
    this.reload();
  }

  private clearAll(): void {
    DataStore.clearHistory();
    this.clearConfirmVisible = false;
    this.reload();
  }

  @Builder
  private clearConfirmation() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        Text('清空播放历史？')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
        Text('所有观看记录与续播进度都会被删除。')
          .fontSize(13)
          .fontColor(AppTheme.TEXT_MUTED)
        Row({ space: 10 }) {
          Button('取消')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              this.clearConfirmVisible = false;
            })
          Button('清空')
            .fontColor('#FFFFFF')
            .backgroundColor(AppTheme.DANGER)
            .onClick((): void => this.clearAll())
        }
      }
      .padding(24)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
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
            Text('播放历史')
              .fontSize(25)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
              .layoutWeight(1)
            if (this.records.length > 0) {
              Button('清空')
                .fontColor(AppTheme.DANGER)
                .backgroundColor(AppTheme.SURFACE_RAISED)
                .onClick((): void => {
                  this.clearConfirmVisible = true;
                })
            }
          }
          .width('100%')
          if (this.records.length > 0) {
            Grid() {
              ForEach(this.records, (item: VodRecord) => {
                GridItem() {
                  HistoryGridCard({
                    item: item,
                    onOpen: (): void => this.open(item),
                    onRemove: (): void => this.remove(item)
                  })
                }
              }, (item: VodRecord): string => item.bizKey)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
            .columnsGap(14)
            .rowsGap(16)
            .layoutWeight(1)
            .width('100%')
          } else {
            EmptyState({ title: '暂无播放历史', detail: '开始播放后，观看进度会保存在这里' })
              .layoutWeight(1)
          }
        }
        .width('100%').height('100%').padding(AppTheme.PAGE_PADDING).backgroundColor(AppTheme.BG)
        if (this.clearConfirmVisible) {
          this.clearConfirmation()
        }
      }
      .width('100%').height('100%')
    }
    .hideTitleBar(true).backgroundColor(AppTheme.BG)
  }
}

@Builder
export function historyPage(_param: Object) {
  HistoryPage()
}
