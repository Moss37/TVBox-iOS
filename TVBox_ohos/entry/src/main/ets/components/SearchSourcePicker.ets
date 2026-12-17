import { SourceBean } from '../services/Models';
import { AppTheme } from '../common/Theme';

/** 搜索来源多选浮层：顶部全选/全不选，正文多列铺开。 */
@Component
export struct SearchSourcePicker {
  @Prop sources: SourceBean[] = [];
  @Prop selectedKeys: string[] = [];
  onChange: (keys: string[]) => void = (_keys: string[]): void => {};
  onDismiss: () => void = (): void => {};

  private isSelected(key: string): boolean {
    return this.selectedKeys.indexOf(key) >= 0;
  }

  private toggle(key: string): void {
    let next: string[] = this.selectedKeys.slice();
    const index: number = next.indexOf(key);
    if (index >= 0) {
      next.splice(index, 1);
    } else {
      next.push(key);
    }
    this.onChange(next);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text('指定搜索源')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
            Text(`已勾选 ${this.selectedKeys.length} / ${this.sources.length}`)
              .fontSize(12)
              .fontColor(this.selectedKeys.length === 0 ? AppTheme.DANGER : AppTheme.TEXT_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('全选')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void =>
              this.onChange(this.sources.map((s: SourceBean): string => s.key)))
          Button('全不选')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => this.onChange([]))
          Button('完成')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => this.onDismiss())
        }
        .width('100%')

        Grid() {
          ForEach(this.sources, (source: SourceBean) => {
            GridItem() {
              Row({ space: 9 }) {
                Text(this.isSelected(source.key) ? '✓' : '')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(AppTheme.ACCENT_DARK)
                  .width(20)
                Text(source.name)
                  .fontSize(14)
                  .fontColor(this.isSelected(source.key) ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .width('100%')
              .height(46)
              .padding({ left: 12, right: 12 })
              .borderRadius(8)
              .backgroundColor(this.isSelected(source.key) ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
              .focusable(true)
              .onClick((): void => this.toggle(source.key))
            }
          }, (source: SourceBean): string => source.key)
        }
        .columnsTemplate('1fr 1fr 1fr')
        .columnsGap(9)
        .rowsGap(9)
        .height(390)
      }
      .width('72%')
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
