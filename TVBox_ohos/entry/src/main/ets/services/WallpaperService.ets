/**
 * services/WallpaperService.ets — 影视仓动态壁纸管理，对齐 iOS `WallpaperManager.swift`。
 *
 * - 支持从配置中的 `wallpaper` URL 拉取最新图片并落盘至 `filesDir/wallpaper.img`；
 * - 「换张壁纸」自动附加防缓存参数 `_t=<timestamp>`，下载成功后覆盖本地文件并广播 `WALLPAPER_DID_CHANGE`；
 * - 「重置壁纸」删除本地壁纸并记录重置标记，恢复默认深黑底色，直到用户手动再次切换壁纸；
 * - 冷启动配置加载完成后自动按需拉取一次默认壁纸（若用户未重置且尚未缓存）。
 */

import { fileIo } from '@kit.CoreFileKit';
import { ApiConfig } from './ApiConfig';
import { Prefs } from './Preferences';
import { Paths } from './Paths';
import { NetworkManager, describeError } from './Http';
import { LogManager } from './Log';
import { AppEvents, WALLPAPER_DID_CHANGE } from './AppEvents';

const KEY_WALLPAPER_RESET: string = 'wallpaper_user_reset';
const KEY_WALLPAPER_VERSION: string = 'wallpaper_version';
const WALLPAPER_FILE_NAME: string = 'wallpaper.img';

export const STORAGE_KEY_WALLPAPER_VERSION: string = 'wallpaperVersion';

class WallpaperServiceImpl {
  private loading: boolean = false;

  get filePath(): string {
    const dir: string = Paths.filesDir;
    if (dir.length === 0) {
      return '';
    }
    return `${dir}/${WALLPAPER_FILE_NAME}`;
  }

  get fileUri(): string {
    const p: string = this.filePath;
    if (p.length === 0 || !this.hasWallpaper) {
      return '';
    }
    // 追加 query 版本号确保 ArkUI Image 组件在同名文件覆盖后立刻重载
    return `file://${p}?v=${this.version}`;
  }

  get hasWallpaper(): boolean {
    if (Prefs.getBool(KEY_WALLPAPER_RESET, false)) {
      return false;
    }
    const p: string = this.filePath;
    return p.length > 0 && Paths.exists(p) && Paths.sizeOf(p) > 256;
  }

  get version(): number {
    return Prefs.getInt(KEY_WALLPAPER_VERSION, 0);
  }

  get configuredUrl(): string {
    const u: string = ApiConfig.wallpaper.trim();
    if (u.startsWith('http://') || u.startsWith('https://')) {
      return u;
    }
    return '';
  }

  get isLoading(): boolean {
    return this.loading;
  }

  /** 启动初始化阶段同步版本号到 AppStorage。 */
  syncStorage(): void {
    try {
      AppStorage.setOrCreate(STORAGE_KEY_WALLPAPER_VERSION, this.version);
    } catch (_err) {
      // ignore
    }
  }

  /** 配置加载完成后按需自动拉取一次壁纸（仅当未主动重置且本地尚无壁纸时）。 */
  ensureInitialWallpaper(): void {
    if (Prefs.getBool(KEY_WALLPAPER_RESET, false)) {
      return;
    }
    if (this.hasWallpaper) {
      this.syncStorage();
      return;
    }
    if (this.configuredUrl.length === 0) {
      return;
    }
    this.changeWallpaper().catch((err: Object): void => {
      LogManager.logDebug(`[Wallpaper] 首次自动拉取壁纸跳过: ${describeError(err)}`);
    });
  }

  /** 换张壁纸：强制跳过缓存拉取新图片并落盘。 */
  async changeWallpaper(): Promise<boolean> {
    const baseUrl: string = this.configuredUrl;
    if (baseUrl.length === 0) {
      throw new Error('当前配置未提供壁纸地址');
    }
    const dest: string = this.filePath;
    if (dest.length === 0) {
      throw new Error('本地存储目录尚未就绪');
    }
    if (this.loading) {
      return false;
    }
    this.loading = true;
    try {
      const sep: string = baseUrl.includes('?') ? '&' : '?';
      const fetchUrl: string = `${baseUrl}${sep}_t=${Date.now()}`;
      const buf: ArrayBuffer = await NetworkManager.getData(fetchUrl, { retries: 1 });
      if (buf.byteLength < 256) {
        throw new Error('壁纸图片数据异常');
      }
      const tmpPath: string = `${dest}.tmp`;
      const f = fileIo.openSync(tmpPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      try {
        fileIo.writeSync(f.fd, buf);
      } finally {
        fileIo.closeSync(f);
      }
      try {
        if (Paths.exists(dest)) {
          fileIo.unlinkSync(dest);
        }
      } catch (_e) {
        // ignore
      }
      fileIo.renameSync(tmpPath, dest);
      Prefs.setBool(KEY_WALLPAPER_RESET, false);
      const nextVer: number = this.version + 1;
      Prefs.setInt(KEY_WALLPAPER_VERSION, nextVer);
      this.syncStorage();
      AppEvents.post(WALLPAPER_DID_CHANGE);
      LogManager.logInfo(`[Wallpaper] 壁纸已更新 (${Math.round(buf.byteLength / 1024)}KB)`);
      return true;
    } finally {
      this.loading = false;
    }
  }

  /** 重置壁纸：删除本地缓存图片并恢复默认深黑主题底色。 */
  resetWallpaper(): void {
    const dest: string = this.filePath;
    if (dest.length > 0 && Paths.exists(dest)) {
      try {
        fileIo.unlinkSync(dest);
      } catch (_e) {
        // ignore
      }
    }
    Prefs.setBool(KEY_WALLPAPER_RESET, true);
    const nextVer: number = this.version + 1;
    Prefs.setInt(KEY_WALLPAPER_VERSION, nextVer);
    this.syncStorage();
    AppEvents.post(WALLPAPER_DID_CHANGE);
    LogManager.logInfo('[Wallpaper] 已重置为默认壁纸');
  }
}

export const WallpaperService: WallpaperServiceImpl = new WallpaperServiceImpl();
