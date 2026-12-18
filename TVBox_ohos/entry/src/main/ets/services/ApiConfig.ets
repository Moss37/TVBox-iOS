/**
 * services/ApiConfig.ets — 配置加载 + 直播解析，对齐 iOS `TVBoxCore/Services/ApiConfig.swift`（H1-2 / H1-3 / H1-8）。
 *
 * 一个文件覆盖 iOS 同名类的全部职责，分段与 Swift 源一一对应：
 *   loadConfigs / fetchConfig（多仓递归 + HTML 跳转 + 图片/网页拒绝 + 注释剥离）
 *   多仓线路（multiRepoList 持久化、applyRepo、performRepoSwitch）
 *   配置历史名称（configDisplayName / historyName / setHistoryName / recordLoadedSiteName）
 *   直播解析（M3U / TXT、内联 channels、并行拉取 + 增量发布）
 *
 * 与 iOS 的对应关系与刻意差异：
 *   @Published            → 普通字段 + AppStorage 标志位（isSwitchingRepo / isLoaded / 版本号）+ AppEvents 事件。
 *                           ArkUI 的 build() 是同步的，页面直接同步读 `ApiConfig.sourceBeanList`，
 *                           靠 CONFIG_DID_RELOAD / LIVE_CHANNELS_DID_LOAD 触发重建。
 *   NSRegularExpression   → 手写扫描。ArkTS 有 RegExp，但配置文件动辄几百 KB，
 *                           手写扫描没有回溯风险，也不必为 `(?!/)` 这类断言操心实现差异。
 *   withTaskGroup         → Promise.all + 每条 live 完成即合并并发事件（增量发布语义完全一致）。
 *   UserDefaults 字典     → Prefs 存 JSON 字符串（preferences 没有字典类型），键名仍是 api_history_names。
 *   去尾逗号              → iOS 用正则 `,\s*([\]\}])` 全文替换，字符串里的 `, }` 也会被吃掉；
 *                           这里按字符串状态跳过引号内内容，只处理真正的结构性尾逗号。
 */

import { HawkConfig, SourceBean, ParseBean, MultiRepoEntry, AppConfigData, MultiRepoConfigData,
  MultiRepoConfigEntry, SiteConfig, ParseConfig, LiveConfig, LiveChannelConfig,
  LiveChannelGroup, LiveChannelItem } from './Models';
import { Prefs } from './Preferences';
import { LogManager, tvboxLog } from './Log';
import { NetworkManager, withTimeout, describeError } from './Http';
import { AppEvents, CONFIG_DID_RELOAD, LIVE_CHANNELS_DID_LOAD } from './AppEvents';
import { parseObject, JsonObject } from './Json';

/** 跳转/多仓递归最大层级，对齐 iOS `maxDepth = 6`。 */
const MAX_DEPTH: number = 6;
/** 原始文本缓存 TTL，对齐 iOS `cacheTTL = 20`（秒）。 */
const CACHE_TTL_MS: number = 20000;
/** 配置加载总超时秒数，对齐 iOS `configLoadTimeout = 30`。 */
const CONFIG_LOAD_TIMEOUT_S: number = 30;
/** 多仓候选 / 跳转候选各自最多尝试条数，对齐 iOS `where i < 20`。 */
const MAX_CANDIDATES: number = 20;

/** AppStorage 键：配置切换中（首页挂全屏 loading），对齐 iOS `@Published isSwitchingRepo`。 */
export const STORAGE_KEY_SWITCHING_REPO: string = 'configSwitching';
/** AppStorage 键：配置已加载完（成功），对齐 iOS `@Published isLoaded`。 */
export const STORAGE_KEY_CONFIG_LOADED: string = 'configLoaded';
/**
 * AppStorage 键：配置版本号，每次配置或直播分组变化 +1。
 * ArkUI 对「同一个数组对象内容变了」无感，页面 @StorageLink 这个数字即可拿到刷新信号。
 */
export const STORAGE_KEY_CONFIG_VERSION: string = 'configVersion';

/** 配置错误，对齐 iOS `enum ConfigError`。message 已带「配置错误: 」前缀，可直接上屏。 */
export class ConfigError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ConfigError';
  }

  static parse(msg: string): ConfigError {
    return new ConfigError(`配置错误: ${msg}`);
  }

  static network(msg: string): ConfigError {
    return new ConfigError(`网络错误: ${msg}`);
  }
}

/** 直播源运行时描述：保留播放、EPG 与展示所需元数据，避免解析后只剩 name/url。 */
export class LiveSourceOption {
  name: string = '';
  url: string = '';
  type: number = 0;
  userAgent: string = '';
  epgUrl: string = '';
  logoTemplate: string = '';
  playerType: number = 0;

  constructor(name: string = '', url: string = '', type: number = 0, userAgent: string = '',
    epgUrl: string = '', logoTemplate: string = '', playerType: number = 0) {
    this.name = name;
    this.url = url;
    this.type = type;
    this.userAgent = userAgent;
    this.epgUrl = epgUrl;
    this.logoTemplate = logoTemplate;
    this.playerType = playerType;
  }

  playbackHeaders(): Record<string, string> {
    const headers: Record<string, string> = {};
    if (this.userAgent.trim().length > 0) {
      headers['User-Agent'] = this.userAgent.trim();
    }
    return headers;
  }
}

/** fetchConfig 的返回值，对齐 iOS 的元组 `(config:loadedFrom:)`。 */
class FetchResult {
  config: AppConfigData;
  loadedFrom: string;

  constructor(config: AppConfigData, loadedFrom: string) {
    this.config = config;
    this.loadedFrom = loadedFrom;
  }
}

/** 原始文本缓存条目。 */
class RawCacheEntry {
  content: string = '';
  time: number = 0;

  constructor(content: string, time: number) {
    this.content = content;
    this.time = time;
  }
}

// MARK: - URL 规范化（对齐 iOS `normalizeUrl` / `convertGitHubBlob`）

/** `https:/x` → `https://x`（少一个斜杠是配置分享时的高频手误），再顺手把 github blob 页转 raw。 */
export function normalizeUrl(raw: string): string {
  const t: string = raw.trim();
  if (t.length === 0) {
    return t;
  }
  let s: string = t;
  // iOS 用 `^https:/(?!/)` 正则；这里直接判前缀 + 下一位不是斜杠。
  if (s.startsWith('https:/') && !s.startsWith('https://')) {
    s = `https://${s.substring('https:/'.length)}`;
  } else if (s.startsWith('http:/') && !s.startsWith('http://')) {
    s = `http://${s.substring('http:/'.length)}`;
  }
  const raw2: string | null = convertGitHubBlob(s);
  return raw2 !== null ? raw2 : s;
}

/** 取 host（剥端口 / user:pass@ / IPv6 方括号）。非 http(s) 或取不到返回空串。 */
function hostOf(u: string): string {
  const i: number = u.indexOf('://');
  if (i < 0) {
    return '';
  }
  let rest: string = u.substring(i + 3);
  let end: number = rest.length;
  const marks: string[] = ['/', '?', '#'];
  for (const ch of marks) {
    const p: number = rest.indexOf(ch);
    if (p >= 0 && p < end) {
      end = p;
    }
  }
  rest = rest.substring(0, end);
  const at: number = rest.lastIndexOf('@');
  if (at >= 0) {
    rest = rest.substring(at + 1);
  }
  if (rest.startsWith('[')) {
    const e: number = rest.indexOf(']');
    return e > 0 ? rest.substring(1, e) : '';
  }
  const colon: number = rest.indexOf(':');
  return colon >= 0 ? rest.substring(0, colon) : rest;
}

/**
 * `github.com/u/repo/blob/main/x.json` → `raw.githubusercontent.com/u/repo/main/x.json`。
 * blob 页返回的是 HTML，不转的话必然走到「返回的是网页」那条错误。
 */
function convertGitHubBlob(u: string): string | null {
  const host: string = hostOf(u).toLowerCase();
  if (host !== 'github.com' && host !== 'www.github.com') {
    return null;
  }
  const i: number = u.indexOf('://');
  let rest: string = u.substring(i + 3);
  const slash: number = rest.indexOf('/');
  if (slash < 0) {
    return null;
  }
  let path: string = rest.substring(slash);
  // query / fragment 不参与 raw 地址构造（?raw=true 这类参数转完就没用了）。
  const q: number = path.indexOf('?');
  if (q >= 0) {
    path = path.substring(0, q);
  }
  const h: number = path.indexOf('#');
  if (h >= 0) {
    path = path.substring(0, h);
  }
  const parts: string[] = path.split('/').filter((s: string): boolean => s.length > 0);
  if (parts.length < 5 || parts[2] !== 'blob') {
    return null;
  }
  const tail: string = parts.slice(4).join('/');
  return `https://raw.githubusercontent.com/${parts[0]}/${parts[1]}/${parts[3]}/${tail}`;
}

/** 播放/直播地址的协议白名单，对齐 iOS `isStreamUrl`。 */
function isStreamUrl(u: string): boolean {
  const l: string = u.toLowerCase();
  return l.startsWith('http://') || l.startsWith('https://') ||
    l.startsWith('rtmp://') || l.startsWith('rtsp://');
}

/** 是否带协议头（`scheme://`，且 `://` 出现在第一个 `/` 之前）。 */
function hasScheme(u: string): boolean {
  const i: number = u.indexOf('://');
  if (i <= 0) {
    return false;
  }
  const slash: number = u.indexOf('/');
  return slash < 0 || slash >= i;
}

/**
 * 相对地址解析，替代 iOS 的 `URL(string:relativeTo:)`。
 * 支持 `//host/x`（继承协议）、`/abs/path`、`rel/path`、`./` 与 `../`。
 * base 不带协议时无从拼起，原样返回（与 iOS 的 guard-else 分支一致）。
 *
 * 导出给 SourceService（jar/ext/api 相对 configUrl 解析）与 WebDAVSpider（`./ext`）复用 ——
 * iOS 那边这三处各自 `URL(string:relativeTo:)`，鸿蒙侧只留这一份实现。
 */
export function resolveRelativeUrl(ref: string, base: string): string {
  const t: string = ref.trim();
  if (t.length === 0 || !hasScheme(base)) {
    return t;
  }
  const schemeEnd: number = base.indexOf('://');
  const scheme: string = base.substring(0, schemeEnd);
  if (t.startsWith('//')) {
    return `${scheme}:${t}`;
  }
  let afterScheme: string = base.substring(schemeEnd + 3);
  // 砍掉 base 自己的 query / fragment，再切出 authority 与目录。
  const bq: number = afterScheme.indexOf('?');
  if (bq >= 0) {
    afterScheme = afterScheme.substring(0, bq);
  }
  const bh: number = afterScheme.indexOf('#');
  if (bh >= 0) {
    afterScheme = afterScheme.substring(0, bh);
  }
  const firstSlash: number = afterScheme.indexOf('/');
  const authority: string = firstSlash < 0 ? afterScheme : afterScheme.substring(0, firstSlash);
  const basePath: string = firstSlash < 0 ? '/' : afterScheme.substring(firstSlash);
  const origin: string = `${scheme}://${authority}`;
  if (t.startsWith('/')) {
    return normalizeUrl(`${origin}${collapseDots(t)}`);
  }
  const lastSlash: number = basePath.lastIndexOf('/');
  const dir: string = lastSlash >= 0 ? basePath.substring(0, lastSlash + 1) : '/';
  return normalizeUrl(`${origin}${collapseDots(`${dir}${t}`)}`);
}

/** 折叠路径里的 `.` / `..`，保证拼出来的地址不带 `/a/../b` 这种段。 */
function collapseDots(path: string): string {
  const out: string[] = [];
  for (const seg of path.split('/')) {
    if (seg === '.' || seg.length === 0) {
      continue;
    }
    if (seg === '..') {
      if (out.length > 0) {
        out.pop();
      }
      continue;
    }
    out.push(seg);
  }
  const tail: string = path.endsWith('/') && out.length > 0 ? '/' : '';
  return `/${out.join('/')}${tail}`;
}

// MARK: - 注释剥离（对齐 iOS `stripComments` / `removeInlineComment`）

/** 整行 `//` 注释直接丢，行内 `//` 截断，最后去结构性尾逗号。TVBox 配置里注释很常见。 */
export function stripComments(json: string): string {
  const out: string[] = [];
  for (const line of json.split('\n')) {
    if (line.trim().startsWith('//')) {
      continue;
    }
    out.push(removeInlineComment(line));
  }
  return stripTrailingCommas(out.join('\n'));
}

/** 行内注释截断。`://` 不算注释（否则所有 http 地址都会被砍一半）。 */
function removeInlineComment(line: string): string {
  let inStr: boolean = false;
  let esc: boolean = false;
  for (let i: number = 0; i < line.length; i++) {
    const c: string = line.charAt(i);
    if (esc) {
      esc = false;
      continue;
    }
    if (c === '\\' && inStr) {
      esc = true;
      continue;
    }
    if (c === '"') {
      inStr = !inStr;
      continue;
    }
    if (!inStr && c === '/' && i + 1 < line.length && line.charAt(i + 1) === '/' &&
      (i === 0 || line.charAt(i - 1) !== ':')) {
      return line.substring(0, i);
    }
  }
  return line;
}

/**
 * 去掉 `,` 与 `]` / `}` 之间只隔空白的尾逗号（JSON.parse 不容忍，很多配置手写就带着）。
 * 与 iOS 的差别：跳过引号内内容，所以 `"a, }"` 这种字符串值不会被误改。
 */
function stripTrailingCommas(text: string): string {
  const chars: string[] = [];
  let inStr: boolean = false;
  let esc: boolean = false;
  for (let i: number = 0; i < text.length; i++) {
    const c: string = text.charAt(i);
    if (inStr) {
      chars.push(c);
      if (esc) {
        esc = false;
      } else if (c === '\\') {
        esc = true;
      } else if (c === '"') {
        inStr = false;
      }
      continue;
    }
    if (c === '"') {
      inStr = true;
      chars.push(c);
      continue;
    }
    if (c === ',') {
      let j: number = i + 1;
      while (j < text.length && isSpaceChar(text.charAt(j))) {
        j++;
      }
      const next: string = j < text.length ? text.charAt(j) : '';
      if (next === ']' || next === '}') {
        // 逗号连同它后面的空白一起丢，下一轮从 `]` / `}` 继续。
        i = j - 1;
        continue;
      }
    }
    chars.push(c);
  }
  return chars.join('');
}

function isSpaceChar(c: string): boolean {
  return c === ' ' || c === '\t' || c === '\n' || c === '\r';
}

// MARK: - 跳转候选提取（对齐 iOS `extractRedirects`）

/**
 * 从「既不是配置、也不是多仓入口」的响应里捞跳转候选。
 *
 * iOS 用两个正则：`"url"\s*:\s*"([^"]+)"` 和 `https?://[^\s"'<>\\]+`。
 * 但它取的是 `m.range(at: 1)` 并要求 `numberOfRanges >= 2` —— 第二个正则没有捕获组，
 * 于是**裸地址那条从来没生效过**。这里两种都真正扫出来（先 "url" 值、后裸地址，去重后保序），
 * 递归有 depth ≤ 6 与候选 ≤ 20 两道闸，多扫出来的候选不会让加载失控。
 */
export function extractRedirects(content: string): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  const push = (raw: string): void => {
    const n: string = normalizeUrl(raw);
    if (n.length === 0) {
      return;
    }
    const k: string = n.toLowerCase();
    if (seen.has(k)) {
      return;
    }
    seen.add(k);
    out.push(n);
  };
  for (const u of scanUrlFields(content)) {
    push(u);
  }
  for (const u of scanBareUrls(content)) {
    push(u);
  }
  return out;
}

/** 扫 `"url"` : `"..."`（键名大小写不敏感，冒号两侧允许空白），取字符串值。 */
function scanUrlFields(text: string): string[] {
  const out: string[] = [];
  const lower: string = text.toLowerCase();
  let from: number = 0;
  while (true) {
    const k: number = lower.indexOf('"url"', from);
    if (k < 0) {
      break;
    }
    let i: number = k + 5;
    while (i < text.length && isSpaceChar(text.charAt(i))) {
      i++;
    }
    if (i < text.length && text.charAt(i) === ':') {
      i++;
      while (i < text.length && isSpaceChar(text.charAt(i))) {
        i++;
      }
      if (i < text.length && text.charAt(i) === '"') {
        const end: number = text.indexOf('"', i + 1);
        if (end > i) {
          out.push(text.substring(i + 1, end));
        }
      }
    }
    from = k + 5;
  }
  return out;
}

/** 扫裸 http(s) 地址，终止符与 iOS 正则的字符类一致：空白、引号、尖括号、反斜杠。 */
function scanBareUrls(text: string): string[] {
  const out: string[] = [];
  const lower: string = text.toLowerCase();
  let i: number = 0;
  while (i < text.length) {
    let start: number = lower.indexOf('http://', i);
    const s2: number = lower.indexOf('https://', i);
    if (start < 0 || (s2 >= 0 && s2 < start)) {
      start = s2;
    }
    if (start < 0) {
      break;
    }
    let end: number = start;
    while (end < text.length && !isUrlTerminator(text.charAt(end))) {
      end++;
    }
    if (end > start) {
      out.push(text.substring(start, end));
    }
    i = end > start ? end : start + 1;
  }
  return out;
}

function isUrlTerminator(c: string): boolean {
  return isSpaceChar(c) || c === '"' || c === '\'' || c === '<' || c === '>' || c === '\\';
}

// MARK: - M3U / logo 小工具（对齐 iOS `m3uAttribute` / `resolveLogoTemplate`）

/** 取 `tvg-logo="xxx"` 这类属性值；名字大小写不敏感。 */
function m3uAttribute(name: string, line: string): string | null {
  const marker: string = `${name.toLowerCase()}="`;
  const idx: number = line.toLowerCase().indexOf(marker);
  if (idx < 0) {
    return null;
  }
  const from: number = idx + marker.length;
  const end: number = line.indexOf('"', from);
  if (end < 0) {
    return null;
  }
  return line.substring(from, end).trim();
}

/** `logo` 模板里的 `{name}` 用频道名（百分号编码）替换；无 `{name}` 则整串当固定地址。 */
function resolveLogoTemplate(template: string, channelName: string): string {
  const value: string = template.trim();
  if (value.length === 0) {
    return '';
  }
  if (value.indexOf('{name}') < 0) {
    return value;
  }
  let encoded: string = channelName;
  try {
    // iOS 用 urlPathAllowed 去掉 /?# —— encodeURIComponent 的保留集更严格（连 : @ 也编码），
    // 对「频道名」这个用途只会更安全，不会漏编码。
    encoded = encodeURIComponent(channelName);
  } catch (err) {
    encoded = channelName;
  }
  return value.split('{name}').join(encoded);
}

class ApiConfigImpl {
  /** 站点列表，对齐 iOS `@Published sourceBeanList`。页面同步读，改动后靠事件刷新。 */
  sourceBeanList: SourceBean[] = [];
  homeSourceBean: SourceBean | null = null;
  parseBeanList: ParseBean[] = [];
  liveChannelGroupList: LiveChannelGroup[] = [];
  wallpaper: string = '';
  configUrl: string = '';
  liveConfigUrl: string = '';
  /** 配置里发现的直播地址（按 lives 顺序，已解析成绝对地址）。 */
  discoveredLiveUrls: string[] = [];
  liveSourceOptions: LiveSourceOption[] = [];
  globalSpiderUrl: string = '';
  isLoaded: boolean = false;
  multiRepoList: MultiRepoEntry[] = [];
  /** 实际生效的配置地址（= loadedFrom，可能是多仓展开后的某条候选）。 */
  activeRepoUrl: string = '';
  isSwitchingRepo: boolean = false;
  /** 启动配置加载是否已出结果（成败都算），首页据此收启动 loading。 */
  configDidLoad: boolean = false;

  private rawCache: Map<string, RawCacheEntry> = new Map<string, RawCacheEntry>();
  /** 最近一次成功解析的配置，供设置页切换直播源时只重建直播数据。 */
  private currentConfig: AppConfigData | null = null;
  /** 每次重建直播数据递增；旧异步任务完成后不得覆盖新选择。 */
  private liveLoadEpoch: number = 0;
  /** 配置操作序号：启动加载、首配与换仓互斥提交，旧操作完成后只能退出。 */
  private configOperationEpoch: number = 0;
  /** 最近启动/完成的换仓操作，页面用它过滤无关的 CONFIG_DID_RELOAD。 */
  repoSwitchOperationId: number = 0;
  completedRepoSwitchOperationId: number = 0;
  /** 最近启动加载的操作号；Bootstrap 只广播仍属于自己的结果。 */
  configLoadOperationId: number = 0;
  /** 本次加载是否命中多仓入口（命中则线路列表已在 fetchConfig 里写好）。 */
  private didResolveMulti: boolean = false;
  private version: number = 0;

  // MARK: - 加载配置

  /**
   * 对齐 iOS `loadConfigs(vodApiUrl:liveApiUrl:)`。
   * `liveOverride` 只供首启表单：先用用户输入构建本轮直播选择，配置验证成功后再由调用方落盘，
   * 避免为了校验表单先污染 preferences。普通启动/换仓不传，继续读取已保存的直播地址。
   *
   * 只负责加载与状态填充，**不发** CONFIG_DID_RELOAD —— 由调用方（启动流程 / applyRepo）发。
   */
  async loadConfigs(vodApiUrl: string, liveOverride?: string): Promise<void> {
    const operationId: number = this.beginConfigOperation();
    this.configLoadOperationId = operationId;
    try {
      await this.loadConfigsForOperation(vodApiUrl, liveOverride, operationId);
    } catch (err) {
      if (operationId === this.configOperationEpoch) {
        this.resetConfigState();
        this.bumpVersion();
      }
      throw err instanceof Error ? err as Error : new Error(`${err}`);
    }
  }

  isCurrentConfigLoad(operationId: number): boolean {
    return operationId > 0 && operationId === this.configOperationEpoch;
  }

  private async loadConfigsForOperation(vodApiUrl: string, liveOverride: string | undefined,
    operationId: number): Promise<void> {
    const vod: string = vodApiUrl.trim();
    tvboxLog('══════ 开始加载配置 ══════');
    tvboxLog(`点播地址: ${vod}`);
    if (vod.length === 0) {
      throw ConfigError.parse('点播接口地址为空');
    }
    this.configUrl = vod;
    this.loadPersistedMultiRepos();
    this.didResolveMulti = false;

    const r: FetchResult = await withTimeout(CONFIG_LOAD_TIMEOUT_S, (): Promise<FetchResult> => {
      return this.fetchConfig(vod, new Set<string>(), 0, operationId);
    });
    this.ensureConfigOperation(operationId);
    tvboxLog(`✅ 配置加载成功, 来源: ${r.loadedFrom}`);
    const cfg: AppConfigData = r.config;
    this.currentConfig = cfg;
    tvboxLog(`sites: ${cfg.sites !== undefined ? cfg.sites.length : 0} 个`);
    tvboxLog(`parses: ${cfg.parses !== undefined ? cfg.parses.length : 0} 个`);
    tvboxLog(`lives: ${cfg.lives !== undefined ? cfg.lives.length : 0} 个`);
    this.parseSites(cfg);
    this.parseParses(cfg);
    this.wallpaper = cfg.wallpaper !== undefined ? cfg.wallpaper : '';
    this.globalSpiderUrl = cfg.spider !== undefined ? cfg.spider : '';
    this.activeRepoUrl = r.loadedFrom;
    this.finalizeMultiRepoList(vod, r.loadedFrom);

    const lives: LiveConfig[] = cfg.lives !== undefined ? cfg.lives : [];
    // 选项/发现地址描述整份配置；实际加载集合由 startLiveLoad 按当前选择隔离。
    this.liveSourceOptions = this.buildLiveSourceOptions(lives, r.loadedFrom);
    this.discoveredLiveUrls = this.liveSourceOptions.map((o: LiveSourceOption): string => o.url);
    let live: string = '';
    if (liveOverride !== undefined) {
      live = liveOverride.trim();
    } else {
      this.reconcileLiveSelection(vod);
      live = Prefs.getString(HawkConfig.LIVE_API_URL).trim();
    }
    this.liveConfigUrl = live.length === 0 ? vod : live;
    this.liveChannelGroupList = [];
    tvboxLog(`直播地址: ${live.length === 0 ? '跟随点播' : live}`);

    // 直播解析不 await：iOS 也是丢进 detached Task，首页/设置页不等它。
    this.startLiveLoad(cfg, r.loadedFrom, live);

    this.recordLoadedSiteName(vod);
    this.isLoaded = true;
    this.bumpVersion();
    tvboxLog(`══════ 配置加载完成: ${this.sourceBeanList.length} 个源, ` +
      `${this.liveChannelGroupList.length} 个直播分组 ══════`);
  }

  private beginConfigOperation(): number {
    this.configOperationEpoch = this.configOperationEpoch + 1;
    return this.configOperationEpoch;
  }

  private ensureConfigOperation(operationId: number): void {
    if (operationId !== this.configOperationEpoch) {
      throw ConfigError.parse('配置加载已被更新的操作取代');
    }
  }

  /**
   * 直播选择严格隔离：空选择（跟随点播）加载配置里的全部 lives；配置选项只加载其对应条目；
   * 其他非空地址视为自定义 M3U/TXT，只拉该地址。每条异步写入仍受 liveLoadEpoch 保护。
   */
  private startLiveLoad(cfg: AppConfigData, loadedFrom: string, selectedUrl: string): void {
    const epoch: number = this.liveLoadEpoch + 1;
    this.liveLoadEpoch = epoch;
    const allLives: LiveConfig[] = cfg.lives !== undefined ? cfg.lives : [];
    const selected: string = selectedUrl.trim();
    const matching: LiveConfig | undefined = selected.length === 0 ? undefined : allLives.find(
      (live: LiveConfig): boolean => {
        const raw: string | undefined = live.url;
        return raw !== undefined && this.sameLiveUrl(this.resolveLiveUrl(raw, loadedFrom), selected);
      });
    const configuredLives: LiveConfig[] = selected.length === 0 ? allLives :
      (matching === undefined ? [] : [matching]);
    const mode: string = selected.length === 0 ? '跟随点播（配置全部 lives）' :
      (matching === undefined ? '自定义 M3U/TXT' : '配置单一 live');
    LogManager.logDebug(`直播加载模式: ${mode}, selected='${selected}', lives=${configuredLives.length}`);

    this.parseLives(configuredLives, loadedFrom, epoch).then(async (initial: LiveChannelGroup[]): Promise<void> => {
      if (epoch !== this.liveLoadEpoch) {
        return;
      }
      let groups: LiveChannelGroup[] = initial;
      if (selected.length > 0 && matching === undefined) {
        try {
          const raw: string = await NetworkManager.getString(selected);
          if (epoch !== this.liveLoadEpoch) {
            return;
          }
          groups = this.parseLiveContent(raw, '');
          LogManager.logDebug(`自定义直播源解析分组=${groups.length}`);
        } catch (err) {
          LogManager.logDebug(`自定义直播源拉取失败: ${describeError(err as Object)}`);
          groups = [];
        }
      }
      if (epoch !== this.liveLoadEpoch) {
        return;
      }
      this.liveChannelGroupList = groups;
      tvboxLog(`直播分组: ${groups.length} 个`);
      LogManager.logDebug(`直播加载结束: liveChannelGroupList=${groups.length} 个`);
      this.bumpVersion();
      AppEvents.post(LIVE_CHANNELS_DID_LOAD);
    }).catch((err: Object): void => {
      if (epoch === this.liveLoadEpoch) {
        LogManager.logError(`直播解析异常: ${err}`);
      }
    });
  }

  private sameLiveUrl(a: string, b: string): boolean {
    return normalizeUrl(a).toLowerCase() === normalizeUrl(b).toLowerCase();
  }

  /** 配置版本号 +1 并写进 AppStorage：页面 @StorageLink 到它就能收到「内容变了」的信号。 */
  private bumpVersion(): void {
    this.version = this.version + 1;
    try {
      AppStorage.setOrCreate(STORAGE_KEY_CONFIG_VERSION, this.version);
      AppStorage.setOrCreate(STORAGE_KEY_CONFIG_LOADED, this.isLoaded);
      AppStorage.setOrCreate(STORAGE_KEY_SWITCHING_REPO, this.isSwitchingRepo);
    } catch (err) {
      // AppStorage 只在 UI 线程可用。
    }
  }

  // MARK: - 直播源选择（对齐 iOS reconcileLiveSelection / buildLiveSourceOptions / setLiveSource）

  /**
   * 配置切换后原记住的直播源失效 → 回落当前配置 lives 第一条（无 lives → 跟随点播）。
   * 同一配置重载（含重启）保留记住的选择：靠 `live_api_url_for` 记住「这个选择属于哪个配置」。
   */
  private reconcileLiveSelection(configUrl: string): void {
    const norm: string = normalizeUrl(configUrl);
    if (Prefs.getString(HawkConfig.LIVE_API_URL_FOR) === norm) {
      return;
    }
    if (this.liveSourceOptions.length > 0) {
      Prefs.setString(HawkConfig.LIVE_API_URL, this.liveSourceOptions[0].url);
    } else {
      Prefs.remove(HawkConfig.LIVE_API_URL);
    }
    Prefs.setString(HawkConfig.LIVE_API_URL_FOR, norm);
  }

  /** 按 config.lives 顺序取 url 非空的条目；名称为空回退成地址。 */
  private buildLiveSourceOptions(lives: LiveConfig[], base: string): LiveSourceOption[] {
    const out: LiveSourceOption[] = [];
    for (const live of lives) {
      const rawUrl: string | undefined = live.url;
      if (rawUrl === undefined) {
        continue;
      }
      const raw: string = rawUrl.trim();
      if (raw.length === 0) {
        continue;
      }
      const url: string = this.resolveLiveUrl(raw, base);
      const rawName: string | undefined = live.name;
      const name: string = rawName === undefined ? '' : rawName.trim();
      const type: number = live.type === undefined ? 0 : live.type;
      const ua: string = live.ua === undefined ? '' : live.ua.trim();
      const epgRaw: string = live.epg === undefined ? '' : live.epg.trim();
      const epg: string = epgRaw.length === 0 ? '' : this.resolveLiveUrl(epgRaw, base);
      const logo: string = live.logo === undefined ? '' : live.logo.trim();
      const playerType: number = live.playerType === undefined ? 0 : live.playerType;
      out.push(new LiveSourceOption(name.length === 0 ? url : name, url, type, ua, epg, logo, playerType));
    }
    return out;
  }

  /** 当前选中直播源的完整运行时元数据；自定义地址回落为仅含 url 的描述。 */
  selectedLiveSource(): LiveSourceOption {
    const selected: string = Prefs.getString(HawkConfig.LIVE_API_URL).trim();
    if (selected.length > 0) {
      const matched: LiveSourceOption | undefined = this.liveSourceOptions.find(
        (option: LiveSourceOption): boolean => this.sameLiveUrl(option.url, selected));
      if (matched !== undefined) {
        return matched;
      }
      return new LiveSourceOption(selected, selected);
    }
    if (this.liveSourceOptions.length > 0) {
      return this.liveSourceOptions[0];
    }
    return new LiveSourceOption('跟随点播', this.liveConfigUrl);
  }

  /** 用户明确切换直播源：持久化后立即按当前配置重建直播列表。空串 = 跟随点播。 */
  setLiveSource(url: string): void {
    const value: string = url.trim();
    if (value.length === 0) {
      Prefs.remove(HawkConfig.LIVE_API_URL);
    } else {
      Prefs.setString(HawkConfig.LIVE_API_URL, value);
    }
    Prefs.setString(HawkConfig.LIVE_API_URL_FOR, normalizeUrl(this.configUrl));
    const cfg: AppConfigData | null = this.currentConfig;
    const vod: string = this.configUrl.trim();
    if (cfg !== null && vod.length > 0) {
      this.liveConfigUrl = value.length === 0 ? vod : value;
      this.liveChannelGroupList = [];
      this.bumpVersion();
      this.startLiveLoad(cfg, this.activeRepoUrl.length > 0 ? this.activeRepoUrl : vod, value);
    }
  }

  // MARK: - 多仓线路（对齐 iOS 同名段）

  /** 读回持久化的线路列表。空列表不覆盖内存（与 iOS 的 guard !list.isEmpty 一致）。 */
  private loadPersistedMultiRepos(): void {
    const s: string = Prefs.getString(HawkConfig.MULTI_REPOS);
    if (s.length === 0) {
      return;
    }
    const list: MultiRepoEntry[] = [];
    try {
      const v: Object = JSON.parse(s) as Object;
      if (!Array.isArray(v)) {
        return;
      }
      for (const it of v as Object[]) {
        if (it === null || typeof it !== 'object' || Array.isArray(it)) {
          continue;
        }
        const o: JsonObject = it as JsonObject;
        const url: Object | undefined = o['url'];
        const name: Object | undefined = o['name'];
        if (typeof url !== 'string' || (url as string).length === 0) {
          continue;
        }
        list.push(new MultiRepoEntry(typeof name === 'string' ? name as string : '', url as string));
      }
    } catch (err) {
      LogManager.logDebug(`多仓线路读取失败（忽略）: ${err}`);
      return;
    }
    if (list.length > 0) {
      this.multiRepoList = list;
    }
  }

  private persistMultiRepos(): void {
    const arr: Record<string, Object>[] = [];
    for (const e of this.multiRepoList) {
      const o: Record<string, Object> = {};
      o['name'] = e.name;
      o['url'] = e.url;
      arr.push(o);
    }
    try {
      Prefs.setString(HawkConfig.MULTI_REPOS, JSON.stringify(arr));
    } catch (err) {
      LogManager.logDebug(`多仓线路持久化失败: ${err}`);
    }
  }

  /**
   * 单仓配置加载完后的线路列表维护，对齐 iOS `finalizeMultiRepoList`。
   * 多仓条目的写入发生在 fetchConfig；单仓时若「请求的地址本就是现有线路之一」，
   * 说明这是线路切换 / 启动恢复，保留整张列表，否则视为用户换了新地址，重置成单条。
   */
  private finalizeMultiRepoList(requested: string, loadedFrom: string): void {
    if (!this.didResolveMulti) {
      const req: string = normalizeUrl(requested).toLowerCase();
      const isLine: boolean = this.multiRepoList.some(
        (e: MultiRepoEntry): boolean => normalizeUrl(e.url).toLowerCase() === req);
      if (!isLine) {
        this.multiRepoList = [new MultiRepoEntry(this.friendlyRepoName(loadedFrom), loadedFrom)];
      }
    }
    this.persistMultiRepos();
  }

  /** 线路显示名：能取到 host 就用 host，否则用完整地址（对齐 iOS `friendlyRepoName`）。 */
  private friendlyRepoName(url: string): string {
    const h: string = hostOf(url);
    return h.length > 0 ? h : url;
  }

  /** 地址是否为当前生效线路（normalizeUrl + 小写比较，容忍大小写与少斜杠的写法差异）。 */
  isActiveRepo(url: string): boolean {
    return normalizeUrl(url).toLowerCase() === normalizeUrl(this.activeRepoUrl).toLowerCase();
  }

  // MARK: - 配置切换（对齐 iOS applyRepo / performRepoSwitch / resetConfigState）

  /**
   * 首次配置的原子入口：先完整验证并装载，成功后才写 preferences 与广播。
   * `loadConfigs` 的直播 override 保证用户在同一张表单输入的直播地址参与本轮解析，
   * 同时避免验证失败时留下半份配置。
   */
  async applyInitialConfig(vodUrl: string, liveUrl: string): Promise<void> {
    const vod: string = vodUrl.trim();
    const live: string = liveUrl.trim();
    const operationId: number = this.beginConfigOperation();
    try {
      await this.loadConfigsForOperation(vod, live, operationId);
      this.ensureConfigOperation(operationId);
    } catch (err) {
      if (operationId === this.configOperationEpoch) {
        this.resetConfigState();
        this.bumpVersion();
      }
      throw err instanceof Error ? err as Error : new Error(`${err}`);
    }
    Prefs.setString(HawkConfig.API_URL, vod);
    Prefs.recordApiHistory(vod);
    this.setLiveSource(live);
    this.configDidLoad = true;
    this.bumpVersion();
    AppEvents.post(CONFIG_DID_RELOAD);
  }

  /**
   * 配置弹窗与线路弹窗共用入口：写 api_url + api_history，重载配置并广播刷新。
   * 返回 false 表示空地址或已有切换在进行；返回 true 只表示本次切换已经成功启动。
   * 最终结果仍由 CONFIG_DID_RELOAD 通知，页面须结合 operation id 与 `isActiveRepo` 判断。
   */
  applyRepo(url: string): boolean {
    const trimmed: string = url.trim();
    if (trimmed.length === 0) {
      return false;
    }
    if (this.isSwitchingRepo) {
      return false; // 切换中忽略重复触发
    }
    const operationId: number = this.beginConfigOperation();
    this.repoSwitchOperationId = operationId;
    LogManager.action('ApiConfig', `切换配置/线路: ${trimmed}`);
    Prefs.setString(HawkConfig.API_URL, trimmed);
    Prefs.recordApiHistory(trimmed);
    this.performRepoSwitch(trimmed, operationId);
    return true;
  }

  /** 实际切换：开 loading → 清空当前配置 → 加载 → 只允许本操作收尾并广播。 */
  private async performRepoSwitch(vodApiUrl: string, operationId: number): Promise<void> {
    const start: number = Date.now();
    this.isSwitchingRepo = true;
    this.resetConfigState();
    this.bumpVersion();
    try {
      await this.loadConfigsForOperation(vodApiUrl, undefined, operationId);
      this.ensureConfigOperation(operationId);
      LogManager.logDebug(`配置切换成功 [${vodApiUrl}] (${Date.now() - start}ms)`);
    } catch (err) {
      if (operationId !== this.configOperationEpoch) {
        LogManager.logDebug(`配置切换结果已过期 [${vodApiUrl}]`);
        return;
      }
      const desc: string = describeError(err as Object);
      tvboxLog(`配置加载失败: ${desc}`);
      LogManager.logDebug(`配置切换失败 [${vodApiUrl}] (${Date.now() - start}ms): ${desc}`);
      this.resetConfigState(); // 失败：保持未配置空态
    }
    if (operationId !== this.configOperationEpoch) {
      return;
    }
    this.isSwitchingRepo = false;
    this.completedRepoSwitchOperationId = operationId;
    // 切换动作本身就是一次「配置加载已出结果」，启动 loading 不该在切换后还挂着。
    this.configDidLoad = true;
    this.bumpVersion();
    AppEvents.post(CONFIG_DID_RELOAD);
  }

  /** 页面在收到无载荷 CONFIG_DID_RELOAD 后，用操作号确认这是自己等待的切换结果。 */
  isRepoSwitchComplete(operationId: number): boolean {
    return operationId > 0 && this.completedRepoSwitchOperationId === operationId;
  }

  /**
   * 清空当前配置状态，让首页回到「未设置配置」空态（源列表空 → 源菜单/分类/内容都空）。
   * 刻意保留 multiRepoList：线路切换失败时列表还在，用户可以切回原线路。
   */
  private resetConfigState(): void {
    this.liveLoadEpoch = this.liveLoadEpoch + 1;
    this.currentConfig = null;
    this.sourceBeanList = [];
    SourceNameCache.reload([]);
    this.homeSourceBean = null;
    this.parseBeanList = [];
    this.liveChannelGroupList = [];
    this.wallpaper = '';
    this.configUrl = '';
    this.liveConfigUrl = '';
    this.discoveredLiveUrls = [];
    this.liveSourceOptions = [];
    this.globalSpiderUrl = '';
    this.activeRepoUrl = '';
    this.didResolveMulti = false;
    this.isLoaded = false;
  }

  // MARK: - 配置历史名称（弹窗显示：自定义名 > 自动站点名 > 域名）

  /** 读 url → name 映射。preferences 不支持字典类型，故整张表存成 JSON 字符串。 */
  private readNameMap(prefKey: string): Map<string, string> {
    const m: Map<string, string> = new Map<string, string>();
    const s: string = Prefs.getString(prefKey);
    if (s.length === 0) {
      return m;
    }
    const o: JsonObject | null = parseObject(s);
    if (o === null) {
      return m;
    }
    for (const k of Object.keys(o)) {
      const v: Object | undefined = o[k];
      if (typeof v === 'string') {
        m.set(k, v as string);
      }
    }
    return m;
  }

  private writeNameMap(prefKey: string, m: Map<string, string>): void {
    const rec: Record<string, Object> = {};
    m.forEach((v: string, k: string): void => {
      rec[k] = v;
    });
    try {
      Prefs.setString(prefKey, JSON.stringify(rec));
    } catch (err) {
      LogManager.logDebug(`配置名称持久化失败: ${err}`);
    }
  }

  /** 配置历史条目的显示名：用户改名 > 自动站点名 > 域名 > 原地址。 */
  configDisplayName(url: string): string {
    const key: string = url.trim();
    const custom: string | null = this.historyName(key);
    if (custom !== null && custom.length > 0) {
      return custom;
    }
    const automatic: string | undefined = this.readNameMap(HawkConfig.API_HISTORY_AUTO_NAMES).get(key);
    if (automatic !== undefined && automatic.length > 0) {
      return automatic;
    }
    return this.friendlyRepoName(key);
  }

  /** 用户设置的名称覆盖；没有则 null。 */
  historyName(url: string): string | null {
    const v: string | undefined = this.readNameMap(HawkConfig.API_HISTORY_NAMES).get(url.trim());
    return v === undefined ? null : v;
  }

  /** 设置 / 清除用户名称：空串删除覆盖，显示自动回退到站点名或域名。 */
  setHistoryName(name: string, url: string): void {
    const key: string = url.trim();
    if (key.length === 0) {
      return;
    }
    const m: Map<string, string> = this.readNameMap(HawkConfig.API_HISTORY_NAMES);
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      m.delete(key);
    } else {
      m.set(key, trimmed);
    }
    this.writeNameMap(HawkConfig.API_HISTORY_NAMES, m);
  }

  /** 配置加载成功后更新自动站点名；用户名称覆盖保存在另一张表，不会被改写。 */
  private recordLoadedSiteName(url: string): void {
    const key: string = url.trim();
    if (key.length === 0) {
      return;
    }
    let n: string = '';
    const home: SourceBean | null = this.homeSourceBean;
    if (home !== null) {
      n = home.name;
    } else if (this.sourceBeanList.length > 0) {
      n = this.sourceBeanList[0].name;
    }
    if (n.length === 0) {
      return;
    }
    const m: Map<string, string> = this.readNameMap(HawkConfig.API_HISTORY_AUTO_NAMES);
    m.set(key, n);
    this.writeNameMap(HawkConfig.API_HISTORY_AUTO_NAMES, m);
  }

  // MARK: - 站点 / 解析器（对齐 iOS parseSites / parseParses）

  private parseSites(cfg: AppConfigData): void {
    const list: SiteConfig[] = cfg.sites !== undefined ? cfg.sites : [];
    const srcs: SourceBean[] = [];
    let i: number = 0;
    for (const s of list) {
      // iOS 缺 key 时用 UUID 兜底，但随机 key 每次加载都变，home_api 记住的首页源必然失配；
      // 这里改成按下标生成稳定 key（同一份配置重载后仍是同一个 key）。
      const key: string = s.key !== undefined && s.key.length > 0 ? s.key : `site_${i}`;
      srcs.push(new SourceBean(
        key,
        s.name !== undefined ? s.name : '未命名',
        s.api !== undefined ? s.api : '',
        s.searchable !== undefined ? s.searchable : 1,
        s.filterable !== undefined ? s.filterable : 1,
        s.quickSearch !== undefined ? s.quickSearch : 0,
        s.playerType !== undefined ? s.playerType : 0,
        s.type !== undefined ? s.type : 1,
        s.ext,
        s.jar));
      i = i + 1;
    }
    this.sourceBeanList = srcs;
    // iOS 靠 .configDidReload 通知 SourceNameCache 重载；这里直接喂数据，省一次事件往返。
    SourceNameCache.reload(srcs);

    const saved: string = Prefs.getString(HawkConfig.HOME_API);
    const found: SourceBean | undefined = saved.length > 0
      ? srcs.find((b: SourceBean): boolean => b.key === saved)
      : undefined;
    if (found !== undefined) {
      this.homeSourceBean = found;
      return;
    }
    // 默认首页源：优先不需要代理的（type≠3），配了 Spider 代理才允许退到 type=3。
    const hasProxy: boolean =
      Prefs.getString(HawkConfig.SPIDER_PROXY_URL, HawkConfig.SPIDER_PROXY_DEFAULT).length > 0;
    let preferred: SourceBean | undefined = srcs.find((b: SourceBean): boolean => b.type !== 3);
    if (preferred === undefined && hasProxy) {
      preferred = srcs.find((b: SourceBean): boolean => b.type === 3);
    }
    if (preferred === undefined && srcs.length > 0) {
      preferred = srcs[0];
    }
    this.homeSourceBean = preferred === undefined ? null : preferred;
  }

  private parseParses(cfg: AppConfigData): void {
    const list: ParseConfig[] = cfg.parses !== undefined ? cfg.parses : [];
    const out: ParseBean[] = [];
    for (const p of list) {
      out.push(new ParseBean(
        p.name !== undefined ? p.name : '',
        p.url !== undefined ? p.url : '',
        p.type !== undefined ? p.type : 0));
    }
    this.parseBeanList = out;
  }

  getSource(key: string): SourceBean | null {
    const b: SourceBean | undefined = this.sourceBeanList.find((s: SourceBean): boolean => s.key === key);
    return b === undefined ? null : b;
  }

  /** 切换首页源并记住选择（对齐 iOS `setHomeSource`，键仍是 home_api）。 */
  setHomeSource(s: SourceBean): void {
    this.homeSourceBean = s;
    Prefs.setString(HawkConfig.HOME_API, s.key);
    this.bumpVersion();
  }

  // MARK: - 抓取 + 逐层降级解析（对齐 iOS fetchConfig / fetchText）

  /**
   * 抓一个配置地址，顺序与 iOS 完全一致：
   *   1. 拉原始文本（20s TTL 缓存）
   *   2. 图片 / 网页响应直接判失效（失效的免费域名多半返回图片或落地页）
   *   3. 剥注释 + 去结构性尾逗号
   *   4. 当点播配置解：sites / lives / parses 任一非空即算有效
   *   5. 当多仓入口解：捕获线路列表，依次递归候选
   *   6. 当中转页解：扫出跳转地址，依次递归
   * depth 超限 / 空地址 / 循环引用直接抛 ConfigError。
   *
   * 与 iOS 的差异：iOS 第 5 步只要「是个 JSON 对象」就一定走多仓分支并在候选为空时抛错，
   * 于是第 6 步对 JSON 中转页永远不可达（`{"url":"…"}` 这种会报「多仓库无可用地址」）。
   * 这里改成候选为空就继续往下走，第 6 步才真正兜得住 JSON 中转页。
   */
  private async fetchConfig(url: string, visited: Set<string>, depth: number,
    operationId: number): Promise<FetchResult> {
    this.ensureConfigOperation(operationId);
    const indent: string = '  '.repeat(depth);
    tvboxLog(`${indent}→ [depth=${depth}] 请求: ${url}`);
    if (depth > MAX_DEPTH) {
      throw ConfigError.parse(`跳转层级过深(${depth})`);
    }
    const norm: string = normalizeUrl(url);
    if (norm.length === 0) {
      throw ConfigError.parse('地址为空');
    }
    const key: string = norm.toLowerCase();
    if (visited.has(key)) {
      throw ConfigError.parse(`循环引用: ${norm}`);
    }
    const nextVisited: Set<string> = new Set<string>();
    visited.forEach((v: string): void => {
      nextVisited.add(v);
    });
    nextVisited.add(key);

    let rawText: string = '';
    try {
      rawText = await this.fetchText(norm);
      this.ensureConfigOperation(operationId);
    } catch (err) {
      const e: Error = err instanceof Error ? err as Error : new Error(`${err}`);
      tvboxLog(`${indent}✗ 网络请求失败: ${describeError(e)}`);
      throw e;
    }
    tvboxLog(`${indent}  原始响应 (${rawText.length} chars)`, rawText);

    if (looksLikeImage(rawText)) {
      tvboxLog(`${indent}✗ 响应是图片文件, 非 JSON 配置`);
      throw ConfigError.parse('此配置地址已失效\n返回的是图片而非 JSON 数据\n请更换配置地址');
    }
    if (looksLikeHtml(rawText)) {
      tvboxLog(`${indent}✗ 响应是 HTML 页面, 非 JSON 配置`);
      throw ConfigError.parse('此配置地址返回的是网页\n请确认 URL 正确指向 JSON 配置文件');
    }

    const cleaned: string = stripComments(rawText);
    if (cleaned !== rawText) {
      tvboxLog(`${indent}  去除注释后 (${cleaned.length} chars)`, cleaned);
    }

    const obj: JsonObject | null = parseObject(cleaned);
    if (obj !== null) {
      const cfg: AppConfigData = AppConfigData.fromJson(obj);
      const nSites: number = cfg.sites !== undefined ? cfg.sites.length : 0;
      const nLives: number = cfg.lives !== undefined ? cfg.lives.length : 0;
      const nParses: number = cfg.parses !== undefined ? cfg.parses.length : 0;
      tvboxLog(`${indent}  配置解析: sites=${nSites}, lives=${nLives}, parses=${nParses}`);
      if (cfg.hasUsableContent) {
        tvboxLog(`${indent}  ✅ 有效配置!`);
        return new FetchResult(cfg, norm);
      }
      tvboxLog(`${indent}  无可用内容, 尝试其他解析方式...`);

      // 多仓入口：同一份 JSON 换 MultiRepoConfigData 再看一遍。
      const multi: MultiRepoConfigData = MultiRepoConfigData.fromJson(obj);
      const cands: string[] = dedupeUrls(
        multi.candidateUrls.map((u: string): string => normalizeUrl(u)));
      if (cands.length > 0) {
        // 线路条目全量捕获（候选全失败也保留列表，用户可手动切换重试）。
        const entries: MultiRepoEntry[] = [];
        const raw: MultiRepoConfigEntry[] = multi.urls !== undefined ? multi.urls : [];
        for (const e of raw) {
          const u: string = e.url !== undefined ? e.url.trim() : '';
          if (u.length === 0) {
            continue;
          }
          entries.push(new MultiRepoEntry(e.name !== undefined ? e.name : '', u));
        }
        if (entries.length > 0) {
          this.ensureConfigOperation(operationId);
          this.didResolveMulti = true;
          this.multiRepoList = entries;
        }
        return await this.tryCandidates(cands, nextVisited, depth, indent, true, operationId);
      }
    } else {
      tvboxLog(`${indent}  不是 JSON 对象, 按中转页处理`);
    }

    // 中转页：把正文里的地址扫出来逐个试（nextVisited 已含本层 key，天然排除自指）。
    const redirects: string[] = dedupeUrls(extractRedirects(cleaned))
      .filter((r: string): boolean => !nextVisited.has(r.toLowerCase()));
    tvboxLog(`${indent}  提取到 ${redirects.length} 个跳转候选`);
    if (redirects.length > 0) {
      return await this.tryCandidates(redirects, nextVisited, depth, indent, false, operationId);
    }

    tvboxLog(`${indent}✗ 所有解析方式均失败`);
    tvboxLog(`${indent}  原始内容前 1000 字符:`, cleaned.substring(0, 1000));
    throw ConfigError.parse(`配置格式不受支持\n(已加载 ${rawText.length} 字符, HTTP 200)\n请在日志中查看原始响应内容`);
  }

  /**
   * 逐个试候选地址，第一个成功即返回。全失败时：
   * 多仓分支抛「多仓库全部失败」（与 iOS 一致，用户能看出是仓地址的问题）；
   * 跳转分支则抛最后一个错误，让外层 fetchConfig 的兜底文案接手。
   */
  private async tryCandidates(cands: string[], visited: Set<string>, depth: number,
    indent: string, isMulti: boolean, operationId: number): Promise<FetchResult> {
    this.ensureConfigOperation(operationId);
    const total: number = Math.min(cands.length, MAX_CANDIDATES);
    let lastErr: Error | null = null;
    for (let i: number = 0; i < total; i++) {
      const c: string = cands[i];
      tvboxLog(`${indent}  ${isMulti ? '尝试' : '尝试跳转'} #${i + 1}/${total}: ${c}`);
      try {
        return await this.fetchConfig(c, visited, depth + 1, operationId);
      } catch (err) {
        const e: Error = err instanceof Error ? err as Error : new Error(`${err}`);
        tvboxLog(`${indent}    #${i + 1} 失败: ${describeError(e)}`);
        lastErr = e;
      }
    }
    if (isMulti) {
      throw ConfigError.parse(lastErr !== null ? `多仓库全部失败: ${describeError(lastErr)}` : '多仓库无可用地址');
    }
    if (lastErr !== null) {
      throw lastErr;
    }
    throw ConfigError.parse('跳转候选全部失败');
  }

  /** 原始文本缓存：同一份多仓入口在一次加载里会被反复读，20s 内直接复用（对齐 iOS fetchText）。 */
  private async fetchText(url: string): Promise<string> {
    const key: string = url.toLowerCase();
    const now: number = Date.now();
    const e: RawCacheEntry | undefined = this.rawCache.get(key);
    if (e !== undefined && now - e.time <= CACHE_TTL_MS) {
      tvboxLog(`  使用缓存: ${truncate(url, 60)}`);
      return e.content;
    }
    this.rawCache.delete(key);
    const text: string = await NetworkManager.getString(url);
    this.rawCache.set(key, new RawCacheEntry(text, now));
    return text;
  }

  // MARK: - 直播解析（对齐 iOS parseLives / parseLiveContent / parseInlineChannels / appendChannel）

  /**
   * 并行拉每条 live：谁先回来谁先合并、先发事件（直播页监听 LIVE_CHANNELS_DID_LOAD 增量刷新），
   * 慢源不拖住整体 —— 与 iOS 的 withTaskGroup + 增量发布语义一致。
   */
  /**
   * 立即应用独立直播地址（设置页「直播地址」或直播页切换直播源调用）：
   * 写入 Prefs、更新 liveSourceOptions 并立即异步解析 M3U/TXT 频道列表。
   */
  applyLiveUrl(rawUrl: string): void {
    const trimmed: string = rawUrl.trim();
    Prefs.setString(HawkConfig.LIVE_API_URL, trimmed);
    const currentVod: string = Prefs.getString(HawkConfig.API_URL).trim();
    if (currentVod.length > 0) {
      Prefs.setString(HawkConfig.LIVE_API_URL_FOR, normalizeUrl(currentVod));
    }
    this.liveLoadEpoch = this.liveLoadEpoch + 1;
    const epoch: number = this.liveLoadEpoch;
    if (trimmed.length === 0) {
      this.liveChannelGroupList = [];
      this.bumpVersion();
      AppEvents.post(LIVE_CHANNELS_DID_LOAD);
      return;
    }
    const normalized: string = normalizeUrl(trimmed);
    const exists: boolean = this.liveSourceOptions.some(
      (o: LiveSourceOption): boolean => normalizeUrl(o.url) === normalized
    );
    if (!exists) {
      const opt: LiveSourceOption = new LiveSourceOption(this.friendlyRepoName(normalized), normalized);
      this.liveSourceOptions = [opt, ...this.liveSourceOptions];
    }
    const cfg: LiveConfig = new LiveConfig();
    cfg.name = this.friendlyRepoName(normalized);
    cfg.url = normalized;
    this.liveChannelGroupList = [];
    this.bumpVersion();
    AppEvents.post(LIVE_CHANNELS_DID_LOAD);
    this.parseLives([cfg], normalized, epoch).catch((err: Object): void => {
      LogManager.logError(`[Live] 加载独立直播地址失败: ${describeError(err)}`);
    });
  }

  private async parseLives(lives: LiveConfig[], apiUrl: string, epoch: number): Promise<LiveChannelGroup[]> {
    const urls: string[] = [];
    for (const live of lives) {
      const u: string | undefined = live.url;
      if (u !== undefined && u.trim().length > 0) {
        urls.push(this.resolveLiveUrl(u, apiUrl));
      }
    }
    LogManager.logDebug(`parseLives 开始: lives=${lives.length}, apiUrl=${apiUrl}, urls=${urls.join(', ')}`);

    const groups: Map<string, LiveChannelGroup> = new Map<string, LiveChannelGroup>();
    const jobs: Promise<void>[] = [];
    let idx: number = 0;
    for (const live of lives) {
      const i: number = idx;
      idx = idx + 1;
      jobs.push(this.loadOneLive(live, apiUrl).then((r: LiveParseResult): void => {
        if (epoch !== this.liveLoadEpoch) {
          return;
        }
        LogManager.logDebug(`  live[${i}] ${r.debug}`);
        this.mergeLiveGroups(r.groups, groups);
        this.liveChannelGroupList = this.sortedGroups(groups);
        this.bumpVersion();
        AppEvents.post(LIVE_CHANNELS_DID_LOAD);
      }));
    }
    await Promise.all(jobs);
    const sorted: LiveChannelGroup[] = this.sortedGroups(groups);
    LogManager.logDebug(`parseLives 结束: 总分组=${sorted.length} ` +
      `[${sorted.map((g: LiveChannelGroup): string => g.groupName).join(', ')}]`);
    return sorted;
  }

  /** 拉 + 解一条 live（远端地址与内联 channels 都算）。永不 reject：单源失败只记 debug。 */
  private async loadOneLive(live: LiveConfig, apiUrl: string): Promise<LiveParseResult> {
    const parsed: LiveChannelGroup[] = [];
    const debug: string[] = [];
    const source: LiveSourceOption = this.runtimeSource(live, apiUrl);
    const logoTemplate: string = source.logoTemplate;
    const u: string | undefined = live.url;
    if (u !== undefined && u.trim().length > 0) {
      const resolved: string = source.url;
      try {
        const content: string = await NetworkManager.getString(resolved,
          { headers: source.playbackHeaders() });
        const p: LiveChannelGroup[] = this.parseLiveContent(content, logoTemplate, source);
        for (const g of p) {
          parsed.push(g);
        }
        debug.push(`getString OK len=${content.length} 解析分组=${p.length} ` +
          `[${p.map((g: LiveChannelGroup): string => g.groupName).join(', ')}]`);
      } catch (err) {
        debug.push(`getString FAIL: ${describeError(err as Object)}`);
      }
    }
    const chs: LiveChannelConfig[] | undefined = live.channels;
    if (chs !== undefined) {
      const defaultGroup: string = live.group === undefined ? '其他' : live.group;
      const p: LiveChannelGroup[] = this.parseInlineChannels(chs, logoTemplate, source, defaultGroup);
      for (const g of p) {
        parsed.push(g);
      }
      debug.push(`内联 channels=${chs.length} 分组=${p.length}`);
    }
    if (debug.length === 0) {
      debug.push('无 url 无内联');
    }
    return new LiveParseResult(parsed, debug.join('; '));
  }

  /**
   * 直播源正文解析。首行是 `#EXTM3U` 走 M3U 分支，否则按 TXT（`name,url` + `,#genre#` 分组）解。
   * 与 iOS 的小差异：group-title 这里也走 m3uAttribute（大小写不敏感），iOS 那处是大小写敏感的。
   */
  private parseLiveContent(content: string, logoTemplate: string,
    source: LiveSourceOption = new LiveSourceOption()): LiveChannelGroup[] {
    const groups: Map<string, LiveChannelGroup> = new Map<string, LiveChannelGroup>();
    const lines: string[] = content.split('\n');
    const first: string = lines.length > 0 ? lines[0].trim().toUpperCase() : '';
    const isM3U: boolean = first.startsWith('#EXTM3U');

    if (isM3U) {
      let name: string = '';
      let grp: string = '默认';
      let channelLogo: string = '';
      for (const line of lines) {
        const t: string = line.trim();
        if (t.startsWith('#EXTINF:')) {
          const comma: number = t.lastIndexOf(',');
          if (comma >= 0) {
            name = t.substring(comma + 1).trim();
          }
          grp = '默认';
          const lg: string | null = m3uAttribute('tvg-logo', t);
          channelLogo = lg !== null ? lg : '';
          const gt: string | null = m3uAttribute('group-title', t);
          if (gt !== null) {
            grp = gt;
          }
        } else if (isStreamUrl(t)) {
          if (name.length > 0) {
            const logo: string = channelLogo.length > 0
              ? channelLogo : resolveLogoTemplate(logoTemplate, name);
            this.appendChannel(name, [t], logo, grp, groups, source);
            name = '';
            channelLogo = '';
          }
        }
      }
      return this.sortedGroups(groups);
    }

    let currentGroup: string = '默认';
    for (const line of lines) {
      const t: string = line.trim();
      if (t.length === 0) {
        continue;
      }
      if (t.endsWith(',#genre#') || t.endsWith('，#genre#')) {
        currentGroup = t.split(',#genre#').join('').split('，#genre#').join('');
        continue;
      }
      const parts: string[] = t.split(',');
      if (parts.length < 2) {
        continue;
      }
      const nm: string = parts[0].trim();
      // url 里可能自带逗号（`?a=1,2`），所以第一个逗号之后的整段都算地址。
      const rawUrl: string = parts.slice(1).join(',').trim();
      const urls: string[] = this.splitTxtUrls(rawUrl);
      if (nm.length > 0 && urls.length > 0) {
        this.appendChannel(nm, urls, resolveLogoTemplate(logoTemplate, nm), currentGroup, groups, source);
      }
    }
    return this.sortedGroups(groups);
  }

  /** TXT 的多线路使用 `#` 分隔；只有每段都能独立识别为流地址时才拆，避免破坏 URL fragment。 */
  private splitTxtUrls(raw: string): string[] {
    const value: string = raw.trim();
    if (!value.includes('#')) {
      return isStreamUrl(value) ? [value] : [];
    }
    const candidates: string[] = value.split('#').map((item: string): string => item.trim());
    if (candidates.length > 1 && candidates.every((item: string): boolean => isStreamUrl(item))) {
      return candidates;
    }
    return isStreamUrl(value) ? [value] : [];
  }

  /** 配置里内联的 channels（无需再拉网络），分组缺省「其他」，对齐 iOS parseInlineChannels。 */
  private parseInlineChannels(chs: LiveChannelConfig[], logoTemplate: string,
    source: LiveSourceOption, defaultGroup: string = '其他'): LiveChannelGroup[] {
    const groups: Map<string, LiveChannelGroup> = new Map<string, LiveChannelGroup>();
    for (const ch of chs) {
      const name: string = ch.name !== undefined ? ch.name : '';
      const own: string = ch.logo !== undefined ? ch.logo : '';
      const logo: string = own.length > 0 ? own : resolveLogoTemplate(logoTemplate, name);
      const rawUrls: string[] = ch.urls !== undefined ? ch.urls : [];
      const rawGroup: string = ch.group !== undefined ? ch.group : defaultGroup;
      const group: LiveGroupSpec = this.parseInlineGroup(rawGroup);
      for (let lineIndex: number = 0; lineIndex < rawUrls.length; lineIndex++) {
        const parsed: LiveInlineLine = this.parseInlineLine(rawUrls[lineIndex], lineIndex);
        if (parsed.url.length === 0) {
          continue;
        }
        const lineSource: LiveSourceOption = new LiveSourceOption(source.name, source.url, source.type,
          source.userAgent, source.epgUrl, source.logoTemplate, source.playerType);
        if (parsed.sourceName.length > 0) {
          lineSource.name = parsed.sourceName;
        }
        this.appendChannel(name, [parsed.url], logo, group.name, groups, lineSource);
        const inserted: LiveChannelGroup | undefined = groups.get(group.name);
        if (inserted !== undefined && group.isPassword) {
          inserted.isPassword = true;
        }
      }
    }
    return this.sortedGroups(groups);
  }

  /** Android 内联分组允许 `分组_密码`；只对内联数据解释该约定，M3U/TXT 的下划线保持原义。 */
  private parseInlineGroup(raw: string): LiveGroupSpec {
    const value: string = raw.trim().length > 0 ? raw.trim() : '其他';
    const separator: number = value.indexOf('_');
    if (separator <= 0 || separator >= value.length - 1) {
      return new LiveGroupSpec(value, false);
    }
    return new LiveGroupSpec(value.substring(0, separator), true);
  }

  /** Android 内联格式允许 `url$线路名`；只切最后一个 `$`，避免误伤 URL 查询参数。 */
  private parseInlineLine(raw: string, index: number): LiveInlineLine {
    const value: string = raw.trim();
    const separator: number = value.lastIndexOf('$');
    if (separator <= 0 || separator >= value.length - 1) {
      return new LiveInlineLine(value, `线路${index + 1}`);
    }
    const candidate: string = value.substring(0, separator).trim();
    const label: string = value.substring(separator + 1).trim();
    return isStreamUrl(candidate) ? new LiveInlineLine(candidate, label) :
      new LiveInlineLine(value, `线路${index + 1}`);
  }

  /**
   * 往分组表里塞一个频道：同名频道合并地址（去重）并补空 logo，否则新建。
   * iOS 的 LiveChannelGroup/Item 是 struct（改副本再写回），这里是 class，直接就地改。
   */
  private appendChannel(name: string, urls: string[], logo: string, groupName: string,
    groups: Map<string, LiveChannelGroup>, source: LiveSourceOption = new LiveSourceOption()): void {
    const nm: string = name.trim();
    // iOS 判空用 trim 后的串、取值却用原串（分组名可能带前后空格），这里照搬以保持分组键一致。
    const gn: string = groupName.trim().length === 0 ? '默认' : groupName;
    const validUrls: string[] = [];
    for (const u of urls) {
      const t: string = u.trim();
      if (isStreamUrl(t) && !validUrls.includes(t)) {
        validUrls.push(t);
      }
    }
    if (nm.length === 0 || validUrls.length === 0) {
      return;
    }
    let grp: LiveChannelGroup | undefined = groups.get(gn);
    if (grp === undefined) {
      const g: LiveChannelGroup = new LiveChannelGroup();
      g.groupName = gn;
      g.groupIndex = groups.size;
      groups.set(gn, g);
      grp = g;
    }
    const existing: LiveChannelItem | undefined = grp.channels.find(
      (c: LiveChannelItem): boolean => c.channelName === nm);
    if (existing !== undefined) {
      for (const u of validUrls) {
        if (!existing.channelUrls.includes(u)) {
          existing.channelUrls.push(u);
          this.appendLineMetadata(existing, source);
        }
      }
      if (existing.logo.length === 0 && logo.length > 0) {
        existing.logo = logo;
      }
      return;
    }
    const ch: LiveChannelItem = new LiveChannelItem();
    ch.channelName = nm;
    ch.channelIndex = grp.channels.length;
    ch.channelUrls = validUrls;
    for (const _url of validUrls) {
      this.appendLineMetadata(ch, source);
    }
    ch.logo = logo;
    grp.channels.push(ch);
  }

  private appendLineMetadata(channel: LiveChannelItem, source: LiveSourceOption): void {
    channel.lineUserAgents.push(source.userAgent);
    channel.lineEpgUrls.push(source.epgUrl);
    channel.lineSourceNames.push(source.name);
    channel.linePlayerTypes.push(source.playerType);
  }

  private runtimeSource(live: LiveConfig, base: string): LiveSourceOption {
    const raw: string = live.url === undefined ? '' : live.url.trim();
    const url: string = raw.length === 0 ? '' : this.resolveLiveUrl(raw, base);
    const nameRaw: string = live.name === undefined ? '' : live.name.trim();
    const name: string = nameRaw.length > 0 ? nameRaw : url;
    const type: number = live.type === undefined ? 0 : live.type;
    const ua: string = live.ua === undefined ? '' : live.ua.trim();
    const epgRaw: string = live.epg === undefined ? '' : live.epg.trim();
    const epg: string = epgRaw.length === 0 ? '' : this.resolveLiveUrl(epgRaw, base);
    const logo: string = live.logo === undefined ? '' : live.logo.trim();
    const playerType: number = live.playerType === undefined ? 0 : live.playerType;
    return new LiveSourceOption(name, url, type, ua, epg, logo, playerType);
  }

  private sourceForChannel(channel: LiveChannelItem, lineIndex: number): LiveSourceOption {
    const source: LiveSourceOption = new LiveSourceOption();
    source.name = lineIndex < channel.lineSourceNames.length ? channel.lineSourceNames[lineIndex] : '';
    source.userAgent = lineIndex < channel.lineUserAgents.length ? channel.lineUserAgents[lineIndex] : '';
    source.epgUrl = lineIndex < channel.lineEpgUrls.length ? channel.lineEpgUrls[lineIndex] : '';
    source.playerType = lineIndex < channel.linePlayerTypes.length ? channel.linePlayerTypes[lineIndex] : 0;
    return source;
  }

  /** 把一批已解析的分组并进累积表；逐线路合并，保留每个 URL 自己的 UA/EPG/来源。 */
  private mergeLiveGroups(incoming: LiveChannelGroup[], groups: Map<string, LiveChannelGroup>): void {
    for (const g of incoming) {
      for (const ch of g.channels) {
        for (let lineIndex: number = 0; lineIndex < ch.channelUrls.length; lineIndex++) {
          this.appendChannel(ch.channelName, [ch.channelUrls[lineIndex]], ch.logo, g.groupName, groups,
            this.sourceForChannel(ch, lineIndex));
        }
      }
    }
  }

  /** 按 groupIndex（= 首次出现顺序）排序，对齐 iOS sortedGroups。 */
  private sortedGroups(groups: Map<string, LiveChannelGroup>): LiveChannelGroup[] {
    const out: LiveChannelGroup[] = [];
    groups.forEach((g: LiveChannelGroup): void => {
      out.push(g);
    });
    return out.sort((a: LiveChannelGroup, b: LiveChannelGroup): number => a.groupIndex - b.groupIndex);
  }

  /**
   * 直播地址解析：带协议直接用，否则相对 base 拼。
   * 先 normalizeUrl 再判协议 —— iOS 靠 `URL(string:)` 能认出 `https:/x` 这种少斜杠写法，
   * 而单纯找 `://` 认不出，会把它错当相对路径拼到 base 上。
   */
  private resolveLiveUrl(url: string, base: string): string {
    const t: string = normalizeUrl(url);
    if (hasScheme(t)) {
      return t;
    }
    return normalizeUrl(resolveRelativeUrl(url.trim(), base));
  }
}

/** parseLives 里单条 live 的产出：分组 + 一行调试文案（对齐 iOS 那个匿名元组）。 */
class LiveParseResult {
  groups: LiveChannelGroup[] = [];
  debug: string = '';

  constructor(groups: LiveChannelGroup[], debug: string) {
    this.groups = groups;
    this.debug = debug;
  }
}

/** 内联频道的一条线路：播放 URL 与可选显示名称。 */
class LiveInlineLine {
  url: string = '';
  sourceName: string = '';

  constructor(url: string, sourceName: string) {
    this.url = url;
    this.sourceName = sourceName;
  }
}

class LiveGroupSpec {
  name: string = '';
  isPassword: boolean = false;

  constructor(name: string, isPassword: boolean) {
    this.name = name;
    this.isPassword = isPassword;
  }
}

// MARK: - 响应类型嗅探 / 小工具

/**
 * 图片响应嗅探。getString 是按 UTF-8 解码的，二进制字节会落成替换字符 U+FFFD：
 * JPEG 的 FF D8 → 两个替换字符，PNG 的 89 → 一个替换字符 + 'PNG'，GIF 头本身是 ASCII。
 * （iOS 直接比 `\u{FF}\u{D8}` 这种「按字节当字符」的前缀，鸿蒙侧拿不到未解码字节，只能认替换字符。）
 */
function looksLikeImage(text: string): boolean {
  const head: string = text.substring(0, 8);
  return head.startsWith('GIF8') || head.startsWith('�PNG') || head.startsWith('��');
}

/** 网页响应嗅探。iOS 只判未 trim 的前缀，这里先掐头去空白（含 BOM）再判，且大小写不敏感。 */
function looksLikeHtml(text: string): boolean {
  const head: string = text.substring(0, 64).trim().toLowerCase();
  return head.startsWith('<!doctype') || head.startsWith('<html');
}

/** 按小写去重 + 丢空串，保持首次出现顺序（iOS 用 Set 去重，候选顺序不确定，这里刻意稳定）。 */
function dedupeUrls(list: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  for (const u of list) {
    const t: string = u.trim();
    if (t.length === 0) {
      continue;
    }
    const k: string = t.toLowerCase();
    if (seen.has(k)) {
      continue;
    }
    seen.add(k);
    out.push(t);
  }
  return out;
}

/** 对齐 iOS `String.truncated(_:)`：日志里截长地址。 */
function truncate(s: string, maxLen: number): string {
  return s.length <= maxLen ? s : `${s.substring(0, maxLen)}…`;
}

// MARK: - 源名短名缓存

/**
 * 对齐 iOS `TVBoxCore/Services/SourceNameCache.swift`：把带装饰的站点名截成短名，
 * 搜索结果、详情页的「来源」标签用它显示。
 *
 * 两处差异（都是刻意的）：
 * 1. iOS 靠监听 `.configDidReload` 自己重载，这里由 `ApiConfig.parseSites` 直接喂数据 ——
 *    少一次事件往返，也没有「事件还没到、页面已经读了旧表」的时序缝。
 * 2. iOS 先把 `┃` 全删掉再按 `┃│｜` 切分，等于 `┃` 这个分隔符自己失效了
 *    （`央视┃高清` 在 iOS 上得到 `央视高清`）。这里三种竖线一视同仁，取第一段。
 */
class SourceNameCacheImpl {
  private map: Map<string, string> = new Map<string, string>();

  /** 没有对应源就返回 null，调用方回落显示 sourceKey 或原始名。 */
  get(key: string): string | null {
    const v: string | undefined = this.map.get(key);
    return v === undefined ? null : v;
  }

  /** 整表替换（而不是增量），确保切换配置后不会残留上一份仓库的源名。 */
  reload(sources: SourceBean[]): void {
    const m: Map<string, string> = new Map<string, string>();
    for (const s of sources) {
      m.set(s.key, shortSourceName(s.name));
    }
    this.map = m;
  }
}

/** `央视┃高清` → `央视`。切出来是空的就回退原名（有些源整个名字就是装饰符）。 */
function shortSourceName(name: string): string {
  let s: string = name;
  const seps: string[] = ['┃', '│', '｜'];
  for (const sep of seps) {
    const i: number = s.indexOf(sep);
    if (i >= 0) {
      s = s.substring(0, i);
    }
  }
  const t: string = s.trim();
  return t.length > 0 ? t : name;
}

/** 全局单例，对齐 iOS `SourceNameCache.shared`。由 ApiConfig 负责刷新，页面只读。 */
export const SourceNameCache: SourceNameCacheImpl = new SourceNameCacheImpl();

/** 全局单例，对齐 iOS `ApiConfig.shared`。 */
export const ApiConfig: ApiConfigImpl = new ApiConfigImpl();
