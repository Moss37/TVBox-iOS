/**
 * services/SourceService.ets — 源分发层，对齐 iOS `TVBoxCore/Services/SourceService.swift`（H1-4）。
 *
 * 职责：把「首页分类 / 分类列表 / 详情 / 搜索 / 取播放地址」按源类型分发出去：
 *   type=0  → GET {api}，响应按 **JSON** 解（`typeDesc` 里写的 "XML" 只是沿用安卓的历史命名，
 *             iOS 实际走 JSONSerialization，鸿蒙侧同样不需要 XML 解析器）
 *   type=1  → GET {api}?ac=detail&…
 *   type=4  → GET {api}?filter=true&ac=detail&…（过滤器走 base64 的 ext 参数）
 *   type=3  → POST 到 Spider 代理 `/api/spider/{method}`（api 是类名不是 URL，
 *             所以这一支必须跳过 `isHttpApi` 检查）
 * 其中 `csp_Local` / `csp_WebDAV` 这两个 type=3 源在本地拦下，转给 LocalSpider / WebDAVSpider：
 * 代理跑在服务器上，它看到的是服务器的文件系统，也没有 WebDAV 客户端。
 *
 * 与 iOS 的有意差异：
 * 1. iOS 是 `actor`，这里是普通单例且**不串行化**。本类没有可变状态（WebDAV 的配置缓存归
 *    WebDAVSpider 自己管），而 iOS 的 actor 方法在 `await` 处会让出执行权、多源搜索本来就是
 *    并发跑的；若在鸿蒙侧套一条串行 Promise 链，反而把并发搜索退化成串行。
 * 2. `searchAllStream` 的 `AsyncStream` 换成「回调 + 句柄」：ArkTS 没有 AsyncStream/异步生成器，
 *    改成每搜完一个源回调一次，返回的 `SearchAllHandle` 可 `cancel()`（取消后不再回调）。
 * 3. `spiderJarUrl` 变同步：iOS 之所以 async 是因为要 await actor 化的 ApiConfig，
 *    鸿蒙侧 ApiConfig 是同步读的单例。
 * 4. `md5Hex` 变异步：HarmonyOS 的 MD5 只有 `cryptoFramework` 的 Promise API，没有同步版。
 * 5. 取播放结果 `[String: Any]` → `JsonObject`（`Record<string, Object>`）。
 * 6. jarUrl 解析只留一份：iOS 在 `resolveSpider` 和 `spiderJarURL` 各写了一遍同样的逻辑
 *    （注释也写着「镜像」），这里让 `resolveSpider` 直接调 `spiderJarUrl`，避免两处漂移。
 *
 * 安全（对齐 PORT_PARITY_PLAN §3）：WebDAV 账号密码不进 URL —— WebDAVSpider 把它放在返回结果的
 * `header` 里，本文件只原样透传，不再往 url 上拼凭据。
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { SourceBean, MovieVideo, VodInfo, Episode, SortData, SortFilter, FilterValue, HawkConfig } from './Models';
import { JsonObject, parseObject, getObj, getArray, getObjectArray, getString, getStringOpt, getIntOpt } from './Json';
import { NetworkManager, HttpOptions, withTimeout, describeError } from './Http';
import { ApiConfig, resolveRelativeUrl } from './ApiConfig';
import { Prefs } from './Preferences';
import { LogManager, tvboxLog } from './Log';
import { SourceError } from './SourceError';
import { LocalSpider } from './LocalSpider';
import { WebDAVSpider, WebDAVConfig } from './WebDAVSpider';

/** 首页加载总超时（秒），对齐 iOS `homeLoadTimeout = 30`：源或网关卡死时直接失败，不无限等。 */
const HOME_LOAD_TIMEOUT_S: number = 30;

/** 豆瓣接口要桌面 UA + 站内 Referer，否则 403（与安卓 `UserFragment.loadHots()` 一致）。 */
const DOUBAN_UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/122.0 Safari/537.36';

// MARK: - 返回值容器（ArkTS 无元组，改用具名类）

/** getSort 的返回：首页分类 + 推荐位。对齐 iOS `(sorts:homeVideos:)`。 */
export class SortResult {
  sorts: SortData[] = [];
  homeVideos: MovieVideo[] = [];
}

/** getCategoryList 的返回：一页条目 + pagecount（0 表示源没给，调用方按空列表判断终止）。 */
export class CategoryResult {
  videos: MovieVideo[] = [];
  pagecount: number = 0;

  constructor(videos: MovieVideo[] = [], pagecount: number = 0) {
    this.videos = videos;
    this.pagecount = pagecount;
  }
}

/**
 * 多源搜索句柄，替代 iOS 的 `AsyncStream`。
 * `done` 在所有源搜完后 resolve（逐源异常已吞，不会 reject）；`cancel()` 后不再回调。
 */
export class SearchAllHandle {
  /** 由 `searchAllStream` 立刻赋值；这里的默认值只为满足 ArkTS 的字段初始化要求。 */
  done: Promise<void> = Promise.resolve();
  private cancelled: boolean = false;

  cancel(): void {
    this.cancelled = true;
  }

  get isCancelled(): boolean {
    return this.cancelled;
  }
}

/**
 * 目录型源里一个文件条目的直链 + 请求头，对齐 iOS `struct ResolvedFileURL`
 * （`TVBoxCore/Services/FileServices.swift`）。
 * header（UA/Referer/Authorization）要一路带到下载 / 图片 / 阅读 / 音频，缺了就 403。
 */
export class ResolvedFileURL {
  url: string;
  headers: Record<string, string>;

  constructor(url: string, headers: Record<string, string>) {
    this.url = url;
    this.headers = headers;
  }
}

/** 多画质条目，对齐 iOS `PlayQualityOption`（来自成对数组 `["4K", "url1", "1080P", "url2"]`）。 */
export class PlayQualityOption {
  label: string;
  url: string;

  constructor(label: string, url: string) {
    this.label = label;
    this.url = url;
  }
}

/** playerContent 的强类型结果；认证信息始终保留在 headers，不写回 URL。 */
export class PlayResult {
  url: string;
  headers: Record<string, string>;
  qualities: PlayQualityOption[];
  danmakuUrl: string;
  parse: number;

  constructor(url: string, headers: Record<string, string>,
    qualities: PlayQualityOption[] = [], danmakuUrl: string = '', parse: number = 0) {
    this.url = url;
    this.headers = headers;
    this.qualities = qualities;
    this.danmakuUrl = danmakuUrl;
    this.parse = parse;
  }
}

// MARK: - 小工具

/** 秒数两位小数，对齐 iOS `fmt(_:)`（入参毫秒）。 */
function fmtMs(ms: number): string {
  return (ms / 1000).toFixed(2);
}

/** 日志用截断，对齐 iOS 的 `String.truncated(_:)`。 */
function truncate(s: string, max: number): string {
  return s.length <= max ? s : `${s.substring(0, max)}…`;
}

/** 统一收敛成 Error 再 rethrow（ArkTS 只允许 throw Error 子类）。 */
function asError(err: Object): Error {
  return err instanceof Error ? err as Error : new Error(`${err}`);
}

/**
 * playerContent 返回的 `header` → 字符串字典，对齐 iOS `headers(from:)`。
 * 值可能是数字/布尔（源里手写 JSON 很随意），一律 stringify（iOS 用 `String(describing:)`）。
 */
function headersFrom(result: JsonObject): Record<string, string> {
  const out: Record<string, string> = {};
  const h: JsonObject | null = getObj(result, 'header');
  if (h === null) {
    return out;
  }
  for (const k of Object.keys(h)) {
    const v: string | undefined = getStringOpt(h, k);
    if (v !== undefined) {
      out[k] = v;
    }
  }
  return out;
}

/**
 * 追加 query 参数，替代 iOS 的 URLComponents。
 * **已存在的同名参数不覆盖**（对齐 iOS 的 `where !existing.contains(k)`）——
 * 有些源的 api 自带 ac/t 等参数，覆盖会把源写死的行为改掉。
 */
function buildUrl(base: string, params: Record<string, string>): string {
  let head: string = base;
  let frag: string = '';
  const h: number = head.indexOf('#');
  if (h >= 0) {
    frag = head.substring(h);
    head = head.substring(0, h);
  }
  const q: number = head.indexOf('?');
  const path: string = q < 0 ? head : head.substring(0, q);
  const query: string = q < 0 ? '' : head.substring(q + 1);
  const existing: string[] = [];
  for (const kv of query.split('&')) {
    if (kv.length === 0) {
      continue;
    }
    const eq: number = kv.indexOf('=');
    existing.push(eq < 0 ? kv : kv.substring(0, eq));
  }
  const parts: string[] = query.length > 0 ? [query] : [];
  for (const k of Object.keys(params)) {
    if (existing.includes(k)) {
      continue;
    }
    const v: string | undefined = params[k];
    parts.push(`${encodeURIComponent(k)}=${encodeURIComponent(v === undefined ? '' : v)}`);
    existing.push(k);
  }
  const joined: string = parts.join('&');
  return joined.length === 0 ? `${path}${frag}` : `${path}?${joined}${frag}`;
}

/** 分类自带过滤器的默认值：每组取第一项。对齐 iOS 的 `sort.filters.reduce(into:)`。 */
function defaultFilters(sort: SortData): Record<string, string> {
  const out: Record<string, string> = {};
  for (const f of sort.filters) {
    if (f.key.length === 0 || f.values.length === 0) {
      continue;
    }
    out[f.key] = f.values[0].v;
  }
  return out;
}

/** UTF-8 → base64（type=4 的 ext 参数）。 */
function base64Utf8(text: string): string {
  const bytes: Uint8Array = new util.TextEncoder().encodeInto(text);
  return new util.Base64Helper().encodeToStringSync(bytes);
}

/** 字节数组 → 小写 hex。 */
function toHex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    const b: number = bytes[i];
    out += b < 16 ? `0${b.toString(16)}` : b.toString(16);
  }
  return out;
}

/** 从 categoryContent 响应里取 pagecount；缺失或非整数返回 0。 */
function extractPagecount(jsonStr: string): number {
  const obj: JsonObject | null = parseObject(jsonStr);
  if (obj === null) {
    return 0;
  }
  const n: number | undefined = getIntOpt(obj, 'pagecount');
  return n === undefined ? 0 : n;
}

/**
 * 豆瓣热播榜解析。条目 id 恒为空（豆瓣没有真实源 id）：上层点按时据此走「按名字搜索」
 * 拿真实播放源，与安卓一致。封面拼 `@User-Agent=`/`@Referer=` 后缀交给图片加载器带 Referer。
 */
function parseDoubanHot(jsonStr: string): MovieVideo[] {
  const out: MovieVideo[] = [];
  const obj: JsonObject | null = parseObject(jsonStr);
  if (obj === null) {
    return out;
  }
  for (const d of getObjectArray(obj, 'data')) {
    const title: string = getString(d, 'title');
    if (title.length === 0) {
      continue;
    }
    const v: MovieVideo = new MovieVideo('', title, '', 'csp_douban');
    const rate: string = getString(d, 'rate');
    v.note = rate.length === 0 ? '' : `${rate} 分`;
    const cover: string = getString(d, 'cover');
    if (cover.length > 0) {
      v.pic = `${cover}@User-Agent=${DOUBAN_UA}@Referer=https://www.douban.com/`;
    }
    v.tag = 'douban_hot';   // 卡片据此显示「豆瓣热播」角标
    out.push(v);
  }
  return out;
}

class SourceServiceImpl {

  // MARK: - 首页分类 + 推荐（homeContent）

  /** 切源/首载共用入口，带 30s 总超时；超时抛 `NetworkError.timeout`，由调用方报失败。 */
  getSort(source: SourceBean): Promise<SortResult> {
    return withTimeout(HOME_LOAD_TIMEOUT_S, (): Promise<SortResult> => this.loadSort(source));
  }

  /** getSort 的实际实现（被超时包装包裹）：负责「开始/成功/失败 + 耗时 + 数量」三行日志。 */
  private async loadSort(source: SourceBean): Promise<SortResult> {
    const start: number = Date.now();
    LogManager.logDebug(`首页加载开始 [${source.name}] key=${source.key}`);
    try {
      const r: SortResult = await this.performLoadSort(source);
      LogManager.logDebug(`首页加载成功 [${source.name}] 分类=${r.sorts.length} ` +
        `推荐=${r.homeVideos.length} (${fmtMs(Date.now() - start)}s)`);
      return r;
    } catch (err) {
      const e: Error = asError(err);
      LogManager.logDebug(`首页加载失败 [${source.name}] ` +
        `${fmtMs(Date.now() - start)}s: ${describeError(e)}`);
      throw e;
    }
  }

  private async performLoadSort(source: SourceBean): Promise<SortResult> {
    if (source.api.length === 0) {
      throw SourceError.emptyApi();
    }
    // 本地存储源（csp_Local）：不转发网关，直接读本机目录，JSON 契约同构。
    if (LocalSpider.isLocalSource(source)) {
      return this.parseSortJson(LocalSpider.homeContent(), source);
    }
    // WebDAV 网盘源：原生 PROPFIND 浏览，不走代理。
    if (WebDAVSpider.isWebDAVSource(source)) {
      const config: WebDAVConfig = await WebDAVSpider.config(source);
      return this.parseSortJson(WebDAVSpider.homeContent(config), source);
    }
    // type=3 → Spider 代理（api 是类名不是 URL，必须跳过 isHttpApi 检查）。
    if (source.type === 3) {
      const json: string = await this.resolveSpider(source, 'homeContent');
      const result: SortResult = this.parseSortJson(json, source);
      // 与 Android SourceViewModel 一致：drpy2 的 home() 只返回 class/filters，不带推荐 list；
      // 这时再要一次 homeVideoContent（JS homeVod）补推荐位。失败就算了，分类照常显示。
      if (result.homeVideos.length === 0) {
        try {
          const homeJson: string = await this.resolveSpider(source, 'homeVideoContent');
          result.homeVideos = this.parseVideoList(homeJson, source.key);
        } catch (err) {
          LogManager.logDebug(`homeVideoContent 补推荐失败 [${source.name}]: ${describeError(err)}`);
        }
      }
      return result;
    }
    if (!source.isHttpApi) {
      throw SourceError.invalidApi(source.api);
    }
    // type=0/1 直接 GET api（安卓 type=1 也不加任何参数）；type=4 带 filter=true。
    let url: string = source.api;
    if (source.type === 4) {
      const p: Record<string, string> = {};
      p['filter'] = 'true';
      url = buildUrl(source.api, p);
    }
    return this.parseSortJson(await NetworkManager.getString(url), source);
  }

  // MARK: - 豆瓣热播榜（首页没有推荐位 / 未配置接口时的兜底榜单）
  //
  // 对齐安卓 `UserFragment.setDouBanData()/loadHots()`：同一个 new_search_subjects 端点、
  // 同样的 year_range=<今年>,<今年>。仅供平板/桌面首页在没有推荐位时调用。

  async getDoubanHot(): Promise<MovieVideo[]> {
    const year: number = new Date().getFullYear();
    const url: string = 'https://movie.douban.com/j/new_search_subjects' +
      `?sort=U&range=0,10&tags=&playable=1&start=0&year_range=${year},${year}`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = DOUBAN_UA;
    headers['Referer'] = 'https://movie.douban.com/';
    const opts: HttpOptions = { headers: headers };
    return parseDoubanHot(await NetworkManager.getString(url, opts));
  }

  // MARK: - 分类列表（categoryContent）

  async getCategoryList(source: SourceBean, sort: SortData, page: number = 1,
                        filters?: Record<string, string>): Promise<CategoryResult> {
    const start: number = Date.now();
    LogManager.logDebug(`分类列表开始 [${source.name}] tid=${sort.id} page=${page}`);
    try {
      const r: CategoryResult = await this.categoryListBody(source, sort, page, filters);
      LogManager.logDebug(`分类列表成功 [${source.name}] tid=${sort.id} 条=${r.videos.length} ` +
        `pagecount=${r.pagecount} (${fmtMs(Date.now() - start)}s)`);
      return r;
    } catch (err) {
      const e: Error = asError(err);
      LogManager.logDebug(`分类列表失败 [${source.name}] tid=${sort.id} ` +
        `(${fmtMs(Date.now() - start)}s): ${describeError(e)}`);
      throw e;
    }
  }

  private async categoryListBody(source: SourceBean, sort: SortData, page: number,
                                 filters?: Record<string, string>): Promise<CategoryResult> {
    if (source.api.length === 0) {
      throw SourceError.emptyApi();
    }
    // 本地存储源：直接列本机目录（tid=路径），不走代理。
    if (LocalSpider.isLocalSource(source)) {
      const json: string = LocalSpider.category(sort.id, page);
      return new CategoryResult(this.parseVideoList(json, source.key), extractPagecount(json));
    }
    // WebDAV 网盘源：PROPFIND 列目录，带排序过滤器。
    if (WebDAVSpider.isWebDAVSource(source)) {
      const config: WebDAVConfig = await WebDAVSpider.config(source);
      const json: string = await WebDAVSpider.category(config, sort.id, page,
        filters !== undefined ? filters : defaultFilters(sort));
      return new CategoryResult(this.parseVideoList(json, source.key), extractPagecount(json));
    }
    let jsonStr: string = '';
    if (source.type === 3) {
      const extra: Record<string, Object> = {};
      extra['tid'] = sort.id;
      extra['pg'] = `${page}`;
      extra['filter'] = true;
      extra['extend'] = filters !== undefined ? filters : defaultFilters(sort);
      jsonStr = await this.resolveSpider(source, 'categoryContent', extra);
    } else {
      if (!source.isHttpApi) {
        throw SourceError.invalidApi(source.api);
      }
      const p: Record<string, string> = {};
      p['ac'] = 'detail';   // 安卓 type=1/4 都是 ac=detail（不是 videolist）
      p['t'] = sort.id;
      p['pg'] = `${page}`;
      if (source.type === 4) {
        p['filter'] = 'true';
        if (filters !== undefined) {
          p['ext'] = base64Utf8(JSON.stringify(filters));
        }
      } else if (filters !== undefined) {
        for (const k of Object.keys(filters)) {
          const v: string | undefined = filters[k];
          if (v !== undefined) {
            p[k] = v;
          }
        }
      }
      jsonStr = await NetworkManager.getString(buildUrl(source.api, p));
    }
    // 安卓 GridFragment 以 pagecount 终止分页：page >= pagecount 即无更多；
    // pagecount 缺失/为 0 时由调用方按空列表判断（兼容旧源）。
    return new CategoryResult(this.parseVideoList(jsonStr, source.key), extractPagecount(jsonStr));
  }

  // MARK: - 详情（detailContent）

  async getDetail(source: SourceBean, vodId: string): Promise<VodInfo | null> {
    const start: number = Date.now();
    LogManager.logDebug(`详情开始 [${source.name}] id=${vodId}`);
    try {
      const r: VodInfo | null = await this.detailBody(source, vodId);
      LogManager.logDebug(`详情成功 [${source.name}] id=${vodId} ` +
        `播放线路=${r !== null ? r.playFlags.length : 0} (${fmtMs(Date.now() - start)}s)`);
      return r;
    } catch (err) {
      const e: Error = asError(err);
      LogManager.logDebug(`详情失败 [${source.name}] id=${vodId} ` +
        `(${fmtMs(Date.now() - start)}s): ${describeError(e)}`);
      throw e;
    }
  }

  private async detailBody(source: SourceBean, vodId: string): Promise<VodInfo | null> {
    if (source.api.length === 0) {
      throw SourceError.emptyApi();
    }
    // 本地存储源：detail 直接返回本机文件路径的播放线路。
    if (LocalSpider.isLocalSource(source)) {
      return this.parseDetail(LocalSpider.detail(vodId), source.key);
    }
    // WebDAV 网盘源：detail 直接返回服务器路径的播放线路。
    if (WebDAVSpider.isWebDAVSource(source)) {
      const config: WebDAVConfig = await WebDAVSpider.config(source);
      return this.parseDetail(WebDAVSpider.detail(config, vodId), source.key);
    }
    if (source.type === 3) {
      const extra: Record<string, Object> = {};
      const ids: string[] = [vodId];
      extra['ids'] = ids;
      return this.parseDetail(await this.resolveSpider(source, 'detailContent', extra), source.key);
    }
    if (!source.isHttpApi) {
      throw SourceError.invalidApi(source.api);
    }
    const p: Record<string, string> = {};
    p['ac'] = source.type === 0 ? 'videolist' : 'detail';
    p['ids'] = vodId;
    return this.parseDetail(await NetworkManager.getString(buildUrl(source.api, p)), source.key);
  }

  // MARK: - 搜索（searchContent）

  async search(source: SourceBean, keyword: string): Promise<MovieVideo[]> {
    const start: number = Date.now();
    LogManager.logDebug(`搜索开始 [${source.name}] 关键字=${keyword}`);
    try {
      const r: MovieVideo[] = await this.searchBody(source, keyword);
      LogManager.logDebug(`搜索成功 [${source.name}] 结果=${r.length} (${fmtMs(Date.now() - start)}s)`);
      return r;
    } catch (err) {
      const e: Error = asError(err);
      LogManager.logDebug(`搜索失败 [${source.name}] 关键字=${keyword} ` +
        `(${fmtMs(Date.now() - start)}s): ${describeError(e)}`);
      throw e;
    }
  }

  private async searchBody(source: SourceBean, keyword: string): Promise<MovieVideo[]> {
    if (source.api.length === 0) {
      throw SourceError.emptyApi();
    }
    // 本地存储源无搜索能力。
    if (LocalSpider.isLocalSource(source)) {
      return [];
    }
    // WebDAV 网盘源无搜索能力（安卓的 jar 没覆盖 searchContent，默认返回空）。
    if (WebDAVSpider.isWebDAVSource(source)) {
      return [];
    }
    if (source.type === 3) {
      const extra: Record<string, Object> = {};
      extra['keyword'] = keyword;
      extra['quick'] = false;
      return this.parseVideoList(await this.resolveSpider(source, 'searchContent', extra), source.key);
    }
    if (!source.isHttpApi) {
      throw SourceError.invalidApi(source.api);
    }
    // 安卓：type=1 搜索加 ac=detail，type=4 再加 quick=false。
    const p: Record<string, string> = {};
    p['wd'] = keyword;
    p['ac'] = 'detail';
    if (source.type === 4) {
      p['quick'] = 'false';
    }
    return this.parseVideoList(await NetworkManager.getString(buildUrl(source.api, p)), source.key);
  }

  /**
   * 多源流式搜索：每搜完一个源立刻回调一次（对齐 iOS 的 `AsyncStream` + `continuation.yield`）。
   * 返回句柄可 `cancel()`；`handle.done` 在全部源结束后 resolve。
   */
  searchAllStream(keyword: string, onBatch: (videos: MovieVideo[]) => void,
                  sourceKeys?: string[]): SearchAllHandle {
    const handle: SearchAllHandle = new SearchAllHandle();
    handle.done = this.runSearchAll(keyword, onBatch, handle, sourceKeys);
    return handle;
  }

  private async runSearchAll(keyword: string, onBatch: (videos: MovieVideo[]) => void,
                             handle: SearchAllHandle, sourceKeys?: string[]): Promise<void> {
    // 与安卓 SearchActivity 一致：CSP(type=3) 源也要搜。sourceKeys 是搜索页多选白名单；
    // undefined 表示全部，空数组表示明确不搜索任何源。
    if (sourceKeys !== undefined && sourceKeys.length === 0) {
      return;
    }
    const sources: SourceBean[] = ApiConfig.sourceBeanList.filter((s: SourceBean): boolean =>
      s.isSearchable && (sourceKeys === undefined || sourceKeys.indexOf(s.key) >= 0) &&
      (s.type === 3 || ((s.type === 0 || s.type === 1 || s.type === 4) && s.isHttpApi)));
    if (sources.length === 0) {
      return;
    }
    const savedConc: number = Prefs.getInt(HawkConfig.SEARCH_CONCURRENCY, 0);
    const maxConcurrency: number = savedConc > 0 ? Math.min(Math.max(savedConc, 1), 32) : 16;
    let nextIdx: number = 0;
    const workerCount: number = Math.min(maxConcurrency, sources.length);
    const workers: Promise<void>[] = [];
    for (let w: number = 0; w < workerCount; w++) {
      workers.push((async (): Promise<void> => {
        while (!handle.isCancelled && nextIdx < sources.length) {
          const s: SourceBean = sources[nextIdx++];
          try {
            const videos: MovieVideo[] = await this.search(s, keyword);
            if (!handle.isCancelled && videos.length > 0) {
              onBatch(videos);
            }
          } catch {
            // 单源失败不影响其它源
          }
        }
      })());
    }
    await Promise.all(workers);
  }

  // MARK: - 取播放地址（playerContent）

  async getPlay(source: SourceBean, flag: string, url: string): Promise<JsonObject> {
    const start: number = Date.now();
    LogManager.logDebug(`取播放开始 [${source.name}] flag=${flag}`);
    try {
      const r: JsonObject = await this.playBody(source, flag, url);
      LogManager.logDebug(`取播放成功 [${source.name}] flag=${flag} ` +
        `url=${LogManager.redactUrl(getString(r, 'url'))} (${fmtMs(Date.now() - start)}s)`);
      return r;
    } catch (err) {
      const e: Error = asError(err);
      LogManager.logDebug(`取播放失败 [${source.name}] flag=${flag} ` +
        `(${fmtMs(Date.now() - start)}s): ${describeError(e)}`);
      throw e;
    }
  }

  /**
   * 解析播放地址并保留 playerContent 返回的全部规范化 header、多画质数组与弹幕 URL。
   * 兼容 Spider 返回 `url` 为字符串或 `["4K", "https://...", "1080P", "https://..."]` 成对数组。
   */
  async resolvePlay(source: SourceBean, flag: string, originalUrl: string): Promise<PlayResult> {
    const result: JsonObject = await this.getPlay(source, flag, originalUrl);
    const qualities: PlayQualityOption[] = [];
    let resolved: string = '';

    const urlArr: Object[] = getArray(result, 'url');
    if (urlArr.length >= 2) {
      for (let i: number = 0; i + 1 < urlArr.length; i += 2) {
        const label: string = `${urlArr[i]}`.trim();
        const u: string = `${urlArr[i + 1]}`.trim();
        if (u.length > 0) {
          qualities.push(new PlayQualityOption(label.length > 0 ? label : `画质${qualities.length + 1}`, u));
        }
      }
      if (qualities.length > 0) {
        resolved = qualities[0].url;
      }
    }
    if (resolved.length === 0) {
      resolved = getString(result, 'url').trim();
    }

    const danmakuUrl: string = (
      getString(result, 'danmaku').trim() ||
      getString(result, 'danmu').trim() ||
      getString(result, 'danmuku').trim()
    );
    const parseVal: number = getIntOpt(result, 'parse') ?? 0;

    return new PlayResult(
      resolved.length > 0 ? resolved : originalUrl,
      headersFrom(result),
      qualities,
      danmakuUrl,
      parseVal
    );
  }

  /**
   * 清理 Spider 代理侧保存的网盘 Cookie（对齐 iOS 设置页「清理网盘 Cookie」）。
   * drive: 'all' | 'quark' | 'uc' | 'ali' | '115' | '123'
   */
  async clearPanCookies(drive: string = 'all'): Promise<boolean> {
    const proxyBase: string = Prefs.getString(HawkConfig.SPIDER_PROXY_URL).trim();
    if (proxyBase.length === 0) {
      return false;
    }
    const base: string = proxyBase.endsWith('/') ? proxyBase.substring(0, proxyBase.length - 1) : proxyBase;
    const body: Record<string, Object> = {};
    body['drive'] = drive;
    try {
      await NetworkManager.postJSON(`${base}/api/pan/clearCookie`, body, { timeoutMs: 8000, retries: 0 });
      return true;
    } catch (err) {
      LogManager.logDebug(`[Pan] 清理 Cookie(${drive}) 失败: ${describeError(err as Object)}`);
      return false;
    }
  }

  private async playBody(source: SourceBean, flag: string, url: string): Promise<JsonObject> {
    // 本地存储源：直接返回 file:// 直链，不走代理。
    if (LocalSpider.isLocalSource(source)) {
      const o: JsonObject | null = parseObject(LocalSpider.play(flag, url));
      if (o !== null) {
        return o;
      }
    }
    // WebDAV 网盘源：干净直链 + `header` 里的 Basic 凭据（凭据不进 URL，见文件头「安全」）。
    if (WebDAVSpider.isWebDAVSource(source)) {
      const config: WebDAVConfig = await WebDAVSpider.config(source);
      const o: JsonObject | null = parseObject(WebDAVSpider.play(config, url));
      if (o !== null) {
        return o;
      }
    }
    if (source.type === 3) {
      const extra: Record<string, Object> = {};
      const vipFlags: string[] = [];
      extra['flag'] = flag;
      extra['id'] = url;
      extra['vipFlags'] = vipFlags;
      const o: JsonObject | null = parseObject(await this.resolveSpider(source, 'playerContent', extra));
      if (o !== null) {
        return o;
      }
    }
    // 非 Spider 源（以及上面解析失败的兜底）：原地址直接播，parse=0 表示不需要解析器。
    const out: JsonObject = {};
    out['parse'] = 0;
    out['url'] = url;
    out['flag'] = flag;
    return out;
  }

  // MARK: - 文件直链解析（目录型源通用）

  /**
   * 取目录型源里一个文件条目的直链，对齐 iOS `resolveFileURL(_:video:)`。
   * 主路径：detailContent → 第一条 playFrom/playUrl → playerContent。
   * 兜底：部分目录源把非媒体文件当文件夹返回、detail 拿不到东西，此时按 drpy 通用约定
   * `drive$path` 把 `$` 前当 flag、后当路径，直接交给 playerContent。
   */
  async resolveFileURL(source: SourceBean, video: MovieVideo): Promise<ResolvedFileURL> {
    const info: VodInfo | null = await this.getDetail(source, video.id).catch((): VodInfo | null => null);
    if (info !== null && info.playFlags.length > 0) {
      const eps: Episode[] = info.currentEpisodes;
      if (eps.length > 0) {
        const r: JsonObject | null = await this.getPlay(source, info.playFlags[0], eps[0].url)
          .catch((): JsonObject | null => null);
        if (r !== null) {
          const u: string = getString(r, 'url');
          if (u.length > 0) {
            return new ResolvedFileURL(u, headersFrom(r));
          }
        }
      }
    }
    if (video.tag === 'folder' || video.tag === 'cover') {
      throw SourceError.parse('无法解析文件地址');
    }
    const dollar: number = video.id.indexOf('$');
    if (dollar <= 0) {
      throw SourceError.parse('无法解析文件地址');
    }
    const flag: string = video.id.substring(0, dollar);
    const path: string = video.id.substring(dollar + 1);
    if (path.length === 0) {
      throw SourceError.parse('无法解析文件地址');
    }
    const result: JsonObject = await this.getPlay(source, flag, path);
    const url: string = getString(result, 'url');
    if (url.length === 0) {
      throw SourceError.parse('文件地址为空');
    }
    return new ResolvedFileURL(url, headersFrom(result));
  }

  // MARK: - 响应解析

  /**
   * homeContent 响应 → 分类表 + 推荐位。首项固定是「推荐」（对齐 iOS `[.home()]`）。
   * `filters` 是以 type_id 为键的字典，故要先取出整块再按分类 id 查。
   * 注意：`class` 里的 `flag` 字段 iOS 不读，这里也不读，保持行为一致。
   */
  private parseSortJson(jsonStr: string, source: SourceBean): SortResult {
    const result: SortResult = new SortResult();
    result.sorts = [SortData.home()];
    const obj: JsonObject | null = parseObject(jsonStr);
    if (obj === null) {
      return result;
    }
    const allFilters: JsonObject | null = getObj(obj, 'filters');
    for (const c of getObjectArray(obj, 'class')) {
      // type_id 可能是数字（getString 会转成字符串，对齐 iOS 的 Int/String 兼容分支）。
      const id: string = getString(c, 'type_id');
      const sort: SortData = new SortData(id, getString(c, 'type_name'));
      if (allFilters !== null) {
        const groups: JsonObject[] = getObjectArray(allFilters, id);
        const list: SortFilter[] = [];
        for (const g of groups) {
          // 缺 key 的整组丢弃（对齐 iOS `guard let key ... else { return nil }`）。
          const key: string | undefined = getStringOpt(g, 'key');
          if (key === undefined) {
            continue;
          }
          const values: FilterValue[] = [];
          for (const v of getObjectArray(g, 'value')) {
            values.push(new FilterValue(getString(v, 'n'), getString(v, 'v')));
          }
          list.push(new SortFilter(key, getString(g, 'name'), values));
        }
        sort.filters = list;
      }
      result.sorts.push(sort);
    }
    result.homeVideos = this.videoList(obj, source.key);
    return result;
  }

  private parseVideoList(jsonStr: string, sourceKey: string): MovieVideo[] {
    const obj: JsonObject | null = parseObject(jsonStr);
    return obj === null ? [] : this.videoList(obj, sourceKey);
  }

  /** 已解析对象的 `list` → MovieVideo[]；sourceKey 由调用方灌入（响应里不带）。 */
  private videoList(obj: JsonObject, sourceKey: string): MovieVideo[] {
    const out: MovieVideo[] = [];
    for (const item of getObjectArray(obj, 'list')) {
      const v: MovieVideo = MovieVideo.fromJson(item);
      v.sourceKey = sourceKey;
      out.push(v);
    }
    return out;
  }

  private parseDetail(jsonStr: string, sourceKey: string): VodInfo | null {
    const obj: JsonObject | null = parseObject(jsonStr);
    if (obj === null) {
      return null;
    }
    const list: JsonObject[] = getObjectArray(obj, 'list');
    if (list.length === 0) {
      return null;
    }
    const first: JsonObject = list[0];
    const video: MovieVideo = MovieVideo.fromJson(first);
    video.sourceKey = sourceKey;
    const info: VodInfo = VodInfo.from(video,
      getString(first, 'vod_play_from'), getString(first, 'vod_play_url'));
    // 响应级 msg：jar 用它在安卓端 Toast + showEmpty（功能卡的结果消息）。
    info.msg = getString(obj, 'msg');
    info.danmakuUrl = (
      getString(first, 'vod_danmaku').trim() ||
      getString(first, 'danmaku').trim() ||
      getString(first, 'danmuku').trim()
    );
    return info;
  }

  // MARK: - Spider 代理

  /**
   * type=3 源统一走这里：把 jarUrl/sourceKey/api/ext + 方法特有参数 POST 给代理。
   * jar 与 ext 的语义按安卓：jar 是可执行 JAR 地址，ext 只是 Spider 扩展载荷，
   * **绝不能把 ext 当 jarUrl 用**。
   */
  private async resolveSpider(source: SourceBean, method: string,
                              extra?: Record<string, Object>): Promise<string> {
    const proxyUrl: string = Prefs.getString(HawkConfig.SPIDER_PROXY_URL,
      HawkConfig.SPIDER_PROXY_DEFAULT);
    if (proxyUrl.length === 0) {
      throw SourceError.parse('type=3 (JAR/Spider) 源需要配置 Spider 代理地址\n' +
        '请在 设置 → Spider代理地址 中填入代理服务 URL');
    }
    const jarUrl: string = this.spiderJarUrl(source);
    // 相对 Spider 扩展按已加载配置的目录展开（对齐安卓，如 ./libs/market.json）。
    let spiderExt: string = source.ext !== undefined ? source.ext : '';
    if (spiderExt.startsWith('./') || spiderExt.startsWith('../')) {
      spiderExt = resolveRelativeUrl(spiderExt, ApiConfig.configUrl);
    }
    let spiderApi: string = source.api;
    if (spiderApi.startsWith('./') || spiderApi.startsWith('../')) {
      spiderApi = resolveRelativeUrl(spiderApi, ApiConfig.configUrl);
    }
    // Ali 家族 token jar 的源把 ext 直接当 token 用（jar 里 Ali.init: f13.f225 = ext.trim()）。
    // 认 Token.jar 可覆盖该 jar 内所有源，再兜底认已知 api 名，避免 jar 地址变动导致回归。
    const apiName: string = source.api.replace('csp_', '');
    const isAliTokenJar: boolean = jarUrl.toLowerCase().includes('token.jar');
    if (apiName === 'Ali' || apiName === 'KungFu404' || isAliTokenJar) {
      const token: string = Prefs.getString(HawkConfig.ALI_TOKEN);
      if (token.length > 0) {
        spiderExt = token;
      }
    }
    const body: Record<string, Object> = {};
    body['jarUrl'] = jarUrl;
    body['sourceKey'] = source.key;
    body['api'] = spiderApi;
    body['ext'] = spiderExt;
    if (extra !== undefined) {
      for (const k of Object.keys(extra)) {
        const v: Object | undefined = extra[k];
        if (v !== undefined) {
          body[k] = v;
        }
      }
    }
    const endpoint: string = `${proxyUrl}/api/spider/${method}`;
    tvboxLog(`Spider代理请求: ${method} -> ${endpoint}`);
    tvboxLog(`  参数: sourceKey=${source.key}, api=${source.api}, jar=${truncate(jarUrl, 80)}`);
    return NetworkManager.postJSON(endpoint, body);
  }

  /**
   * 解析 jar 源的 jarUrl：`source.jar` 空则用全局 spider，相对路径按 config 目录展开，
   * 最后剥掉安卓的 `url;md5;hash` 后缀。
   * 授权推送浮层用 `_jar=<md5(jarUrl)>` 把 do=input 路由到对应 jar，故这里也对外暴露。
   */
  spiderJarUrl(source: SourceBean): string {
    let rawJar: string = source.jar !== undefined ? source.jar : '';
    if (rawJar.length === 0) {
      rawJar = ApiConfig.globalSpiderUrl;
    }
    if (rawJar.length > 0 && (rawJar.startsWith('./') || rawJar.startsWith('../') ||
      (!rawJar.startsWith('http') && rawJar.includes('.jar')))) {
      rawJar = resolveRelativeUrl(rawJar, ApiConfig.configUrl);
    }
    const semi: number = rawJar.indexOf(';md5;');
    return (semi >= 0 ? rawJar.substring(0, semi) : rawJar).trim();
  }

  /** md5 小写 hex（与 worker/网关的 `MD5.string2MD5` 一致），jarKey 用。 */
  async md5Hex(s: string): Promise<string> {
    const md: cryptoFramework.Md = cryptoFramework.createMd('MD5');
    const blob: cryptoFramework.DataBlob = { data: new util.TextEncoder().encodeInto(s) };
    await md.update(blob);
    const digest: cryptoFramework.DataBlob = await md.digest();
    return toHex(digest.data);
  }

  // MARK: - 阿里云盘 Token 同步 / worker 缓存清理

  /**
   * 同步阿里云盘 Token 到网关（token.txt），与设置页「配置阿里云盘 Token」一致。
   * 发出即忘：iOS 那边是 `URLSession.dataTask(...).resume()` 不看结果，这里至少把失败记一行日志。
   */
  syncAliToken(token: string): void {
    const base: string = Prefs.getString(HawkConfig.SPIDER_PROXY_URL,
      HawkConfig.SPIDER_PROXY_DEFAULT);
    if (base.length === 0) {
      return;
    }
    const body: Record<string, Object> = {};
    body['token'] = token;
    NetworkManager.postJSON(`${base}/api/token`, body).then((): void => {
      LogManager.logDebug('阿里云盘 Token 已同步到网关');
    }).catch((err: Object): void => {
      LogManager.logDebug(`阿里云盘 Token 同步失败: ${describeError(err)}`);
    });
  }

  /** 清空指定网关的 spider 缓存；用于切换/关闭代理前清理旧网关。 */
  clearSpiderCacheAt(baseUrl: string): void {
    const base: string = baseUrl.trim();
    if (base.length === 0) {
      return;
    }
    const empty: Record<string, Object> = {};
    NetworkManager.postJSON(`${base}/api/spider/clear`, empty).then((): void => {
      LogManager.logDebug('已清空网关 spider 缓存');
    }).catch((err: Object): void => {
      LogManager.logDebug(`清空网关 spider 缓存失败: ${describeError(err)}`);
    });
  }

  /** 清空当前有效网关的 spider 缓存。 */
  clearSpiderCache(): void {
    const base: string = Prefs.getString(HawkConfig.SPIDER_PROXY_URL,
      HawkConfig.SPIDER_PROXY_DEFAULT);
    this.clearSpiderCacheAt(base);
  }
}

/** 全局单例。用法与 iOS 一致：`await SourceService.getSort(source)`。 */
export const SourceService: SourceServiceImpl = new SourceServiceImpl();
