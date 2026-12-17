/**
 * components/WallpaperBackground.ets — 全局底层壁纸组件，对齐 iOS 2.0 `WallpaperBackground`。
 *
 * - 当存在已下载的动态壁纸且用户未重置时，平铺铺满整个窗口并叠加 `rgba(0,0,0,0.58)` 暗化蒙层；
 * - 否则回落为纯色 `Theme.bg`（`#0F1115`）；
 * - 监听 `WALLPAPER_DID_CHANGE` 与 `STORAGE_KEY_WALLPAPER_VERSION`，换壁纸/重置壁纸实时无感生效。
 */

import { AppTheme } from '../common/Theme';
import { WallpaperService, STORAGE_KEY_WALLPAPER_VERSION } from '../services/WallpaperService';
import { AppEvents, EventToken, WALLPAPER_DID_CHANGE } from '../services/AppEvents';

@Component
export struct WallpaperBackground {
  @StorageLink(STORAGE_KEY_WALLPAPER_VERSION) @Watch('onVersionChange') wallpaperVer: number = 0;
  @State private uri: string = '';
  private token: EventToken = 0;

  aboutToAppear(): void {
    this.refreshUri();
    this.token = AppEvents.on(WALLPAPER_DID_CHANGE, (): void => {
      this.refreshUri();
    });
  }

  aboutToDisappear(): void {
    if (this.token !== 0) {
      AppEvents.off(WALLPAPER_DID_CHANGE, this.token);
      this.token = 0;
    }
  }

  private onVersionChange(): void {
    this.refreshUri();
  }

  private refreshUri(): void {
    this.uri = WallpaperService.fileUri;
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(AppTheme.BG)

      if (this.uri.length > 0) {
        Image(this.uri)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .syncLoad(false)

        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#94000000')
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
  }
}
