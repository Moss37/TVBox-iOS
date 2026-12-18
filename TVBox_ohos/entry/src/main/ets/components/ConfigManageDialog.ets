import { promptAction } from '@kit.ArkUI';
import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD } from '../services/AppEvents';
import { HawkConfig } from '../services/Models';
import { Prefs } from '../services/Preferences';

/**
 * 影视仓 2.0「配置（仓库管理）」居中白色浮层弹窗，像素级对齐 iOS 2.0 `ConfigManageViewController.swift`：
 * - 居中纯白大圆角卡片（12vp 圆角 + 半透明黑遮罩，点击空白处关闭）；
 * - 左侧（34%）：「扫码远程推送」标题 + 当前/推送地址 + 黑白原生 `QRCode`；
 * - 右侧（66%）：「推送链接」标题 + 历史仓库列表（深灰圆角块 `#666A70`，选中带橙色圆底白勾，右侧独立深灰垃圾桶删除按钮）；
 * - 底部：`[输入名字]` 下划线输入框 + `[输入推送链接]` 下划线输入框 + 深灰 `[确定]` 按钮。
 */
@Component
export struct ConfigManageDialog {
  onDismiss: () => void = (): void => {};
  onApplied: () => void = (): void => {};

  @State private history: string[] = [];
  @State private activeUrl: string = '';
  @State private nameDraft: string = '';
  @State private urlDraft: string = '';

  aboutToAppear(): void {
    this.reloadHistory();
  }

  private reloadHistory(): void {
    const active: string = Prefs.getString(HawkConfig.API_URL).trim();
    this.activeUrl = active;
    const list: string[] = Prefs.apiHistory().slice();
    if (active.length > 0 && list.indexOf(active) < 0) {
      list.unshift(active);
    }
    this.history = list;
  }

  private qrPayload(): string {
    if (this.activeUrl.length > 0) {
      return this.activeUrl;
    }
    const proxy: string = Prefs.getString(HawkConfig.SPIDER_PROXY_URL).trim();
    return proxy.length > 0 ? proxy : 'http://127.0.0.1:9978/repo.json';
  }

  private displayNameFor(url: string, idx: number): string {
    const name: string = ApiConfig.configDisplayName(url).trim();
    if (name.length > 0 && name !== url) {
      return name;
    }
    return `自用仓库${idx}`;
  }

  private applyUrl(rawUrl: string, customName: string = ''): void {
    const url: string = rawUrl.trim();
    if (url.length === 0) {
      try {
        promptAction.showToast({ message: '请输入配置链接' });
      } catch (_e) {
      }
      return;
    }
    if (customName.trim().length > 0) {
      ApiConfig.setHistoryName(url, customName.trim());
    }
    Prefs.recordApiHistory(url);
    ApiConfig.applyRepo(url);
    this.activeUrl = url;
    this.reloadHistory();
    AppEvents.post(CONFIG_DID_RELOAD);
    try {
      promptAction.showToast({ message: '已切换配置，正在加载…' });
    } catch (_e) {
    }
    this.onApplied();
    this.onDismiss();
  }

  private removeUrl(url: string): void {
    Prefs.removeApiHistory(url);
    this.history = this.history.filter((it: string): boolean => it !== url);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 半透明黑遮罩，点击空白关闭
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#8C000000')
        .onClick((): void => this.onDismiss())

      // 居中白色卡片
      Column({ space: 14 }) {
        // 上部双栏：左二维码 + 右推送链接列表
        Row({ space: 18 }) {
          // 左侧二维码区
          Column({ space: 6 }) {
            Text('扫码远程推送')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#222222')
              .textAlign(TextAlign.Center)
              .width('100%')

            Text(this.qrPayload())
              .fontSize(11)
              .fontColor('#555555')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .textAlign(TextAlign.Center)
              .width('100%')

            QRCode(this.qrPayload())
              .width(176)
              .height(176)
              .color('#000000')
              .backgroundColor('#FFFFFF')
              .margin({ top: 6 })
          }
          .width('34%')
          .alignItems(HorizontalAlign.Center)
          .justifyContent(FlexAlign.Start)

          // 右侧仓库列表区
          Column({ space: 10 }) {
            Text('推送链接')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor('#222222')
              .width('100%')

            if (this.history.length === 0) {
              Column() {
                Text('暂无历史配置，请在下方输入推送链接')
                  .fontSize(13)
                  .fontColor('#8A909E')
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else {
              List({ space: 8 }) {
                ForEach(this.history, (url: string, idx: number) => {
                  ListItem() {
                    Row({ space: 8 }) {
                      // 左侧深灰圆角配置条
                      Row({ space: 8 }) {
                        if (url.trim() === this.activeUrl.trim()) {
                          Text('✓')
                            .fontSize(11)
                            .fontWeight(FontWeight.Bold)
                            .fontColor('#FFFFFF')
                            .textAlign(TextAlign.Center)
                            .width(18)
                            .height(18)
                            .borderRadius(9)
                            .backgroundColor('#FA8C16')
                        }
                        Text(this.displayNameFor(url, idx))
                          .fontSize(14)
                          .fontWeight(FontWeight.Medium)
                          .fontColor('#FFFFFF')
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      .layoutWeight(1)
                      .height(40)
                      .padding({ left: 14, right: 14 })
                      .justifyContent(FlexAlign.Center)
                      .alignItems(VerticalAlign.Center)
                      .backgroundColor('#6C717A')
                      .borderRadius(6)
                      .focusable(true)
                      .onClick((): void => this.applyUrl(url))

                      // 右侧独立深灰删除按钮
                      Button('🗑')
                        .width(40)
                        .height(40)
                        .fontSize(16)
                        .fontColor('#FFFFFF')
                        .backgroundColor('#6C717A')
                        .borderRadius(6)
                        .padding(0)
                        .onClick((): void => this.removeUrl(url))
                    }
                    .width('100%')
                  }
                }, (url: string, idx: number): string => `${idx}_${url}`)
              }
              .width('100%')
              .layoutWeight(1)
              .scrollBar(BarState.Off)
            }
          }
          .layoutWeight(1)
          .height('100%')
        }
        .width('100%')
        .height(236)

        // 底部输入行：输入名字（下划线） + 输入推送链接（下划线） + 确定按钮
        Row({ space: 12 }) {
          Column({ space: 2 }) {
            TextInput({ placeholder: '输入名字', text: this.nameDraft })
              .width('100%')
              .height(40)
              .fontSize(14)
              .fontColor('#222222')
              .placeholderColor('#9AA0AE')
              .backgroundColor(Color.Transparent)
              .textAlign(TextAlign.Center)
              .padding({ left: 4, right: 4, top: 4, bottom: 4 })
              .onChange((v: string): void => {
                this.nameDraft = v;
              })
            Divider().color('#DCDFE6').strokeWidth(1)
          }
          .width('25%')

          Column({ space: 2 }) {
            TextInput({ placeholder: '输入推送链接', text: this.urlDraft })
              .width('100%')
              .height(40)
              .fontSize(14)
              .fontColor('#222222')
              .placeholderColor('#9AA0AE')
              .backgroundColor(Color.Transparent)
              .textAlign(TextAlign.Center)
              .padding({ left: 4, right: 4, top: 4, bottom: 4 })
              .onChange((v: string): void => {
                this.urlDraft = v;
              })
              .onSubmit((): void => this.applyUrl(this.urlDraft, this.nameDraft))
            Divider().color('#DCDFE6').strokeWidth(1)
          }
          .layoutWeight(1)

          Button('确定')
            .width(84)
            .height(38)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor('#6C717A')
            .borderRadius(6)
            .onClick((): void => this.applyUrl(this.urlDraft, this.nameDraft))
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
      }
      .width('66%')
      .constraintSize({ minWidth: 520, maxWidth: 740 })
      .padding({ left: 22, right: 22, top: 20, bottom: 18 })
      .backgroundColor('#FFFFFF')
      .borderRadius(12)
      .shadow({ radius: 28, color: '#66000000', offsetX: 0, offsetY: 10 })
    }
    .width('100%')
    .height('100%')
  }
}
