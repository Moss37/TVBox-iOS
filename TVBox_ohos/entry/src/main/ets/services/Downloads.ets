/**
 * services/Downloads.ets — 下载管理，对齐 iOS
 * `TVBoxCore/Services/FileServices.swift` 里的 `DownloadManager`（H1-9）。
 *
 * 落盘位置与 iOS 一致：`下载` 目录（iOS 是 Documents/下载，鸿蒙是 filesDir/下载），
 * 也就是本地源（csp_Local）的浏览根 —— 下完立刻能在「本地文件」里点开播。
 *
 * 实现映射（iOS URLSessionDownloadTask → 鸿蒙 request.agent）：
 * - `download(name:from:headers:progress:completion:)` → `DownloadManager.download(...)`，
 *   返回 `DownloadHandle`（替代 URLSessionDownloadTask 这个句柄角色）。
 * - `pause(_:completion:)` 取回 `resumeData` → `handle.pause()`。鸿蒙的续传状态由系统
 *   任务队列自己保存，**没有 resumeData 这种数据块**，所以不照搬「拿着 resumeData 再
 *   起一个新任务」的形状，直接 `handle.resume()` 恢复同一个任务，调用方更简单。
 * - `cancel(_:)` → `handle.cancel()`（stop + remove，不再续传）。
 * - 0.3s 速度采样、fraction/已下/总字节 的口径与 iOS 逐行一致。
 *
 * 两处必须的平台差异：
 * 1. **先下到 cache 再搬家**。`request.agent` 的 `saveas` 只接受「相对 cacheDir 的路径」，
 *    到不了 filesDir，所以下到 `cacheDir/tmp/download/<名字>`，completed 后
 *    `fileIo.moveFileSync` 搬进 `下载` 目录 —— 正好对应 iOS「URLSession 下到临时目录、
 *    didFinishDownloadingTo 里 moveItem」那两步，语义没变。
 * 2. **FOREGROUND 模式**。对齐 iOS 的普通 URLSession：随应用退出而结束，不弹系统通知。
 *    代价是应用被杀后任务不会续跑（BACKGROUND 模式可以，但会常驻通知栏，与 iOS 行为不符）。
 *
 * 默认 UA 仍是 `okhttp/3.12.1`（与 Http.ets 同源，源站按 UA 白名单放行），
 * 调用方传的 headers 覆盖它 —— 与 iOS `request(_:headers:)` 的覆盖顺序一致。
 */

import { request } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Paths } from './Paths';
import { LogManager } from './Log';
import { DEFAULT_UA, describeError } from './Http';

/** 速度采样间隔，对齐 iOS 的 `dt >= 0.3`。 */
const SPEED_SAMPLE_MS: number = 300;
/** 临时下载目录名（cacheDir/tmp/download），与 saveas 的相对路径一一对应。 */
const TMP_SUBDIR: string = 'download';

/** 下载进度：比例、已下载/总字节数、实时速度（字节/秒）。字段名对齐 iOS `DownloadProgress`。 */
export class DownloadProgress {
  fraction: number = 0;
  downloadedBytes: number = 0;
  /** 源站没给 Content-Length 时为 0（鸿蒙给 -1，这里统一成 0）。 */
  totalBytes: number = 0;
  bytesPerSecond: number = 0;
}

/** 终态回调载荷，替代 iOS 的 `Result<URL, NSError>`：`error` 为空串表示成功。 */
export class DownloadResult {
  /** 成功时是 `下载/<名字>` 的绝对路径，失败为空串。 */
  path: string = '';
  error: string = '';
}

export type DownloadProgressCallback = (p: DownloadProgress) => void;
export type DownloadDoneCallback = (r: DownloadResult) => void;

/**
 * 一个在飞的下载。角色对应 iOS 手里的 `URLSessionDownloadTask`：
 * 调用方只需要 pause / resume / cancel 三个动作。
 */
export class DownloadHandle {
  readonly name: string;
  /** 系统任务 id，日志与排查用。 */
  readonly tid: string;
  private task: request.agent.Task;
  /** cacheDir 下的临时落点，completed 后搬到 `下载` 目录。 */
  readonly tempPath: string;
  onProgress: DownloadProgressCallback;
  onDone: DownloadDoneCallback;
  lastSampleAt: number = Date.now();
  lastBytes: number = 0;
  speed: number = 0;
  private paused: boolean = false;
  private finished: boolean = false;

  constructor(name: string, task: request.agent.Task, tempPath: string,
              onProgress: DownloadProgressCallback, onDone: DownloadDoneCallback) {
    this.name = name;
    this.task = task;
    this.tid = task.tid;
    this.tempPath = tempPath;
    this.onProgress = onProgress;
    this.onDone = onDone;
  }

  get isPaused(): boolean {
    return this.paused;
  }

  get isFinished(): boolean {
    return this.finished;
  }

  /** @internal 由 DownloadManager 在终态时置位。 */
  markFinished(): void {
    this.finished = true;
  }

  /** 暂停。返回 false 表示系统拒绝（例如任务已结束），调用方应保持原状态显示。 */
  async pause(): Promise<boolean> {
    if (this.finished || this.paused) {
      return this.paused;
    }
    try {
      await this.task.pause();
      this.paused = true;
      return true;
    } catch (err) {
      LogManager.logDebug(`下载暂停失败 ${this.name}: ${describeError(err as Object)}`);
      return false;
    }
  }

  /** 继续（对齐 iOS 拿 resumeData 重启任务，这里是恢复同一个任务）。 */
  async resume(): Promise<boolean> {
    if (this.finished || !this.paused) {
      return !this.paused;
    }
    try {
      await this.task.resume();
      this.paused = false;
      this.lastSampleAt = Date.now();
      return true;
    } catch (err) {
      LogManager.logDebug(`下载继续失败 ${this.name}: ${describeError(err as Object)}`);
      return false;
    }
  }

  /** 取消并从系统队列里摘掉（不再续传），对齐 iOS `cancel(_:)`。 */
  async cancel(): Promise<void> {
    this.finished = true;
    try {
      await this.task.stop();
    } catch (err) {
      // 已结束的任务 stop 会抛，无害。
    }
    try {
      await request.agent.remove(this.tid);
    } catch (err) {
    }
  }
}

function makeResult(path: string, error: string): DownloadResult {
  const r: DownloadResult = new DownloadResult();
  r.path = path;
  r.error = error;
  return r;
}

class DownloadManagerImpl {
  /** 安全文件名 → 在飞任务。用名字做键：UI 要的就是「这个文件在下吗」。 */
  private active: Map<string, DownloadHandle> = new Map<string, DownloadHandle>();

  /** 下载目录（= 本地源浏览根），对齐 iOS `downloadsDirectory`。 */
  get downloadsDir(): string {
    return Paths.downloadsDir;
  }

  /** 已完整存在的下载文件绝对路径；没有则空串。对齐 iOS `existingDownloadURL(for:)`。 */
  existingDownload(name: string): string {
    const dir: string = Paths.downloadsDir;
    if (dir.length === 0) {
      return '';
    }
    const p: string = `${dir}/${Paths.safeFileName(name)}`;
    return Paths.exists(p) ? p : '';
  }

  /** 同名任务是否在飞（供 UI 显示进度条 / 暂停按钮）。 */
  activeDownload(name: string): DownloadHandle | null {
    const h: DownloadHandle | undefined = this.active.get(Paths.safeFileName(name));
    return h === undefined || h.isFinished ? null : h;
  }

  /**
   * 开始下载。对齐 iOS `download(name:from:headers:progress:completion:)`。
   * 失败（context 未就绪 / 建任务失败）时回调 `onDone` 并返回 null，调用方不用另写分支。
   */
  async download(name: string, url: string, headers: Record<string, string>,
                 onProgress: DownloadProgressCallback,
                 onDone: DownloadDoneCallback): Promise<DownloadHandle | null> {
    const ctx: common.UIAbilityContext | null = Paths.context;
    if (ctx === null) {
      onDone(makeResult('', '下载服务未初始化'));
      return null;
    }
    const safe: string = Paths.safeFileName(name);
    const running: DownloadHandle | undefined = this.active.get(safe);
    if (running !== undefined && !running.isFinished) {
      // 同名任务已在跑：把回调换成最新的，不再起第二个（否则两个任务写同一个文件）。
      running.onProgress = onProgress;
      running.onDone = onDone;
      return running;
    }
    const tmpDir: string = Paths.tempDir(TMP_SUBDIR);
    if (tmpDir.length === 0) {
      onDone(makeResult('', '缓存目录不可用'));
      return null;
    }
    const h: Record<string, string> = {};
    h['User-Agent'] = DEFAULT_UA;
    for (const k of Object.keys(headers)) {
      h[k] = headers[k];
    }
    const config: request.agent.Config = {
      action: request.agent.Action.DOWNLOAD,
      url: url,
      mode: request.agent.Mode.FOREGROUND,
      method: 'GET',
      headers: h,
      // saveas 只认「相对 cacheDir」的路径，且必须与 Paths.tempDir(TMP_SUBDIR) 指同一处。
      saveas: `./tmp/${TMP_SUBDIR}/${safe}`,
      overwrite: true,
      redirect: true,
      title: safe,
    };
    let task: request.agent.Task;
    try {
      task = await request.agent.create(ctx, config);
    } catch (err) {
      const msg: string = describeError(err as Object);
      LogManager.logError(`下载创建失败 ${safe}: ${msg}`);
      onDone(makeResult('', msg));
      return null;
    }
    const handle: DownloadHandle = new DownloadHandle(safe, task, `${tmpDir}/${safe}`, onProgress, onDone);
    this.active.set(safe, handle);
    task.on('progress', (p: request.agent.Progress): void => {
      this.emit(handle, p);
    });
    task.on('completed', (p: request.agent.Progress): void => {
      this.complete(handle, p);
    });
    task.on('failed', (p: request.agent.Progress): void => {
      this.fail(handle, p);
    });
    try {
      await task.start();
    } catch (err) {
      const msg: string = describeError(err as Object);
      this.active.delete(safe);
      handle.markFinished();
      LogManager.logError(`下载启动失败 ${safe}: ${msg}`);
      onDone(makeResult('', msg));
      return null;
    }
    LogManager.logInfo(`下载开始 ${safe} ← ${LogManager.redactUrl(url)} (tid=${handle.tid})`);
    return handle;
  }

  // MARK: - 内部

  /** 进度回调：0.3s 采样一次速度，口径与 iOS `didWriteData` 里那段完全一致。 */
  private emit(h: DownloadHandle, p: request.agent.Progress): void {
    const processed: number = p.processed;
    const sizes: number[] = p.sizes;
    let total: number = 0;
    if (sizes.length > 0) {
      // 单文件下载只有 sizes[0]；源站没给 Content-Length 时是 -1。
      const s: number = p.index >= 0 && p.index < sizes.length ? sizes[p.index] : sizes[0];
      total = s > 0 ? s : 0;
    }
    const now: number = Date.now();
    const dt: number = now - h.lastSampleAt;
    const delta: number = processed - h.lastBytes;
    if (dt >= SPEED_SAMPLE_MS && delta >= 0) {
      h.speed = delta / (dt / 1000);
      h.lastSampleAt = now;
      h.lastBytes = processed;
    }
    const out: DownloadProgress = new DownloadProgress();
    out.downloadedBytes = processed;
    out.totalBytes = total;
    out.fraction = total > 0 ? processed / total : 0;
    out.bytesPerSecond = h.speed;
    h.onProgress(out);
  }

  /** 完成：把 cache 里的临时文件搬进 `下载` 目录，对齐 iOS `didFinishDownloadingTo`。 */
  private complete(h: DownloadHandle, p: request.agent.Progress): void {
    if (h.isFinished) {
      return;
    }
    h.markFinished();
    this.active.delete(h.name);
    const dir: string = Paths.downloadsDir;
    if (dir.length === 0) {
      h.onDone(makeResult('', '下载目录不可用'));
      this.cleanup(h);
      return;
    }
    const dest: string = `${dir}/${h.name}`;
    try {
      if (Paths.exists(dest)) {
        // 对齐 iOS 的 `try? fm.removeItem(at: dest)`：重下同名文件应当覆盖。
        fileIo.unlinkSync(dest);
      }
      fileIo.moveFileSync(h.tempPath, dest, 0);
    } catch (err) {
      const msg: string = describeError(err as Object);
      LogManager.logError(`下载落盘失败 ${h.name}: ${msg}`);
      h.onDone(makeResult('', msg));
      this.cleanup(h);
      return;
    }
    LogManager.logInfo(`下载完成 ${h.name} ${p.processed}B → ${dest}`);
    h.onDone(makeResult(dest, ''));
    this.cleanup(h);
  }

  private fail(h: DownloadHandle, p: request.agent.Progress): void {
    if (h.isFinished) {
      return;
    }
    h.markFinished();
    this.active.delete(h.name);
    LogManager.logError(`下载失败 ${h.name} state=${p.state} ${p.processed}B`);
    // 具体原因要再查一次任务信息，异步拿到只写日志，用户看到的文案保持确定。
    this.logFailReason(h.tid, h.name);
    h.onDone(makeResult('', '下载失败'));
    this.cleanup(h);
  }

  private logFailReason(tid: string, name: string): void {
    request.agent.show(tid).then((info: request.agent.TaskInfo): void => {
      LogManager.logDebug(`下载失败详情 ${name}: reason=${info.reason} faults=${info.faults}`);
    }).catch((): void => {
      // 任务已被系统回收就查不到了，无关紧要。
    });
  }

  /** 终态后从系统队列摘掉任务记录；文件已经搬走，remove 不会动它。 */
  private cleanup(h: DownloadHandle): void {
    request.agent.remove(h.tid).catch((): void => {
      // FOREGROUND 任务完成后系统可能已自动回收，remove 抛 21900006 属正常。
    });
  }
}

/**
 * 全局单例，名字对齐 iOS `DownloadManager.shared`。
 * 用法：
 * ```
 * const h = await DownloadManager.download(name, url, headers,
 *   (p) => { this.percent = p.fraction; },
 *   (r) => { r.error.length === 0 ? toast('已保存') : toast(r.error); });
 * ```
 */
export const DownloadManager: DownloadManagerImpl = new DownloadManagerImpl();
