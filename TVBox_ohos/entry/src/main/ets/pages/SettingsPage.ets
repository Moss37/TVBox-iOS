import { promptAction } from '@kit.ArkUI';
import { ApiConfig } from '../services/ApiConfig';
import { AppEvents, CONFIG_DID_RELOAD, HOME_RECOMMENDATION_DID_CHANGE } from '../services/AppEvents';
import { DanmakuService } from '../services/DanmakuService';
import { DataStore } from '../services/DataStore';
import { describeError } from '../services/Http';
import { ImageLoader } from '../services/ImageLoader';
import { HawkConfig, SourceBean } from '../services/Models';
import { Prefs } from '../services/Preferences';
import { SourceService } from '../services/SourceService';
import { WallpaperService } from '../services/WallpaperService';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { SourcePickerDialog } from '../components/SourcePickerDialog';
import { WallpaperBackground } from '../components/WallpaperBackground';

const HOME_REC_LABELS: string[] = ['豆瓣热播', '站点推荐', '观看历史'];
const SEARCH_VIEW_LABELS: string[] = ['缩略图', '文字列表'];
const SCALE_LABELS: string[] = ['默认', '铺满', '16:9', '4:3'];
const STEP_OPTIONS: number[] = [5, 10, 15, 30, 60];
const TIMEOUT_OPTIONS: number[] = [5, 10, 15, 30];
const DOH_LABELS: string[] = ['关闭', '腾讯 DoH', '阿里 DoH', '360 DoH'];
const HISTORY_LIMITS: number[] = [20, 50, 100, 200];

/**
 * 影视仓 2.0 网格设置页，完全对齐 iOS 2.0 `SettingsViewController.swift`：
 * - 底层挂载全局 `WallpaperBackground`；
 * - 上部 2 列宽条卡片：配置地址 / 线路切换 / Spider 代理 / 直播地址；
 * - 下部 4 列紧凑功能网格：首页数据源、首页推荐、搜索展示、搜索并发（预设+自定义 1~32）、
 *   换张壁纸、重置壁纸、弹幕开关、画面缩放、快进步长、超时换源、安全 DNS、历史上限、
 *   阿里云盘 Token、清理网盘 Cookie、清空历史记录、清空图片缓存、运行日志、版本信息。
 */
@Component
struct SettingsPage {
  @State private apiUrl: string = '';
  @State private spiderProxyUrl: string = '';
  @State private liveApiUrl: string = '';
  @State private aliyunToken: string = '';
  @State private homeSourceName: string = '未选择';
  @State private homeRecIndex: number = 0;
  @State private searchViewIndex: number = 0;
  @State private searchConcurrency: number = 16;
  @State private danmakuEnabled: boolean = true;
  @State private scaleIndex: number = 0;
  @State private fastStepSec: number = 15;
  @State private timeoutSwitchSec: number = 10;
  @State private dohIndex: number = 0;
  @State private historyLimit: number = 100;
  @State private repoCount: number = 0;
  @State private changingWallpaper: boolean = false;

  // 弹窗状态
  @State private sourcePickerVisible: boolean = false;
  @State private sources: SourceBean[] = [];
  @State private currentSourceKey: string = '';

  @State private inputModalVisible: boolean = false;
  @State private inputModalTitle: string = '';
  @State private inputModalHint: string = '';
  @State private inputModalValue: string = '';
  @State private inputModalKey: string = '';

  @State private concurrencyModalVisible: boolean = false;
  @State private concurrencyDraft: string = '16';
  @State private panCookieModalVisible: boolean = false;
  @State private clearHistoryConfirmVisible: boolean = false;

  aboutToAppear(): void {
    this.syncAllState();
  }

  private syncAllState(): void {
    this.apiUrl = Prefs.getString(HawkConfig.API_URL);
    this.spiderProxyUrl = Prefs.getString(HawkConfig.SPIDER_PROXY_URL);
    this.liveApiUrl = Prefs.getString(HawkConfig.LIVE_API_URL);
    this.aliyunToken = Prefs.getString(HawkConfig.ALIYUN_TOKEN);
    const home: SourceBean | null = ApiConfig.homeSourceBean;
    this.homeSourceName = home !== null && home.name.length > 0 ? home.name : '未选择';
    this.currentSourceKey = home !== null ? home.key : '';
    this.sources = ApiConfig.sourceBeanList.filter((s: SourceBean): boolean => s.isSupported);
    this.repoCount = ApiConfig.multiRepoList.length;
    this.homeRecIndex = Math.max(0, Math.min(2, Prefs.getInt(HawkConfig.HOME_REC, 0)));
    this.searchViewIndex = Math.max(0, Math.min(1, Prefs.getInt(HawkConfig.SEARCH_VIEW, 0)));
    this.searchConcurrency = Math.max(1, Math.min(32, Prefs.getInt(HawkConfig.SEARCH_CONCURRENCY, 16)));
    this.danmakuEnabled = DanmakuService.enabled;
    this.scaleIndex = Math.max(0, Math.min(3, Prefs.getInt(HawkConfig.PLAY_SCALE, 0)));
    this.fastStepSec = Prefs.getInt(HawkConfig.PLAY_TIME_STEP, 15);
    this.timeoutSwitchSec = Prefs.getInt(HawkConfig.TIMEOUT_SWITCH_SOURCE, 10);
    this.dohIndex = Math.max(0, Math.min(3, Prefs.getInt(HawkConfig.DOH_URL, 0)));
    this.historyLimit = Prefs.getInt(HawkConfig.HISTORY_NUM, 100);
  }

  private toast(msg: string): void {
    try {
      promptAction.showToast({ message: msg });
    } catch (_e) {
      // ignore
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

  private handleResetWallpaper(): void {
    WallpaperService.resetWallpaper();
    this.toast('已重置为默认壁纸');
  }

  private handleClearPanCookie(drive: string, label: string): void {
    this.panCookieModalVisible = false;
    SourceService.clearPanCookies(drive).then((ok: boolean): void => {
      this.toast(ok ? `已清理${label} Cookie` : `未连接 Spider 代理或清理失败`);
    }).catch((): void => {
      this.toast('清理失败');
    });
  }

  @Builder
  private wideCard(title: string, value: string, onTap: () => void) {
    Row({ space: 12 }) {
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text(value.length > 0 ? value : '未配置')
        .fontSize(13)
        .fontColor('#B8C0D0')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.End)
        .layoutWeight(1)
      Text('›')
        .fontSize(16)
        .fontColor('#8A909E')
    }
    .width('100%')
    .height(54)
    .padding({ left: 16, right: 16 })
    .backgroundColor('#2B1C2029')
    .borderRadius(10)
    .border({ width: 0.5, color: '#2EFFFFFF' })
    .focusable(true)
    .onClick(() => onTap())
  }

  @Builder
  private gridTile(title: string, subtitle: string, highlight: boolean, onTap: () => void) {
    Column({ space: 5 }) {
      Text(title)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(subtitle)
        .fontSize(12)
        .fontColor(highlight ? '#91CAFF' : '#A7ADC2')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(68)
    .padding({ left: 12, right: 12 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#2B1C2029')
    .borderRadius(10)
    .border({ width: 0.5, color: '#2EFFFFFF' })
    .focusable(true)
    .onClick(() => onTap())
  }

  @Builder
  private concurrencyPresetBtn(val: number) {
    Button(`${val}`)
      .layoutWeight(1)
      .height(36)
      .fontSize(13)
      .fontWeight(this.searchConcurrency === val ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.searchConcurrency === val ? '#FFFFFF' : '#1F2329')
      .backgroundColor(this.searchConcurrency === val ? '#1890FF' : '#F0F2F5')
      .borderRadius(8)
      .onClick(() => this.applyConcurrency(val))
  }

  @Builder
  private panDriveBtn(drive: string, label: string) {
    Button(label)
      .width('100%')
      .height(38)
      .fontSize(13)
      .fontColor('#1F2329')
      .backgroundColor('#F2F4F7')
      .borderRadius(8)
      .onClick(() => this.handleClearPanCookie(drive, label))
  }

  build() {
    NavDestination() {
      Stack() {
        WallpaperBackground()

        Column({ space: 12 }) {
          // 顶部栏
          Row({ space: 12 }) {
            Button('‹ 返回')
              .height(36)
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor('#29FFFFFF')
              .borderRadius(18)
              .padding({ left: 14, right: 14 })
              .onClick((): void => {
                RouterModule.pop();
              })

            Text('设置')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .layoutWeight(1)

            Text('TVBox HarmonyOS 2.0.0')
              .fontSize(12)
              .fontColor('#91CAFF')
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .backgroundColor('#331890FF')
              .borderRadius(12)
          }
          .width('100%')

          Scroll() {
            Column({ space: 14 }) {
              // 上部：2 列宽条（配置地址 / 线路切换 / Spider 代理 / 直播地址）
              Grid() {
                GridItem() {
                  this.wideCard('配置地址', this.apiUrl, () => {
                    RouterModule.push(RouteName.CONFIG_HISTORY);
                  })
                }
                GridItem() {
                  this.wideCard('线路切换', this.repoCount > 0 ? `${this.repoCount} 条线路` : '单仓配置', () => {
                    RouterModule.push(RouteName.REPO);
                  })
                }
                GridItem() {
                  this.wideCard('Spider 代理', this.spiderProxyUrl || '未配置', () => {
                    this.openTextInput('Spider 代理地址', '例如 http://192.168.1.10:9978',
                      HawkConfig.SPIDER_PROXY_URL, this.spiderProxyUrl);
                  })
                }
                GridItem() {
                  this.wideCard('直播地址', this.liveApiUrl || '跟随点播配置', () => {
                    this.openTextInput('独立直播配置地址', '留空则跟随点播接口里的 lives',
                      HawkConfig.LIVE_API_URL, this.liveApiUrl);
                  })
                }
              }
              .columnsTemplate('1fr 1fr')
              .columnsGap(12)
              .rowsGap(10)
              .width('100%')

              // 下部：4 列紧凑功能网格
              Grid() {
                GridItem() {
                  this.gridTile('首页数据源', this.homeSourceName, true, () => {
                    this.syncAllState();
                    this.sourcePickerVisible = true;
                  })
                }
                GridItem() {
                  this.gridTile('首页推荐', HOME_REC_LABELS[this.homeRecIndex], false, () => {
                    this.homeRecIndex = (this.homeRecIndex + 1) % HOME_REC_LABELS.length;
                    Prefs.setInt(HawkConfig.HOME_REC, this.homeRecIndex);
                    AppEvents.post(HOME_RECOMMENDATION_DID_CHANGE);
                    this.toast(`首页推荐：${HOME_REC_LABELS[this.homeRecIndex]}`);
                  })
                }
                GridItem() {
                  this.gridTile('搜索展示', SEARCH_VIEW_LABELS[this.searchViewIndex], false, () => {
                    this.searchViewIndex = (this.searchViewIndex + 1) % SEARCH_VIEW_LABELS.length;
                    Prefs.setInt(HawkConfig.SEARCH_VIEW, this.searchViewIndex);
                    this.toast(`搜索展示：${SEARCH_VIEW_LABELS[this.searchViewIndex]}`);
                  })
                }
                GridItem() {
                  this.gridTile('搜索并发', `${this.searchConcurrency} 并发`, true, () => {
                    this.concurrencyDraft = `${this.searchConcurrency}`;
                    this.concurrencyModalVisible = true;
                  })
                }
                GridItem() {
                  this.gridTile('换张壁纸', this.changingWallpaper ? '拉取中…' : '随机动态壁纸', true, () => {
                    this.handleChangeWallpaper();
                  })
                }
                GridItem() {
                  this.gridTile('重置壁纸', '恢复默认深黑', false, () => {
                    this.handleResetWallpaper();
                  })
                }
                GridItem() {
                  this.gridTile('弹幕开关', this.danmakuEnabled ? '已开启' : '已关闭', this.danmakuEnabled, () => {
                    this.danmakuEnabled = !this.danmakuEnabled;
                    DanmakuService.enabled = this.danmakuEnabled;
                    this.toast(this.danmakuEnabled ? '弹幕已开启' : '弹幕已关闭');
                  })
                }
                GridItem() {
                  this.gridTile('画面缩放', SCALE_LABELS[this.scaleIndex], false, () => {
                    this.scaleIndex = (this.scaleIndex + 1) % SCALE_LABELS.length;
                    Prefs.setInt(HawkConfig.PLAY_SCALE, this.scaleIndex);
                    this.toast(`默认画面缩放：${SCALE_LABELS[this.scaleIndex]}`);
                  })
                }
                GridItem() {
                  this.gridTile('快进步长', `${this.fastStepSec} 秒`, false, () => {
                    const idx: number = STEP_OPTIONS.indexOf(this.fastStepSec);
                    this.fastStepSec = STEP_OPTIONS[(idx + 1) % STEP_OPTIONS.length];
                    Prefs.setInt(HawkConfig.PLAY_TIME_STEP, this.fastStepSec);
                    this.toast(`快进步长：${this.fastStepSec} 秒`);
                  })
                }
                GridItem() {
                  this.gridTile('超时换源', `${this.timeoutSwitchSec} 秒`, false, () => {
                    const idx: number = TIMEOUT_OPTIONS.indexOf(this.timeoutSwitchSec);
                    this.timeoutSwitchSec = TIMEOUT_OPTIONS[(idx + 1) % TIMEOUT_OPTIONS.length];
                    Prefs.setInt(HawkConfig.TIMEOUT_SWITCH_SOURCE, this.timeoutSwitchSec);
                    this.toast(`超时换源：${this.timeoutSwitchSec} 秒`);
                  })
                }
                GridItem() {
                  this.gridTile('安全 DNS', DOH_LABELS[this.dohIndex], this.dohIndex > 0, () => {
                    this.dohIndex = (this.dohIndex + 1) % DOH_LABELS.length;
                    Prefs.setInt(HawkConfig.DOH_URL, this.dohIndex);
                    this.toast(`安全 DNS：${DOH_LABELS[this.dohIndex]}`);
                  })
                }
                GridItem() {
                  this.gridTile('历史上限', `${this.historyLimit} 条`, false, () => {
                    const idx: number = HISTORY_LIMITS.indexOf(this.historyLimit);
                    this.historyLimit = HISTORY_LIMITS[(idx + 1) % HISTORY_LIMITS.length];
                    Prefs.setInt(HawkConfig.HISTORY_NUM, this.historyLimit);
                    this.toast(`历史记录上限：${this.historyLimit} 条`);
                  })
                }
                GridItem() {
                  this.gridTile('阿里云盘 Token', this.aliyunToken.length > 0 ? '已设置' : '未设置', false, () => {
                    this.openTextInput('阿里云盘 Refresh Token', '输入 32 位 refresh_token',
                      HawkConfig.ALIYUN_TOKEN, this.aliyunToken);
                  })
                }
                GridItem() {
                  this.gridTile('清理网盘 Cookie', '夸克/UC/阿里/115', false, () => {
                    this.panCookieModalVisible = true;
                  })
                }
                GridItem() {
                  this.gridTile('清空历史记录', '删除观看记录', false, () => {
                    this.clearHistoryConfirmVisible = true;
                  })
                }
                GridItem() {
                  this.gridTile('清空图片缓存', '释放内存缓存', false, () => {
                    ImageLoader.clearImageCache();
                    this.toast('图片缓存已清空');
                  })
                }
                GridItem() {
                  this.gridTile('运行日志', '查看调试输出', false, () => {
                    RouterModule.push(RouteName.LOG);
                  })
                }
                GridItem() {
                  this.gridTile('当前版本', 'v2.0.0', true, () => {
                    this.toast('TVBox HarmonyOS 2.0.0（对齐 iOS 2.0）');
                  })
                }
              }
              .columnsTemplate('1fr 1fr 1fr 1fr')
              .columnsGap(10)
              .rowsGap(10)
              .width('100%')
            }
            .width('100%')
            .padding({ bottom: 20 })
          }
          .layoutWeight(1)
          .align(Alignment.TopStart)
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)

        // 1. 首页数据源选择弹窗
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

        // 2. 通用文本输入弹窗
        if (this.inputModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#99000000')
              .onClick((): void => {
                this.inputModalVisible = false;
              })

            Column({ space: 14 }) {
              Text(this.inputModalTitle)
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')

              TextInput({ placeholder: this.inputModalHint, text: this.inputModalValue })
                .width('100%')
                .height(42)
                .fontSize(14)
                .fontColor('#1F2329')
                .placeholderColor('#9AA0AE')
                .backgroundColor('#F2F4F7')
                .borderRadius(10)
                .padding({ left: 12, right: 12 })
                .onChange((val: string): void => {
                  this.inputModalValue = val;
                })

              Row({ space: 10 }) {
                Button('取消')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#555B68')
                  .backgroundColor('#F0F2F5')
                  .borderRadius(10)
                  .onClick((): void => {
                    this.inputModalVisible = false;
                  })
                Button('保存')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#1890FF')
                  .borderRadius(10)
                  .onClick((): void => this.saveTextInput())
              }
              .width('100%')
            }
            .width('50%')
            .constraintSize({ minWidth: 340, maxWidth: 480 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(16)
          }
          .width('100%')
          .height('100%')
        }

        // 3. 搜索并发自定义弹窗（预设档位 + 1~32 自定义输入）
        if (this.concurrencyModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#99000000')
              .onClick((): void => {
                this.concurrencyModalVisible = false;
              })

            Column({ space: 14 }) {
              Text('搜索并发数（1 ~ 32）')
                .fontSize(18)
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
                  .borderRadius(10)
                  .padding({ left: 12, right: 12 })
                  .onChange((val: string): void => {
                    this.concurrencyDraft = val;
                  })
                Button('应用')
                  .height(40)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#1890FF')
                  .borderRadius(10)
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
            .width('48%')
            .constraintSize({ minWidth: 340, maxWidth: 460 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(16)
          }
          .width('100%')
          .height('100%')
        }

        // 4. 清理网盘 Cookie 弹窗
        if (this.panCookieModalVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#99000000')
              .onClick((): void => {
                this.panCookieModalVisible = false;
              })

            Column({ space: 10 }) {
              Text('选择要清理的网盘 Cookie')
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

              Button('取消')
                .width('100%')
                .height(36)
                .fontSize(13)
                .fontColor('#6E7585')
                .backgroundColor('#F7F8FA')
                .borderRadius(8)
                .onClick((): void => {
                  this.panCookieModalVisible = false;
                })
            }
            .width('44%')
            .constraintSize({ minWidth: 320, maxWidth: 420 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(16)
          }
          .width('100%')
          .height('100%')
        }

        // 5. 清空历史确认弹窗
        if (this.clearHistoryConfirmVisible) {
          Stack({ alignContent: Alignment.Center }) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#99000000')
              .onClick((): void => {
                this.clearHistoryConfirmVisible = false;
              })

            Column({ space: 14 }) {
              Text('确认清空全部观看历史？')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor('#1A1D24')
              Text('此操作不可恢复，收藏列表不受影响。')
                .fontSize(13)
                .fontColor('#6E7585')
              Row({ space: 10 }) {
                Button('取消')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(14)
                  .fontColor('#555B68')
                  .backgroundColor('#F0F2F5')
                  .borderRadius(10)
                  .onClick((): void => {
                    this.clearHistoryConfirmVisible = false;
                  })
                Button('确认清空')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor('#D93025')
                  .borderRadius(10)
                  .onClick((): void => {
                    this.clearHistoryConfirmVisible = false;
                    DataStore.clearHistory();
                    this.toast('历史记录已清空');
                  })
              }
              .width('100%')
            }
            .width('42%')
            .constraintSize({ minWidth: 300, maxWidth: 400 })
            .padding(20)
            .backgroundColor('#FFFFFF')
            .borderRadius(16)
          }
          .width('100%')
          .height('100%')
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
export function settingsPage(_param: Object) {
  SettingsPage()
}
