import { promptAction } from '@kit.ArkUI';
import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, EventToken, HOME_RECOMMENDATION_DID_CHANGE, LIVE_CHANNELS_DID_LOAD } from '../services/AppEvents';
import { DanmakuService } from '../services/DanmakuService';
import { DataStore } from '../services/DataStore';
import { describeError } from '../services/Http';
import { ImageLoader } from '../services/ImageLoader';
import { HawkConfig, MultiRepoEntry, PlayerEngine, playerEngineFromRaw, playerEngineTitle, SourceBean } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { SourceService } from '../services/SourceService';
import { WallpaperService } from '../services/WallpaperService';
import { RouteName, RouterModule } from '../common/RouterModule';
import { ConfigManageDialog } from '../components/ConfigManageDialog';
import { RoutePickerDialog } from '../components/RoutePickerDialog';
import { SourcePickerDialog } from '../components/SourcePickerDialog';
import { WallpaperBackground } from '../components/WallpaperBackground';

const HOME_REC_LABELS: string[] = ['豆瓣热播', '站点推荐', '观看历史'];
const PLAYER_ENGINE_LABELS: string[] = ['系统播放器', 'FFmpeg播放器'];
const PLAYER_ENGINE_VALUES: PlayerEngine[] = [PlayerEngine.System, PlayerEngine.FFmpeg];
const SEARCH_VIEW_LABELS: string[] = ['缩略图', '文字列表'];
const SCALE_LABELS: string[] = ['默认', '铺满', '16:9', '4:3'];
const STEP_LABELS: string[] = ['5秒', '10秒', '15秒', '30秒', '60秒'];
const STEP_VALUES: number[] = [5, 10, 15, 30, 60];
const TIMEOUT_LABELS: string[] = ['5s', '10s', '15s', '30s'];
const TIMEOUT_VALUES: number[] = [5, 10, 15, 30];
const DOH_LABELS: string[] = ['关闭', '腾讯', '阿里', '360'];
const HISTORY_LABELS: string[] = ['20条', '30条', '50条', '100条', '200条'];
const HISTORY_VALUES: number[] = [20, 30, 50, 100, 200];

/**
 * 影视仓 2.0 设置页，像素级对齐 iOS 2.0 `SettingsViewController.swift`（`compare_ios_settings.png`）：
 * - 顶栏：左白字「设置」，右深灰圆形 `✕` 关闭按钮；
 * - 全部磁贴统一左右单行排布（左白字标题 + 右灰字当前值 + `>` 箭头，深黑微透底 + 细描边）；
 * - 上部 2 列宽条（配置地址 / 线路切换 / Spider代理 / 直播地址），下部 4 列功能网格；
 * - 选项弹窗像素级对齐 `compare_ios_settings_option.png`（居中白色圆角卡片 + 选中蓝底橙圆白勾 + 未选中灰底白字）。
 */
@Component
struct SettingsPage {
  @State private apiUrl: string = '';
  @State private spiderProxyUrl: string = '';
  @State private liveApiUrl: string = '';
  @State private aliyunToken: string = '';
  @State private homeSourceName: string = '未配置';
  @State private homeRecIndex: number = 0;
  @State private searchViewIndex: number = 0;
  @State private searchConcurrency: number = 16;
  @State private danmakuEnabled: boolean = true;
  @State private playerEngine: PlayerEngine = PlayerEngine.System;
  @State private scaleIndex: number = 0;
  @State private fastStepSec: number = 10;
  @State private timeoutSwitchSec: number = 10;
  @State private dohIndex: number = 0;
  @State private historyLimit: number = 30;
  @State private repos: MultiRepoEntry[] = [];
  @State private changingWallpaper: boolean = false;

  // 各类居中白色弹窗
  @State private configDialogVisible: boolean = false;
  @State private routePickerVisible: boolean = false;
  @State private sourcePickerVisible: boolean = false;
  @State private sources: SourceBean[] = [];
  @State private currentSourceKey: string = '';

  @State private optionModalVisible: boolean = false;
  @State private optionModalTitle: string = '';
  @State private optionModalItems: string[] = [];
  @State private optionModalSelected: number = 0;
  @State private optionModalId: string = '';

  @State private inputModalVisible: boolean = false;
  @State private inputModalTitle: string = '';
  @State private inputModalHint: string = '';
  @State private inputModalValue: string = '';
  @State private inputModalKey: string = '';

  @State private concurrencyModalVisible: boolean = false;
  @State private concurrencyDraft: string = '16';
  @State private panCookieModalVisible: boolean = false;
  @State private clearHistoryConfirmVisible: boolean = false;

  private configEventToken: EventToken = 0;
  private liveEventToken: EventToken = 0;

  aboutToAppear(): void {
    this.syncAllState();
    this.configEventToken = AppEvents.on(CONFIG_DID_RELOAD, (): void => this.syncAllState());
    this.liveEventToken = AppEvents.on(LIVE_CHANNELS_DID_LOAD, (): void => this.syncAllState());
  }

  aboutToDisappear(): void {
    if (this.configEventToken !== 0) {
      AppEvents.off(CONFIG_DID_RELOAD, this.configEventToken);
      this.configEventToken = 0;
    }
    if (this.liveEventToken !== 0) {
      AppEvents.off(LIVE_CHANNELS_DID_LOAD, this.liveEventToken);
      this.liveEventToken = 0;
    }
  }

  private syncAllState(): void {
    this.apiUrl = Prefs.getString(HawkConfig.API_URL);
    this.spiderProxyUrl = Prefs.getString(HawkConfig.SPIDER_PROXY_URL);
    this.liveApiUrl = Prefs.getString(HawkConfig.LIVE_API_URL);
    this.aliyunToken = Prefs.getString(HawkConfig.ALIYUN_TOKEN);
    const home: SourceBean | null = ApiConfig.homeSourceBean;
    this.homeSourceName = home !== null && home.name.length > 0 ? home.name : '未配置';
    this.currentSourceKey = home !== null ? home.key : '';
    this.sources = ApiConfig.sourceBeanList.filter((s: SourceBean): boolean => s.isSupported);
    this.repos = ApiConfig.multiRepoList.slice();
    this.homeRecIndex = Math.max(0, Math.min(2, Prefs.getInt(HawkConfig.HOME_REC, 0)));
    this.searchViewIndex = Math.max(0, Math.min(1, Prefs.getInt(HawkConfig.SEARCH_VIEW, 0)));
    this.searchConcurrency = Math.max(1, Math.min(32, Prefs.getInt(HawkConfig.SEARCH_CONCURRENCY, 16)));
    this.danmakuEnabled = DanmakuService.enabled;
    this.playerEngine = playerEngineFromRaw(Prefs.getInt(HawkConfig.PLAY_TYPE, PlayerEngine.System), PlayerEngine.System);
    this.scaleIndex = Math.max(0, Math.min(3, Prefs.getInt(HawkConfig.PLAY_SCALE, 0)));
    this.fastStepSec = Prefs.getInt(HawkConfig.PLAY_TIME_STEP, 10);
    this.timeoutSwitchSec = Prefs.getInt(HawkConfig.TIMEOUT_SWITCH_SOURCE, 10);
    this.dohIndex = Math.max(0, Math.min(3, Prefs.getInt(HawkConfig.DOH_URL, 0)));
    this.historyLimit = Prefs.getInt(HawkConfig.HISTORY_NUM, 30);
  }

  private toast(msg: string): void {
    try {
      promptAction.showToast({ message: msg });
    } catch (_e) {
    }
  }

  private openOptionModal(id: string, title: string, items: string[], selectedIdx: number): void {
    this.optionModalId = id;
    this.optionModalTitle = title;
    this.optionModalItems = items;
    this.optionModalSelected = selectedIdx;
    this.optionModalVisible = true;
  }

  private selectOption(idx: number): void {
    this.optionModalVisible = false;
    const id: string = this.optionModalId;
    if (id === 'home_rec') {
      this.homeRecIndex = idx;
      Prefs.setInt(HawkConfig.HOME_REC, idx);
      AppEvents.post(HOME_RECOMMENDATION_DID_CHANGE);
    } else if (id === 'search_view') {
      this.searchViewIndex = idx;
      Prefs.setInt(HawkConfig.SEARCH_VIEW, idx);
    } else if (id === 'scale') {
      this.scaleIndex = idx;
      Prefs.setInt(HawkConfig.PLAY_SCALE, idx);
    } else if (id === 'step') {
      this.fastStepSec = STEP_VALUES[idx] ?? 10;
      Prefs.setInt(HawkConfig.PLAY_TIME_STEP, this.fastStepSec);
    } else if (id === 'timeout') {
      this.timeoutSwitchSec = TIMEOUT_VALUES[idx] ?? 10;
      Prefs.setInt(HawkConfig.TIMEOUT_SWITCH_SOURCE, this.timeoutSwitchSec);
    } else if (id === 'doh') {
      this.dohIndex = idx;
      Prefs.setInt(HawkConfig.DOH_URL, idx);
    } else if (id === 'history') {
      this.historyLimit = HISTORY_VALUES[idx] ?? 30;
      Prefs.setInt(HawkConfig.HISTORY_NUM, this.historyLimit);
    } else if (id === 'danmaku') {
      this.danmakuEnabled = idx === 0;
      DanmakuService.enabled = this.danmakuEnabled;
    } else if (id === 'player_engine') {
      const selected: PlayerEngine = PLAYER_ENGINE_VALUES[idx] ?? PlayerEngine.System;
      this.playerEngine = selected;
      Prefs.setInt(HawkConfig.PLAY_TYPE, selected);
      this.toast(`播放器已切换为${playerEngineTitle(selected)}`);
    }
  }

  private openTextInput(title: string, hint: string, key: string, current: string): void {
    this.inputModalTitle = title;
    this.inputModalHint = hint;
    this.inputModalKey = key;
    this.inputModalValue = current;
    this.inputModalVisible = true;
  }

  private saveTextInput(): void {
    const val: string = this.inputModalValue.trim();
    const key: string = this.inputModalKey;
    this.inputModalVisible = false;
    if (key === HawkConfig.LIVE_API_URL) {
      this.liveApiUrl = val;
      ApiConfig.applyLiveUrl(val);
      this.syncAllState();
      this.toast(val.length > 0 ? '直播地址已保存，正在加载频道…' : '已清除独立直播地址');
      return;
    }
    Prefs.setString(key, val);
    this.syncAllState();
    this.toast('设置已保存');
  }

  private applyConcurrency(n: number): void {
    const clamped: number = Math.max(1, Math.min(32, Math.round(n)));
    Prefs.setInt(HawkConfig.SEARCH_CONCURRENCY, clamped);
    this.searchConcurrency = clamped;
    this.concurrencyDraft = `${clamped}`;
    this.concurrencyModalVisible = false;
    this.toast(`搜索并发已设为 ${clamped}`);
  }

  private handleChangeWallpaper(): void {
    if (this.changingWallpaper) {
      return;
    }
    this.changingWallpaper = true;
    WallpaperService.changeWallpaper().then((): void => {
      this.changingWallpaper = false;
      this.toast('壁纸已更换');
    }).catch((err: Object): void => {
      this.changingWallpaper = false;
      this.toast(`换壁纸失败：${describeError(err)}`);
    });
  }

  private handleClearPanCookie(drive: string, label: string): void {
    this.panCookieModalVisible = false;
    SourceService.clearPanCookies(drive).then((ok: boolean): void => {
      this.toast(ok ? `已清理${label} Cookie` : '未连接 Spider 代理或清理失败');
    }).catch((): void => {
      this.toast('清理失败');
    });
  }

  private currentConfigLabel(): string {
    if (this.apiUrl.length === 0) {
      return '未配置';
    }
    return ApiConfig.configDisplayName(this.apiUrl);
  }

  private currentRepoLabel(): string {
    if (this.repos.length === 0) {
      return '默认线路';
    }
    const found: MultiRepoEntry | undefined = this.repos.find(
      (r: MultiRepoEntry): boolean => r.url.trim() === this.apiUrl.trim()
    );
    return found !== undefined && found.name.length > 0 ? found.name : `${this.repos.length} 条线路`;
  }

  private currentLiveLabel(): string {
    const saved: string = this.liveApiUrl.trim();
    if (saved.length > 0) {
      const matched = ApiConfig.liveSourceOptions.find(
        (o): boolean => o.url.trim() === saved
      );
      if (matched !== undefined && matched.name.trim().length > 0) {
        return matched.name.trim();
      }
      return saved;
    }
    const selected = ApiConfig.selectedLiveSource();
    if (selected.url.trim().length > 0) {
      return selected.name.trim().length > 0 ? selected.name.trim() : selected.url.trim();
    }
    return '未配置';
  }

  /** 像素级对齐 iOS 2.0 `TVBoxSettingTileButton`：左白字标题 + 右灰字值 + `>` 箭头 */
  @Builder
  private settingTile(title: string, value: string, valueColor: string, onTap: () => void) {
    Row({ space: 6 }) {
      Text(title)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .maxLines(1)
      Text(value)
        .fontSize(13)
        .fontColor(valueColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.End)
        .layoutWeight(1)
      Text('>')
        .fontSize(13)
        .fontColor('#8A909E')
    }
    .width('100%')
    .height(44)
    .padding({ left: 14, right: 12 })
    .backgroundColor('#CC14161B')
    .borderRadius(8)
    .border({ width: 0.8, color: '#26FFFFFF' })
    .focusable(true)
    .onClick(() => onTap())
  }

  @Builder
  private concurrencyPresetBtn(val: number) {
    Button(`${val}`)
      .layoutWeight(1)
      .height(36)
      .fontSize(13)
      .fontColor('#FFFFFF')
      .backgroundColor(this.searchConcurrency === val ? '#1890FF' : '#6C717A')
      .borderRadius(8)
      .onClick(() => this.applyConcurrency(val))
  }

  @Builder
  private panDriveBtn(drive: string, label: string) {
    Button(label)
      .width('100%')
      .height(40)
      .fontSize(14)
      .fontColor('#FFFFFF')
      .backgroundColor('#6C717A')
      .borderRadius(8)
      .onClick(() => this.handleClearPanCookie(drive, label))
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperBackground()

        Column({ space: 10 }) {
          // 顶栏：左「设置」+ 右圆形深灰关闭按钮 ✕（像素级对齐 `compare_ios_settings.png`）
          Row() {
            Text('设置')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
            Blank()
            Button('✕')
              .width(38)
              .height(38)
              .fontSize(16)
              .fontColor('#FFFFFF')
              .backgroundColor('#2B2E36')
              .border({ width: 0.8, color: '#33FFFFFF' })
              .borderRadius(19)
              .padding(0)
              .onClick((): void => {
                RouterModule.pop();
              })
          }
          .width('100%')
          .height(46)

          Scroll() {
            Column({ space: 10 }) {
              // 上部 2 列宽条区
              Grid() {
                GridItem() {
                  this.settingTile('配置地址', this.currentConfigLabel(), '#B8C0D0', () => {
                    this.configDialogVisible = true;
                  })
                }
                GridItem() {
                  this.settingTile('线路切换', this.currentRepoLabel(), '#B8C0D0', () => {
                    this.syncAllState();
                    this.routePickerVisible = true;
                  })
                }
                GridItem() {
                  this.settingTile('Spider代理', this.spiderProxyUrl || '未配置', '#B8C0D0', () => {
                    this.openTextInput('Spider 代理地址', '例如 http://192.168.1.10:9978',
                      HawkConfig.SPIDER_PROXY_URL, this.spiderProxyUrl);
                  })
                }
                GridItem() {
                  this.settingTile('直播地址', this.currentLiveLabel(), '#B8C0D0', () => {
                    this.openTextInput('直播地址', '留空则跟随点播接口里的 lives',
                      HawkConfig.LIVE_API_URL, this.liveApiUrl);
                  })
                }
              }
              .columnsTemplate('1fr 1fr')
              .columnsGap(8)
              .rowsGap(8)
              .width('100%')

              // 下部 4 列紧凑功能网格区（全部左右单行 `标题 + 值 >`）
              Grid() {
                GridItem() {
                  this.settingTile('首页数据源', this.homeSourceName, '#B8C0D0', () => {
                    this.syncAllState();
                    this.sourcePickerVisible = true;
                  })
                }
                GridItem() {
                  this.settingTile('首页推荐', HOME_REC_LABELS[this.homeRecIndex], '#B8C0D0', () => {
                    this.openOptionModal('home_rec', '首页推荐', HOME_REC_LABELS, this.homeRecIndex);
                  })
                }
                GridItem() {
                  this.settingTile('搜索展示', SEARCH_VIEW_LABELS[this.searchViewIndex], '#B8C0D0', () => {
                    this.openOptionModal('search_view', '搜索展示', SEARCH_VIEW_LABELS, this.searchViewIndex);
                  })
                }
                GridItem() {
                  this.settingTile('搜索并发', `${this.searchConcurrency}`, '#91CAFF', () => {
                    this.concurrencyDraft = `${this.searchConcurrency}`;
                    this.concurrencyModalVisible = true;
                  })
                }
                GridItem() {
                  this.settingTile('换张壁纸', this.changingWallpaper ? '拉取中…' : '', '#B8C0D0', () => {
                    this.handleChangeWallpaper();
                  })
                }
                GridItem() {
                  this.settingTile('重置壁纸', '', '#B8C0D0', () => {
                    WallpaperService.resetWallpaper();
                    this.toast('已重置为默认壁纸');
                  })
                }
                GridItem() {
                  this.settingTile('弹幕开关', this.danmakuEnabled ? '开启' : '关闭', '#B8C0D0', () => {
                    this.openOptionModal('danmaku', '弹幕开关', ['开启', '关闭'], this.danmakuEnabled ? 0 : 1);
                  })
                }
                GridItem() {
                  this.settingTile('播放器', playerEngineTitle(this.playerEngine), '#91CAFF', () => {
                    const idx: number = this.playerEngine === PlayerEngine.FFmpeg ? 1 : 0;
                    this.openOptionModal('player_engine', '播放器选择', PLAYER_ENGINE_LABELS, idx);
                  })
                }
                GridItem() {
                  this.settingTile('画面缩放', SCALE_LABELS[this.scaleIndex], '#B8C0D0', () => {
                    this.openOptionModal('scale', '画面缩放', SCALE_LABELS, this.scaleIndex);
                  })
                }
                GridItem() {
                  this.settingTile('快进步长', `${this.fastStepSec}秒`, '#B8C0D0', () => {
                    const idx: number = Math.max(0, STEP_VALUES.indexOf(this.fastStepSec));
                    this.openOptionModal('step', '快进步长', STEP_LABELS, idx);
                  })
                }
                GridItem() {
                  this.settingTile('超时换源', `${this.timeoutSwitchSec}s`, '#B8C0D0', () => {
                    const idx: number = Math.max(0, TIMEOUT_VALUES.indexOf(this.timeoutSwitchSec));
                    this.openOptionModal('timeout', '超时换源', TIMEOUT_LABELS, idx);
                  })
                }
                GridItem() {
                  this.settingTile('安全DNS', DOH_LABELS[this.dohIndex], '#B8C0D0', () => {
                    this.openOptionModal('doh', '安全 DNS', DOH_LABELS, this.dohIndex);
                  })
                }
                GridItem() {
                  this.settingTile('阿里云盘', this.aliyunToken.length > 0 ? '已配置' : '未配置', '#B8C0D0', () => {
                    this.openTextInput('阿里云盘 Token', '输入 32 位 refresh_token',
                      HawkConfig.ALIYUN_TOKEN, this.aliyunToken);
                  })
                }
                GridItem() {
                  this.settingTile('历史记录', `${this.historyLimit}条`, '#B8C0D0', () => {
                    const idx: number = Math.max(0, HISTORY_VALUES.indexOf(this.historyLimit));
                    this.openOptionModal('history', '历史记录上限', HISTORY_LABELS, idx);
                  })
                }
                GridItem() {
                  this.settingTile('清空历史', '', '#B8C0D0', () => {
                    this.clearHistoryConfirmVisible = true;
                  })
                }
                GridItem() {
                  this.settingTile('清空缓存', '', '#B8C0D0', () => {
                    ImageLoader.clearImageCache();
                    this.toast('缓存已清空');
                  })
                }
                GridItem() {
                  this.settingTile('清理网盘', 'Cookie', '#B8C0D0', () => {
                    this.panCookieModalVisible = true;
                  })
                }
                GridItem() {
                  this.settingTile('运行日志', 'v2.0.0', '#B8C0D0', () => {
                    RouterModule.push(RouteName.LOG);
                  })
                }
              }
              .columnsTemplate('1fr 1fr 1fr 1fr')
              .columnsGap(8)
              .rowsGap(8)
              .width('100%')
            }
            .width('100%')
            .padding({ bottom: 16 })
          }
          .layoutWeight(1)
          .align(Alignment.TopStart)
          .scrollBar(BarState.Off)
        }
        .width('100%')
        .height('100%')
        .padding({ left: 26, right: 26, top: 14, bottom: 12 })

        // 1. 居中白色配置弹窗（像素级对齐 `compare_ios_config.png`）
        if (this.configDialogVisible) {
          ConfigManageDialog({
            onDismiss: (): void => {
              this.configDialogVisible = false;
            },
            onApplied: (): void => {
              this.syncAllState();
            }
          })
        }

        // 2. 居中白色线路弹窗
        if (this.routePickerVisible) {
          RoutePickerDialog({
            repos: this.repos,
            currentUrl: this.apiUrl,
            onSelect: (repo: MultiRepoEntry): void => {
              this.routePickerVisible = false;
              ApiConfig.applyRepo(repo.url);
              this.syncAllState();
              this.toast(`正在切换线路：${repo.name || '默认线路'}`);
            },
            onManage: (): void => {
              this.routePickerVisible = false;
              RouterModule.push(RouteName.REPO);
            },
            onDismiss: (): void => {
              this.routePickerVisible = false;
            }
          })
        }

        // 3. 居中白色首页数据源弹窗
        if (this.sourcePickerVisible) {
          SourcePickerDialog({
            sources: this.sources,
            currentKey: this.currentSourceKey,
            onSelect: (source: SourceBean): void => {
              this.sourcePickerVisible = false;
              ApiConfig.setHomeSource(source);
              this.syncAllState();
              AppEvents.post(CONFIG_DID_RELOAD);
              this.toast(`已切换首页数据源：${source.name}`);
            },
            onDismiss: (): void => {
              this.sourcePickerVisible = false;
            }
          })
        }

        // 4. 居中白色选项弹窗（像素级对齐 `compare_ios_settings_option.png`：蓝底橙勾 + 灰底白字）
        if (this.optionModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#8C000000')
              .onClick((): void => {
                this.optionModalVisible = false;
              })

            Column({ space: 10 }) {
              Text(this.optionModalTitle)
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')
                .margin({ bottom: 6 })

              ForEach(this.optionModalItems, (label: string, idx: number) => {
                Stack({ alignContent: Alignment.Center }) {
                  Row() {
                    Text(label)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#FFFFFF')
                      .textAlign(TextAlign.Center)
                      .width('100%')
                  }
                  .width('100%')
                  .height(44)
                  .backgroundColor(idx === this.optionModalSelected ? '#1890FF' : '#6C717A')
                  .borderRadius(8)

                  if (idx === this.optionModalSelected) {
                    Text('✓')
                      .fontSize(12)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#FFFFFF')
                      .textAlign(TextAlign.Center)
                      .width(22)
                      .height(22)
                      .borderRadius(11)
                      .backgroundColor('#FA8C16')
                      .position({ right: 14, top: 11 })
                  }
                }
                .width('100%')
                .height(44)
                .onClick((): void => this.selectOption(idx))
              }, (label: string, idx: number): string => `${idx}_${label}`)
            }
            .width('44%')
            .constraintSize({ minWidth: 320, maxWidth: 460 })
            .padding({ left: 20, right: 20, top: 20, bottom: 20 })
            .backgroundColor('#FFFFFF')
            .borderRadius(14)
            .shadow({ radius: 24, color: '#66000000', offsetX: 0, offsetY: 8 })
          }
          .width('100%')
          .height('100%')
        }

        // 5. 居中白色文本输入弹窗
        if (this.inputModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#8C000000')
              .onClick((): void => {
                this.inputModalVisible = false;
              })

            Column({ space: 14 }) {
              Text(this.inputModalTitle)
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')

              TextInput({ placeholder: this.inputModalHint, text: this.inputModalValue })
                .width('100%')
                .height(42)
                .fontSize(14)
                .fontColor('#1F2329')
                .placeholderColor('#9AA0AE')
                .backgroundColor('#F2F4F7')
                .borderRadius(8)
                .padding({ left: 12, right: 12 })
                .cancelButton({ style: CancelButtonStyle.INPUT })
                .onChange((val: string): void => {
                  this.inputModalValue = val;
                })

              Row({ space: 10 }) {
                Button('取消')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#6C717A')
                  .borderRadius(8)
                  .onClick((): void => {
                    this.inputModalVisible = false;
                  })
                Button('清空')
                  .width(84)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#1F2329')
                  .backgroundColor('#E5E7EB')
                  .borderRadius(8)
                  .onClick((): void => {
                    this.inputModalValue = '';
                  })
                Button('确定')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#1890FF')
                  .borderRadius(8)
                  .onClick((): void => this.saveTextInput())
              }
              .width('100%')
            }
            .width('46%')
            .constraintSize({ minWidth: 340, maxWidth: 480 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(14)
          }
          .width('100%')
          .height('100%')
        }

        // 6. 搜索并发自定义弹窗
        if (this.concurrencyModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#8C000000')
              .onClick((): void => {
                this.concurrencyModalVisible = false;
              })

            Column({ space: 14 }) {
              Text('搜索并发（1 ~ 32）')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')

              Row({ space: 8 }) {
                this.concurrencyPresetBtn(4)
                this.concurrencyPresetBtn(8)
                this.concurrencyPresetBtn(12)
                this.concurrencyPresetBtn(16)
                this.concurrencyPresetBtn(24)
                this.concurrencyPresetBtn(32)
              }
              .width('100%')

              Row({ space: 10 }) {
                TextInput({ placeholder: '输入 1~32', text: this.concurrencyDraft })
                  .type(InputType.Number)
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#1F2329')
                  .backgroundColor('#F2F4F7')
                  .borderRadius(8)
                  .padding({ left: 12, right: 12 })
                  .onChange((val: string): void => {
                    this.concurrencyDraft = val;
                  })
                Button('确定')
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#1890FF')
                  .borderRadius(8)
                  .padding({ left: 18, right: 18 })
                  .onClick((): void => {
                    const parsed: number = parseInt(this.concurrencyDraft, 10);
                    if (isNaN(parsed) || parsed < 1 || parsed > 32) {
                      this.toast('请输入 1 到 32 之间的整数');
                      return;
                    }
                    this.applyConcurrency(parsed);
                  })
              }
              .width('100%')
            }
            .width('46%')
            .constraintSize({ minWidth: 340, maxWidth: 460 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(14)
          }
          .width('100%')
          .height('100%')
        }

        // 7. 清理网盘 Cookie 弹窗
        if (this.panCookieModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#8C000000')
              .onClick((): void => {
                this.panCookieModalVisible = false;
              })

            Column({ space: 10 }) {
              Text('清理网盘 Cookie')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')

              Grid() {
                GridItem() { this.panDriveBtn('all', '全部网盘') }
                GridItem() { this.panDriveBtn('quark', '夸克网盘') }
                GridItem() { this.panDriveBtn('uc', 'UC 网盘') }
                GridItem() { this.panDriveBtn('ali', '阿里云盘') }
                GridItem() { this.panDriveBtn('115', '115 网盘') }
                GridItem() { this.panDriveBtn('123', '123 网盘') }
              }
              .columnsTemplate('1fr 1fr')
              .columnsGap(8)
              .rowsGap(8)
              .width('100%')
            }
            .width('42%')
            .constraintSize({ minWidth: 320, maxWidth: 420 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(14)
          }
          .width('100%')
          .height('100%')
        }

        // 8. 清空历史确认弹窗
        if (this.clearHistoryConfirmVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#8C000000')
              .onClick((): void => {
                this.clearHistoryConfirmVisible = false;
              })

            Column({ space: 14 }) {
              Text('确认清空全部观看历史？')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')
              Row({ space: 10 }) {
                Button('取消')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#6C717A')
                  .borderRadius(8)
                  .onClick((): void => {
                    this.clearHistoryConfirmVisible = false;
                  })
                Button('确认清空')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#D93025')
                  .borderRadius(8)
                  .onClick((): void => {
                    this.clearHistoryConfirmVisible = false;
                    DataStore.clearHistory();
                    this.toast('历史记录已清空');
                  })
              }
              .width('100%')
            }
            .width('40%')
            .constraintSize({ minWidth: 300, maxWidth: 400 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(14)
          }
          .width('100%')
          .height('100%')
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
    }
    .hideTitleBar(true)
    .backgroundColor('#000000')
  }
}

@Builder
export function settingsPage(_param: Object) {
  SettingsPage()
}
