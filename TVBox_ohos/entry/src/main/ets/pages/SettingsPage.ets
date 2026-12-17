import { ApiConfig, LiveSourceOption } from '../services/ApiConfig';
import { AppEvents, HOME_RECOMMENDATION_DID_CHANGE } from '../services/AppEvents';
import { HawkConfig } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { SourceService } from '../services/SourceService';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';

class SettingChoice {
  label: string = '';
  value: number = 0;

  constructor(label: string, value: number) {
    this.label = label;
    this.value = value;
  }
}

const HOME_CHOICES: SettingChoice[] = [
  new SettingChoice('豆瓣热播', 0),
  new SettingChoice('站点推荐', 1),
  new SettingChoice('观看历史', 2)
];
const SEARCH_CHOICES: SettingChoice[] = [
  new SettingChoice('文字列表', 0),
  new SettingChoice('海报网格', 1)
];
const DOH_CHOICES: SettingChoice[] = [
  new SettingChoice('关闭', 0),
  new SettingChoice('腾讯', 1),
  new SettingChoice('阿里', 2),
  new SettingChoice('360', 3)
];

@Component
struct SettingsPage {
  @State private homeRec: number = 0;
  @State private searchView: number = 0;
  @State private dohMode: number = 0;
  @State private liveUrl: string = '';
  @State private customLiveUrl: string = '';
  @State private spiderProxy: string = '';
  @State private aliToken: string = '';
  @State private feedbackText: string = '';
  @State private feedbackError: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    this.homeRec = Prefs.getInt(HawkConfig.HOME_REC, 0);
    this.searchView = Prefs.getInt(HawkConfig.SEARCH_VIEW, 0);
    this.dohMode = Prefs.has(HawkConfig.DOH_URL) ? Prefs.getInt(HawkConfig.DOH_URL, 0) : -1;
    this.liveUrl = Prefs.getString(HawkConfig.LIVE_API_URL);
    this.customLiveUrl = this.isKnownLiveUrl(this.liveUrl) ? '' : this.liveUrl;
    this.spiderProxy = Prefs.getString(HawkConfig.SPIDER_PROXY_URL, HawkConfig.SPIDER_PROXY_DEFAULT);
    this.aliToken = Prefs.getString(HawkConfig.ALI_TOKEN);
  }

  private isKnownLiveUrl(url: string): boolean {
    return ApiConfig.liveSourceOptions.some((item: LiveSourceOption): boolean => item.url === url);
  }

  private liveSelected(url: string): boolean {
    return url.length === 0 ? this.liveUrl.length === 0 : this.liveUrl === url;
  }

  private setHomeRec(value: number): void {
    this.homeRec = value;
    Prefs.setInt(HawkConfig.HOME_REC, value);
    AppEvents.post(HOME_RECOMMENDATION_DID_CHANGE);
    this.showFeedback('首页推荐方式已保存');
  }

  private setSearchView(value: number): void {
    this.searchView = value;
    Prefs.setInt(HawkConfig.SEARCH_VIEW, value);
    this.showFeedback('搜索结果样式已保存');
  }

  private setDohMode(value: number): void {
    this.dohMode = value;
    Prefs.setInt(HawkConfig.DOH_URL, value);
    this.showFeedback(value === 0 ? '安全 DNS 已关闭' : '安全 DNS 已保存');
  }

  private restoreDefaultDoh(): void {
    this.dohMode = -1;
    Prefs.remove(HawkConfig.DOH_URL);
    this.showFeedback('已恢复默认 DNS 顺序');
  }

  private setLiveSource(url: string): void {
    this.liveUrl = url.trim();
    ApiConfig.setLiveSource(this.liveUrl);
    this.showFeedback(this.liveUrl.length === 0 ? '直播源将跟随点播配置' : '直播源已保存');
  }

  private saveCustomLive(): void {
    const value: string = this.customLiveUrl.trim();
    if (value.length === 0) {
      this.showFeedback('请输入自定义直播地址', true);
      return;
    }
    this.customLiveUrl = value;
    this.setLiveSource(value);
  }

  private saveProxy(): void {
    const value: string = this.spiderProxy.trim();
    const previous: string = Prefs.getString(HawkConfig.SPIDER_PROXY_URL, HawkConfig.SPIDER_PROXY_DEFAULT).trim();
    this.spiderProxy = value;
    if (value.length === 0) {
      SourceService.clearSpiderCacheAt(previous);
      Prefs.setString(HawkConfig.SPIDER_PROXY_URL, '');
    } else {
      Prefs.setString(HawkConfig.SPIDER_PROXY_URL, value);
      SourceService.clearSpiderCache();
    }
    this.showFeedback(value.length === 0 ? 'Spider 代理已关闭' : 'Spider 代理已保存');
  }

  private saveAliToken(): void {
    const value: string = this.aliToken.trim();
    this.aliToken = value;
    if (value.length === 0) {
      Prefs.remove(HawkConfig.ALI_TOKEN);
    } else {
      Prefs.setString(HawkConfig.ALI_TOKEN, value);
    }
    SourceService.syncAliToken(value);
    SourceService.clearSpiderCache();
    this.showFeedback(value.length === 0 ? '阿里云盘 Token 已清除' : '阿里云盘 Token 已保存');
  }

  private showFeedback(message: string, error: boolean = false): void {
    this.feedbackText = message;
    this.feedbackError = error;
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2200 });
    } catch (_error) {
    }
  }

  @Builder
  private choiceButton(choice: SettingChoice, selected: boolean, action: () => void) {
    Button(choice.label)
      .fontColor(selected ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
      .backgroundColor(selected ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
      .onClick(action)
  }

  @Builder
  private sectionTitle(title: string, detail: string) {
    Column({ space: 3 }) {
      Text(title).fontSize(18).fontWeight(FontWeight.Bold).fontColor(AppTheme.TEXT).width('100%')
      Text(detail).fontSize(12).fontColor(AppTheme.TEXT_MUTED).width('100%')
    }
    .alignItems(HorizontalAlign.Start).width('100%')
  }

  @Builder
  private generalSection() {
    Column({ space: 13 }) {
      this.sectionTitle('界面与网络', '只显示当前鸿蒙版本已经实际生效的选项')
      Row({ space: 10 }) {
        Text('首页推荐').fontSize(14).fontColor(AppTheme.TEXT).width(110)
        ForEach(HOME_CHOICES, (choice: SettingChoice) => {
          this.choiceButton(choice, this.homeRec === choice.value, (): void => this.setHomeRec(choice.value))
        }, (choice: SettingChoice): string => `${choice.value}`)
      }
      .width('100%')
      Row({ space: 10 }) {
        Text('搜索结果').fontSize(14).fontColor(AppTheme.TEXT).width(110)
        ForEach(SEARCH_CHOICES, (choice: SettingChoice) => {
          this.choiceButton(choice, this.searchView === choice.value,
            (): void => this.setSearchView(choice.value))
        }, (choice: SettingChoice): string => `${choice.value}`)
      }
      .width('100%')
      Row({ space: 10 }) {
        Text('安全 DNS').fontSize(14).fontColor(AppTheme.TEXT).width(110)
        Button('默认')
          .fontColor(this.dohMode < 0 ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
          .backgroundColor(this.dohMode < 0 ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
          .onClick((): void => this.restoreDefaultDoh())
        ForEach(DOH_CHOICES, (choice: SettingChoice) => {
          this.choiceButton(choice, this.dohMode === choice.value, (): void => this.setDohMode(choice.value))
        }, (choice: SettingChoice): string => `${choice.value}`)
      }
      .width('100%')
    }
    .width('100%').padding(18).backgroundColor(AppTheme.SURFACE).borderRadius(AppTheme.CARD_RADIUS)
  }

  @Builder
  private liveSection() {
    Column({ space: 13 }) {
      this.sectionTitle('直播源', '可跟随点播配置、选用配置中的直播线路，或输入自定义地址')
      Row({ space: 8 }) {
        Button('跟随点播')
          .fontColor(this.liveSelected('') ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
          .backgroundColor(this.liveSelected('') ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
          .onClick((): void => this.setLiveSource(''))
        ForEach(ApiConfig.liveSourceOptions, (option: LiveSourceOption) => {
          Button(option.name)
            .fontColor(this.liveSelected(option.url) ? AppTheme.ACCENT_DARK : AppTheme.TEXT)
            .backgroundColor(this.liveSelected(option.url) ? AppTheme.ACCENT : AppTheme.SURFACE_RAISED)
            .onClick((): void => this.setLiveSource(option.url))
        }, (option: LiveSourceOption): string => option.url)
      }
      .width('100%')
      Row({ space: 10 }) {
        TextInput({ text: this.customLiveUrl, placeholder: '自定义 M3U / TXT 地址' })
          .fontColor(AppTheme.TEXT).placeholderColor(AppTheme.TEXT_MUTED)
          .backgroundColor(AppTheme.SURFACE_RAISED).layoutWeight(1)
          .onChange((value: string): void => {
            this.customLiveUrl = value;
          })
          .onSubmit((): void => this.saveCustomLive())
        Button('保存').fontColor(AppTheme.ACCENT_DARK).backgroundColor(AppTheme.ACCENT)
          .onClick((): void => this.saveCustomLive())
      }
      .width('100%')
    }
    .width('100%').padding(18).backgroundColor(AppTheme.SURFACE).borderRadius(AppTheme.CARD_RADIUS)
  }

  @Builder
  private serviceSection() {
    Column({ space: 13 }) {
      this.sectionTitle('Spider 与网盘', '代理地址用于 JAR / Spider 源；Token 会同步到当前代理并清空缓存')
      Row({ space: 10 }) {
        TextInput({ text: this.spiderProxy, placeholder: 'Spider 代理地址' })
          .fontColor(AppTheme.TEXT).placeholderColor(AppTheme.TEXT_MUTED)
          .backgroundColor(AppTheme.SURFACE_RAISED).layoutWeight(1)
          .onChange((value: string): void => {
            this.spiderProxy = value;
          })
        Button('保存代理').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
          .onClick((): void => this.saveProxy())
      }
      .width('100%')
      Row({ space: 10 }) {
        TextInput({ text: this.aliToken, placeholder: '阿里云盘 Token' })
          .type(InputType.Password)
          .fontColor(AppTheme.TEXT).placeholderColor(AppTheme.TEXT_MUTED)
          .backgroundColor(AppTheme.SURFACE_RAISED).layoutWeight(1)
          .onChange((value: string): void => {
            this.aliToken = value;
          })
        Button('保存 Token').fontColor(AppTheme.ACCENT_DARK).backgroundColor(AppTheme.ACCENT)
          .onClick((): void => this.saveAliToken())
      }
      .width('100%')
    }
    .width('100%').padding(18).backgroundColor(AppTheme.SURFACE).borderRadius(AppTheme.CARD_RADIUS)
  }

  @Builder
  private navigationSection() {
    Column({ space: 13 }) {
      this.sectionTitle('管理与诊断', '配置历史可添加、应用、改名和删除；命名线路只在“线路”页面切换')
      Row({ space: 10 }) {
        Button('配置历史').fontColor(AppTheme.ACCENT_DARK).backgroundColor(AppTheme.ACCENT)
          .onClick((): void => RouterModule.push(RouteName.CONFIG_HISTORY))
        Button('命名线路').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
          .onClick((): void => RouterModule.push(RouteName.REPO))
        Button('观看历史').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
          .onClick((): void => RouterModule.push(RouteName.HISTORY))
        Button('运行日志').fontColor('#FFFFFF').backgroundColor(AppTheme.WARM)
          .onClick((): void => RouterModule.push(RouteName.LOG))
      }
      .width('100%')
    }
    .width('100%').padding(18).backgroundColor(AppTheme.SURFACE).borderRadius(AppTheme.CARD_RADIUS)
  }

  build() {
    NavDestination() {
      Column({ space: 14 }) {
        Row({ space: 14 }) {
          Button('返回').fontColor(AppTheme.TEXT).backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              RouterModule.pop();
            })
          Column({ space: 3 }) {
            Text('设置').fontSize(25).fontWeight(FontWeight.Bold).fontColor(AppTheme.TEXT)
            Text('播放引擎等尚未接入的选项不会在这里伪装成可用设置')
              .fontSize(12).fontColor(AppTheme.TEXT_MUTED)
          }
          .alignItems(HorizontalAlign.Start).layoutWeight(1)
        }
        .width('100%')
        if (this.feedbackText.length > 0) {
          Text(this.feedbackText).fontSize(12)
            .fontColor(this.feedbackError ? AppTheme.DANGER : AppTheme.ACCENT).width('100%')
        }
        Scroll() {
          Column({ space: 14 }) {
            this.navigationSection()
            this.generalSection()
            this.liveSection()
            this.serviceSection()
          }
          .width('100%')
        }
        .layoutWeight(1).width('100%')
      }
      .width('100%').height('100%').padding(AppTheme.PAGE_PADDING).backgroundColor(AppTheme.BG)
    }
    .hideTitleBar(true).backgroundColor(AppTheme.BG)
  }
}

@Builder
export function settingsPage(_param: Object) {
  SettingsPage()
}
