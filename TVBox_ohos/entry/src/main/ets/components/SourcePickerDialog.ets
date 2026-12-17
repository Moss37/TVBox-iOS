import { SourceBean } from '../services/Models';

/**
 * 居中白色圆角首页源选择弹窗，对齐 iOS 2.0 源选择弹窗：
 * - 居中白色卡片，当前选中源高亮蓝色并带 `✓`；
 * - 弹出时自动居中滚动定位到当前选中源。
 */
@Component
export struct SourcePickerDialog {
  @Prop sources: SourceBean[] = [];
  @Prop currentKey: string = '';
  onSelect: (source: SourceBean) => void = (_source: SourceBean): void => {};
  onDismiss: () => void = (): void => {};

  private scroller: ListScroller = new ListScroller();

  aboutToAppear(): void {
    const idx: number = this.sources.findIndex((s: SourceBean): boolean => s.key === this.currentKey);
    if (idx >= 0) {
      setTimeout((): void => {
        try {
          this.scroller.scrollToIndex(idx, false, ScrollAlign.CENTER);
        } catch (_err) {
          // ignore
        }
      }, 40);
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick((): void => this.onDismiss())

      Column({ space: 0 }) {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('选择首页数据源')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#1A1D24')
            Text(`共 ${this.sources.length} 个可用站点`)
              .fontSize(12)
              .fontColor('#6E7585')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Button('关闭')
            .height(32)
            .fontSize(12)
            .fontColor('#555B68')
            .backgroundColor('#F0F2F5')
            .borderRadius(16)
            .padding({ left: 14, right: 14 })
            .onClick((): void => this.onDismiss())
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 16, bottom: 14 })

        Divider().color('#EAECEF').strokeWidth(1)

        List({ space: 6, scroller: this.scroller }) {
          ForEach(this.sources, (source: SourceBean, index: number) => {
            ListItem() {
              Row({ space: 10 }) {
                Text(`${index + 1}.`)
                  .fontSize(12)
                  .fontColor(source.key === this.currentKey ? '#1890FF' : '#9AA0AE')
                  .width(28)

                Text(source.name)
                  .fontSize(14)
                  .fontWeight(source.key === this.currentKey ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(source.key === this.currentKey ? '#1890FF' : '#1F2329')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)

                Text(source.typeDesc)
                  .fontSize(11)
                  .fontColor(source.key === this.currentKey ? '#1890FF' : '#8A909E')
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor(source.key === this.currentKey ? '#D6ECFF' : '#ECEEF2')
                  .borderRadius(4)

                if (source.key === this.currentKey) {
                  Text('✓')
                    .fontSize(15)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#1890FF')
                }
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 11, bottom: 11 })
              .borderRadius(10)
              .backgroundColor(source.key === this.currentKey ? '#EDF6FF' : '#F7F8FA')
              .border({
                width: source.key === this.currentKey ? 1 : 0,
                color: '#91CAFF'
              })
              .focusable(true)
              .onClick((): void => this.onSelect(source))
            }
          }, (source: SourceBean): string => source.key)
        }
        .width('100%')
        .constraintSize({ maxHeight: 350 })
        .padding({ left: 16, right: 16, top: 12, bottom: 16 })
        .scrollBar(BarState.Auto)
      }
      .width('56%')
      .constraintSize({ minWidth: 340, maxWidth: 560 })
      .backgroundColor('#FFFFFF')
      .borderRadius(16)
      .clip(true)
      .shadow({ radius: 28, color: '#55000000', offsetX: 0, offsetY: 10 })
    }
    .width('100%')
    .height('100%')
  }
}
