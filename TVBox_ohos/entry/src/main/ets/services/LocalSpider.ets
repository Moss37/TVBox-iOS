/**
 * services/LocalSpider.ets — 本地存储源（`type=3` + `api=csp_Local`），
 * 对齐 iOS `TVBoxCore/Services/FileServices.swift` 里的 `enum LocalSpider`（H1-4）。
 *
 * 为什么要特判：这类源在配置里写成 type=3（JAR/Spider），但 Spider 代理跑在服务器上，
 * 它访问的是**服务器**的文件系统。所以这里拦下来直接读本机沙箱，JSON 契约与
 * Android fty.jar 的 `com.github.catvod.spider.Local` 保持一致：
 *   homeContent → `class` 列出存储根、`list` 为空
 *   categoryContent(tid=路径) → 目录/文件列表
 *   detailContent(id=路径) → 单线路「播放」
 *   playerContent(flag, id=路径) → `file://` 直链
 * 这样上层的目录表格 / 文件分发完全复用，不需要为本地源写第二套 UI。
 *
 * 与 iOS 的差异：
 * 1. 浏览根是 `filesDir/下载`（iOS 是 Documents/下载）—— 鸿蒙沙箱没有「Documents」这一层。
 * 2. iOS 用 `URL(fileURLWithPath:)`/`resourceValues`，这里用 `fileIo.listFileSync`/`statSync`，
 *    全部同步：目录列举本来就快，异步化只会把 UI 逻辑搞复杂。
 * 3. 排序用自写的自然序比较（数字段按数值比），对齐 `localizedStandardCompare`
 *    的实际观感（`第2集` 排在 `第10集` 前面），比 `localeCompare` 更可控。
 */

import { fileIo } from '@kit.CoreFileKit';
import { SourceBean } from './Models';
import { Paths } from './Paths';
import { LogManager } from './Log';

/**
 * 空/普通列表响应：`pagecount=1` 让调用方立刻停止翻页（本地目录与网盘目录都不分页）。
 * 导出给 WebDAVSpider 复用 —— iOS 那边 LocalSpider / WebDAVSpider 各写了一份同样的 `listJSON`。
 */
export function listJson(list: Record<string, Object>[]): string {
  const o: Record<string, Object> = {};
  o['list'] = list;
  o['pagecount'] = 1;
  return JSON.stringify(o);
}

/** `yyyy/MM/dd HH:mm:ss`，对齐 iOS 的 DateFormatter（本地时区）。 */
export function formatFileTime(epochSeconds: number): string {
  if (epochSeconds <= 0) {
    return '';
  }
  const d: Date = new Date(epochSeconds * 1000);
  const p2 = (n: number): string => n < 10 ? `0${n}` : `${n}`;
  return `${d.getFullYear()}/${p2(d.getMonth() + 1)}/${p2(d.getDate())} ` +
    `${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}`;
}

/**
 * 自然序比较：把连续数字当一个数值比，其余按 code unit 比。
 * 对齐 `localizedStandardCompare` 最关键的那条特性（数字不按字典序）。
 */
export function naturalCompare(a: string, b: string): number {
  let i: number = 0;
  let j: number = 0;
  while (i < a.length && j < b.length) {
    const ca: string = a.charAt(i);
    const cb: string = b.charAt(j);
    const da: boolean = ca >= '0' && ca <= '9';
    const db: boolean = cb >= '0' && cb <= '9';
    if (da && db) {
      let si: number = i;
      let sj: number = j;
      while (i < a.length && a.charAt(i) >= '0' && a.charAt(i) <= '9') {
        i++;
      }
      while (j < b.length && b.charAt(j) >= '0' && b.charAt(j) <= '9') {
        j++;
      }
      // 用字符串长度先比，避免超长数字段溢出（去掉前导 0 后长者为大）。
      const na: string = a.substring(si, i).replace(/^0+(?=\d)/, '');
      const nb: string = b.substring(sj, j).replace(/^0+(?=\d)/, '');
      if (na.length !== nb.length) {
        return na.length < nb.length ? -1 : 1;
      }
      if (na !== nb) {
        return na < nb ? -1 : 1;
      }
      continue;
    }
    const la: string = ca.toLowerCase();
    const lb: string = cb.toLowerCase();
    if (la !== lb) {
      return la < lb ? -1 : 1;
    }
    i++;
    j++;
  }
  const ra: number = a.length - i;
  const rb: number = b.length - j;
  if (ra !== rb) {
    return ra < rb ? -1 : 1;
  }
  return 0;
}

/** 目录里的一项，只留列表要用的字段。 */
class LocalEntry {
  name: string = '';
  path: string = '';
  isDir: boolean = false;
  size: number = 0;
  mtime: number = 0;
}

class LocalSpiderImpl {
  /** 对齐 iOS `isLocalSource`：type=3 且 api 为 `csp_Local` 或 `csp_LocalFile`。 */
  isLocalSource(source: SourceBean): boolean {
    return source.type === 3 && (source.api === 'csp_Local' || source.api === 'csp_LocalFile');
  }

  /** 浏览根 = 下载目录，与下载落盘位置一致（下完即可在「本地文件」里看到）。 */
  rootDir(): string {
    return Paths.downloadsDir;
  }

  /**
   * homeContent：只给一个存储根分类，`list` 留空。
   * 留空是刻意的 —— 首页九宫格不渲染目录卡片，用户点进「本地文件」分类才下钻。
   */
  homeContent(): string {
    const root: Record<string, Object> = {};
    root['type_id'] = this.rootDir();
    root['type_name'] = '本地文件';
    root['flag'] = '1';
    const o: Record<string, Object> = {};
    o['class'] = [root];
    o['list'] = [];
    return JSON.stringify(o);
  }

  /** 本地源没有「推荐」概念，恒空（对齐 iOS）。 */
  homeVideoContent(): string {
    return listJson([]);
  }

  /** categoryContent：tid 是绝对路径；空/`home` 视为根。page>1 恒空。 */
  category(tid: string, page: number): string {
    if (page > 1) {
      return listJson([]);
    }
    const dir: string = tid.length === 0 || tid === 'home' ? this.rootDir() : tid;
    if (dir.length === 0) {
      return listJson([]);
    }
    const entries: LocalEntry[] = this.readDir(dir);
    // 目录在前、文件在后，组内自然序（与 Android Local.java 一致）。
    const dirs: LocalEntry[] = entries.filter((e: LocalEntry): boolean => e.isDir);
    const files: LocalEntry[] = entries.filter((e: LocalEntry): boolean => !e.isDir);
    const cmp = (a: LocalEntry, b: LocalEntry): number => naturalCompare(a.name, b.name);
    dirs.sort(cmp);
    files.sort(cmp);
    const items: Record<string, Object>[] = [];
    for (const e of dirs) {
      items.push(this.itemJson(e));
    }
    for (const e of files) {
      items.push(this.itemJson(e));
    }
    return listJson(items);
  }

  /** detailContent：单线路「播放」，play_url = `名称$路径`（与 Android 一致）。 */
  detail(id: string): string {
    const name: string = Paths.lastComponent(id);
    const vod: Record<string, Object> = {};
    vod['vod_id'] = id;
    vod['vod_name'] = name;
    vod['vod_pic'] = '';
    vod['vod_play_from'] = '播放';
    vod['vod_play_url'] = `${name}$${id}`;
    return listJson([vod]);
  }

  /**
   * playerContent：`file://` + 绝对路径。
   *
   * 播放器层（H2）注意：AVPlayer 对沙箱文件更推荐 `fd://`，
   * 拿到 `file://` 前缀的直链时应当 `fileIo.open` 转 fd 再喂给播放器；
   * 这里保留 `file://` 是为了让「直链」这一层与 iOS/Android 契约一致。
   */
  play(flag: string, id: string): string {
    const o: Record<string, Object> = {};
    o['url'] = `file://${id}`;
    o['header'] = {} as Record<string, Object>;
    o['parse'] = 0;
    return JSON.stringify(o);
  }

  // MARK: - 内部

  private itemJson(e: LocalEntry): Record<string, Object> {
    const o: Record<string, Object> = {};
    o['vod_id'] = e.path;
    o['vod_name'] = e.name;
    o['vod_pic'] = '';
    o['vod_time'] = formatFileTime(e.mtime);
    o['vod_tag'] = e.isDir ? 'folder' : 'file';
    o['vod_size'] = e.size;
    return o;
  }

  /** 列目录；读不到就返回空（对齐 iOS `try?` 的静默失败）。隐藏文件跳过。 */
  private readDir(dir: string): LocalEntry[] {
    const out: LocalEntry[] = [];
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (err) {
      LogManager.logDebug(`本地源列目录失败 ${dir}: ${err}`);
      return out;
    }
    for (const name of names) {
      if (name.startsWith('.')) {
        continue;
      }
      const path: string = `${dir}/${name}`;
      const e: LocalEntry = new LocalEntry();
      e.name = name;
      e.path = path;
      try {
        const st: fileIo.Stat = fileIo.statSync(path);
        e.isDir = st.isDirectory();
        e.size = e.isDir ? 0 : st.size;
        e.mtime = st.mtime;
      } catch (err) {
        // stat 失败仍然列出来（当普通文件），总比整个目录消失好。
        e.isDir = false;
      }
      out.push(e);
    }
    return out;
  }
}

/** 全局单例，对齐 iOS 的 `enum LocalSpider` 静态方法集合。 */
export const LocalSpider: LocalSpiderImpl = new LocalSpiderImpl();
