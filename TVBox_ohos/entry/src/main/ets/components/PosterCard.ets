import { image } from '@kit.ImageKit';
import { ImageLoader } from '../services/ImageLoader';
import { AppTheme } from '../common/Theme';

/**
 * 影视仓 2.0 海报卡片，完全对齐 iOS 2.0 `VodCardCell.swift`：
 * - 整卡 8vp 圆角，封面全铺 `ImageFit.Cover`；
 * - 底部固定半透明黑条（`rgba(0,0,0,0.68)`）居中显示单行白字片名；
 * - 片名条上方左侧悬浮半透明黑底胶囊显示备注/评分（note）；
 * - 左上角深黑/天蓝圆角角标显示来源或「豆瓣热播」（badge）。
 */
@Component
export struct PosterCard {
  @Prop @Watch('onImageUrlChanged') imageUrl: string = '';
  @Prop title: string = '';
  @Prop note: string = '';
  @Prop badge: string = '';
  @Prop badgeHighlight: boolean = false;
  @Prop imageMaxSide: number = 480;
  onActivate: () => void = (): void => {};

  @State private pixelMap: image.PixelMap | null = null;
  private active: boolean = false;
  private imageEpoch: number = 0;

  aboutToAppear(): void {
    this.active = true;
    this.beginImageLoad();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.imageEpoch = this.imageEpoch + 1;
  }

  onImageUrlChanged(): void {
    this.beginImageLoad();
  }

  private beginImageLoad(): void {
    const raw: string = this.imageUrl.trim();
    const epoch: number = this.imageEpoch + 1;
    this.imageEpoch = epoch;
    this.pixelMap = raw.length === 0 ? null : ImageLoader.cached(raw, this.imageMaxSide);
    if (raw.length === 0 || this.pixelMap !== null) {
      return;
    }
    ImageLoader.load(raw, this.imageMaxSide).then((pm: image.PixelMap | null): void => {
      if (!this.active || epoch !== this.imageEpoch || raw !== this.imageUrl.trim()) {
        return;
      }
      this.pixelMap = pm;
    }).catch((_err: Object): void => {
      // ImageLoader 已记录失败；卡片保留占位图。
    });
  }

  build() {
    Stack({ alignContent: Alignment.BottomStart }) {
      // 1. 封面底图 / 占位图
      if (this.pixelMap !== null) {
        Image(this.pixelMap as image.PixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else {
        Column({ space: 6 }) {
          Text('TV')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor('#4D5566')
          Text(this.title.length > 0 ? this.title : '暂无封面')
            .fontSize(11)
            .fontColor(AppTheme.TEXT_MUTED)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textAlign(TextAlign.Center)
            .padding({ left: 8, right: 8 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(AppTheme.SURFACE)
      }

      // 2. 左上角来源/热播角标
      if (this.badge.length > 0) {
        Text(this.badge)
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '80%' })
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          .backgroundColor(this.badgeHighlight ? '#CC1890FF' : '#B3000000')
          .borderRadius({ topLeft: 0, topRight: 0, bottomLeft: 0, bottomRight: 6 })
          .align(Alignment.TopStart)
          .position({ x: 0, y: 0 })
      }

      // 3. 底部：上方左侧评分/备注胶囊 + 底部半透明黑条片名
      Column({ space: 4 }) {
        if (this.note.length > 0) {
          Row() {
            Text(this.note)
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor('#F5F7FA')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor('#B8000000')
              .borderRadius(4)
          }
          .width('100%')
          .padding({ left: 6, right: 6 })
          .justifyContent(FlexAlign.Start)
        }

        Text(this.title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ left: 6, right: 6, top: 6, bottom: 6 })
          .backgroundColor('#AD000000')
      }
      .width('100%')
    }
    .width('100%')
    .aspectRatio(0.68)
    .borderRadius(AppTheme.CARD_RADIUS)
    .clip(true)
    .backgroundColor(AppTheme.SURFACE)
    .border({ width: 0.5, color: '#26FFFFFF' })
    .focusable(true)
    .onClick((): void => this.onActivate())
  }
}
