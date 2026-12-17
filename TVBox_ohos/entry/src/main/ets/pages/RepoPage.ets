import { ApiConfig, STORAGE_KEY_SWITCHING_REPO } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken } from '../services/AppEvents';
import { MultiRepoEntry } from '../services/Models';
import { AppTheme } from '../common/Theme';
import { RouterModule } from '../common/RouterModule';
import { LoadingOverlay } from '../components/LoadingOverlay';

@Component
struct RepoPage {
  @StorageLink(STORAGE_KEY_SWITCHING_REPO) switching: boolean = false;
  @State private entries: MultiRepoEntry[] = [];
  @State private pendingUrl: string = '';
  @State private pendingOperationId: number = 0;
  @State private errorMessage: string = '';
  private eventToken: EventToken = 0;

  aboutToAppear(): void {
    this.reloadEntries();
    this.eventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => this.switchFinished());
  }

  aboutToDisappear(): void {
    if (this.eventToken !== 0) {
      AppEvents.off(CONFIG_DID_RELOAD, this.eventToken);
      this.eventToken = 0;
    }
  }

  private reloadEntries(): void {
    this.entries = ApiConfig.multiRepoList.slice();
  }

  private choose(entry: MultiRepoEntry): void {
    if (this.switching || ApiConfig.isActiveRepo(entry.url)) {
      return;
    }
    this.errorMessage = '';
    if (ApiConfig.applyRepo(entry.url)) {
      this.pendingUrl = entry.url;
      this.pendingOperationId = ApiConfig.repoSwitchOperationId;
    }
  }

  private switchFinished(): void {
    this.reloadEntries();
    if (this.pendingUrl.length === 0 || !ApiConfig.isRepoSwitchComplete(this.pendingOperationId)) {
      return;
    }
    if (ApiConfig.isActiveRepo(this.pendingUrl)) {
      this.pendingUrl = '';
      this.pendingOperationId = 0;
      RouterModule.popToRoot();
      return;
    }
    this.errorMessage = '配置切换失败，请检查地址或稍后重试';
    this.pendingUrl = '';
    this.pendingOperationId = 0;
  }

  build() {
    NavDestination() {
      Stack() {
        Column({ space: 14 }) {
          Row({ space: 14 }) {
            Button('返回')
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .fontColor(AppTheme.TEXT)
              .onClick((): void => {
                RouterModule.pop();
              })
            Column({ space: 3 }) {
              Text('配置线路')
                .fontSize(25)
                .fontWeight(FontWeight.Bold)
                .fontColor(AppTheme.TEXT)
              Text('切换成功后自动回到首页')
                .fontSize(12)
                .fontColor(AppTheme.TEXT_MUTED)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')

          if (this.errorMessage.length > 0) {
            Text(this.errorMessage)
              .fontSize(13)
              .fontColor(AppTheme.DANGER)
          }

          if (this.entries.length > 0) {
            Scroll() {
              Column({ space: 9 }) {
                ForEach(this.entries, (entry: MultiRepoEntry) => {
                  Row({ space: 14 }) {
                    Column({ space: 4 }) {
                      Text(entry.name.length > 0 ? entry.name : ApiConfig.configDisplayName(entry.url))
                        .fontSize(16)
                        .fontColor(AppTheme.TEXT)
                        .maxLines(1)
                      Text(entry.url)
                        .fontSize(11)
                        .fontColor(AppTheme.TEXT_MUTED)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (ApiConfig.isActiveRepo(entry.url)) {
                      Text('当前')
                        .fontSize(11)
                        .fontColor(AppTheme.ACCENT_DARK)
                        .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                        .backgroundColor(AppTheme.ACCENT)
                        .borderRadius(5)
                    }
                  }
                  .width('100%')
                  .padding(16)
                  .backgroundColor(AppTheme.SURFACE)
                  .border({ width: 1, color: AppTheme.LINE })
                  .borderRadius(10)
                  .focusable(true)
                  .onClick((): void => this.choose(entry))
                }, (entry: MultiRepoEntry): string => entry.url)
              }
              .width('100%')
            }
            .layoutWeight(1)
          } else {
            Column({ space: 8 }) {
              Text('当前配置没有可切换线路')
                .fontSize(19)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppTheme.TEXT)
              Text('这里仅显示多仓配置展开后的命名线路；手动添加的配置地址请到“设置 → 配置历史”管理。')
                .fontSize(13)
                .fontColor(AppTheme.TEXT_MUTED)
                .textAlign(TextAlign.Center)
                .maxLines(3)
            }
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          }
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .backgroundColor(AppTheme.BG)
        if (this.switching) {
          LoadingOverlay({ message: '正在切换配置…' })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Builder
export function repoPage(_param: Object) {
  RepoPage()
}
