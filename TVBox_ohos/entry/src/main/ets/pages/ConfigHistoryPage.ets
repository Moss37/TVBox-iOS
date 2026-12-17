import { ApiConfig, STORAGE_KEY_SWITCHING_REPO } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken } from '../services/AppEvents';
import { Prefs } from '../services/Preferences';
import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { LoadingOverlay } from '../components/LoadingOverlay';

@Component
struct ConfigHistoryRow {
  @Prop url: string = '';
  @Prop current: boolean = false;
  onApply: () => void = (): void => {};
  onRename: () => void = (): void => {};
  onDelete: () => void = (): void => {};

  @Builder
  private itemMenu() {
    Column({ space: 7 }) {
      Text(ApiConfig.configDisplayName(this.url))
        .fontSize(14).fontColor(AppTheme.TEXT).maxLines(1).width('100%')
      Button('改名').width('100%').fontColor(AppTheme.TEXT)
        .backgroundColor(AppTheme.SURFACE_RAISED).onClick((): void => this.onRename())
      Button('删除').width('100%').fontColor(AppTheme.DANGER)
        .backgroundColor(AppTheme.SURFACE_RAISED).onClick((): void => this.onDelete())
    }
    .width(250).padding(12).backgroundColor(AppTheme.SURFACE).borderRadius(9)
  }

  build() {
    Row({ space: 14 }) {
      Column({ space: 4 }) {
        Text(ApiConfig.configDisplayName(this.url))
          .fontSize(16).fontColor(this.current ? AppTheme.ACCENT : AppTheme.TEXT).maxLines(1)
        Text(this.url).fontSize(11).fontColor(AppTheme.TEXT_MUTED).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.current) {
        Text('当前').fontSize(11).fontColor(AppTheme.ACCENT_DARK)
          .padding({ left: 9, right: 9, top: 5, bottom: 5 })
          .backgroundColor(AppTheme.ACCENT).borderRadius(5)
      }
    }
    .width('100%').padding(16).backgroundColor(AppTheme.SURFACE)
    .border({ width: 1, color: AppTheme.LINE }).borderRadius(10).focusable(true)
    .bindContextMenu(this.itemMenu, ResponseType.LongPress).onClick((): void => this.onApply())
  }
}

@Component
struct ConfigHistoryPage {
  @StorageLink(STORAGE_KEY_SWITCHING_REPO) switching: boolean = false;
  @State private history: string[] = [];
  @State private addUrl: string = '';
  @State private pendingUrl: string = '';
  @State private pendingOperationId: number = 0;
  @State private errorMessage: string = '';
  @State private renameVisible: boolean = false;
  @State private renameUrl: string = '';
  @State private renameText: string = '';
  @State private deleteVisible: boolean = false;
  @State private deleteUrl: string = '';
  private eventToken: EventToken = 0;

  aboutToAppear(): void {
    this.reload();
    this.eventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => this.switchFinished());
  }

  aboutToDisappear(): void {
    if (this.eventToken !== 0) {
      AppEvents.off(CONFIG_DID_RELOAD, this.eventToken);
      this.eventToken = 0;
    }
  }

  private reload(): void {
    this.history = Prefs.apiHistory();
  }

  private apply(url: string): void {
    const value: string = url.trim();
    if (value.length === 0 || this.switching) {
      if (value.length === 0) {
        this.errorMessage = '请输入配置地址';
      }
      return;
    }
    this.errorMessage = '';
    if (ApiConfig.applyRepo(value)) {
      this.pendingUrl = value;
      this.pendingOperationId = ApiConfig.repoSwitchOperationId;
      this.addUrl = '';
      this.reload();
    }
  }

  private switchFinished(): void {
    this.reload();
    if (this.pendingUrl.length === 0 || !ApiConfig.isRepoSwitchComplete(this.pendingOperationId)) {
      return;
    }
    if (ApiConfig.isActiveRepo(this.pendingUrl)) {
      this.pendingUrl = '';
      this.pendingOperationId = 0;
      RouterModule.popToRoot();
      return;
    }
    this.pendingUrl = '';
    this.pendingOperationId = 0;
    this.errorMessage = '配置加载失败，请检查地址、网络或日志后重试';
  }

  private beginRename(url: string): void {
    this.renameUrl = url;
    const saved: string | null = ApiConfig.historyName(url);
    this.renameText = saved === null ? '' : saved;
    this.renameVisible = true;
  }

  private saveRename(): void {
    ApiConfig.setHistoryName(this.renameText, this.renameUrl);
    this.renameVisible = false;
    this.reload();
  }

  private beginDelete(url: string): void {
    this.deleteUrl = url;
    this.deleteVisible = true;
  }

  private confirmDelete(): void {
    Prefs.removeApiHistory(this.deleteUrl);
    this.deleteVisible = false;
    this.reload();
  }

  @Builder
  private renameDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 13 }) {
        Text('修改名称').fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppTheme.TEXT)
        Text(this.renameUrl).fontSize(11).fontColor(AppTheme.TEXT_MUTED).maxLines(2).width('100%')
        TextInput({ text: this.renameText, placeholder: '留空恢复自动名称' })
          .fontColor(AppTheme.TEXT)
          .placeholderColor(AppTheme.TEXT_MUTED)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .onChange((value: string): void => {
            this.renameText = value;
          })
        Row({ space: 10 }) {
          Button('取消').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              this.renameVisible = false;
            })
          Button('保存').fontColor(AppTheme.ACCENT_DARK).backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.saveRename())
        }
      }
      .width('46%')
      .padding(24)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
  }

  @Builder
  private deleteDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 13 }) {
        Text('删除这条配置历史？').fontSize(20).fontWeight(FontWeight.Bold).fontColor(AppTheme.TEXT)
        Text(this.deleteUrl).fontSize(12).fontColor(AppTheme.TEXT_MUTED).maxLines(3).width('100%')
        Text('只删除历史记录，不会切换或清空当前内容。').fontSize(13).fontColor(AppTheme.TEXT_MUTED)
        Row({ space: 10 }) {
          Button('取消').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              this.deleteVisible = false;
            })
          Button('删除').fontColor('#FFFFFF').backgroundColor(AppTheme.DANGER)
            .onClick((): void => this.confirmDelete())
        }
      }
      .padding(24)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
  }

  build() {
    NavDestination() {
      Stack() {
        Column({ space: 14 }) {
          Row({ space: 14 }) {
            Button('返回').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
              .onClick((): void => {
                RouterModule.pop();
              })
            Column({ space: 3 }) {
              Text('配置历史').fontSize(25).fontWeight(FontWeight.Bold).fontColor(AppTheme.TEXT)
              Text('点按应用；长按可改名或删除，最多保留 20 条')
                .fontSize(12).fontColor(AppTheme.TEXT_MUTED)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')

          Row({ space: 10 }) {
            TextInput({ text: this.addUrl, placeholder: '输入配置地址，添加并应用' })
              .fontColor(AppTheme.TEXT)
              .placeholderColor(AppTheme.TEXT_MUTED)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .layoutWeight(1)
              .onChange((value: string): void => {
                this.addUrl = value;
              })
              .onSubmit((): void => this.apply(this.addUrl))
            Button('添加').fontColor(AppTheme.ACCENT_DARK).backgroundColor(AppTheme.ACCENT)
              .enabled(!this.switching)
              .onClick((): void => this.apply(this.addUrl))
          }
          .width('100%')

          if (this.errorMessage.length > 0) {
            Text(this.errorMessage).fontSize(13).fontColor(AppTheme.DANGER).width('100%')
          }

          if (this.history.length > 0) {
            Scroll() {
              Column({ space: 9 }) {
                ForEach(this.history, (url: string) => {
                  ConfigHistoryRow({
                    url: url,
                    current: ApiConfig.isActiveRepo(url),
                    onApply: (): void => this.apply(url),
                    onRename: (): void => this.beginRename(url),
                    onDelete: (): void => this.beginDelete(url)
                  })
                }, (url: string): string => url)
              }
              .width('100%')
            }
            .layoutWeight(1)
          } else {
            Column({ space: 8 }) {
              Text('暂无配置历史').fontSize(19).fontColor(AppTheme.TEXT)
              Text('在上方输入配置地址即可添加并立即验证。').fontSize(13).fontColor(AppTheme.TEXT_MUTED)
            }
            .layoutWeight(1).justifyContent(FlexAlign.Center)
          }
        }
        .width('100%').height('100%').padding(AppTheme.PAGE_PADDING).backgroundColor(AppTheme.BG)
        if (this.switching) {
          LoadingOverlay({ message: '正在加载配置…' })
        }
        if (this.renameVisible) {
          this.renameDialog()
        }
        if (this.deleteVisible) {
          this.deleteDialog()
        }
      }
      .width('100%').height('100%')
    }
    .hideTitleBar(true).backgroundColor(AppTheme.BG)
  }
}

@Builder
export function configHistoryPage(_param: Object) {
  ConfigHistoryPage()
}
