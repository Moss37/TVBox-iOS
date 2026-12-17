/**
 * services/Paths.ets — 沙箱目录集中处，供下载 / 本地源 / 图片缓存 / 解压共用。
 *
 * iOS 侧这些路径散在各处（`DownloadManager.downloadsDirectory` 拿 Documents/下载、
 * 阅读器自己拼 tmp 目录）。鸿蒙侧 `filesDir`/`cacheDir` 只能从 `UIAbilityContext` 拿，
 * 每个服务各自存一份 context 既啰嗦又容易出现「init 早于赋值」的空路径，所以收在这里，
 * 由 Bootstrap 在启动第 1 步之后调一次 `Paths.init(context)`。
 *
 * 目录语义：
 * - `filesDir`   持久（收藏/历史 json 也在这，DataStore 自己存了一份）
 * - `cacheDir`   系统可回收，放解压中间产物、图片落盘缓存
 * - `downloadsDir` = `filesDir/下载`，对齐 iOS 的 Documents/下载；本地源（csp_Local）的浏览根
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';

/** 下载目录名，与 iOS 完全一致（用户在文件管理里看到的就是这个名字）。 */
const DOWNLOADS_DIR_NAME: string = '下载';

class PathsImpl {
  private files: string = '';
  private caches: string = '';
  private ctx: common.UIAbilityContext | null = null;

  /** Bootstrap 早期调用一次；重复调用只是覆盖同样的值，无副作用。 */
  init(context: common.UIAbilityContext): void {
    this.ctx = context;
    this.files = context.filesDir;
    this.caches = context.cacheDir;
  }

  /**
   * 真实 context，给必须拿 context 的系统 API 用（`request.agent.create` 等）。
   * 收在这里是为了让「启动时 init 一次」这件事只有一处：各服务再各存一份 context
   * 就会出现「谁先初始化」的空指针问题。未 init 时返回 null，调用方应直接放弃。
   */
  get context(): common.UIAbilityContext | null {
    return this.ctx;
  }

  get filesDir(): string {
    return this.files;
  }

  get cacheDir(): string {
    return this.caches;
  }

  /**
   * 下载目录，取用时才建（对齐 iOS `downloadsDirectory` 的 lazy createDirectory）。
   * 未 init 时返回空串 —— 调用方拿到空串应当直接放弃，而不是往根目录写。
   */
  get downloadsDir(): string {
    if (this.files.length === 0) {
      return '';
    }
    const dir: string = `${this.files}/${DOWNLOADS_DIR_NAME}`;
    this.ensureDir(dir);
    return dir;
  }

  /** 解压 / 图片等中间产物目录：cacheDir/tmp/<name>，系统内存紧张时可被回收。 */
  tempDir(name: string): string {
    if (this.caches.length === 0) {
      return '';
    }
    const dir: string = `${this.caches}/tmp/${name}`;
    this.ensureDir(dir);
    return dir;
  }

  /** 递归建目录；已存在视为成功。 */
  ensureDir(dir: string): boolean {
    if (dir.length === 0) {
      return false;
    }
    try {
      if (fileIo.accessSync(dir)) {
        return true;
      }
    } catch (err) {
      // accessSync 抛错等同「不存在」，继续往下建。
    }
    try {
      fileIo.mkdirSync(dir, true);
      return true;
    } catch (err) {
      // 并发建同一目录时后手会拿到 EEXIST，再确认一次。
      try {
        return fileIo.accessSync(dir);
      } catch (err2) {
        return false;
      }
    }
  }

  /** 路径末段（对齐 `URL.lastPathComponent`），结尾斜杠会先去掉。 */
  lastComponent(path: string): string {
    let p: string = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    const i: number = p.lastIndexOf('/');
    return i >= 0 ? p.substring(i + 1) : p;
  }

  /** 去掉末段（对齐 `deletingLastPathComponent`）；只有一段时返回空串。 */
  parentOf(path: string): string {
    let p: string = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    const i: number = p.lastIndexOf('/');
    return i > 0 ? p.substring(0, i) : '';
  }

  /**
   * 文件名合法化：换掉路径分隔符与控制字符，避免下载文件名带 `/` 时穿目录，
   * 也是解压时的路径穿越（`../`）第一道闸。
   */
  safeFileName(raw: string): string {
    let out: string = '';
    for (const ch of raw) {
      const code: number = ch.charCodeAt(0);
      if (ch === '/' || ch === '\\' || ch === ':' || code < 0x20) {
        out += '_';
      } else {
        out += ch;
      }
    }
    const t: string = out.trim();
    if (t.length === 0 || t === '.' || t === '..') {
      return 'file';
    }
    return t.length > 120 ? t.substring(0, 120) : t;
  }

  /** 文件是否存在（同步，异常一律当不存在）。 */
  exists(path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    try {
      return fileIo.accessSync(path);
    } catch (err) {
      return false;
    }
  }

  /** 文件大小；不存在或出错返回 0。 */
  sizeOf(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (err) {
      return 0;
    }
  }
}

/** 全局单例。Bootstrap 负责 init，其余服务直接读。 */
export const Paths: PathsImpl = new PathsImpl();
