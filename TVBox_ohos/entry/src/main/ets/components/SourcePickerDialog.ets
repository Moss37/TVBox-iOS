import { SourceBean } from '../services/Models';
import { AppTheme } from '../common/Theme';

/** 首页源选择浮层。传快照数组，选择后由父页面真正切源。 */
@Component
export struct SourcePickerDialog {
  @Prop sources: SourceBean[] = [];
  @Prop currentKey: string = '';
  onSelect: (source: SourceBean) => void = (_source: SourceBean): void => {};
  onDismiss: () => void = (): void => {};

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        Row() {
          Column({ space: 3 }) {
            Text('选择首页源')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
            Text(`${this.sources.length} 个可用来源`)
              .fontSize(12)
              .fontColor(AppTheme.TEXT_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('关闭')
            .fontColor(AppTheme.TEXT_MUTED)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => this.onDismiss())
        }
        .width('100%')

        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.sources, (source: SourceBean) => {
              Row({ space: 12 }) {
                Text(source.name)
                  .fontSize(15)
                  .fontColor(source.key === this.currentKey ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(source.typeDesc)
                  .fontSize(11)
                  .fontColor(source.key === this.currentKey ? AppTheme.ACCENT_DARK : AppTheme.TEXT_MUTED)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 13, bottom: 13 })
              .borderRadius(8)
              .backgroundColor(source.key === this.currentKey ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
              .focusable(true)
              .onClick((): void => this.onSelect(source))
            }, (source: SourceBean): string => source.key)
          }
          .width('100%')
        }
        .height(390)
      }
      .width('58%')
      .padding(20)
      .backgroundColor(AppTheme.SURFACE)
      .border({ width: 1, color: AppTheme.LINE })
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
  }
}
