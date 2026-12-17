import { SourceNameCache } from '../services/ApiConfig';
import { DataStore, VodCollect } from '../services/DataStore';
import { MovieVideo } from '../services/Models';
import { DetailRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { EmptyState } from '../components/EmptyState';
import { PosterCard } from '../components/PosterCard';

@Component
struct CollectGridCard {
  @Prop item: VodCollect = new VodCollect();
  onOpen: () => void = (): void => {};
  onRemove: () => void = (): void => {};

  private sourceName(): string {
    const cached: string | null = SourceNameCache.get(this.item.sourceKey);
    return cached === null || cached.length === 0 ? this.item.sourceKey : cached;
  }

  @Builder
  private itemMenu() {
    Column({ space: 4 }) {
      Text(this.item.vodName)
        .fontSize(13)
        .fontColor(AppTheme.TEXT_MUTED)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Button('删除收藏')
        .width('100%')
        .fontColor(AppTheme.DANGER)
        .backgroundColor(AppTheme.SURFACE_RAISED)
        .onClick((): void => this.onRemove())
    }
    .width(220)
    .padding(12)
    .backgroundColor(AppTheme.SURFACE)
    .borderRadius(9)
  }

  build() {
    Column() {
      PosterCard({ imageUrl: this.item.vodPic, title: this.item.vodName,
        badge: this.sourceName(), onActivate: (): void => this.onOpen() })
    }
    .width('100%')
    .bindContextMenu(this.itemMenu, ResponseType.LongPress)
  }
}

/** 收藏页：四列起步，宽屏增加列数；长按卡片可持久化移除。 */
@Component
struct CollectPage {
  @State private collects: VodCollect[] = [];
  @State private contentWidth: number = 0;

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    this.collects = DataStore.allCollects();
  }

  private videoOf(item: VodCollect): MovieVideo {
    return new MovieVideo(item.vodId, item.vodName, item.vodPic, item.sourceKey);
  }

  private open(item: VodCollect): void {
    RouterModule.push(RouteName.DETAIL, new DetailRouteParam(this.videoOf(item)));
  }

  private remove(item: VodCollect): void {
    DataStore.removeCollect(item.vodId, item.sourceKey);
    this.reload();
  }

  private columnsTemplate(): string {
    if (this.contentWidth >= 1500) {
      return '1fr 1fr 1fr 1fr 1fr 1fr';
    }
    if (this.contentWidth >= 1100) {
      return '1fr 1fr 1fr 1fr 1fr';
    }
    return '1fr 1fr 1fr 1fr';
  }

  build() {
    NavDestination() {
      Column({ space: 14 }) {
        Row({ space: 14 }) {
          Button('返回')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              RouterModule.pop();
            })
          Column({ space: 3 }) {
            Text('我的收藏')
              .fontSize(25)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
            Text(`${this.collects.length} 部内容 · 长按卡片可移除`)
              .fontSize(12)
              .fontColor(AppTheme.TEXT_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')

        if (this.collects.length > 0) {
          Grid() {
            ForEach(this.collects, (item: VodCollect) => {
              GridItem() {
                CollectGridCard({
                  item: item,
                  onOpen: (): void => this.open(item),
                  onRemove: (): void => this.remove(item)
                })
              }
            }, (item: VodCollect): string => item.bizKey)
          }
          .columnsTemplate(this.columnsTemplate())
          .columnsGap(14)
          .rowsGap(16)
          .layoutWeight(1)
          .width('100%')
          .onAreaChange((_oldArea: Area, newArea: Area): void => {
            const width: number = Number(newArea.width);
            if (width > 0 && Math.abs(width - this.contentWidth) > 0.5) {
              this.contentWidth = width;
            }
          })
        } else {
          EmptyState({ title: '暂无收藏', detail: '在详情页选择“加入收藏”，内容会显示在这里' })
            .layoutWeight(1)
        }
      }
      .width('100%')
      .height('100%')
      .padding(AppTheme.PAGE_PADDING)
      .backgroundColor(AppTheme.BG)
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Builder
export function collectPage(_param: Object) {
  CollectPage()
}
