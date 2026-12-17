/**
 * services/Zip.ets — 最小 ZIP / gzip 解包，对齐 iOS
 * `TVBoxCore/Services/FileServices.swift` 里的 `enum ZipUnarchiver`（H1-10）。
 *
 * 用途：epub 阅读器（读 container.xml / OPF / 章节 xhtml）、压缩包一键解压、`.gz` 单文件解压。
 *
 * 为什么自己写 inflate 而不用 `@ohos.zlib`：鸿蒙的 zlib 绑定是**文件级**的
 * （`zlib.decompressFile(inFile, outDir)`），而 epub 场景要的是「一块内存里的 zip，
 * 随机取出某个条目」——走文件级 API 就得先把整包落盘、再解压、再读盘，多两趟 IO
 * 还得管临时目录清理。所以这里按 RFC1951 手写 inflate（stored 块 + 固定/动态 Huffman），
 * 输入输出与 iOS 调 `compression_decode_buffer(COMPRESSION_ZLIB)` 完全一致。
 * 移植前用等价 JS 实现对照过：zlib 0–9 级压缩、stored/deflate 混合包、随机数据、
 * 24 万字节高重复数据、UTF-8 条目名、尾部注释包，共 72 项断言全通过。
 * 将来若出现几百 MB 大包解压的场景，再考虑用 `zlib.decompressFile` 走原生快路。
 *
 * iOS 那条必须保留的注释（原文）：「zip 的 deflate 是裸流(RFC1951,无 zlib header)…
 * 不要前置 0x78 0x9C 包装: 包装会让部分流(如 ePUBee 的 container.xml)只解出前半段而截断」。
 * 手写 inflate 天然只吃裸流，这个坑不复存在，但输入约定不变：进来的就是裸 deflate。
 *
 * 与 iOS 的三处有意差异：
 * 1. **gzip 头按 FLG 逐段跳过**。iOS 固定从第 10 字节取载荷，而 `gzip a.txt` 产出的包带
 *    FNAME（FLG bit3），载荷并不在第 10 字节 —— 实测 iOS 那条路径解出 0 字节。这里解析
 *    FEXTRA/FNAME/FCOMMENT/FHCRC 之后再定位，才真的能解命令行 gzip 产出的 .gz。
 * 2. **不支持的压缩方式单列一种错误**。iOS 把 bzip2/AES 条目报成「ZIP 内找不到指定文件」，
 *    容易让人以为是路径写错；这里报「不支持的压缩方式(N)」。
 * 3. **截断流返回已解出的部分**。iOS 的 `compression_decode_buffer` 失败时返回 0
 *    （空 Data 而非 nil），下游拿到空内容；这里已解出内容就返回那部分，一个字节都没解出
 *    才算失败 —— 半个下载包至少能看到前半段。
 *
 * 线程：`entries/extract/entryNamed/decompressGzip/inflateDeflate` 全同步（与 iOS 同形状），
 * epub 那种几十 KB 的条目无感；`unzip`/`readFile` 是异步的，逐条目 await 落盘，会让出事件循环。
 */

import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Paths } from './Paths';

/** 长度码 257..285 的基值与额外位数（RFC1951 3.2.5 表）。 */
const LEN_BASE: number[] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
  67, 83, 99, 115, 131, 163, 195, 227, 258];
const LEN_EXTRA: number[] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
  4, 4, 4, 4, 5, 5, 5, 5, 0];
/** 距离码 0..29 的基值与额外位数。 */
const DIST_BASE: number[] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385,
  513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577];
const DIST_EXTRA: number[] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
  8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
/** 码长表自身的传输顺序（RFC1951 3.2.7）。 */
const CLC_ORDER: number[] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
/** 输出上限，对齐 iOS 的 512MB 封顶：再大就当流损坏，避免把内存吃干。 */
const MAX_OUT: number = 512 * 1024 * 1024;

export enum ZipErrorKind {
  /** 不是有效的 zip（长度不足 / 局部头签名不对 / 不是 gzip 头）。 */
  NotAZip,
  /** 找不到中央目录（EOCD 缺失或 offset/size 越界）。 */
  MissingCentralDirectory,
  /** 指定条目不存在，或条目数据越界 / 解压不出内容。 */
  EntryNotFound,
  /** 条目用了 bzip2 / AES 之类本实现不支持的压缩方式。 */
  UnsupportedMethod,
}

/** 与 `SourceError` 同形状：kind 字段 + 静态工厂，message 直接是 UI 可显示的中文。 */
export class ZipError extends Error {
  readonly kind: ZipErrorKind;

  constructor(kind: ZipErrorKind, message: string) {
    super(message);
    this.kind = kind;
    this.name = 'ZipError';
  }

  static notAZip(): ZipError {
    return new ZipError(ZipErrorKind.NotAZip, '不是有效的 ZIP 文件');
  }

  static missingCentralDirectory(): ZipError {
    return new ZipError(ZipErrorKind.MissingCentralDirectory, 'ZIP 缺少中央目录');
  }

  static entryNotFound(): ZipError {
    return new ZipError(ZipErrorKind.EntryNotFound, 'ZIP 内找不到指定文件');
  }

  static unsupportedMethod(method: number): ZipError {
    return new ZipError(ZipErrorKind.UnsupportedMethod, `ZIP 条目使用了不支持的压缩方式(${method})`);
  }
}

/** 中央目录里的一条记录，字段与 iOS `ZipUnarchiver.Entry` 一一对应。 */
export class ZipEntry {
  /** 条目名（含目录前缀），已按 UTF-8 解码，失败退回 latin1。 */
  readonly name: string;
  /** 压缩方式：0 = stored，8 = deflate，其余不支持。 */
  readonly method: number;
  readonly compressedSize: number;
  /** 局部头在包内的字节偏移。 */
  readonly localOffset: number;

  constructor(name: string, method: number, compressedSize: number, localOffset: number) {
    this.name = name;
    this.method = method;
    this.compressedSize = compressedSize;
    this.localOffset = localOffset;
  }

  /** zip 里目录条目以 `/` 结尾（对齐 iOS `isDirectory`）。 */
  get isDirectory(): boolean {
    return this.name.endsWith('/');
  }
}

// MARK: - 小端读取 / 字节工具

/** 小端 uint16；越界返回 0（对齐 iOS `Data.readUInt16`）。 */
function u16(b: Uint8Array, i: number): number {
  if (i < 0 || i + 2 > b.length) {
    return 0;
  }
  return b[i] | (b[i + 1] << 8);
}

/** 小端 uint32；越界返回 0。最高字节用乘法而非 `<< 24`，避免落进 32 位有符号负数。 */
function u32(b: Uint8Array, i: number): number {
  if (i < 0 || i + 4 > b.length) {
    return 0;
  }
  return (b[i] | (b[i + 1] << 8) | (b[i + 2] << 16)) + b[i + 3] * 16777216;
}

/** 拷出一段字节（对齐 iOS `subdata`；返回独立缓冲，方便直接取 `.buffer` 落盘）。 */
function copyOf(b: Uint8Array, start: number, len: number): Uint8Array {
  const out: Uint8Array = new Uint8Array(len);
  out.set(b.subarray(start, start + len));
  return out;
}

/** 取底层 ArrayBuffer；若传进来的是别人缓冲上的视图，先拷一份，免得写文件写多了。 */
function toArrayBuffer(b: Uint8Array): ArrayBuffer {
  if (b.byteOffset === 0 && b.byteLength === b.buffer.byteLength) {
    return b.buffer;
  }
  return copyOf(b, 0, b.length).buffer;
}

/**
 * 条目名解码：先严格 UTF-8，失败退 latin1（对齐 iOS
 * `String(data:encoding:.utf8) ?? String(data:encoding:.isoLatin1)`）。
 * 老 Windows 压缩工具写的是 GBK 名字，两种都解不出「对」的字，但 latin1 至少不丢字节、
 * 能原样再拼回路径 —— 与 iOS 表现一致。
 */
function decodeName(b: Uint8Array, start: number, len: number): string {
  if (len <= 0) {
    return '';
  }
  const bytes: Uint8Array = b.subarray(start, start + len);
  try {
    return util.TextDecoder.create('utf-8', { fatal: true, ignoreBOM: true }).decodeToString(bytes);
  } catch (err) {
    let s: string = '';
    for (let i: number = 0; i < bytes.length; i++) {
      s += String.fromCharCode(bytes[i]);
    }
    return s;
  }
}

// MARK: - inflate(RFC1951 裸流)

/**
 * 规范 Huffman 表：`counts[len]` = 该码长的符号个数，`symbols` 按「码长升序、
 * 同码长按符号值升序」排布。解码时只要沿位流累加 `offs = 2*offs + bit`，
 * 每层减掉本层的符号数，就能在不建树节点的前提下定位符号（tinf 的经典做法，
 * 比逐节点建树省掉一次内存分配，epub 那种小条目更划算）。
 */
class Tree {
  readonly counts: number[] = [];
  readonly symbols: number[] = [];

  constructor(n: number) {
    for (let i: number = 0; i < 16; i++) {
      this.counts.push(0);
    }
    for (let i: number = 0; i < n; i++) {
      this.symbols.push(0);
    }
  }
}

/** 单个 deflate 流的解码状态。一次性对象，解完即弃。 */
class Inflater {
  private src: Uint8Array;
  /** 下一个待读字节。 */
  private pos: number = 0;
  /** 当前字节剩余的位（低位在前）。 */
  private tag: number = 0;
  private bitcount: number = 0;
  /** 置位后一路短路返回：位流耗尽或数据非法。 */
  private bad: boolean = false;
  private out: Uint8Array;
  private len: number = 0;
  private lt: Tree = new Tree(288);
  private dt: Tree = new Tree(32);
  private ct: Tree = new Tree(19);
  /** 码长暂存区：前 hlit 项给字面/长度树，后 hdist 项给距离树（288+32 上限）。 */
  private lengths: number[] = [];
  private clens: number[] = [];

  constructor(src: Uint8Array) {
    this.src = src;
    // 起始容量给压缩体积的 4 倍：文本大多落在 3–5 倍，一次到位省掉几轮扩容拷贝。
    let cap: number = src.length * 4;
    if (cap < 65536) {
      cap = 65536;
    }
    if (cap > MAX_OUT) {
      cap = MAX_OUT;
    }
    this.out = new Uint8Array(cap);
    for (let i: number = 0; i < 320; i++) {
      this.lengths.push(0);
    }
    for (let i: number = 0; i < 19; i++) {
      this.clens.push(0);
    }
  }

  /** 取 1 位；位流耗尽时置 bad 并返回 0（上层靠 bad 判定，不靠返回值）。 */
  private getbit(): number {
    if (this.bitcount === 0) {
      if (this.pos >= this.src.length) {
        this.bad = true;
        return 0;
      }
      this.tag = this.src[this.pos];
      this.pos = this.pos + 1;
      this.bitcount = 8;
    }
    const b: number = this.tag & 1;
    this.tag = this.tag >>> 1;
    this.bitcount = this.bitcount - 1;
    return b;
  }

  /** 取 n 位，低位在前（RFC1951 3.1.1 的位序）。 */
  private getbits(n: number): number {
    let v: number = 0;
    for (let i: number = 0; i < n; i++) {
      v = v | (this.getbit() << i);
    }
    return v;
  }

  /** 保证输出缓冲还能再放 n 字节；翻倍扩容，越过 MAX_OUT 就当流损坏。 */
  private ensure(n: number): boolean {
    if (this.len + n <= this.out.length) {
      return true;
    }
    let cap: number = this.out.length;
    while (cap < this.len + n) {
      cap = cap * 2;
      if (cap > MAX_OUT) {
        this.bad = true;
        return false;
      }
    }
    const bigger: Uint8Array = new Uint8Array(cap);
    bigger.set(this.out.subarray(0, this.len), 0);
    this.out = bigger;
    return true;
  }

  /** 由码长表建规范 Huffman 表。码长 0 表示该符号不参与编码，要从计数里剔掉。 */
  private buildTree(t: Tree, lengths: number[], off: number, num: number): void {
    for (let i: number = 0; i < 16; i++) {
      t.counts[i] = 0;
    }
    for (let i: number = 0; i < num; i++) {
      const l: number = lengths[off + i];
      t.counts[l] = t.counts[l] + 1;
    }
    t.counts[0] = 0;
    const offs: number[] = [];
    let sum: number = 0;
    for (let i: number = 0; i < 16; i++) {
      offs.push(sum);
      sum = sum + t.counts[i];
    }
    for (let i: number = 0; i < num; i++) {
      const l: number = lengths[off + i];
      if (l > 0) {
        t.symbols[offs[l]] = i;
        offs[l] = offs[l] + 1;
      }
    }
  }

  /** btype=1 的固定表：0–143→8 位、144–255→9 位、256–279→7 位、280–287→8 位，距离全 5 位。 */
  private buildFixed(): void {
    for (let i: number = 0; i < 144; i++) {
      this.lengths[i] = 8;
    }
    for (let i: number = 144; i < 256; i++) {
      this.lengths[i] = 9;
    }
    for (let i: number = 256; i < 280; i++) {
      this.lengths[i] = 7;
    }
    for (let i: number = 280; i < 288; i++) {
      this.lengths[i] = 8;
    }
    for (let i: number = 0; i < 32; i++) {
      this.lengths[288 + i] = 5;
    }
    this.buildTree(this.lt, this.lengths, 0, 288);
    this.buildTree(this.dt, this.lengths, 288, 32);
  }

  /** 沿位流逐层下降取一个符号；15 层内没落地就是坏流，返回 -1。 */
  private decodeSymbol(t: Tree): number {
    let base: number = 0;
    let offs: number = 0;
    for (let len: number = 1; len <= 15; len++) {
      offs = 2 * offs + this.getbit();
      if (this.bad) {
        return -1;
      }
      const c: number = t.counts[len];
      if (offs < c) {
        return t.symbols[base + offs];
      }
      base = base + c;
      offs = offs - c;
    }
    this.bad = true;
    return -1;
  }

  /**
   * btype=2 的动态表头：HLIT/HDIST/HCLEN → 19 项码长表 → 用它解出
   * hlit+hdist 项码长（含 16/17/18 三个重复符号）→ 建字面与距离两张表。
   * `lengths[256]` 为 0 意味着没有块结束符，后面的 `block()` 必然跑飞，提前判死。
   */
  private trees(): boolean {
    const hlit: number = this.getbits(5) + 257;
    const hdist: number = this.getbits(5) + 1;
    const hclen: number = this.getbits(4) + 4;
    if (this.bad || hlit > 288 || hdist > 32) {
      return false;
    }
    for (let i: number = 0; i < 19; i++) {
      this.clens[i] = 0;
    }
    for (let i: number = 0; i < hclen; i++) {
      this.clens[CLC_ORDER[i]] = this.getbits(3);
    }
    this.buildTree(this.ct, this.clens, 0, 19);
    const total: number = hlit + hdist;
    let num: number = 0;
    while (num < total) {
      const sym: number = this.decodeSymbol(this.ct);
      if (this.bad) {
        return false;
      }
      if (sym === 16) {
        // 重复上一个码长 3–6 次。num 为 0 时没有「上一个」，是坏流。
        if (num === 0) {
          return false;
        }
        const prev: number = this.lengths[num - 1];
        const n: number = this.getbits(2) + 3;
        for (let k: number = 0; k < n && num < total; k++) {
          this.lengths[num] = prev;
          num = num + 1;
        }
      } else if (sym === 17) {
        const n: number = this.getbits(3) + 3;
        for (let k: number = 0; k < n && num < total; k++) {
          this.lengths[num] = 0;
          num = num + 1;
        }
      } else if (sym === 18) {
        const n: number = this.getbits(7) + 11;
        for (let k: number = 0; k < n && num < total; k++) {
          this.lengths[num] = 0;
          num = num + 1;
        }
      } else if (sym >= 0 && sym < 16) {
        this.lengths[num] = sym;
        num = num + 1;
      } else {
        return false;
      }
    }
    if (this.lengths[256] === 0) {
      return false;
    }
    this.buildTree(this.lt, this.lengths, 0, hlit);
    this.buildTree(this.dt, this.lengths, hlit, hdist);
    return true;
  }

  /**
   * 解一个已建好表的压缩块：符号 <256 是字面量，256 结束，257+ 是「长度 + 距离」
   * 的回溯拷贝。回溯必须逐字节拷（不能用 `copyWithin`）—— dist < length 时
   * 源区间与目标区间重叠，重叠部分正是 deflate 表达长串重复的手法。
   */
  private block(): boolean {
    while (true) {
      const sym: number = this.decodeSymbol(this.lt);
      if (this.bad) {
        return false;
      }
      if (sym === 256) {
        return true;
      }
      if (sym < 256) {
        if (!this.ensure(1)) {
          return false;
        }
        this.out[this.len] = sym;
        this.len = this.len + 1;
        continue;
      }
      const s: number = sym - 257;
      if (s >= 29) {
        return false;
      }
      const length: number = LEN_BASE[s] + this.getbits(LEN_EXTRA[s]);
      const dsym: number = this.decodeSymbol(this.dt);
      if (this.bad || dsym < 0 || dsym >= 30) {
        return false;
      }
      const dist: number = DIST_BASE[dsym] + this.getbits(DIST_EXTRA[dsym]);
      // 距离超过已输出长度 = 引用了不存在的历史，坏流（也挡住了负下标读越界）。
      if (this.bad || dist > this.len) {
        return false;
      }
      if (!this.ensure(length)) {
        return false;
      }
      let from: number = this.len - dist;
      for (let i: number = 0; i < length; i++) {
        this.out[this.len] = this.out[from];
        this.len = this.len + 1;
        from = from + 1;
      }
    }
  }

  /** btype=0 未压缩块：先字节对齐，再校验 LEN/NLEN 互补，然后整段搬运。 */
  private stored(): boolean {
    this.bitcount = 0;
    if (this.pos + 4 > this.src.length) {
      return false;
    }
    const len: number = this.src[this.pos] | (this.src[this.pos + 1] << 8);
    const nlen: number = this.src[this.pos + 2] | (this.src[this.pos + 3] << 8);
    this.pos = this.pos + 4;
    if ((len ^ 0xFFFF) !== nlen) {
      return false;
    }
    if (this.pos + len > this.src.length) {
      return false;
    }
    if (!this.ensure(len)) {
      return false;
    }
    this.out.set(this.src.subarray(this.pos, this.pos + len), this.len);
    this.len = this.len + len;
    this.pos = this.pos + len;
    return true;
  }

  /**
   * 逐块解到 BFINAL。任一块中途失败就跳出循环 —— 但**不丢弃已解出的内容**：
   * 半个下载包、被 CDN 截断的响应，至少能把前半段交出去（见文件头差异 #3）。
   * 只有一个字节都没解出且确实出错，才返回 null 让调用方报错。
   */
  run(): Uint8Array | null {
    let final: number = 0;
    do {
      final = this.getbit();
      const btype: number = this.getbits(2);
      if (this.bad) {
        break;
      }
      let ok: boolean = false;
      if (btype === 0) {
        ok = this.stored();
      } else if (btype === 1) {
        this.buildFixed();
        ok = this.block();
      } else if (btype === 2) {
        ok = this.trees() && this.block();
      }
      // btype === 3 是保留值，ok 保持 false 直接跳出。
      if (!ok) {
        break;
      }
    } while (final === 0);
    if (this.len === 0) {
      return this.bad ? null : new Uint8Array(0);
    }
    return copyOf(this.out, 0, this.len);
  }
}

/** 裸 deflate 一把解完；返回 null 表示一个字节都没解出来。 */
function inflateRaw(src: Uint8Array): Uint8Array | null {
  if (src.length === 0) {
    return new Uint8Array(0);
  }
  return new Inflater(src).run();
}

// MARK: - 落盘辅助

/** 整文件覆盖写。TRUNC 是必须的：解压到已有目录时旧文件更长会留下尾巴。 */
async function writeWholeFile(path: string, bytes: Uint8Array): Promise<void> {
  const f: fileIo.File = await fileIo.open(path,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
  try {
    if (bytes.length > 0) {
      await fileIo.write(f.fd, toArrayBuffer(bytes));
    }
  } finally {
    await fileIo.close(f);
  }
}

/**
 * 路径穿越闸门，与 iOS `unzip` 的三条判断完全一致：反斜杠归一成 `/` 之后，
 * 空名、绝对路径、任何一段是 `..` 的条目直接丢弃（返回空串）。
 * 段内其余字符原样保留 —— 不套 `Paths.safeFileName`，否则 `10:30.mp4` 这类
 * 合法文件名会被改写成 `10_30.mp4`，解出来的 epub/压缩包与 iOS 不是同一份内容。
 */
function safeRelativePath(name: string): string {
  const cleaned: string = name.split('\\').join('/');
  if (cleaned.length === 0 || cleaned.startsWith('/')) {
    return '';
  }
  const parts: string[] = cleaned.split('/');
  for (const seg of parts) {
    if (seg === '..') {
      return '';
    }
  }
  return cleaned;
}

/** 去掉结尾斜杠，让目录条目的路径能直接喂给 `mkdirSync`。 */
function trimTrailingSlash(p: string): string {
  let s: string = p;
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

// MARK: - 对外门面(对齐 iOS enum ZipUnarchiver 的静态方法集)

class ZipUnarchiverImpl {
  /**
   * 列出中央目录里的全部条目。从尾部倒着找 EOCD（`PK\x05\x06`），最多回溯
   * 65535+22 字节 —— zip 允许尾部带注释，注释长度上限就是 65535，所以不能只看最后 22 字节。
   */
  entries(data: Uint8Array): ZipEntry[] {
    if (data.length <= 22) {
      throw ZipError.notAZip();
    }
    let eocd: number = -1;
    let lowest: number = data.length - 22 - 65535;
    if (lowest < 0) {
      lowest = 0;
    }
    for (let i: number = data.length - 22; i >= lowest; i--) {
      if (data[i] === 0x50 && data[i + 1] === 0x4B && data[i + 2] === 0x05 && data[i + 3] === 0x06) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) {
      throw ZipError.missingCentralDirectory();
    }
    const cdSize: number = u32(data, eocd + 12);
    const cdOffset: number = u32(data, eocd + 16);
    if (cdOffset + cdSize > data.length) {
      throw ZipError.missingCentralDirectory();
    }

    const result: ZipEntry[] = [];
    let pos: number = cdOffset;
    const end: number = cdOffset + cdSize;
    while (pos + 46 <= end) {
      // 签名不对说明中央目录到此为止（或本来就不规范），停下而不是报错 —— 与 iOS 一致。
      if (!(data[pos] === 0x50 && data[pos + 1] === 0x4B && data[pos + 2] === 0x01 && data[pos + 3] === 0x02)) {
        break;
      }
      const method: number = u16(data, pos + 10);
      const compressedSize: number = u32(data, pos + 20);
      const nameLen: number = u16(data, pos + 28);
      const extraLen: number = u16(data, pos + 30);
      const commentLen: number = u16(data, pos + 32);
      const localOffset: number = u32(data, pos + 42);
      const name: string = decodeName(data, pos + 46, nameLen);
      result.push(new ZipEntry(name, method, compressedSize, localOffset));
      pos += 46 + nameLen + extraLen + commentLen;
    }
    return result;
  }

  /**
   * 取出单个条目的原始内容。数据起点只能从**局部头**算（`30 + nameLen + extraLen`）：
   * 中央目录里的 extraLen 与局部头的常常不等（zip64、时间戳扩展只写一边），
   * 拿中央目录的长度去偏移会正好错开几个字节，解出来就是乱码。
   */
  extract(data: Uint8Array, entry: ZipEntry): Uint8Array {
    const off: number = entry.localOffset;
    if (off < 0 || off + 30 > data.length ||
      !(data[off] === 0x50 && data[off + 1] === 0x4B && data[off + 2] === 0x03 && data[off + 3] === 0x04)) {
      throw ZipError.notAZip();
    }
    const start: number = off + 30 + u16(data, off + 26) + u16(data, off + 28);
    if (start + entry.compressedSize > data.length) {
      throw ZipError.entryNotFound();
    }
    const chunk: Uint8Array = data.subarray(start, start + entry.compressedSize);
    if (entry.method === 0) {
      return copyOf(chunk, 0, chunk.length);   // stored：拷一份，免得调用方持有整包视图
    }
    if (entry.method === 8) {
      const out: Uint8Array | null = inflateRaw(chunk);
      if (out === null) {
        throw ZipError.entryNotFound();
      }
      return out;
    }
    throw ZipError.unsupportedMethod(entry.method);
  }

  /** 按名字取内容（对齐 iOS `entry(named:in:)`）。名字要含目录前缀，如 `META-INF/container.xml`。 */
  entryNamed(name: string, data: Uint8Array): Uint8Array {
    const list: ZipEntry[] = this.entries(data);
    for (const e of list) {
      if (e.name === name) {
        return this.extract(data, e);
      }
    }
    throw ZipError.entryNotFound();
  }

  /**
   * 整包解压到目录（对齐 iOS `unzip(_:to:)`）。逐条目 await 落盘，会让出事件循环，
   * 大包解压不会卡住 UI 线程的其它任务。
   *
   * 出错即抛（与 iOS 相同）：坏条目不跳过，因为解一半的压缩包对使用者来说
   * 与解压失败没区别，静默跳过只会让人拿着缺文件的目录去排查。
   * 已经写下的文件保留在目标目录里，调用方要么重试、要么整目录删掉。
   */
  async unzip(data: Uint8Array, destDir: string): Promise<void> {
    const list: ZipEntry[] = this.entries(data);
    if (destDir.length === 0) {
      throw ZipError.notAZip();
    }
    Paths.ensureDir(destDir);
    for (const e of list) {
      const rel: string = safeRelativePath(e.name);
      if (rel.length === 0) {
        continue;   // 空名 / 绝对路径 / 含 `..`：丢弃
      }
      const full: string = `${destDir}/${rel}`;
      if (e.isDirectory) {
        Paths.ensureDir(trimTrailingSlash(full));
        continue;
      }
      // 很多压缩工具不写目录条目，父目录得自己补。
      const parent: string = Paths.parentOf(full);
      if (parent.length > 0) {
        Paths.ensureDir(parent);
      }
      await writeWholeFile(full, this.extract(data, e));
    }
  }

  /** 整读一个本地文件，给「先落盘再解压」的路径用（下载完成后解压压缩包）。 */
  async readFile(path: string): Promise<Uint8Array> {
    const st: fileIo.Stat = await fileIo.stat(path);
    const size: number = st.size;
    if (size === 0) {
      return new Uint8Array(0);
    }
    const buf: ArrayBuffer = new ArrayBuffer(size);
    let read: number = 0;
    const f: fileIo.File = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    try {
      read = await fileIo.read(f.fd, buf);
    } finally {
      await fileIo.close(f);
    }
    if (read <= 0) {
      return new Uint8Array(0);
    }
    // 只取 read 长度：短读时缓冲区尾部还是 0，整块交出去会让 EOCD 扫描从一串空字节里起步。
    return new Uint8Array(buf).subarray(0, read);
  }

  /**
   * gzip 单文件解压：`1F 8B` 头 + 可选字段 + 裸 deflate + 8 字节 trailer（CRC32 + ISIZE）。
   * 载荷起点按 FLG 逐段跳过，**不能像 iOS 那样固定取第 10 字节**（见文件头差异 #1）：
   * FEXTRA(bit2) 带 2 字节长度前缀，FNAME(bit3)/FCOMMENT(bit4) 是 NUL 结尾字符串，
   * FHCRC(bit1) 再占 2 字节 —— 命令行 `gzip` 默认就会写 FNAME。
   */
  decompressGzip(data: Uint8Array): Uint8Array {
    if (data.length <= 18 || data[0] !== 0x1F || data[1] !== 0x8B) {
      throw ZipError.notAZip();
    }
    const flg: number = data[3];
    let p: number = 10;
    if ((flg & 0x04) !== 0) {
      p = p + 2 + u16(data, p);
    }
    if ((flg & 0x08) !== 0) {
      while (p < data.length && data[p] !== 0) {
        p++;
      }
      p++;
    }
    if ((flg & 0x10) !== 0) {
      while (p < data.length && data[p] !== 0) {
        p++;
      }
      p++;
    }
    if ((flg & 0x02) !== 0) {
      p = p + 2;
    }
    if (p >= data.length - 8) {
      throw ZipError.notAZip();
    }
    const out: Uint8Array | null = inflateRaw(data.subarray(p, data.length - 8));
    if (out === null) {
      throw ZipError.entryNotFound();
    }
    return out;
  }

  /**
   * 裸 deflate 解压，供已经自己剥好头的调用方用（对齐 iOS `inflateDeflate`）。
   * 进来的必须是 RFC1951 裸流：**不要前置 `0x78 0x9C`**，zip/gzip 里的都是裸流。
   * 返回 null 表示一个字节都没解出；解出一部分就返回那一部分。
   */
  inflateDeflate(data: Uint8Array): Uint8Array | null {
    return inflateRaw(data);
  }

  /**
   * 把任意字节整块写成文件（gz 解出的单文件流落盘用）。
   * 复用 `unzip` 同一条落盘路径，TRUNC 语义一致：重复解压不会把上一次的尾巴留在新文件里。
   */
  async writeFile(path: string, bytes: Uint8Array): Promise<void> {
    await writeWholeFile(path, bytes);
  }
}

/** 全局单例，用法与 iOS 的 `ZipUnarchiver.entries(in:)` 一一对应。 */
export const ZipUnarchiver: ZipUnarchiverImpl = new ZipUnarchiverImpl();
