/**
 * services/ImageLoader.ets — 海报/封面加载与内存缓存，对齐 iOS
 * `TVBoxShared/Views/UIImageView+loadImage.swift` 里的 `loadImage(url:placeholder:)`
 * 与 `ImageURLRequest`（H1-7）。
 *
 * 为什么不能直接用 ArkUI 的 `Image(url)`：TVBox 的海报地址常把请求头写成后缀 ——
 *   `https://x.com/p.jpg@Referer=https://y.com/@User-Agent=Mozilla/5.0`
 * 这段后缀是**元数据不是路径**，必须转成 HTTP 头再请求；`Image` 组件不支持自定义头，
 * 带后缀的地址会直接 404/403。所以这里自己下载 + 解码成 PixelMap 交给 `Image(pixelMap)`。
 *
 * 与 iOS 的差异（都是刻意的）：
 * 1. **标记解析修正**。iOS 取 UA 时是「`@User-Agent=` 之后到字符串结尾」，遇到
 *    `…@User-Agent=<UA>@Referer=<R>` 这种顺序（豆瓣热门就是这个顺序，见
 *    `SourceService.getDoubanHot`）会把 `@Referer=…` 一起塞进 UA 头。这里改成
 *    「到下一个任意标记为止」，两种顺序都正确。
 * 2. **标记大小写不敏感**。部分源写成 `@referer=`，iOS 精确匹配会漏掉。
 * 3. **失败短记忆**（30s）。iOS 每次单元格复用都会重新请求，死站点会被反复砸；
 *    这里 30s 内不再重试同一张图。
 * 4. **不重试**（`retries: 0`）。对齐 iOS 图片会话「一次请求，失败就留占位图」；
 *    NetworkManager 默认 2 次重试，一屏 30 张海报会放大成 90 个请求。
 * 5. **LRU 有上限**。iOS 的 NSCache 由系统按内存压力回收；鸿蒙的 PixelMap 是显式
 *    native 内存，不设上限会一路涨到 OOM，这里按张数 + 字节数双上限淘汰。
 *
 * 淘汰/清空时**只丢引用、不调 `release()`**：被淘汰的 PixelMap 很可能还挂在某个
 * 可见的 `Image` 组件上，`release()` 会立刻释放 native buffer —— 画面变白甚至崩。
 * 交给 GC 在没人引用时回收才是安全的。
 */

import { image } from '@kit.ImageKit';
import { NetworkManager, HttpOptions, describeError } from './Http';
import { LogManager } from './Log';

/** 单张图的读超时，对齐 iOS `timeoutIntervalForRequest = 15`。 */
const IMAGE_TIMEOUT_MS: number = 15000;
/** 单张图体积上限：海报几百 KB，16MB 足够，也挡住恶意大响应。 */
const MAX_IMAGE_BYTES: number = 16 * 1024 * 1024;
/** 缓存上限：张数与字节数任一超限就淘汰最久未用的。 */
const CACHE_MAX_COUNT: number = 240;
const CACHE_MAX_BYTES: number = 96 * 1024 * 1024;
/** 失败后多久内不再重试同一张图。 */
const FAIL_MEMO_MS: number = 30 * 1000;
/** 默认 UA，对齐 iOS 的 `"Mozilla/5.0"`（图片站对 okhttp 的 UA 常直接 403）。 */
const DEFAULT_IMAGE_UA: string = 'Mozilla/5.0';

/** 两个标记都用小写形式匹配（差异 2）。 */
const M_REFERER: string = '@referer=';
const M_UA: string = '@user-agent=';

/** 解析后的图片请求：真实地址 + 从后缀里拆出来的两个头（空串表示没写）。 */
export class ImageRequest {
  url: string = '';
  referer: string = '';
  userAgent: string = '';
}

function percentDecode(s: string): string {
  if (s.indexOf('%') < 0) {
    return s;
  }
  try {
    return decodeURIComponent(s);
  } catch (err) {
    // 非法转义序列按原样用，对齐 iOS `removingPercentEncoding ?? 原值`。
    return s;
  }
}

/** 从 start 取到「下一个任意标记」之前 —— 这就是与 iOS 的差异 1。 */
function sliceValue(raw: string, low: string, start: number): string {
  let end: number = raw.length;
  const a: number = low.indexOf(M_REFERER, start);
  const b: number = low.indexOf(M_UA, start);
  if (a >= 0 && a < end) {
    end = a;
  }
  if (b >= 0 && b < end) {
    end = b;
  }
  return percentDecode(raw.substring(start, end));
}

/**
 * 拆 `…jpg@Referer=…@User-Agent=…`（顺序任意、可只有一个、可都没有）。
 * 导出给下载/播放器复用：它们拿到的封面地址是同一套格式。
 */
export function parseImageUrl(raw: string): ImageRequest {
  const out: ImageRequest = new ImageRequest();
  const low: string = raw.toLowerCase();
  const iRef: number = low.indexOf(M_REFERER);
  const iUa: number = low.indexOf(M_UA);
  let cut: number = raw.length;
  if (iRef >= 0 && iRef < cut) {
    cut = iRef;
  }
  if (iUa >= 0 && iUa < cut) {
    cut = iUa;
  }
  out.url = raw.substring(0, cut).trim();
  out.referer = iRef < 0 ? '' : sliceValue(raw, low, iRef + M_REFERER.length);
  out.userAgent = iUa < 0 ? '' : sliceValue(raw, low, iUa + M_UA.length);
  return out;
}

/**
 * 取 host 用于 Referer 兜底 `https://<host>/`（对齐 iOS `u.host`）。
 * 与 Http.ets 里那个同名私有函数的唯一区别：IPv6 保留方括号 —— 这里的结果要拼进 URL。
 */
function hostOf(u: string): string {
  const i: number = u.indexOf('://');
  if (i < 0) {
    return '';
  }
  let rest: string = u.substring(i + 3);
  for (const ch of ['/', '?', '#']) {
    const p: number = rest.indexOf(ch);
    if (p >= 0) {
      rest = rest.substring(0, p);
    }
  }
  const at: number = rest.lastIndexOf('@');
  if (at >= 0) {
    rest = rest.substring(at + 1);
  }
  if (rest.startsWith('[')) {
    const e: number = rest.indexOf(']');
    return e > 0 ? rest.substring(0, e + 1) : '';
  }
  const colon: number = rest.indexOf(':');
  return colon >= 0 ? rest.substring(0, colon) : rest;
}

class CacheEntry {
  pm: image.PixelMap;
  /** 解码后占用的字节数（PixelMap.getPixelBytesNumber），用于字节上限统计。 */
  bytes: number;

  constructor(pm: image.PixelMap, bytes: number) {
    this.pm = pm;
    this.bytes = bytes;
  }
}

class ImageLoaderImpl {
  private entries: Map<string, CacheEntry> = new Map<string, CacheEntry>();
  /** LRU 顺序，最久未用在前。上限 240 张，splice 的 O(n) 可以忽略。 */
  private order: string[] = [];
  private totalBytes: number = 0;
  /** 同一张图并发请求只发一次（iOS 没做，一屏里的重复海报会重复下载）。 */
  private inflight: Map<string, Promise<image.PixelMap | null>> =
    new Map<string, Promise<image.PixelMap | null>>();
  /** key → 失败记忆到期时间戳（ms），见差异 3。 */
  private failedUntil: Map<string, number> = new Map<string, number>();

  /**
   * 同步取缓存。ArkUI 的 `aboutToAppear` 里先调它，命中就不会有「占位图闪一下」。
   * @param maxSide 必须与 load 传的一致，否则算不同 key。
   */
  cached(raw: string, maxSide: number = 0): image.PixelMap | null {
    const key: string = this.keyOf(raw, maxSide);
    if (key.length === 0) {
      return null;
    }
    const hit: CacheEntry | undefined = this.entries.get(key);
    if (hit === undefined) {
      return null;
    }
    this.touch(key);
    return hit.pm;
  }

  /**
   * 下载 + 解码。失败返回 null 而不抛 —— 调用方保留占位图，对齐 iOS 的
   * `catch { 什么都不做，占位图留着 }`。
   * @param maxSide >0 时按长边等比降采样：列表里的小封面不该把 1500px 原图整张解进内存。
   */
  load(raw: string, maxSide: number = 0): Promise<image.PixelMap | null> {
    const key: string = this.keyOf(raw, maxSide);
    if (key.length === 0) {
      return Promise.resolve(null);
    }
    const hit: CacheEntry | undefined = this.entries.get(key);
    if (hit !== undefined) {
      this.touch(key);
      return Promise.resolve(hit.pm);
    }
    const until: number | undefined = this.failedUntil.get(key);
    if (until !== undefined) {
      if (until > Date.now()) {
        return Promise.resolve(null);
      }
      this.failedUntil.delete(key);
    }
    const running: Promise<image.PixelMap | null> | undefined = this.inflight.get(key);
    if (running !== undefined) {
      return running;
    }
    const task: Promise<image.PixelMap | null> = this.fetch(raw, key, maxSide);
    this.inflight.set(key, task);
    return task;
  }

  /**
   * 清空内存缓存，对齐 iOS `UIImageView.clearImageCache()`（设置页「清除图片缓存」）。
   * 只丢引用不 release，原因见文件头。
   */
  clearImageCache(): void {
    this.entries.clear();
    this.order = [];
    this.totalBytes = 0;
    this.failedUntil.clear();
  }

  /** 供设置页显示「已缓存 N 张 / X MB」。 */
  get cachedCount(): number {
    return this.order.length;
  }

  get cachedBytes(): number {
    return this.totalBytes;
  }

  // MARK: - 内部

  private keyOf(raw: string, maxSide: number): string {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return '';
    }
    const req: ImageRequest = parseImageUrl(trimmed);
    if (req.url.length === 0) {
      return '';
    }
    // 缓存键用「剥掉后缀的真实地址」，与 iOS 用 `URL(string: imageRequest.url)` 做键一致。
    return maxSide > 0 ? `${req.url}|${maxSide}` : req.url;
  }

  private async fetch(raw: string, key: string, maxSide: number): Promise<image.PixelMap | null> {
    const req: ImageRequest = parseImageUrl(raw.trim());
    const headers: Record<string, string> = {};
    headers['User-Agent'] = req.userAgent.length > 0 ? req.userAgent : DEFAULT_IMAGE_UA;
    if (req.referer.length > 0) {
      headers['Referer'] = req.referer;
    } else {
      const host: string = hostOf(req.url);
      if (host.length > 0) {
        headers['Referer'] = `https://${host}/`;
      }
    }
    const opts: HttpOptions = {
      headers: headers,
      retries: 0,
      timeoutMs: IMAGE_TIMEOUT_MS,
      maxBytes: MAX_IMAGE_BYTES,
    };
    let pm: image.PixelMap | null = null;
    try {
      const buf: ArrayBuffer = await NetworkManager.getData(req.url, opts);
      // 网络失败 NetworkManager 已经记过日志，这里不再重复记。
      pm = buf.byteLength === 0 ? null : await this.decode(buf, maxSide);
    } catch (err) {
      pm = null;
    }
    this.inflight.delete(key);
    if (pm === null) {
      this.failedUntil.set(key, Date.now() + FAIL_MEMO_MS);
      return null;
    }
    this.put(key, pm);
    return pm;
  }

  /** 解码；`maxSide>0` 时先读一次 ImageInfo 算 desiredSize（解码器直接出小图，省内存）。 */
  private async decode(buf: ArrayBuffer, maxSide: number): Promise<image.PixelMap | null> {
    let src: image.ImageSource | null = null;
    try {
      src = image.createImageSource(buf);
      let dw: number = 0;
      let dh: number = 0;
      if (maxSide > 0) {
        const info: image.ImageInfo = await src.getImageInfo();
        const w: number = info.size.width;
        const h: number = info.size.height;
        const longSide: number = Math.max(w, h);
        if (longSide > maxSide) {
          const scale: number = maxSide / longSide;
          dw = Math.max(1, Math.round(w * scale));
          dh = Math.max(1, Math.round(h * scale));
        }
      }
      if (dw > 0 && dh > 0) {
        return await src.createPixelMap({ desiredSize: { width: dw, height: dh } });
      }
      return await src.createPixelMap();
    } catch (err) {
      LogManager.logDebug(`图片解码失败：${describeError(err as Object)}`);
      return null;
    } finally {
      if (src !== null) {
        try {
          await src.release();
        } catch (err) {
          // 已释放时会抛，无害。
        }
      }
    }
  }

  private put(key: string, pm: image.PixelMap): void {
    let bytes: number = 0;
    try {
      bytes = pm.getPixelBytesNumber();
    } catch (err) {
      bytes = 0;
    }
    const old: CacheEntry | undefined = this.entries.get(key);
    if (old !== undefined) {
      this.totalBytes -= old.bytes;
      this.removeOrder(key);
    }
    this.entries.set(key, new CacheEntry(pm, bytes));
    this.order.push(key);
    this.totalBytes += bytes;
    this.evict();
  }

  private touch(key: string): void {
    this.removeOrder(key);
    this.order.push(key);
  }

  private removeOrder(key: string): void {
    const i: number = this.order.indexOf(key);
    if (i >= 0) {
      this.order.splice(i, 1);
    }
  }

  /** 张数或字节数超限就丢最久未用的；至少留 1 张（刚 put 进来的那张）。 */
  private evict(): void {
    while (this.order.length > 1 &&
      (this.order.length > CACHE_MAX_COUNT || this.totalBytes > CACHE_MAX_BYTES)) {
      const key: string = this.order[0];
      this.order.splice(0, 1);
      const e: CacheEntry | undefined = this.entries.get(key);
      if (e !== undefined) {
        this.totalBytes -= e.bytes;
        this.entries.delete(key);
      }
    }
  }
}

/** 全局单例。用法：`const pm = await ImageLoader.load(video.pic, 400);` */
export const ImageLoader: ImageLoaderImpl = new ImageLoaderImpl();
