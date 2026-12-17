import { AppTheme } from '../common/Theme';

/** 空态与失败态共用视图；失败态可同时显示“重试 / 取消”。 */
@Component
export struct EmptyState {
  @Prop title: string = '暂无数据';
  @Prop detail: string = '';
  @Prop showAction: boolean = false;
  @Prop actionText: string = '重试';
  @Prop showSecondary: boolean = false;
  @Prop secondaryText: string = '取消';
  onAction: () => void = (): void => {};
  onSecondary: () => void = (): void => {};

  build() {
    Column({ space: 12 }) {
      Text(this.title)
        .fontSize(21)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT)
        .textAlign(TextAlign.Center)
      if (this.detail.length > 0) {
        Text(this.detail)
          .fontSize(14)
          .fontColor(AppTheme.TEXT_MUTED)
          .textAlign(TextAlign.Center)
          .maxLines(4)
      }
      if (this.showAction) {
        Row({ space: 12 }) {
          Button(this.actionText)
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.onAction())
          if (this.showSecondary) {
            Button(this.secondaryText)
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onClick((): void => this.onSecondary())
          }
        }
        .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(24)
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
  }
}
