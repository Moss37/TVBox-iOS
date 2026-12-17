import { image } from '@kit.ImageKit';
import { ImageLoader } from '../services/ImageLoader';
import { AppTheme } from '../common/Theme';

/**
 * 五列海报卡。只接收基础字段，后续收藏、历史和搜索页可直接复用。
 * 图片必须走 ImageLoader，TVBox URL 后缀里的 Referer/UA 才会成为请求头。
 */
@Component
export struct PosterCard {
  @Prop @Watch('onImageUrlChanged') imageUrl: string = '';
  @Prop title: string = '';
  @Prop note: string = '';
  @Prop badge: string = '';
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
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.pixelMap !== null) {
        Image(this.pixelMap as image.PixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else {
        Column({ space: 8 }) {
          Text('TV')
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.LINE)
          Text('暂无封面')
            .fontSize(11)
            .fontColor(AppTheme.TEXT_MUTED)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(AppTheme.SURFACE_RAISED)
      }

      if (this.badge.length > 0) {
        Text(this.badge)
          .fontSize(10)
          .fontColor(AppTheme.ACCENT_DARK)
          .maxLines(1)
          .padding({ left: 7, right: 7, top: 4, bottom: 4 })
          .backgroundColor(AppTheme.ACCENT)
          .borderRadius({ topLeft: 0, topRight: 0, bottomLeft: 0, bottomRight: 7 })
          .align(Alignment.TopStart)
      }

      Column({ space: 4 }) {
        if (this.note.length > 0) {
          Text(this.note)
            .fontSize(11)
            .fontColor(AppTheme.ACCENT)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .textAlign(TextAlign.End)
        }
        Text(this.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 18, bottom: 10 })
      .linearGradient({
        angle: 180,
        colors: [['#0010101B', 0.0], ['#F010101B', 1.0]]
      })
    }
    .width('100%')
    .aspectRatio(0.62)
    .borderRadius(AppTheme.CARD_RADIUS)
    .clip(true)
    .backgroundColor(AppTheme.SURFACE_RAISED)
    .focusable(true)
    .onClick((): void => this.onActivate())
  }
}
