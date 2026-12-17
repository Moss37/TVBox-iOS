/**
 * services/Log.ets — 统一日志门面，对应 TVBoxCore/Logging/LogManager.swift(188)。
 *
 * iOS 用 CocoaLumberjack（控制台 + DDFileLogger 滚动 1MB×7 + 内存环缓冲）。HarmonyOS 无对应库，手写：
 *   - 控制台 → `hilog`（域 0x0000 / tag TVBox）；
 *   - 文件   → 沙箱 `{filesDir}/Logs/tvbox.log`，1MB 滚动保留 7 个（tvbox.log + tvbox.1..6.log）；
 *   - 内存环 → 最近 1000 行，供应用内日志查看器同步读。
 *
 * 与 iOS 的一处有意差异：**攒批落盘**。iOS 的 DDFileLogger 自带后台串行队列，ArkTS 只有单 UI 线程，
 * 每行都 open/write/close 会把日志写变成 UI 卡顿源；这里改为写内存环 + pending，
 * 满 64 行或 500ms 到点才异步落一次盘（进程被杀最多丢 500ms 日志，换 UI 不掉帧）。
 *
 * 行格式与 iOS 逐字一致：`[2026-09-04 10:00:00.123][信息] 消息`（日志查看器按此解析级别着色）。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'TVBox';

const LOG_FILE_NAME: string = 'tvbox.log';
/** 单个日志文件 1MB 滚动（对齐 iOS maxFileSize）。 */
const MAX_FILE_SIZE: number = 1024 * 1024;
/** 保留最近 7 个文件（对齐 iOS maxFiles）。 */
const MAX_FILES: number = 7;
/** 内存环缓冲行数（对齐 iOS maxBufferLines）。 */
const MAX_BUFFER_LINES: number = 1000;
/** 攒批阈值：行数到了立刻落盘，否则等 FLUSH_DELAY_MS。 */
const FLUSH_LINES: number = 64;
const FLUSH_DELAY_MS: number = 500;

/** URL query 中需要打码的参数名（对齐 iOS redact 的 sensitive 表）。 */
const SENSITIVE: string[] = ['token', 'auth', 'authorization', 'key', 'secret', 'cookie',
  'password', 'passwd', 'apikey', 'sign', 'client_secret'];

function pad(n: number, width: number): string {
  let s: string = n.toString();
  while (s.length < width) {
    s = `0${s}`;
  }
  return s;
}

/** `yyyy-MM-dd HH:mm:ss.SSS`（ArkTS 无 DateFormatter，手拼；固定本地时区，与 iOS 一致）。 */
function timestamp(): string {
  const d: Date = new Date();
  return `${d.getFullYear()}-${pad(d.getMonth() + 1, 2)}-${pad(d.getDate(), 2)} ` +
    `${pad(d.getHours(), 2)}:${pad(d.getMinutes(), 2)}:${pad(d.getSeconds(), 2)}.${pad(d.getMilliseconds(), 3)}`;
}

class LogManagerImpl {
  private dir: string = '';
  private path: string = '';
  /** 内存环缓冲（查看器数据源）。 */
  private ring: string[] = [];
  /** 待落盘行。 */
  private pending: string[] = [];
  private timer: number = -1;
  private writing: boolean = false;
  /** 当前文件字节数，落盘后用 statSync 校准，用于判断是否该滚动。 */
  private size: number = 0;

  /** 启动早期调用（Bootstrap）。没调用也不会崩，只是不落盘（仅 hilog + 内存环）。 */
  init(context: common.UIAbilityContext): void {
    try {
      this.dir = `${context.filesDir}/Logs`;
      if (!fileIo.accessSync(this.dir)) {
        fileIo.mkdirSync(this.dir);
      }
      this.path = `${this.dir}/${LOG_FILE_NAME}`;
      this.size = fileIo.accessSync(this.path) ? fileIo.statSync(this.path).size : 0;
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'log dir init failed: %{public}s', JSON.stringify(err));
      this.path = '';
    }
    this.logInfo('══════ TVBox 日志系统启动 ══════');
    this.logInfo(`日志目录: ${this.dir}`);
  }

  // MARK: - 对外 API（命名对齐 iOS LogManager）

  logInfo(msg: string): void {
    this.emit('信息', msg);
    hilog.info(DOMAIN, TAG, '%{public}s', msg);
  }

  logError(msg: string): void {
    this.emit('错误', msg);
    hilog.error(DOMAIN, TAG, '%{public}s', msg);
  }

  logDebug(msg: string): void {
    this.emit('调试', msg);
    hilog.debug(DOMAIN, TAG, '%{public}s', msg);
  }

  logVerbose(msg: string): void {
    this.emit('详细', msg);
    hilog.debug(DOMAIN, TAG, '%{public}s', msg);
  }

  /** `lifecycle('DetailPage', 'aboutToAppear')` → `▸ 生命周期 DetailPage aboutToAppear`。 */
  lifecycle(screen: string, event: string): void {
    this.logInfo(`▸ 生命周期 ${screen} ${event}`);
  }

  /** `action('DetailPage', '点击播放 第3集')` → `▶ 操作 …`。 */
  action(screen: string, act: string): void {
    this.logInfo(`▶ 操作 ${screen} ${act}`);
  }

  /** 请求成功行。status 传 -1 表示该阶段无状态码；duration 传毫秒（iOS 传秒，这里统一 ms 入口）。 */
  request(method: string, url: string, status: number, bytes: number,
          durationMs: number, attempt: number, total: number): void {
    const statusStr: string = status >= 0 ? status.toString() : '-';
    this.logDebug(`请求 ${method} ${LogManagerImpl.redact(url)} → ${statusStr} ${bytes}B ` +
      `${LogManagerImpl.fmtDuration(durationMs)}s (attempt ${attempt}/${total})`);
  }

  /** 请求失败行。 */
  requestFailed(method: string, url: string, error: string,
                durationMs: number, attempt: number, total: number): void {
    this.logDebug(`请求失败 ${method} ${LogManagerImpl.redact(url)} → ${error} ` +
      `${LogManagerImpl.fmtDuration(durationMs)}s (attempt ${attempt}/${total})`);
  }

  /** 内存环当前内容（查看器同步读）。 */
  currentLogs(): string[] {
    return this.ring.slice(0);
  }

  /** 日志目录（导出/「打开日志文件夹」用）。 */
  logsDir(): string {
    return this.dir;
  }

  /** 当前滚动文件绝对路径；未初始化返回空串。 */
  latestLogFile(): string {
    return this.path;
  }

  /**
   * 等待 pending 与正在写入的批次全部落盘，并返回适合复制/分享的最新日志文本。
   * 文件读取失败或尚未初始化时退回内存环，避免查看器因 I/O 故障变成空白页。
   */
  async exportText(): Promise<string> {
    await this.flushPending();
    if (this.path.length > 0) {
      try {
        const text: string = await fileIo.readText(this.path);
        if (text.length > 0) {
          return text;
        }
      } catch (err) {
        hilog.error(DOMAIN, TAG, 'log export read failed: %{public}s', JSON.stringify(err));
      }
    }
    return this.ring.join('\n');
  }

  /** 秒数格式化（入参毫秒）：`1.23`。 */
  static fmtDuration(durationMs: number): string {
    return (durationMs / 1000).toFixed(2);
  }

  /**
   * `redact` 的实例入口，对齐 iOS 的 `LogManager.redact(_:)` 调用形态。
   * 静态方法挂在未导出的实现类上，别的文件只拿得到单例，所以必须有这一层。
   */
  redactUrl(url: string): string {
    return LogManagerImpl.redact(url);
  }

  /**
   * URL query 里的敏感参数打码。ArkTS 无 URLComponents，手工切 `?` / `#` / `&` / `=`。
   * 只改值不改名，便于排查时仍能看出「带了哪些参数」。
   */
  static redact(url: string): string {
    const q: number = url.indexOf('?');
    if (q < 0) {
      return url;
    }
    const base: string = url.substring(0, q);
    let query: string = url.substring(q + 1);
    let frag: string = '';
    const h: number = query.indexOf('#');
    if (h >= 0) {
      frag = query.substring(h);
      query = query.substring(0, h);
    }
    const parts: string[] = query.split('&').map((kv: string): string => {
      const eq: number = kv.indexOf('=');
      if (eq < 0) {
        return kv;
      }
      const name: string = kv.substring(0, eq);
      return SENSITIVE.includes(name.toLowerCase()) ? `${name}=***` : kv;
    });
    return `${base}?${parts.join('&')}${frag}`;
  }

  // MARK: - 内部：内存环 + 攒批落盘

  private emit(level: string, msg: string): void {
    const line: string = `[${timestamp()}][${level}] ${msg}`;
    this.ring.push(line);
    if (this.ring.length > MAX_BUFFER_LINES) {
      this.ring.splice(0, this.ring.length - MAX_BUFFER_LINES);
    }
    if (this.path === '') {
      return;
    }
    this.pending.push(line);
    if (this.pending.length >= FLUSH_LINES) {
      this.flush();
      return;
    }
    if (this.timer < 0) {
      this.timer = setTimeout(() => {
        this.timer = -1;
        this.flush();
      }, FLUSH_DELAY_MS);
    }
  }

  private flush(): void {
    if (this.writing || this.pending.length === 0 || this.path === '') {
      return;
    }
    this.writing = true;
    const chunk: string = `${this.pending.join('\n')}\n`;
    this.pending = [];
    this.writeChunk(chunk).then(() => {
      this.writing = false;
      // 落盘期间又攒了新行（比如一次批量请求日志）→ 立刻再冲一次，避免要等下一个 timer。
      if (this.pending.length > 0) {
        this.flush();
      }
    }).catch((err: Object) => {
      this.writing = false;
      // 落盘失败不能再走 logError（会递归回 emit → 又一次落盘失败），只能走 hilog。
      hilog.error(DOMAIN, TAG, 'log flush failed: %{public}s', JSON.stringify(err));
    });
  }

  /** 为导出提供可等待的排空屏障；写入失败由现有 flush 路径记录，调用方仍可使用内存环。 */
  private async flushPending(): Promise<void> {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    this.flush();
    while (this.writing || this.pending.length > 0) {
      if (!this.writing) {
        this.flush();
      }
      await new Promise<void>((resolve: (value: void) => void): void => {
        setTimeout(resolve, 20);
      });
    }
  }

  private async writeChunk(text: string): Promise<void> {
    this.rotateIfNeeded();
    const f: fileIo.File = await fileIo.open(this.path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.APPEND);
    try {
      await fileIo.write(f.fd, text);
    } finally {
      await fileIo.close(f);
    }
    try {
      this.size = fileIo.statSync(this.path).size;
    } catch (err) {
      // 拿不到真实大小就按估算走（宁可多滚一次，也别让文件无限长）。
      this.size += text.length;
    }
  }

  /** tvbox.log → tvbox.1.log，1→2 …… 6 删除。共保留 MAX_FILES 个文件。 */
  private rotateIfNeeded(): void {
    if (this.size < MAX_FILE_SIZE || this.path === '') {
      return;
    }
    try {
      const oldest: string = `${this.dir}/tvbox.${MAX_FILES - 1}.log`;
      if (fileIo.accessSync(oldest)) {
        fileIo.unlinkSync(oldest);
      }
      for (let i: number = MAX_FILES - 2; i >= 1; i--) {
        const from: string = `${this.dir}/tvbox.${i}.log`;
        if (fileIo.accessSync(from)) {
          fileIo.renameSync(from, `${this.dir}/tvbox.${i + 1}.log`);
        }
      }
      fileIo.renameSync(this.path, `${this.dir}/tvbox.1.log`);
      this.size = 0;
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'log rotate failed: %{public}s', JSON.stringify(err));
    }
  }
}

/** 全局单例。用法与 iOS 一致：`LogManager.logInfo(...)` / `LogManager.action(page, act)`。 */
export const LogManager: LogManagerImpl = new LogManagerImpl();

/** 兼容 iOS 全仓 ~40 处的 `tvboxLog(_:)` / `tvboxLog(_:_:)`（detail 截断 500 字符）。 */
export function tvboxLog(msg: string, detail?: string): void {
  if (detail === undefined) {
    LogManager.logInfo(msg);
    return;
  }
  const preview: string = detail.length > 500 ? `${detail.substring(0, 500)}…(${detail.length} chars)` : detail;
  LogManager.logInfo(`${msg}\n  └ ${preview}`);
}
