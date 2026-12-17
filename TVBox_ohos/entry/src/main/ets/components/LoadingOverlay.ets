import { AppTheme } from '../common/Theme';

/** 全屏阻塞态。仅表示当前页面动作，不创建新的 Navigation。 */
@Component
export struct LoadingOverlay {
  @Prop message: string = '正在加载…';

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        LoadingProgress()
          .width(42)
          .height(42)
          .color(AppTheme.ACCENT)
        Text(this.message)
          .fontSize(15)
          .fontColor(AppTheme.TEXT)
      }
      .padding({ left: 30, right: 30, top: 24, bottom: 24 })
      .backgroundColor(AppTheme.SURFACE_RAISED)
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
  }
}
