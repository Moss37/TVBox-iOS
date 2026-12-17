import { ApiConfig } from '../services/ApiConfig';
import { Bootstrap } from '../services/Bootstrap';
import { describeError } from '../services/Http';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';

/** 首次启动配置。只有完整加载成功后才持久化，失败仍停留在表单。 */
@Component
export struct InitialConfigPage {
  @State private vodUrl: string = '';
  @State private liveUrl: string = '';
  @State private submitting: boolean = false;
  @State private errorMessage: string = '';

  private async submit(): Promise<void> {
    const vod: string = this.vodUrl.trim();
    const live: string = this.liveUrl.trim();
    if (vod.length === 0 || this.submitting) {
      if (vod.length === 0) {
        this.errorMessage = '请输入点播配置地址';
      }
      return;
    }
    this.submitting = true;
    this.errorMessage = '';
    try {
      await ApiConfig.applyInitialConfig(vod, live);
      RouterModule.popToRoot();
      Bootstrap.refreshConfigured();
    } catch (err) {
      this.errorMessage = describeError(err as Object);
    }
    this.submitting = false;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row() {
        Column({ space: 22 }) {
          Column({ space: 7 }) {
            Text('TVBox')
              .fontSize(44)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.TEXT)
            Text('先连接内容源，再进入主界面')
              .fontSize(15)
              .fontColor(AppTheme.ACCENT)
          }
          .alignItems(HorizontalAlign.Start)

          Column({ space: 14 }) {
            Text('点播配置')
              .fontSize(13)
              .fontColor(AppTheme.TEXT_MUTED)
            TextInput({ text: this.vodUrl, placeholder: 'https://…/config.json' })
              .fontColor(AppTheme.TEXT)
              .placeholderColor(AppTheme.TEXT_MUTED)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onChange((value: string): void => {
                this.vodUrl = value;
              })
            Text('直播配置（可选）')
              .fontSize(13)
              .fontColor(AppTheme.TEXT_MUTED)
            TextInput({ text: this.liveUrl, placeholder: '留空则跟随点播配置' })
              .fontColor(AppTheme.TEXT)
              .placeholderColor(AppTheme.TEXT_MUTED)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onChange((value: string): void => {
                this.liveUrl = value;
              })
            if (this.errorMessage.length > 0) {
              Text(this.errorMessage)
                .fontSize(13)
                .fontColor(AppTheme.DANGER)
                .maxLines(4)
            }
            Button(this.submitting ? '正在验证…' : '验证并进入')
              .width('100%')
              .enabled(!this.submitting)
              .fontColor(AppTheme.ACCENT_DARK)
              .backgroundColor(AppTheme.ACCENT)
              .onClick((): void => {
                this.submit().catch((_err: Object): void => {});
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('46%')
        .padding(30)
        .backgroundColor(AppTheme.SURFACE)
        .border({ width: 1, color: AppTheme.LINE })
        .borderRadius(16)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.BG)
  }
}
