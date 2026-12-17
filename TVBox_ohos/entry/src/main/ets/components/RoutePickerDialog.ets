import { MultiRepoEntry } from '../services/Models';

/**
 * 居中白色圆角多仓线路选择弹窗，对齐 iOS 2.0 `HomeViewController` 线路弹窗：
 * - 居中白色卡片（圆角 16vp，固定清晰对比度）；
 * - 当前选中线路带蓝色高亮底与右侧勾选符号 `✓`；
 * - 弹出时通过 `ListScroller.scrollToIndex(activeIndex, false, ScrollAlign.CENTER)` 自动滚动居中定位到当前选中线路。
 */
@Component
export struct RoutePickerDialog {
  @Prop repos: MultiRepoEntry[] = [];
  @Prop currentUrl: string = '';
  onSelect: (repo: MultiRepoEntry) => void = (_repo: MultiRepoEntry): void => {};
  onManage: () => void = (): void => {};
  onDismiss: () => void = (): void => {};

  private scroller: ListScroller = new ListScroller();

  aboutToAppear(): void {
    const idx: number = this.activeIndex();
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

  private activeIndex(): number {
    const cur: string = this.currentUrl.trim();
    if (cur.length === 0) {
      return -1;
    }
    return this.repos.findIndex((r: MultiRepoEntry): boolean => r.url.trim() === cur);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 点击遮罩关闭
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick((): void => this.onDismiss())

      Column({ space: 0 }) {
        // 标题栏
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('选择线路')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor('#1A1D24')
            Text(this.repos.length > 0 ? `共 ${this.repos.length} 条多仓线路` : '当前配置暂无多仓线路')
              .fontSize(12)
              .fontColor('#6E7585')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Button('线路管理')
            .height(32)
            .fontSize(12)
            .fontColor('#1890FF')
            .backgroundColor('#EBF5FF')
            .borderRadius(16)
            .padding({ left: 12, right: 12 })
            .onClick((): void => this.onManage())

          Button('关闭')
            .height(32)
            .fontSize(12)
            .fontColor('#555B68')
            .backgroundColor('#F0F2F5')
            .borderRadius(16)
            .padding({ left: 12, right: 12 })
            .onClick((): void => this.onDismiss())
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 16, bottom: 14 })

        Divider().color('#EAECEF').strokeWidth(1)

        if (this.repos.length === 0) {
          Column({ space: 10 }) {
            Text('暂无可选线路')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor('#333842')
            Text('可点击右上角「线路管理」或前往「配置」输入多仓接口地址')
              .fontSize(12)
              .fontColor('#8A909E')
          }
          .width('100%')
          .height(220)
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: 6, scroller: this.scroller }) {
            ForEach(this.repos, (repo: MultiRepoEntry, index: number) => {
              ListItem() {
                Row({ space: 10 }) {
                  Text(`${index + 1}.`)
                    .fontSize(13)
                    .fontColor(repo.url.trim() === this.currentUrl.trim() ? '#1890FF' : '#9AA0AE')
                    .width(26)

                  Column({ space: 2 }) {
                    Text(repo.name.length > 0 ? repo.name : repo.url)
                      .fontSize(14)
                      .fontWeight(repo.url.trim() === this.currentUrl.trim() ? FontWeight.Bold : FontWeight.Medium)
                      .fontColor(repo.url.trim() === this.currentUrl.trim() ? '#1890FF' : '#1F2329')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(repo.url)
                      .fontSize(11)
                      .fontColor('#8A909E')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  if (repo.url.trim() === this.currentUrl.trim()) {
                    Text('✓')
                      .fontSize(16)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#1890FF')
                  }
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 11, bottom: 11 })
                .borderRadius(10)
                .backgroundColor(repo.url.trim() === this.currentUrl.trim() ? '#EDF6FF' : '#F7F8FA')
                .border({
                  width: repo.url.trim() === this.currentUrl.trim() ? 1 : 0,
                  color: '#91CAFF'
                })
                .focusable(true)
                .onClick((): void => this.onSelect(repo))
              }
            }, (repo: MultiRepoEntry, index: number): string => `${index}_${repo.url}`)
          }
          .width('100%')
          .constraintSize({ maxHeight: 340 })
          .padding({ left: 16, right: 16, top: 12, bottom: 16 })
          .scrollBar(BarState.Auto)
        }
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
