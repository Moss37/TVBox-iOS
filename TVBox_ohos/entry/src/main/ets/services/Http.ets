/**
 * services/Http.ets — 网络层，对齐 iOS `TVBoxCore/Services/NetworkManager.swift`（H1-1）。
 *
 * 对齐点（逐条照搬 iOS 行为）：
 *   - UA 固定 `okhttp/3.12.1`（不少源站按 UA 白名单放行，改了就 403）；
 *   - 指数退避重试：base 0.5s、上限 8s、抖动 0–0.5s，默认重试 2 次（总共 3 次尝试）；
 *   - 可重试 HTTP 状态：408/429/500/502/503/504；
 *   - `file://` 直连磁盘读，不进 HTTP 栈（本地源 csp_Local 的直链就是 file://）；
 *   - `postJSON` 默认 120s 读超时（jar 源首次要在 worker 侧下载 jar + 初始化 spider，短超时会永远加载不出）；
 *   - `withTimeout(30, …)` 给「配置加载 / 首页切源」兜总时长。
 *
 * 三处有意的平台差异，都是 HarmonyOS 侧更优或必须：
 *   1. **证书校验保留**。iOS 的 `TVBoxSessionDelegate` 无条件信任服务端证书，那是为了让 DoH「把 host 换成 IP
 *      直连」还能握手成功。鸿蒙侧 DoH 走 `connection.addCustomDnsRule(host, ip[])`：URL 里仍是域名，
 *      SNI 与证书校验都正常，所以**不照搬 iOS 的无条件信任**（PORT_PARITY_PLAN §3 明确要求），
 *      这里不设 caPath / 不关校验，走系统默认校验。
 *   2. **DoH 覆盖 HTTPS**。同理，iOS 因为改写 URL 主机名会破坏 SNI，只能对 http:// 生效；鸿蒙不改 URL，
 *      https:// 也能享受抗污染解析。
 *   3. **`doh_url` 设置真正生效**。iOS 设置页写了这个键但 NetworkManager 从没读过（死设置），
 *      这里读它：0=关闭、1=腾讯、2=阿里、3=360；**键不存在时按 iOS 的实际行为（腾讯+阿里依次试）**，
 *      不按设置页显示的「关闭」，避免比 iOS 弱。
 *
 * 另外：`usingCache: false`（iOS 走 URLCache 协议缓存，但配置/spider 接口经常不带 no-cache，
 * 缓存命中会导致「改了配置刷不出来」）；`maxLimit` 必须从默认 5MB 提到 64MB（电子书/大 JSON 会被截断）。
 */

import { http, connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { LogManager } from './Log';
import { Prefs } from './Preferences';
import { HawkConfig } from './Models';
import { parseObject, getArray, getInt, getString, JsonObject } from './Json';

/** 对齐 iOS `req.setValue("okhttp/3.12.1", forHTTPHeaderField: "User-Agent")`。 */
export const DEFAULT_UA: string = 'okhttp/3.12.1';
/** 默认重试次数（总尝试 = retries + 1），对齐 iOS `NetworkManager.defaultRetries`。 */
export const DEFAULT_RETRIES: number = 2;

const RETRY_BASE_MS: number = 500;
const RETRY_MAX_MS: number = 8000;
const RETRY_JITTER_MS: number = 500;
/** 连接建立超时，对齐 iOS `timeoutIntervalForRequest = 15`。 */
const CONNECT_TIMEOUT_MS: number = 15000;
/** 单请求读超时，对齐 iOS `timeoutIntervalForResource = 60`。 */
const READ_TIMEOUT_MS: number = 60000;
/** postJSON 默认读超时，对齐 iOS 的 120s。 */
const POST_TIMEOUT_MS: number = 120000;
/** 响应体上限：默认 5MB 对电子书/大配置不够用。 */
const MAX_BYTES: number = 64 * 1024 * 1024;

/** 可重试的 HTTP 状态码，与 iOS 同表。 */
const RETRYABLE_STATUS: number[] = [408, 429, 500, 502, 503, 504];
/**
 * 可重试的鸿蒙网络错误码（curl 错误码 + 2300000），对齐 iOS 那份 NSURLError 白名单：
 * 2300005 代理域名解析失败 / 2300006 域名解析失败 / 2300007 连接失败 / 2300028 超时 /
 * 2300035 SSL 握手失败 / 2300052 服务端没返回内容 / 2300055 发送失败 / 2300056 接收失败。
 * 注意 2300042（被主动中断）不在表内 —— 那是我们自己 destroy() 取消的，重试等于无视取消。
 */
const RETRYABLE_ERRNO: number[] = [2300005, 2300006, 2300007, 2300028, 2300035, 2300052, 2300055, 2300056];

/** DoH 服务器；索引与设置页「安全 DNS」选项一致（0 = 关闭，故这里从 1 开始映射）。 */
const DOH_SERVERS: string[] = [
  'https://doh.pub/dns-query',
  'https://dns.alidns.com/resolve',
  'https://doh.360.cn/dns-query',
];
/** 键不存在时的默认尝试顺序（腾讯 → 阿里），等价 iOS 硬编码的 dohServers。 */
const DOH_DEFAULT_ORDER: number[] = [0, 1];
const DOH_TIMEOUT_MS: number = 5000;
/** 解析结果缓存时长：DoH 应答里的 TTL 一般 60–600s，取 5 分钟折中。 */
const DOH_TTL_MS: number = 5 * 60 * 1000;

// MARK: - 错误

export enum NetworkErrorKind { InvalidURL, InvalidResponse, HttpError, Decoding, Timeout, Cancelled }

/** 对齐 iOS `enum NetworkError: LocalizedError`；message 即 iOS 的 errorDescription（用户可见文案照抄）。 */
export class NetworkError extends Error {
  readonly kind: NetworkErrorKind;
  /** HttpError 时的状态码，其余为 -1。 */
  readonly status: number;

  constructor(kind: NetworkErrorKind, message: string, status: number = -1) {
    super(message);
    this.name = 'NetworkError';
    this.kind = kind;
    this.status = status;
  }

  static invalidURL(u: string): NetworkError {
    return new NetworkError(NetworkErrorKind.InvalidURL, `invalid url: ${u}`);
  }

  static invalidResponse(): NetworkError {
    return new NetworkError(NetworkErrorKind.InvalidResponse, 'invalid response');
  }

  static httpError(code: number): NetworkError {
    return new NetworkError(NetworkErrorKind.HttpError, `HTTP ${code}`, code);
  }

  static decoding(msg: string): NetworkError {
    return new NetworkError(NetworkErrorKind.Decoding, `decode error: ${msg}`);
  }

  /** 文案与 iOS 一致（seconds=30 时逐字节相同）：`加载超时(30 秒)\n请检查网络后重试`。 */
  static timeout(seconds: number): NetworkError {
    return new NetworkError(NetworkErrorKind.Timeout, `加载超时(${seconds} 秒)\n请检查网络后重试`);
  }

  static cancelled(): NetworkError {
    return new NetworkError(NetworkErrorKind.Cancelled, 'cancelled');
  }
}

/** 把任意 catch 到的东西转成一行可读描述（对齐 iOS `errorDesc`）。 */
export function describeError(e: Object): string {
  if (e instanceof NetworkError) {
    return e.message;
  }
  if (e instanceof Error) {
    const be: BusinessError = e as BusinessError;
    const code: number = be.code === undefined ? 0 : be.code;
    return code > 0 ? `${e.message} (code ${code})` : e.message;
  }
  return `${e}`;
}

function errnoOf(e: Object): number {
  if (e instanceof Error) {
    const be: BusinessError = e as BusinessError;
    return be.code === undefined ? -1 : be.code;
  }
  return -1;
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (value: void) => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

// MARK: - 取消令牌

/**
 * 取消令牌，替代 iOS 的 `Task.cancel()`。
 * 鸿蒙没有结构化并发，只能靠 `HttpRequest.destroy()` 掐断底层连接；一个令牌可挂多个在飞请求
 * （重试会换新的 HttpRequest 实例，令牌要一路跟着）。
 * 用法：`const t = new HttpCancelToken(); NetworkManager.getString(u, { cancel: t }); … t.cancel()`。
 */
export class HttpCancelToken {
  private live: Set<http.HttpRequest> = new Set<http.HttpRequest>();
  private done: boolean = false;

  get cancelled(): boolean {
    return this.done;
  }

  cancel(): void {
    if (this.done) {
      return;
    }
    this.done = true;
    this.live.forEach((r: http.HttpRequest): void => {
      try {
        r.destroy();
      } catch (err) {
        // destroy 在请求已结束时会抛，忽略即可。
      }
    });
    this.live.clear();
  }

  /** @internal 由 perform() 调用。 */
  attach(r: http.HttpRequest): void {
    if (this.done) {
      try {
        r.destroy();
      } catch (err) {
      }
      return;
    }
    this.live.add(r);
  }

  /** @internal 由 perform() 调用。 */
  detach(r: http.HttpRequest): void {
    this.live.delete(r);
  }
}

/** 请求可选项。对齐 iOS 的 `headers:` / `retries:` 尾随参数，另加超时与取消。 */
export interface HttpOptions {
  headers?: Record<string, string>;
  retries?: number;
  /** 读超时（ms）。默认 60000；postJSON 默认 120000。 */
  timeoutMs?: number;
  /** 响应体上限（字节）。默认 64MB。 */
  maxBytes?: number;
  cancel?: HttpCancelToken;
}

/**
 * 给异步操作套统一总超时，对齐 iOS 顶层函数 `withTimeout(_:_:)`。
 * 超时时会顺手 cancel 传入的令牌，让底层连接立刻断开（iOS 靠 TaskGroup.cancelAll 达到同样效果）。
 */
export function withTimeout<T>(seconds: number, op: () => Promise<T>, cancel?: HttpCancelToken): Promise<T> {
  return new Promise<T>((resolve: (v: T) => void, reject: (e: Object) => void): void => {
    let settled: boolean = false;
    const timer: number = setTimeout((): void => {
      if (settled) {
        return;
      }
      settled = true;
      if (cancel !== undefined) {
        cancel.cancel();
      }
      reject(NetworkError.timeout(seconds));
    }, seconds * 1000);
    op().then((v: T): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      resolve(v);
    }).catch((e: Object): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      reject(e);
    });
  });
}

// MARK: - URL 小工具（不引 url 模块，避免为了取个 host 走一遍完整解析）

function schemeOf(u: string): string {
  const i: number = u.indexOf('://');
  return i < 0 ? '' : u.substring(0, i).toLowerCase();
}

/** 取主机名；顺带剥掉 `user:pass@`（WebDAV 直链会把账号密码塞在这里）与端口、IPv6 方括号。 */
function hostOf(u: string): string {
  const i: number = u.indexOf('://');
  if (i < 0) {
    return '';
  }
  let rest: string = u.substring(i + 3);
  let end: number = rest.length;
  for (const ch of ['/', '?', '#']) {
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

/** IP 字面量（或 IPv6）不需要 DoH，对齐 iOS `host.components(separatedBy:".").allSatisfy` 那条判断。 */
function isIpLiteral(host: string): boolean {
  if (host.indexOf(':') >= 0) {
    return true;
  }
  const parts: string[] = host.split('.');
  if (parts.length !== 4) {
    return false;
  }
  for (const p of parts) {
    if (p.length === 0 || p.length > 3) {
      return false;
    }
    for (let k: number = 0; k < p.length; k++) {
      const c: number = p.charCodeAt(k);
      if (c < 48 || c > 57) {
        return false;
      }
    }
  }
  return true;
}

function isFileURL(s: string): boolean {
  return s.toLowerCase().startsWith('file://');
}

/** `file:///data/x.txt` → `/data/x.txt`，顺带 percent-decode。 */
function pathOfFileURL(s: string): string {
  let p: string = s.substring('file://'.length);
  if (p.length === 0) {
    return p;
  }
  try {
    p = decodeURIComponent(p);
  } catch (err) {
    // 非法转义序列就按原样用。
  }
  return p;
}

// MARK: - 响应解码

/** 响应头大小写不固定（HTTP/2 全小写、HTTP/1.1 常见首字母大写），统一忽略大小写取值。 */
function headerValue(header: Object, name: string): string {
  if (header === null || header === undefined) {
    return '';
  }
  const rec: Record<string, Object> = header as Record<string, Object>;
  const want: string = name.toLowerCase();
  for (const k of Object.keys(rec)) {
    if (k.toLowerCase() === want) {
      const v: Object = rec[k];
      return typeof v === 'string' ? v as string : `${v}`;
    }
  }
  return '';
}

/** 从 `text/html; charset=gb2312` 里取 `gb2312`；没有则空串。 */
function charsetOf(contentType: string): string {
  const i: number = contentType.toLowerCase().indexOf('charset=');
  if (i < 0) {
    return '';
  }
  let v: string = contentType.substring(i + 8).trim();
  const semi: number = v.indexOf(';');
  if (semi >= 0) {
    v = v.substring(0, semi);
  }
  return v.split('"').join('').split('\'').join('').trim();
}

function tryDecode(bytes: Uint8Array, encoding: string, fatal: boolean): string | null {
  try {
    const dec: util.TextDecoder = util.TextDecoder.create(encoding, { fatal: fatal, ignoreBOM: false });
    return dec.decodeToString(bytes);
  } catch (err) {
    return null;
  }
}

/**
 * 解码正文。链路：声明的 charset（严格）→ utf-8（严格）→ gbk（严格）→ utf-8 宽松。
 * 与 iOS 的 charsets 列表刻意不同：iOS 那串里 isoLatin1 对任何字节都「解得出来」，
 * 于是没声明 charset 的 GBK 页面在 iOS 上必然落到 latin1 变乱码；这里先严格试 GBK，
 * 中文源（尤其 TXT 直播列表）才不会花屏。
 */
/** 去掉开头的 BOM（U+FEFF）。JSON.parse 遇到 BOM 会直接抛，配置抓取必踩。 */
function stripBOM(s: string): string {
  return s.length > 0 && s.charCodeAt(0) === 0xFEFF ? s.substring(1) : s;
}

function decodeBody(buf: ArrayBuffer, declaredCharset: string): string {
  const bytes: Uint8Array = new Uint8Array(buf);
  if (bytes.length === 0) {
    return '';
  }
  const tries: string[] = [];
  const declared: string = declaredCharset.toLowerCase();
  if (declared.length > 0) {
    tries.push(declared);
  }
  for (const enc of ['utf-8', 'gbk']) {
    if (!tries.includes(enc)) {
      tries.push(enc);
    }
  }
  for (const enc of tries) {
    const s: string | null = tryDecode(bytes, enc, true);
    if (s !== null) {
      return stripBOM(s);
    }
  }
  const lenient: string | null = tryDecode(bytes, 'utf-8', false);
  return stripBOM(lenient === null ? '' : lenient);
}

// MARK: - DoH（抗 DNS 污染）

class DohEntry {
  ip: string = '';
  /** 到期时间戳（ms）。解析失败也写一条空 ip 的短期记录，避免每个请求都重试一遍 DoH。 */
  expireAt: number = 0;
}

/**
 * DoH 解析器。与 iOS 的关键区别：不改写 URL，而是把「域名 → IP」注册给系统解析器
 * （`connection.addCustomDnsRule`），于是 SNI/证书校验/Host 头全都不用管，HTTPS 也能用。
 * 规则是进程级全局的，所以同一 host 只注册一次，TTL 内不重复注册。
 */
class DohResolver {
  private cache: Map<string, DohEntry> = new Map<string, DohEntry>();
  /** 正在解析中的 host → 同一个 Promise，避免并发请求把同一域名解析 N 遍。 */
  private inflight: Map<string, Promise<void>> = new Map<string, Promise<void>>();

  /** 读设置页「安全 DNS」：0=关闭、1=腾讯、2=阿里、3=360；键缺失 → 腾讯+阿里（iOS 实际行为）。 */
  private serverOrder(): number[] {
    if (!Prefs.has(HawkConfig.DOH_URL)) {
      return DOH_DEFAULT_ORDER;
    }
    const idx: number = Prefs.getInt(HawkConfig.DOH_URL, 0);
    if (idx <= 0 || idx > DOH_SERVERS.length) {
      return [];
    }
    return [idx - 1];
  }

  /** 请求发出前调用。内部吞掉所有异常：DoH 只是优化，失败就直连（对齐 iOS「无结果，直连」）。 */
  async ensure(urlString: string): Promise<void> {
    const host: string = hostOf(urlString);
    if (host.length === 0 || isIpLiteral(host)) {
      return;
    }
    const order: number[] = this.serverOrder();
    if (order.length === 0) {
      return;
    }
    const now: number = Date.now();
    const hit: DohEntry | undefined = this.cache.get(host);
    if (hit !== undefined && hit.expireAt > now) {
      return;
    }
    const running: Promise<void> | undefined = this.inflight.get(host);
    if (running !== undefined) {
      await running;
      return;
    }
    const task: Promise<void> = this.resolveAndApply(host, order);
    this.inflight.set(host, task);
    try {
      await task;
    } finally {
      this.inflight.delete(host);
    }
  }

  private async resolveAndApply(host: string, order: number[]): Promise<void> {
    for (const i of order) {
      const server: string = DOH_SERVERS[i];
      const ip: string = await this.query(host, server);
      if (ip.length === 0) {
        continue;
      }
      try {
        await connection.addCustomDnsRule(host, [ip]);
        const e: DohEntry = new DohEntry();
        e.ip = ip;
        e.expireAt = Date.now() + DOH_TTL_MS;
        this.cache.set(host, e);
        LogManager.logDebug(`DoH ${host} → ${ip} (${server})`);
        return;
      } catch (err) {
        LogManager.logDebug(`DoH ${host} 注册解析规则失败：${describeError(err as Object)}`);
        break;
      }
    }
    // 失败也记一条 1 分钟的空记录：否则每个请求都要再等两次 5s 的 DoH 超时。
    const miss: DohEntry = new DohEntry();
    miss.expireAt = Date.now() + 60 * 1000;
    this.cache.set(host, miss);
    LogManager.logDebug(`DoH ${host} 无结果，直连`);
  }

  /** 单次 DoH 查询。走裸 http 请求，不能复用 NetworkManager（会递归回 DoH）。 */
  private async query(host: string, server: string): Promise<string> {
    const req: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['Accept'] = 'application/dns-json';
      headers['User-Agent'] = DEFAULT_UA;
      const resp: http.HttpResponse = await req.request(`${server}?name=${host}&type=A`, {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: DOH_TIMEOUT_MS,
        readTimeout: DOH_TIMEOUT_MS,
      });
      if (resp.responseCode < 200 || resp.responseCode > 299) {
        return '';
      }
      const obj: JsonObject | null = parseObject(stripBOM(`${resp.result}`));
      if (obj === null) {
        return '';
      }
      // 应答格式（doh.pub / alidns / 360 都兼容 Google JSON）：{"Answer":[{"type":1,"data":"1.2.3.4"}]}
      for (const item of getArray(obj, 'Answer')) {
        if (item === null || typeof item !== 'object') {
          continue;
        }
        const a: JsonObject = item as JsonObject;
        if (getInt(a, 'type', 0) === 1) {
          const ip: string = getString(a, 'data', '');
          if (ip.length > 0) {
            return ip;
          }
        }
      }
      return '';
    } catch (err) {
      return '';
    } finally {
      try {
        req.destroy();
      } catch (err) {
      }
    }
  }
}

// MARK: - 核心

class RawResult {
  data: ArrayBuffer = new ArrayBuffer(0);
  status: number = 0;
  /** 响应头声明的字符集，供 decodeBody 优先尝试。 */
  charset: string = '';
}

interface RequestSpec {
  method: http.RequestMethod;
  url: string;
  headers: Record<string, string>;
  body?: string;
  retries: number;
  readTimeoutMs: number;
  maxBytes: number;
  cancel?: HttpCancelToken;
}

function methodLabel(m: http.RequestMethod): string {
  if (m === http.RequestMethod.POST) {
    return 'POST';
  }
  if (m === http.RequestMethod.HEAD) {
    return 'HEAD';
  }
  if (m === http.RequestMethod.PUT) {
    return 'PUT';
  }
  if (m === http.RequestMethod.DELETE) {
    return 'DELETE';
  }
  return 'GET';
}

function toArrayBuffer(text: string): ArrayBuffer {
  const u8: Uint8Array = new util.TextEncoder().encodeInto(text);
  const ab: ArrayBuffer = new ArrayBuffer(u8.length);
  new Uint8Array(ab).set(u8);
  return ab;
}

/** 本地文件整读。对齐 iOS `Data(contentsOf:)` —— 本地源直链是 file://，不该进 HTTP 栈。 */
async function readLocalFile(path: string): Promise<ArrayBuffer> {
  const st: fileIo.Stat = await fileIo.stat(path);
  const size: number = st.size;
  const buf: ArrayBuffer = new ArrayBuffer(size);
  if (size === 0) {
    return buf;
  }
  const f: fileIo.File = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    await fileIo.read(f.fd, buf);
  } finally {
    await fileIo.close(f);
  }
  return buf;
}

class NetworkManagerImpl {
  private doh: DohResolver = new DohResolver();
  /** 总开关，对齐 iOS `var useDoH = true`（设置页的 doh_url 是更细的开关）。 */
  useDoH: boolean = true;

  // MARK: - 对外 API（签名对齐 iOS：url + 可选 headers/retries）

  /** 对齐 `getString(_:headers:retries:)`。 */
  async getString(urlString: string, opts?: HttpOptions): Promise<string> {
    const trimmed: string = urlString.trim();
    if (isFileURL(trimmed)) {
      const path: string = pathOfFileURL(trimmed);
      const buf: ArrayBuffer = await readLocalFile(path);
      LogManager.logDebug(`本地读取 ${path} ${buf.byteLength}B`);
      return decodeBody(buf, '');
    }
    const r: RawResult = await this.send(http.RequestMethod.GET, trimmed, undefined, opts);
    return decodeBody(r.data, r.charset);
  }

  /** 原始字节（电子书 txt/epub、图片等），对齐 `getData(_:headers:retries:)`。 */
  async getData(urlString: string, opts?: HttpOptions): Promise<ArrayBuffer> {
    const trimmed: string = urlString.trim();
    if (isFileURL(trimmed)) {
      const path: string = pathOfFileURL(trimmed);
      const buf: ArrayBuffer = await readLocalFile(path);
      LogManager.logDebug(`本地读取 ${path} ${buf.byteLength}B`);
      return buf;
    }
    const r: RawResult = await this.send(http.RequestMethod.GET, trimmed, undefined, opts);
    return r.data;
  }

  /**
   * 对齐 `getJSON(_:type:…)`：iOS 靠 Decodable 直接映射成模型，ArkTS 没有反射，
   * 这里只负责拿到 JsonObject，具体字段交给各模型的 fromJson（与 Models.ets 的写法一致）。
   * 解析失败抛 NetworkError.decoding，而不是静默返回 null —— 调用方才能区分「空响应」和「格式不对」。
   */
  async getJson(urlString: string, opts?: HttpOptions): Promise<JsonObject> {
    const text: string = await this.getString(urlString, opts);
    const obj: JsonObject | null = parseObject(text);
    if (obj === null) {
      throw NetworkError.decoding('not a json object');
    }
    return obj;
  }

  /** 对齐 `postJSON(_:body:timeout:)`：默认 120s 读超时，只重试 1 次（iOS 传 retries: 1）。 */
  async postJSON(urlString: string, body: Record<string, Object>, opts?: HttpOptions): Promise<string> {
    let payload: string = '';
    try {
      payload = JSON.stringify(body);
    } catch (err) {
      throw NetworkError.decoding('JSON encode');
    }
    const o: HttpOptions = opts === undefined ? {} : opts;
    const merged: HttpOptions = {
      headers: o.headers,
      retries: o.retries === undefined ? 1 : o.retries,
      timeoutMs: o.timeoutMs === undefined ? POST_TIMEOUT_MS : o.timeoutMs,
      maxBytes: o.maxBytes,
      cancel: o.cancel,
    };
    const r: RawResult = await this.send(http.RequestMethod.POST, urlString.trim(), payload, merged);
    return decodeBody(r.data, r.charset);
  }

  // MARK: - 内部

  private async send(method: http.RequestMethod, url: string, body: string | undefined,
                     opts?: HttpOptions): Promise<RawResult> {
    if (url.length === 0 || schemeOf(url).length === 0) {
      throw NetworkError.invalidURL(url);
    }
    if (this.useDoH) {
      // DoH 只是优化：内部已吞掉全部异常，这里不需要再包 try。
      await this.doh.ensure(url);
    }
    const headers: Record<string, string> = {};
    headers['User-Agent'] = DEFAULT_UA;
    if (body !== undefined) {
      headers['Content-Type'] = 'application/json';
    }
    const o: HttpOptions = opts === undefined ? {} : opts;
    const extra: Record<string, string> | undefined = o.headers;
    if (extra !== undefined) {
      // 调用方的头覆盖默认头（源站要求特定 UA/Referer 时靠这个）。
      for (const k of Object.keys(extra)) {
        headers[k] = extra[k];
      }
    }
    const spec: RequestSpec = {
      method: method,
      url: url,
      headers: headers,
      body: body,
      retries: o.retries === undefined ? DEFAULT_RETRIES : o.retries,
      readTimeoutMs: o.timeoutMs === undefined ? READ_TIMEOUT_MS : o.timeoutMs,
      maxBytes: o.maxBytes === undefined ? MAX_BYTES : o.maxBytes,
      cancel: o.cancel,
    };
    return await this.perform(spec);
  }

  /** 重试循环，逐行对齐 iOS `perform(_:retries:)`。 */
  private async perform(spec: RequestSpec): Promise<RawResult> {
    const label: string = methodLabel(spec.method);
    const total: number = Math.max(1, spec.retries + 1);
    const start: number = Date.now();

    for (let attempt: number = 0; attempt < total; attempt++) {
      if (spec.cancel !== undefined && spec.cancel.cancelled) {
        throw NetworkError.cancelled();
      }
      const options: http.HttpRequestOptions = {
        method: spec.method,
        header: spec.headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: spec.readTimeoutMs,
        maxLimit: spec.maxBytes,
      };
      const payload: string | undefined = spec.body;
      if (payload !== undefined) {
        options.extraData = payload;
      }
      const req: http.HttpRequest = http.createHttp();
      if (spec.cancel !== undefined) {
        spec.cancel.attach(req);
      }
      try {
        const resp: http.HttpResponse = await req.request(spec.url, options);
        const status: number = resp.responseCode as number;
        const raw: string | Object | ArrayBuffer = resp.result;
        const buf: ArrayBuffer = raw instanceof ArrayBuffer ? raw as ArrayBuffer : toArrayBuffer(`${raw}`);
        const elapsed: number = Date.now() - start;
        if (status < 200 || status > 299) {
          const e: NetworkError = NetworkError.httpError(status);
          LogManager.requestFailed(label, spec.url, `HTTP ${status}`, elapsed, attempt + 1, total);
          if (RETRYABLE_STATUS.includes(status) && attempt < spec.retries) {
            await sleep(backoffMs(attempt));
            continue;
          }
          throw e;
        }
        LogManager.request(label, spec.url, status, buf.byteLength, elapsed, attempt + 1, total);
        const out: RawResult = new RawResult();
        out.data = buf;
        out.status = status;
        out.charset = charsetOf(headerValue(resp.header, 'Content-Type'));
        return out;
      } catch (err) {
        // ArkTS 只允许 throw Error 及其子类，先统一收敛成 Error。
        const e: Error = err instanceof Error ? err as Error : new Error(`${err}`);
        if (e instanceof NetworkError && (e as NetworkError).kind === NetworkErrorKind.HttpError) {
          throw e;   // 上面已记日志、已判定不可重试
        }
        if (spec.cancel !== undefined && spec.cancel.cancelled) {
          throw NetworkError.cancelled();
        }
        const elapsed: number = Date.now() - start;
        LogManager.requestFailed(label, spec.url, describeError(e), elapsed, attempt + 1, total);
        if (RETRYABLE_ERRNO.includes(errnoOf(e)) && attempt < spec.retries) {
          await sleep(backoffMs(attempt));
          continue;
        }
        throw e;
      } finally {
        if (spec.cancel !== undefined) {
          spec.cancel.detach(req);
        }
        try {
          req.destroy();
        } catch (err) {
          // 请求已结束时 destroy 会抛，无害。
        }
      }
    }
    throw NetworkError.invalidResponse();
  }
}

/** 退避时长：`min(0.5 * 2^attempt + rand(0, 0.5), 8)` 秒，与 iOS 同公式。 */
function backoffMs(attempt: number): number {
  const d: number = RETRY_BASE_MS * Math.pow(2, attempt) + Math.random() * RETRY_JITTER_MS;
  return Math.min(d, RETRY_MAX_MS);
}

/**
 * 全局单例，名字对齐 iOS `NetworkManager.shared`（两端 grep `NetworkManager.get` 能一一对上）。
 * 用法：`const s = await NetworkManager.getString(url)`；
 *      带总超时：`await withTimeout(30, () => NetworkManager.getString(url, { cancel: token }), token)`。
 */
export const NetworkManager: NetworkManagerImpl = new NetworkManagerImpl();
