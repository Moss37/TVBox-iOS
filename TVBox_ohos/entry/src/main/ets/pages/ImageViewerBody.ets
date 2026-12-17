import { image } from '@kit.ImageKit';
import { MovieVideo, SourceBean } from '../services/Models';
import { SourceService } from '../services/SourceService';
import { describeError, HttpOptions, NetworkManager } from '../services/Http';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { LoadingOverlay } from '../components/LoadingOverlay';

/**
 * 图片浏览器正文，对齐 iOS `ImageBrowserViewController` + `ImagePageCell`
 * （`TVBox/ViewControllers/FileViewerControllers.swift:1477-1695`）。
 *
 * 与 iOS 的两处实现差异，都在接受范围内：
 *   - iOS 用 `isPagingEnabled` 的横向 collectionView（懒加载 + 复用），这里用 `Swiper`。
 *     Swiper 会一次性建出全部子页，所以**子页只在成为当前页时才真正下载图片**
 *     （`active` 属性 + @Watch），否则打开一个几百张图的目录会立刻发起几百个请求。
 *   - iOS 靠 UIScrollView 的 zoom 负责缩放与平移；ArkUI 没有等价物，用 PinchGesture 手写缩放。
 *     **平移只在放大后可用**（未放大时不能挂 Pan，否则会抢掉 Swiper 的翻页手势）。
 *
 * 未上机验证（本工作区无签名配置）：多指缩放与 Swiper 的手势竞争需要 H3-2 上机确认。
 */

/** 缩放上限，对齐 iOS `maximumZoomScale = 4`。 */
const MAX_SCALE: number = 4;
/** 双击缩放档，对齐 iOS 的 2.5。 */
const DOUBLE_TAP_SCALE: number = 2.5;

@Component
struct ImagePageView {
  /** 只有当前页为 true：Swiper 会预建全部子页，绝不能一上来就全部下载。 */
  @Prop @Watch('onActiveChanged') active: boolean = false;
  @Prop source: SourceBean = new SourceBean();
  @Prop video: MovieVideo = new MovieVideo();

  /** 通知父级当前页是否处于放大态，父级据此决定要不要禁掉 Swiper 的翻页手势。 */
  onZoomChanged: (zoomed: boolean) => void = (_zoomed: boolean): void => {};

  @State private pixelMap: image.PixelMap | null = null;
  @State private loading: boolean = false;
  @State private errorMessage: string = '';
  @State private zoomScale: number = 1;
  @State private translateX: number = 0;
  @State private translateY: number = 0;

  private onStage: boolean = false;
  private loadedOnce: boolean = false;
  private loadEpoch: number = 0;
  private pinchBaseScale: number = 1;
  private panBaseX: number = 0;
  private panBaseY: number = 0;

  aboutToAppear(): void {
    this.onStage = true;
    if (this.active) {
      this.beginLoad();
    }
  }

  aboutToDisappear(): void {
    this.onStage = false;
    this.loadEpoch = this.loadEpoch + 1;
  }

  onActiveChanged(): void {
    if (this.active) {
      this.beginLoad();
      return;
    }
    // 对齐 iOS `prepareForReuse`：翻走时复位缩放，回来是干净的 1x。
    this.resetZoom();
  }

  private resetZoom(): void {
    this.zoomScale = 1;
    this.translateX = 0;
    this.translateY = 0;
    this.onZoomChanged(false);
  }

  private beginLoad(): void {
    if (this.loadedOnce || this.loading) {
      return;
    }
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.loading = true;
    this.errorMessage = '';
    this.fetchImage(epoch);
  }

  /**
   * 取原图。iOS 是 `resolveFileURL` → `NetworkManager.getData` → `UIImage(data:)`，这里逐句对应，
   * 但**不能走 `ImageLoader`**：它只返回按 `maxSide` 降采样过的 PixelMap，没有「原图字节」接口，
   * 看图页要的就是原始分辨率（靠手势放大才有意义）。
   */
  private async fetchImage(epoch: number): Promise<void> {
    try {
      const resolved = await SourceService.resolveFileURL(this.source, this.video);
      const options: HttpOptions = { headers: resolved.headers };
      const buffer: ArrayBuffer = await NetworkManager.getData(resolved.url, options);
      const source: image.ImageSource = image.createImageSource(buffer);
      try {
        const pixelMap: image.PixelMap = await source.createPixelMap();
        if (!this.onStage || epoch !== this.loadEpoch) {
          return;
        }
        this.pixelMap = pixelMap;
        this.loadedOnce = true;
        this.loading = false;
      } finally {
        source.release();
      }
    } catch (error) {
      if (!this.onStage || epoch !== this.loadEpoch) {
        return;
      }
      this.loading = false;
      const message: string = describeError(error as Object);
      this.errorMessage = message.length > 0 ? `加载失败：${message}` : '加载失败：无法解码图片';
    }
  }

  private toggleZoom(): void {
    if (this.zoomScale > 1) {
      this.resetZoom();
      return;
    }
    this.zoomScale = DOUBLE_TAP_SCALE;
    this.onZoomChanged(true);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.pixelMap !== null) {
        Image(this.pixelMap as image.PixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .scale({ x: this.zoomScale, y: this.zoomScale })
          .translate({ x: this.translateX, y: this.translateY })
      }

      if (this.loading) {
        LoadingProgress()
          .width(42)
          .height(42)
          .color(AppTheme.WARM)
      } else if (this.errorMessage.length > 0) {
        Text(this.errorMessage)
          .fontSize(14)
          .fontColor(AppTheme.TEXT_MUTED)
          .textAlign(TextAlign.Center)
          .padding(24)
      }

      // 常驻手势层：两指缩放 + 双击缩放。刻意只吃多指/双击，单指拖动留给 Swiper 翻页。
      Column()
        .width('100%')
        .height('100%')
        .gesture(
          GestureGroup(GestureMode.Parallel,
            PinchGesture({ fingers: 2 })
              .onActionStart((): void => {
                this.pinchBaseScale = this.zoomScale;
              })
              .onActionUpdate((event: GestureEvent): void => {
                const next: number = this.pinchBaseScale * event.scale;
                this.zoomScale = Math.min(MAX_SCALE, Math.max(1, next));
              })
              .onActionEnd((): void => {
                if (this.zoomScale <= 1) {
                  this.resetZoom();
                  return;
                }
                this.onZoomChanged(true);
              }),
            TapGesture({ count: 2 })
              .onAction((): void => this.toggleZoom())
          )
        )

      // 放大后才存在的平移层：未放大时它不存在，所以不会抢 Swiper 的单指翻页手势。
      if (this.zoomScale > 1) {
        Column()
          .width('100%')
          .height('100%')
          .gesture(
            PanGesture({ fingers: 1, direction: PanDirection.All })
              .onActionStart((): void => {
                this.panBaseX = this.translateX;
                this.panBaseY = this.translateY;
              })
              .onActionUpdate((event: GestureEvent): void => {
                this.translateX = this.panBaseX + event.offsetX;
                this.translateY = this.panBaseY + event.offsetY;
              })
          )
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}

/**
 * 图片浏览器：黑底、横向翻页、底部居中的「序号 / 总数  文件名」，顶部标题跟随当前文件。
 * 与 iOS 一致地**用取整后的当前页**驱动标题，而不是用滑动中的可见项（否则标题会错位）。
 * 头部由本页自己渲染：各查看器的底色不同（图片黑底、阅读器白底），不适合由外层统一画。
 */
@Component
export struct ImageViewerBody {
  @Prop source: SourceBean = new SourceBean();
  @Prop playlist: MovieVideo[] = [];
  @Prop initialIndex: number = 0;

  @State private currentIndex: number = 0;
  @State private zoomed: boolean = false;

  aboutToAppear(): void {
    this.currentIndex = Math.max(0, Math.min(this.initialIndex, Math.max(0, this.playlist.length - 1)));
  }

  private currentName(): string {
    if (this.currentIndex < 0 || this.currentIndex >= this.playlist.length) {
      return '';
    }
    return this.playlist[this.currentIndex].name;
  }

  private caption(): string {
    return `${this.currentIndex + 1} / ${this.playlist.length}  ${this.currentName()}`;
  }

  @Builder
  private header() {
    Row({ space: 14 }) {
      Button('返回')
        .fontColor(AppTheme.TEXT)
        .backgroundColor(AppTheme.SURFACE_RAISED)
        .onClick((): void => {
          RouterModule.pop();
        })
      Text(this.currentName())
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(AppTheme.HEADER_HEIGHT)
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
  }

  build() {
    Column() {
      this.header()

      Swiper() {
        ForEach(this.playlist, (video: MovieVideo, index: number) => {
          ImagePageView({
            active: index === this.currentIndex,
            source: this.source,
            video: video,
            onZoomChanged: (zoomed: boolean): void => {
              this.zoomed = zoomed;
            }
          })
        }, (video: MovieVideo, index: number): string => `${index}::${video.name}`)
      }
      .index(this.currentIndex)
      .loop(false)
      .indicator(false)
      // 放大后禁掉翻页：否则平移图片会同时翻页（对齐 iOS 上「放大后 UIScrollView 吃掉手势」的行为）。
      .disableSwipe(this.zoomed)
      .width('100%')
      .layoutWeight(1)
      .onChange((index: number): void => {
        if (index === this.currentIndex) {
          return;
        }
        this.currentIndex = index;
        this.zoomed = false;
      })

      Text(this.caption())
        .fontSize(13)
        .fontColor(AppTheme.TEXT_MUTED)
        .maxLines(1)
        .textAlign(TextAlign.Center)
        .width('100%')
        .padding({ top: 10, bottom: 10 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}
