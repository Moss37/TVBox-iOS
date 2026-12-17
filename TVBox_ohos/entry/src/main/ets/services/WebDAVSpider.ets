/**
 * services/WebDAVSpider.ets — WebDAV 网盘源（`type=3` + `api=csp_WebDAV`），
 * 对齐 iOS `TVBoxCore/Services/FileServices.swift` 的 `enum WebDAVSpider`（H1-4 / H1-11）。
 *
 * 为什么也要特判：Spider 代理跑在服务器上，它没有 WebDAV 客户端，转发过去等于白跑。
 * 所以和本地源一样在客户端直连，JSON 契约对齐 Android fty.jar 的
 * `com.github.catvod.spider.WebDAV`：
 *   homeContent → 每个 drive 一个分类 + 排序过滤器（`list` 空）
 *   categoryContent(tid=`drive名/服务器路径`) → PROPFIND Depth:1 列目录
 *   detailContent(id) → 单线路，play_from = drive 名
 *   playerContent(flag, id) → 直链
 *
 * ── 两处刻意的实现差异 ──────────────────────────────────────────────
 * 1. **PROPFIND 走 rcp，不走 http**：`@ohos.net.http` 的 `RequestMethod` 是固定枚举，
 *    没有 PROPFIND，塞不进去。`@kit.RemoteCommunicationKit`（rcp）的 method 是字符串，
 *    可以下自定义方法 —— 这是鸿蒙端能做 WebDAV 的关键（原先被判为「硬阻塞」）。
 *    超时不依赖 rcp.Configuration 的形状，直接复用 Http.ets 里已经在跑的 `withTimeout`。
 * 2. **凭据不进 URL**（安全差异，见 PORT_PARITY_PLAN §3）：iOS 的直链是
 *    `scheme://user:pass@host/path`，账号密码会随 URL 进日志、进历史记录、进播放器缓存。
 *    鸿蒙端一律返回**不带凭据**的干净 URL，把 Basic 凭据放在返回值的 `header` 里：
 *      `{"url":"https://host/path","header":{"Authorization":"Basic …","User-Agent":"…"},"parse":0}`
 *    播放器层（H2）必须用 `media.createMediaSourceWithUrl(url, headers)` 把这份 header 带上；
 *    下载/取字节走 `NetworkManager.getData(url, { headers })`。
 *    这也顺带修掉一个 iOS 上的真 bug：密码含 `@` / `:` / `/` 时内嵌 userinfo 会解析错。
 *
 * 另外：`vod_time` 复用 LocalSpider 的 `formatFileTime`（`yyyy/MM/dd HH:mm:ss`），
 * 名称排序复用 `naturalCompare`（对齐 `localizedStandardCompare`）。
 */

import { rcp } from '@kit.RemoteCommunicationKit';
import { util, xml } from '@kit.ArkTS';
import { SourceBean } from './Models';
import { JsonObject, parseObject, getArray, getObjectArray, getString } from './Json';
import { ApiConfig, resolveRelativeUrl } from './ApiConfig';
import { NetworkManager, DEFAULT_UA, withTimeout } from './Http';
import { LogManager } from './Log';
import { SourceError } from './SourceError';
import { formatFileTime, naturalCompare, listJson } from './LocalSpider';

/** ext 配置缓存 TTL，对齐 iOS `cacheTTL = 600`。 */
const CACHE_TTL_MS: number = 600 * 1000;
/** PROPFIND 总超时秒数，对齐 iOS `timeoutIntervalForRequest = 45`。 */
const PROPFIND_TIMEOUT_S: number = 45;

/** 与 iOS `propfindBody` 逐字一致（只问 4 个属性，减少大目录的响应体）。 */
const PROPFIND_BODY: string = '<?xml version="1.0" encoding="utf-8"?>\n' +
  '<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/>' +
  '<d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>';

/**
 * 自定义 HTTP 方法名。抽成常量是为了留一个显眼的改点：
 * 若某个 SDK 版本把 `rcp.Request` 的 method 收紧成字面量联合类型，
 * 编译报错只会指到这一行（把类型断言加在这里即可）。
 */
const METHOD_PROPFIND: string = 'PROPFIND';

/** 一个网盘。iOS 的 `user`/`pass` 是 `String?`，这里用空串表示「无凭据」（所有判断都是非空判断）。 */
export class WebDAVDrive {
  name: string = '';
  server: string = '';
  user: string = '';
  pass: string = '';

  static fromJson(o: JsonObject): WebDAVDrive | null {
    const d: WebDAVDrive = new WebDAVDrive();
    d.name = getString(o, 'name').trim();
    d.server = getString(o, 'server').trim();
    d.user = getString(o, 'user');
    d.pass = getString(o, 'pass');
    if (d.name.length === 0 || d.server.length === 0) {
      return null;
    }
    return d;
  }
}

/** ext 解出来的配置：`{"drives":[…]}`。 */
export class WebDAVConfig {
  drives: WebDAVDrive[] = [];

  static fromJson(o: JsonObject): WebDAVConfig {
    const c: WebDAVConfig = new WebDAVConfig();
    for (const item of getObjectArray(o, 'drives')) {
      const d: WebDAVDrive | null = WebDAVDrive.fromJson(item);
      if (d !== null) {
        c.drives.push(d);
      }
    }
    return c;
  }
}

/** PROPFIND multistatus 里的一项，对齐 iOS `struct DAVResource`。 */
export class DAVResource {
  /** 服务器绝对路径，如 `/dav/mov/a.mp4`（可能带 %XX 转义）。 */
  href: string = '';
  /** displayname；缺失时取 href 末段解码。 */
  name: string = '';
  isDirectory: boolean = false;
  size: number = 0;
  /** 修改时间的 epoch 秒；0 表示没有/不可用（iOS 用 `Date?`）。 */
  modified: number = 0;
}

/** ext → 配置 的缓存项。 */
class ConfigCacheEntry {
  at: number = 0;
  config: WebDAVConfig = new WebDAVConfig();
}

/** `driveAndPath` 的返回值（ArkTS 不用元组，显式小类更好读）。 */
class DriveAndPath {
  drive: WebDAVDrive;
  path: string;

  constructor(drive: WebDAVDrive, path: string) {
    this.drive = drive;
    this.path = path;
  }
}

// MARK: - 小工具（不用正则：ArkTS 里 `exec` 的可选捕获组会给出 undefined，
//         与 strict 模式下 `string` 的非空类型冲突，纯字符串解析更稳）

/** 一组过滤器：`{key,name,value:[{n,v}]}`。pairs 每项是 `[显示名, 值]`。 */
function filterJson(key: string, name: string, pairs: string[][]): Record<string, Object> {
  const values: Record<string, Object>[] = [];
  for (const p of pairs) {
    const v: Record<string, Object> = {};
    v['n'] = p[0];
    v['v'] = p[1];
    values.push(v);
  }
  const f: Record<string, Object> = {};
  f['key'] = key;
  f['name'] = name;
  f['value'] = values;
  return f;
}

/** `extend` 取值：Record 索引在 ArkTS 里是非空类型，必须先落到 `string | undefined` 才能判空。 */
function extendValue(extend: Record<string, string>, key: string): string {
  const v: string | undefined = extend[key];
  return v === undefined ? '' : v;
}

/** 纯数字串 → 数值；非法/空/含非数字返回 -1。 */
function toInt(s: string): number {
  const t: string = s.trim();
  if (t.length === 0) {
    return -1;
  }
  for (let i: number = 0; i < t.length; i++) {
    const c: number = t.charCodeAt(i);
    if (c < 48 || c > 57) {
      return -1;
    }
  }
  const n: number = parseInt(t, 10);
  return isNaN(n) ? -1 : n;
}

const MONTHS: string[] = ['jan', 'feb', 'mar', 'apr', 'may', 'jun',
  'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/** ISO 串尾部时区偏移（毫秒）。从第 10 位起找，避免把日期里的 `-` 当成偏移符号。 */
function isoOffsetMs(s: string): number {
  const tail: string = s.length > 10 ? s.substring(10) : '';
  const plus: number = tail.lastIndexOf('+');
  const minus: number = tail.lastIndexOf('-');
  let idx: number = -1;
  let sign: number = 1;
  if (plus >= 0 && plus > minus) {
    idx = plus;
  } else if (minus >= 0) {
    idx = minus;
    sign = -1;
  }
  if (idx < 0) {
    return 0;
  }
  const z: string = tail.substring(idx + 1).replace(':', '');
  if (z.length < 2) {
    return 0;
  }
  const h: number = toInt(z.substring(0, 2));
  const m: number = z.length >= 4 ? toInt(z.substring(2, 4)) : 0;
  if (h < 0 || m < 0) {
    return 0;
  }
  return sign * (h * 3600 + m * 60) * 1000;
}

/**
 * `getlastmodified` 解析 → epoch 秒。RFC 4918 要求 HTTP-date（RFC 1123），
 * 但 Nginx dav / 群晖等会回 ISO 8601，两种都认；其余格式返回 0（UI 显示空时间）。
 * 早于 1970 的一律当无效 —— 部分服务器根节点会回 year 0001 的占位时间（对齐 iOS 的过滤）。
 */
export function parseDavDate(raw: string): number {
  const s: string = raw.trim();
  if (s.length < 10) {
    return 0;
  }
  let ms: number = NaN;
  if (s.charAt(3) === ',') {
    // `Tue, 15 Nov 1994 12:45:26 GMT`
    const parts: string[] = s.substring(4).trim().split(' ').filter((p: string): boolean => p.length > 0);
    if (parts.length < 4) {
      return 0;
    }
    const day: number = toInt(parts[0]);
    const mon: number = MONTHS.indexOf(parts[1].toLowerCase());
    const year: number = toInt(parts[2]);
    const hms: string[] = parts[3].split(':');
    if (day < 0 || mon < 0 || year < 0 || hms.length < 3) {
      return 0;
    }
    const h: number = toInt(hms[0]);
    const mi: number = toInt(hms[1]);
    const sec: number = toInt(hms[2]);
    if (h < 0 || mi < 0 || sec < 0) {
      return 0;
    }
    // 第 5 段是时区名（GMT/UTC），RFC 1123 只允许 GMT，不再解析。
    ms = Date.UTC(year, mon, day, h, mi, sec);
  } else {
    // `2024-05-01T08:30:00[.123][Z|+08:00]`
    const t: string = s.charAt(10);
    if (s.length < 19 || s.charAt(4) !== '-' || s.charAt(7) !== '-' ||
      (t !== 'T' && t !== 't' && t !== ' ') || s.charAt(13) !== ':' || s.charAt(16) !== ':') {
      return 0;
    }
    const year: number = toInt(s.substring(0, 4));
    const mon: number = toInt(s.substring(5, 7));
    const day: number = toInt(s.substring(8, 10));
    const h: number = toInt(s.substring(11, 13));
    const mi: number = toInt(s.substring(14, 16));
    const sec: number = toInt(s.substring(17, 19));
    if (year < 0 || mon < 1 || day < 0 || h < 0 || mi < 0 || sec < 0) {
      return 0;
    }
    // 不带时区的按 UTC 处理（多数服务器就是这个意思）。
    ms = Date.UTC(year, mon - 1, day, h, mi, sec) - isoOffsetMs(s);
  }
  return ms > 0 ? Math.floor(ms / 1000) : 0;
}

/** 转义还原；非法序列原样返回（与 Http.ets 的 `pathOfFileURL` 一致）。 */
function percentDecode(s: string): string {
  if (s.indexOf('%') < 0) {
    return s;
  }
  try {
    return decodeURIComponent(s);
  } catch (err) {
    return s;
  }
}

/** 剥掉命名空间前缀：服务器前缀不固定（`d:` / `D:` / 无），统一按本地名匹配。 */
function localName(name: string): string {
  const i: number = name.lastIndexOf(':');
  return i >= 0 ? name.substring(i + 1) : name;
}

/**
 * href 归一成「服务器绝对路径」。
 * RFC 4918 允许 href 写成完整 URL，少数服务器（某些 mod_dav 配置）真的会这么回。
 * iOS 直接把 href 拼进 `vod_id`，碰上完整 URL 时 `driveAndPath` 会在 `http:` 处切错；
 * 这里先剥掉 `scheme://host`，让 vod_id 的契约在两种服务器上都成立。
 */
function hrefToServerPath(href: string): string {
  const i: number = href.indexOf('://');
  if (i < 0) {
    return href;
  }
  const rest: string = href.substring(i + 3);
  const slash: number = rest.indexOf('/');
  return slash < 0 ? '/' : rest.substring(slash);
}

/** 末段（跳过结尾空段 —— 目录的 href 以 `/` 结尾）；全空时返回原串。 */
function lastSegment(path: string): string {
  const segs: string[] = path.split('/');
  for (let i: number = segs.length - 1; i >= 0; i--) {
    if (segs[i].length > 0) {
      return segs[i];
    }
  }
  return path;
}

/**
 * multistatus 解析，对齐 iOS 的 `DAVParserDelegate`：
 * 一个 `response` 可能带多个 `propstat`（200 的属性段 + 404 的缺失段），
 * 属性只在**非空**时覆盖，避免 404 段里的空字段把 200 段的真值清掉。
 *
 * 用 `tokenValueCallbackFunction` 而不是 `tagValueCallbackFunction`：
 * 后者只给「标签名 + 文本」，拿不到 `<d:collection/>` 这种自闭合空元素的出现时机，
 * 而 resourcetype 判目录恰恰只看它在不在。
 */
function parseMultiStatus(buf: ArrayBuffer): DAVResource[] {
  const out: DAVResource[] = [];
  let current: DAVResource | null = null;
  let isCollection: boolean = false;
  let href: string = '';
  let text: string = '';
  const onToken = (eventType: xml.EventType, value: xml.ParseInfo): boolean => {
    if (eventType === xml.EventType.START_TAG) {
      text = '';
      const n: string = localName(value.getName());
      if (n === 'response') {
        current = new DAVResource();
        isCollection = false;
      } else if (n === 'collection') {
        isCollection = true;
      }
      return true;
    }
    if (eventType === xml.EventType.TEXT || eventType === xml.EventType.CDSECT) {
      text += value.getText();
      return true;
    }
    if (eventType !== xml.EventType.END_TAG) {
      return true;
    }
    const n: string = localName(value.getName());
    const v: string = text.trim();
    const cur: DAVResource | null = current;
    if (n === 'href') {
      if (v.length > 0) {
        href = v;
      }
    } else if (n === 'displayname') {
      if (v.length > 0 && cur !== null) {
        cur.name = v;
      }
    } else if (n === 'getcontentlength') {
      const size: number = toInt(v);
      if (size >= 0 && cur !== null) {
        cur.size = size;
      }
    } else if (n === 'getlastmodified') {
      if (v.length > 0 && cur !== null) {
        cur.modified = parseDavDate(v);
      }
    } else if (n === 'response') {
      if (cur !== null) {
        cur.href = hrefToServerPath(href);
        cur.isDirectory = isCollection;
        if (cur.name.length === 0) {
          cur.name = percentDecode(lastSegment(cur.href));
        }
        out.push(cur);
      }
      current = null;
      href = '';
    }
    return true;
  };
  const opts: xml.ParseOptions = {
    supportDoctype: false,
    ignoreNameSpace: false,
    tokenValueCallbackFunction: onToken,
  };
  new xml.XmlPullParser(buf, 'utf-8').parse(opts);
  return out;
}

class WebDAVSpiderImpl {
  /** ext 地址 → 配置，TTL 600s（对齐 iOS 的 `ConfigStore` actor）。 */
  private cache: Map<string, ConfigCacheEntry> = new Map<string, ConfigCacheEntry>();

  /** 对齐 iOS `isWebDAVSource`：type=3 且 api 正好是 `csp_WebDAV`。 */
  isWebDAVSource(source: SourceBean): boolean {
    return source.type === 3 && source.api === 'csp_WebDAV';
  }

  /**
   * ext → 配置。ext 三种写法（对齐 Android `init`）：
   * http(s) 地址 → 下载；`./x.json`、`../x.json` → 相对配置基址解析后下载；其余 → 直接当 JSON。
   * 缓存 key 用解析后的地址（内联 JSON 的 key 就是它自身）。
   */
  async config(source: SourceBean): Promise<WebDAVConfig> {
    const ext: string | undefined = source.ext;
    const raw: string = (ext === undefined ? '' : ext).trim();
    let extKey: string = raw;
    if (raw.startsWith('./') || raw.startsWith('../')) {
      const base: string = ApiConfig.configUrl;
      if (base.length === 0) {
        throw SourceError.parse('WebDAV 配置基址无效');
      }
      extKey = resolveRelativeUrl(raw, base);
    }
    const cached: WebDAVConfig | null = this.cacheGet(extKey);
    if (cached !== null) {
      return cached;
    }
    const text: string = extKey.startsWith('http') ? await NetworkManager.getString(extKey) : raw;
    const cfg: WebDAVConfig = this.parseConfig(text);
    this.cacheSet(extKey, cfg);
    // 内联 JSON 的 ext 里含账号密码，绝不能进日志；只有 http 形态才打地址。
    const from: string = extKey.startsWith('http') ? LogManager.redactUrl(extKey) : '内联 JSON';
    LogManager.logDebug(`WebDAV 配置就绪: ${cfg.drives.length} 个驱动器 (${from})`);
    return cfg;
  }

  /**
   * 解析 `{"drives":[{name,server,user,pass}]}`。
   * 与 iOS 的差异：iOS 靠 Codable，缺 `drives` 键才报错、空数组能过；
   * 这里把「空数组」也判成错 —— 空配置进到 home 只会得到一个空白页，不如直接把原因写在错误里。
   */
  private parseConfig(text: string): WebDAVConfig {
    const o: JsonObject | null = parseObject(text);
    if (o === null) {
      throw SourceError.parse('WebDAV 配置不是合法 JSON');
    }
    if (getArray(o, 'drives').length === 0) {
      throw SourceError.parse('WebDAV 配置缺少 drives');
    }
    const cfg: WebDAVConfig = WebDAVConfig.fromJson(o);
    if (cfg.drives.length === 0) {
      throw SourceError.parse('WebDAV 配置里没有可用驱动器（name/server 必填）');
    }
    return cfg;
  }

  private cacheGet(key: string): WebDAVConfig | null {
    const e: ConfigCacheEntry | undefined = this.cache.get(key);
    if (e === undefined || Date.now() - e.at >= CACHE_TTL_MS) {
      return null;
    }
    return e.config;
  }

  private cacheSet(key: string, config: WebDAVConfig): void {
    const e: ConfigCacheEntry = new ConfigCacheEntry();
    e.at = Date.now();
    e.config = config;
    this.cache.set(key, e);
  }

  /**
   * homeContent → 每个 drive 一个分类 + 排序过滤器，`list` 空（与 Android 一致）。
   * 过滤器文案保持繁体：这是 Android fty.jar 的原文，iOS 也照抄，改了跟用户记忆里的按钮不一致。
   */
  homeContent(config: WebDAVConfig): string {
    const classes: Record<string, Object>[] = [];
    const filters: Record<string, Object> = {};
    for (const drive of config.drives) {
      const c: Record<string, Object> = {};
      c['type_id'] = drive.name;
      c['type_name'] = drive.name;
      c['flag'] = '1';
      classes.push(c);
      filters[drive.name] = [
        filterJson('type', '排序類型',
          [['預設', ''], ['名稱', 'name'], ['大小', 'size'], ['修改時間', 'date']]),
        filterJson('order', '排序方式', [['預設', ''], ['⬆', 'asc'], ['⬇', 'desc']]),
      ];
    }
    const o: Record<string, Object> = {};
    o['class'] = classes;
    o['filters'] = filters;
    o['list'] = [];
    return JSON.stringify(o);
  }

  /**
   * categoryContent(tid=`drive名/服务器路径`) → PROPFIND 列目录。
   * tid 里没有 `/` 时表示 drive 根；page>1 恒空（网盘目录不翻页），pagecount=1。
   */
  async category(config: WebDAVConfig, tid: string, page: number,
                 extend: Record<string, string>): Promise<string> {
    if (page > 1 || tid.length === 0 || tid === 'home') {
      return listJson([]);
    }
    const dp: DriveAndPath = this.driveAndPath(config, tid);
    let resources: DAVResource[] = await this.propfind(dp.drive, dp.path);
    // 第一条是被查询的集合自身（对齐 iOS/Android 的 `list.remove(0)`）。
    if (resources.length > 0 && resources[0].isDirectory) {
      resources = resources.slice(1);
    }
    // 隐藏文件、以及「没有扩展名的非目录项」都不列（对齐 Android 只列目录 + 文件）。
    resources = resources.filter((r: DAVResource): boolean =>
      !r.name.startsWith('.') && (r.isDirectory || r.name.indexOf('.') >= 0));
    const sorted: DAVResource[] = this.sortResources(resources,
      extendValue(extend, 'type'), extendValue(extend, 'order'));
    const items: Record<string, Object>[] = [];
    for (const r of sorted) {
      items.push(this.itemJson(dp.drive, r));
    }
    return listJson(items);
  }

  /** detailContent(id=`drive名/服务器路径`) → 单线路，play_from = drive 名，play_url = `名称$id`。 */
  detail(config: WebDAVConfig, id: string): string {
    const dp: DriveAndPath = this.driveAndPath(config, id);
    const name: string = percentDecode(lastSegment(dp.path));
    const vod: Record<string, Object> = {};
    vod['vod_id'] = id;
    vod['vod_name'] = name;
    vod['vod_pic'] = '';
    vod['vod_play_from'] = dp.drive.name;
    vod['vod_play_url'] = `${name}$${id}`;
    return listJson([vod]);
  }

  /**
   * playerContent(flag, id) → 直链 + Basic 头。`parse:0` 表示直链、无需二次解析。
   * **不**把 `user:pass@` 拼进 URL（见文件头第 2 条），凭据一律走 `header`。
   */
  play(config: WebDAVConfig, id: string): string {
    const dp: DriveAndPath = this.driveAndPath(config, id);
    const o: Record<string, Object> = {};
    o['url'] = this.absoluteUrl(dp.drive, dp.path);
    o['header'] = this.authHeaders(dp.drive);
    o['parse'] = 0;
    return JSON.stringify(o);
  }

  /** 播放/下载要带的请求头（Authorization + UA）。无凭据时只有 UA。 */
  authHeaders(drive: WebDAVDrive): Record<string, string> {
    const h: Record<string, string> = {};
    h['User-Agent'] = DEFAULT_UA;
    const auth: string = basicAuth(drive);
    if (auth.length > 0) {
      h['Authorization'] = auth;
    }
    return h;
  }

  /**
   * 按 URL 反查该走哪个 drive 的头。播放链路（含历史记录里存下的直链）常常只剩 URL，
   * 那时靠它把 Basic 头找回来 —— 这是「凭据不进 URL」这条改动的必要配套。
   * 同一台服务器上挂多个 drive 时取最长前缀匹配；找不到返回 null（调用方按普通直链处理）。
   */
  headersForUrl(config: WebDAVConfig, url: string): Record<string, string> | null {
    let best: WebDAVDrive | null = null;
    let bestLen: number = 0;
    for (const d of config.drives) {
      for (const p of [trimTrailingSlash(d.server), hostRoot(d.server)]) {
        if (p.length > bestLen && url.startsWith(p)) {
          best = d;
          bestLen = p.length;
        }
      }
    }
    return best === null ? null : this.authHeaders(best);
  }

  // MARK: - 内部

  /** tid → (drive, 服务器路径)。tid 无 `/` 时是 drive 根（path 为空串）。 */
  private driveAndPath(config: WebDAVConfig, tid: string): DriveAndPath {
    const slash: number = tid.indexOf('/');
    const name: string = slash < 0 ? tid : tid.substring(0, slash);
    const path: string = slash < 0 ? '' : tid.substring(slash);
    for (const d of config.drives) {
      if (d.name === name) {
        return new DriveAndPath(d, path);
      }
    }
    throw SourceError.parse(`WebDAV 驱动器不存在: ${name}`);
  }

  /**
   * `scheme://host[:port]` + 服务器绝对路径。
   * href 是服务器给的**已编码**路径，不能再 encode 一次（否则 `%20` 会变成 `%2520`）。
   */
  private absoluteUrl(drive: WebDAVDrive, path: string): string {
    if (path.length === 0) {
      return drive.server;
    }
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return path;
    }
    const root: string = hostRoot(drive.server);
    if (root.length === 0) {
      return `${drive.server}${path}`;
    }
    return path.startsWith('/') ? `${root}${path}` : `${root}/${path}`;
  }

  /** 排序：目录始终在文件之前；`type` 空时保持服务器顺序（对齐 iOS 的 default 分支）。 */
  private sortResources(items: DAVResource[], type: string, order: string): DAVResource[] {
    if (type !== 'name' && type !== 'size' && type !== 'date') {
      return items;
    }
    const desc: boolean = order === 'desc';
    const cmp = (a: DAVResource, b: DAVResource): number => {
      let r: number = 0;
      if (type === 'name') {
        r = naturalCompare(a.name, b.name);
      } else if (type === 'size') {
        r = a.size < b.size ? -1 : (a.size > b.size ? 1 : 0);
      } else {
        r = a.modified < b.modified ? -1 : (a.modified > b.modified ? 1 : 0);
      }
      return desc ? -r : r;
    };
    const dirs: DAVResource[] = items.filter((r: DAVResource): boolean => r.isDirectory).sort(cmp);
    const files: DAVResource[] = items.filter((r: DAVResource): boolean => !r.isDirectory).sort(cmp);
    return dirs.concat(files);
  }

  /**
   * PROPFIND Depth:1 列目录。走 rcp 的原因见文件头第 1 条。
   * 请求头名一律小写 —— rcp 会校验头名规范。超时靠 Http.ets 的 `withTimeout`（45s），
   * 到点后 finally 里 `session.close()` 把连接断掉。
   */
  private async propfind(drive: WebDAVDrive, path: string): Promise<DAVResource[]> {
    const target: string = this.absoluteUrl(drive, path);
    if (target.indexOf('://') < 0) {
      throw SourceError.parse(`WebDAV 地址无效: ${drive.server}${path}`);
    }
    const headers: rcp.RequestHeaders = {};
    headers['depth'] = '1';
    headers['content-type'] = 'application/xml';
    headers['user-agent'] = DEFAULT_UA;
    const auth: string = basicAuth(drive);
    if (auth.length > 0) {
      headers['authorization'] = auth;
    }
    const session: rcp.Session = rcp.createSession();
    const start: number = Date.now();
    try {
      const req: rcp.Request = new rcp.Request(target, METHOD_PROPFIND, headers, PROPFIND_BODY);
      const resp: rcp.Response = await withTimeout(PROPFIND_TIMEOUT_S,
        (): Promise<rcp.Response> => session.fetch(req));
      const code: number = resp.statusCode;
      if (code < 200 || code > 299) {
        // 401 单独提示：WebDAV 最常见的失败就是账号密码没填对。
        throw SourceError.parse(code === 401
          ? 'WebDAV 鉴权失败（检查 user / pass）'
          : `WebDAV 请求失败: HTTP ${code}`);
      }
      const body: ArrayBuffer | undefined = resp.body;
      if (body === undefined || body.byteLength === 0) {
        throw SourceError.parse('WebDAV 响应为空');
      }
      const list: DAVResource[] = parseMultiStatus(body);
      LogManager.logDebug(`PROPFIND ${safeUrlForLog(target)} → ${code} ` +
        `${body.byteLength}B ${list.length} 项 ${Date.now() - start}ms`);
      return list;
    } finally {
      session.close();
    }
  }

  /** 列表项，字段与 iOS `itemDict` 完全一致（vod_id = drive 名 + 服务器路径）。 */
  private itemJson(drive: WebDAVDrive, r: DAVResource): Record<string, Object> {
    const o: Record<string, Object> = {};
    o['vod_id'] = `${drive.name}${r.href}`;
    o['vod_name'] = r.name;
    o['vod_pic'] = '';
    o['vod_time'] = formatFileTime(r.modified);
    o['vod_tag'] = r.isDirectory ? 'folder' : 'file';
    o['vod_size'] = r.size;
    return o;
  }
}

// MARK: - 凭据 / 地址小工具

/** `Basic base64(user:pass)`；无 user 时返回空串（匿名网盘不带这个头）。 */
function basicAuth(drive: WebDAVDrive): string {
  if (drive.user.length === 0) {
    return '';
  }
  const bytes: Uint8Array = new util.TextEncoder().encodeInto(`${drive.user}:${drive.pass}`);
  return `Basic ${new util.Base64Helper().encodeToStringSync(bytes)}`;
}

/** 取 `scheme://authority`（丢掉路径 / 查询 / 片段）；解析不出来返回空串。 */
function hostRoot(server: string): string {
  const i: number = server.indexOf('://');
  if (i < 0) {
    return '';
  }
  const rest: string = server.substring(i + 3);
  const authority: string = rest.substring(0, authorityEnd(rest));
  return authority.length === 0 ? '' : `${server.substring(0, i)}://${authority}`;
}

/** authority 结束位置：`/`、`?`、`#` 里最早出现的那个。 */
function authorityEnd(afterScheme: string): number {
  let end: number = afterScheme.length;
  for (const ch of ['/', '?', '#']) {
    const p: number = afterScheme.indexOf(ch);
    if (p >= 0 && p < end) {
      end = p;
    }
  }
  return end;
}

function trimTrailingSlash(s: string): string {
  let out: string = s;
  while (out.length > 1 && out.endsWith('/')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

/**
 * 日志安全化：先按通用规则打码 query 里的敏感参数，再去掉 `user:pass@`。
 * 后半段是必需的 —— 有人会把凭据直接写进配置的 `server` 字段，`redactUrl` 不管 userinfo。
 */
function safeUrlForLog(url: string): string {
  const redacted: string = LogManager.redactUrl(url);
  const i: number = redacted.indexOf('://');
  if (i < 0) {
    return redacted;
  }
  const rest: string = redacted.substring(i + 3);
  const end: number = authorityEnd(rest);
  const authority: string = rest.substring(0, end);
  const at: number = authority.lastIndexOf('@');
  if (at < 0) {
    return redacted;
  }
  return `${redacted.substring(0, i + 3)}***@${authority.substring(at + 1)}${rest.substring(end)}`;
}

/** 全局单例，对齐 iOS 的 `enum WebDAVSpider` 静态方法集合。 */
export const WebDAVSpider: WebDAVSpiderImpl = new WebDAVSpiderImpl();
