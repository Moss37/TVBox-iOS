/**
 * services/DataStore.ets — 收藏 / 观看历史持久化，对齐 iOS `TVBoxCore/Persistence/DataStore.swift`（H1-5）。
 *
 * 落盘位置 `filesDir/collects.json`、`filesDir/records.json`（iOS 是 Documents 下同名文件），
 * 键名照抄 iOS Codable 的字段名，唯一差异是 `updateTime`：
 * iOS `JSONEncoder` 默认把 Date 编码成「2001-01-01 起的秒数」，这里用**epoch 毫秒**。
 * 两端文件本来就在各自沙箱里、不互通，所以只在本文件内自洽即可 —— 但别拿 iOS 的 json 直接塞进鸿蒙沙箱。
 *
 * 并发模型：iOS 用 `actor` 串行化，读也是 async。ArkUI 的 build() 是同步的，
 * 所以这里改成 **Prefs 那一套**：启动时 init() 把两个文件读进内存（Bootstrap 里 await），
 * 之后读全部同步、写先改内存再排进串行队列落盘。
 * 顺带消掉了 iOS 那个 `ensureLoaded()` 陷阱（没读过盘就写会把 json 覆盖成空数组，见 iOS 源码注释与 §3）。
 *
 * 落盘用「临时文件 + rename」而不是直接覆写：iOS 的 `Data.write(to:)` 没开 .atomic，
 * 写一半被杀进程就会把整份收藏写成半截 json；这点鸿蒙侧刻意做得更稳。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { LogManager } from './Log';
import { MovieVideo } from './Models';
import { parseAny, getString, getInt, JsonObject } from './Json';

/** 历史记录条数上限，对齐 iOS `if records.count > 200`。 */
const RECORD_CAP: number = 200;
const COLLECTS_FILE: string = 'collects.json';
const RECORDS_FILE: string = 'records.json';

/** 收藏条目。`bizKey` 与 iOS 一致：`sourceKey::vodId`。 */
export class VodCollect {
  vodId: string = '';
  vodName: string = '';
  vodPic: string = '';
  sourceKey: string = '';
  /** epoch 毫秒。 */
  updateTime: number = 0;

  get bizKey(): string {
    return `${this.sourceKey}::${this.vodId}`;
  }

  static fromJson(o: JsonObject): VodCollect {
    const c: VodCollect = new VodCollect();
    c.vodId = getString(o, 'vodId');
    c.vodName = getString(o, 'vodName');
    c.vodPic = getString(o, 'vodPic');
    c.sourceKey = getString(o, 'sourceKey');
    c.updateTime = getInt(o, 'updateTime', 0);
    return c;
  }

  toJson(): Record<string, Object> {
    const o: Record<string, Object> = {};
    o['vodId'] = this.vodId;
    o['vodName'] = this.vodName;
    o['vodPic'] = this.vodPic;
    o['sourceKey'] = this.sourceKey;
    o['updateTime'] = this.updateTime;
    return o;
  }
}

/** 观看历史条目。`playNote` = 「线路·第N集」之类的展示文案，`dataJson` = VodPlaybackState 的 JSON。 */
export class VodRecord {
  vodId: string = '';
  vodName: string = '';
  vodPic: string = '';
  sourceKey: string = '';
  playNote: string = '';
  dataJson: string = '';
  updateTime: number = 0;

  get bizKey(): string {
    return `${this.sourceKey}::${this.vodId}`;
  }

  static fromJson(o: JsonObject): VodRecord {
    const r: VodRecord = new VodRecord();
    r.vodId = getString(o, 'vodId');
    r.vodName = getString(o, 'vodName');
    r.vodPic = getString(o, 'vodPic');
    r.sourceKey = getString(o, 'sourceKey');
    r.playNote = getString(o, 'playNote');
    r.dataJson = getString(o, 'dataJson');
    r.updateTime = getInt(o, 'updateTime', 0);
    return r;
  }

  toJson(): Record<string, Object> {
    const o: Record<string, Object> = {};
    o['vodId'] = this.vodId;
    o['vodName'] = this.vodName;
    o['vodPic'] = this.vodPic;
    o['sourceKey'] = this.sourceKey;
    o['playNote'] = this.playNote;
    o['dataJson'] = this.dataJson;
    o['updateTime'] = this.updateTime;
    return o;
  }
}

/** 续播状态：线路 flag + 集数下标 + 秒数。存在 VodRecord.dataJson 里，字段名与 iOS 一致。 */
export class VodPlaybackState {
  flag: string = '';
  episodeIndex: number = 0;
  progressSeconds: number = 0;

  constructor(flag: string = '', episodeIndex: number = 0, progressSeconds: number = 0) {
    this.flag = flag;
    this.episodeIndex = episodeIndex;
    this.progressSeconds = progressSeconds;
  }

  static fromJson(o: JsonObject): VodPlaybackState {
    const s: VodPlaybackState = new VodPlaybackState();
    s.flag = getString(o, 'flag');
    s.episodeIndex = getInt(o, 'episodeIndex', 0);
    // progressSeconds 是小数，getInt 会截断，这里手动取。
    const v: Object | undefined = o['progressSeconds'];
    if (typeof v === 'number') {
      s.progressSeconds = v as number;
    } else if (typeof v === 'string') {
      const n: number = parseFloat(v as string);
      s.progressSeconds = isNaN(n) ? 0 : n;
    }
    return s;
  }

  toJson(): Record<string, Object> {
    const o: Record<string, Object> = {};
    o['flag'] = this.flag;
    o['episodeIndex'] = this.episodeIndex;
    o['progressSeconds'] = this.progressSeconds;
    return o;
  }
}

class DataStoreImpl {
  private dir: string = '';
  private collects: VodCollect[] = [];
  private records: VodRecord[] = [];
  private initPromise: Promise<void> | null = null;
  /** 串行落盘队列：两个文件共用一条链，写入顺序即调用顺序，不会互相打断。 */
  private queue: Promise<void> = Promise.resolve();
  private collectsDirty: boolean = false;
  private recordsDirty: boolean = false;

  /** 启动早期调用一次（Bootstrap），await 完成后所有同步读才有真实数据。幂等。 */
  init(context: common.UIAbilityContext): Promise<void> {
    if (this.initPromise !== null) {
      return this.initPromise;
    }
    this.initPromise = this.doInit(context);
    return this.initPromise;
  }

  /**
   * 对齐 iOS `ensureLoaded()`：这里不再是"补救"，只是等 init 完成。
   * 详情页等在进过收藏/历史页之前就要读写的场景，鸿蒙侧不需要额外操心。
   */
  async ensureLoaded(): Promise<void> {
    if (this.initPromise !== null) {
      await this.initPromise;
    }
  }

  private async doInit(context: common.UIAbilityContext): Promise<void> {
    this.dir = context.filesDir;
    this.collects = await this.loadCollects();
    this.records = await this.loadRecords();
    LogManager.logInfo(`本地数据加载完成：收藏 ${this.collects.length} 条，历史 ${this.records.length} 条`);
  }

  // MARK: - 收藏

  /** 对齐 `addCollect(_:)`：已存在则只刷新时间，否则插到最前。 */
  addCollect(video: MovieVideo): void {
    const key: string = `${video.sourceKey}::${video.id}`;
    const idx: number = this.collects.findIndex((c: VodCollect): boolean => c.bizKey === key);
    if (idx >= 0) {
      this.collects[idx].updateTime = Date.now();
    } else {
      const c: VodCollect = new VodCollect();
      c.vodId = video.id;
      c.vodName = video.name;
      c.vodPic = video.pic;
      c.sourceKey = video.sourceKey;
      c.updateTime = Date.now();
      this.collects.unshift(c);
    }
    this.saveCollects();
  }

  removeCollect(vodId: string, sourceKey: string): void {
    const key: string = `${sourceKey}::${vodId}`;
    this.collects = this.collects.filter((c: VodCollect): boolean => c.bizKey !== key);
    this.saveCollects();
  }

  isCollected(vodId: string, sourceKey: string): boolean {
    const key: string = `${sourceKey}::${vodId}`;
    return this.collects.some((c: VodCollect): boolean => c.bizKey === key);
  }

  /** 按更新时间倒序，对齐 iOS `sorted { $0.updateTime > $1.updateTime }`。返回副本，调用方随便改。 */
  allCollects(): VodCollect[] {
    return this.collects.slice(0).sort((a: VodCollect, b: VodCollect): number => b.updateTime - a.updateTime);
  }

  // MARK: - 历史

  /** 对齐 `addRecord(_:playNote:state:)`：整条替换（不是合并）+ 置顶 + 截到 200 条。 */
  addRecord(video: MovieVideo, playNote: string, state: VodPlaybackState | null): void {
    const key: string = `${video.sourceKey}::${video.id}`;
    const r: VodRecord = new VodRecord();
    r.vodId = video.id;
    r.vodName = video.name;
    r.vodPic = video.pic;
    r.sourceKey = video.sourceKey;
    r.playNote = playNote;
    r.updateTime = Date.now();
    if (state !== null) {
      try {
        r.dataJson = JSON.stringify(state.toJson());
      } catch (err) {
        r.dataJson = '';
      }
    }
    const idx: number = this.records.findIndex((it: VodRecord): boolean => it.bizKey === key);
    if (idx >= 0) {
      this.records[idx] = r;
    } else {
      this.records.unshift(r);
    }
    if (this.records.length > RECORD_CAP) {
      this.records = this.records.slice(0, RECORD_CAP);
    }
    this.saveRecords();
  }

  /** 续播状态；无记录 / dataJson 空 / 解析失败都返回 null（对齐 iOS 的 guard 链）。 */
  getPlaybackState(vodId: string, sourceKey: string): VodPlaybackState | null {
    const key: string = `${sourceKey}::${vodId}`;
    const r: VodRecord | undefined = this.records.find((it: VodRecord): boolean => it.bizKey === key);
    if (r === undefined || r.dataJson.length === 0) {
      return null;
    }
    const o: Object | null = parseAny(r.dataJson);
    if (o === null || typeof o !== 'object' || Array.isArray(o)) {
      return null;
    }
    return VodPlaybackState.fromJson(o as JsonObject);
  }

  allRecords(): VodRecord[] {
    return this.records.slice(0).sort((a: VodRecord, b: VodRecord): number => b.updateTime - a.updateTime);
  }

  clearHistory(): void {
    this.records = [];
    this.saveRecords();
  }

  /** 单条删除。iOS 手机端的滑动删除只清了内存没落盘，这里和 tvOS 一样落盘（见 §1 I2）。 */
  removeRecord(vodId: string, sourceKey: string): void {
    this.records = this.records.filter(
      (it: VodRecord): boolean => !(it.vodId === vodId && it.sourceKey === sourceKey));
    this.saveRecords();
  }

  // MARK: - 落盘

  private pathOf(name: string): string {
    return `${this.dir}/${name}`;
  }

  /**
   * 排一次收藏落盘。dirty 标记在任务开头就清掉：清完立刻序列化当前数组，
   * 此后任何改动都会再排一次，不会丢写；而连续 N 次修改只会合并成 1–2 次真实写盘。
   */
  private saveCollects(): void {
    if (this.collectsDirty) {
      return;
    }
    this.collectsDirty = true;
    this.enqueue(async (): Promise<void> => {
      this.collectsDirty = false;
      const arr: Record<string, Object>[] = this.collects.map((c: VodCollect): Record<string, Object> => c.toJson());
      await this.writeAtomic(this.pathOf(COLLECTS_FILE), JSON.stringify(arr));
    });
  }

  private saveRecords(): void {
    if (this.recordsDirty) {
      return;
    }
    this.recordsDirty = true;
    this.enqueue(async (): Promise<void> => {
      this.recordsDirty = false;
      const arr: Record<string, Object>[] = this.records.map((r: VodRecord): Record<string, Object> => r.toJson());
      await this.writeAtomic(this.pathOf(RECORDS_FILE), JSON.stringify(arr));
    });
  }

  private enqueue(task: () => Promise<void>): void {
    this.queue = this.queue.then(task).catch((err: Object): void => {
      LogManager.logError(`本地数据落盘失败: ${err}`);
    });
  }

  /** 先写 .tmp 再 rename，避免写一半被杀进程把收藏/历史写成半截 json。 */
  private async writeAtomic(path: string, text: string): Promise<void> {
    if (this.dir.length === 0) {
      return;
    }
    const tmp: string = `${path}.tmp`;
    const f: fileIo.File = await fileIo.open(tmp,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      await fileIo.write(f.fd, text);
      await fileIo.fsync(f.fd);
    } finally {
      await fileIo.close(f);
    }
    try {
      await fileIo.rename(tmp, path);
    } catch (err) {
      // 个别实现里 rename 不覆盖已存在目标，退一步先删再改名。
      try {
        await fileIo.unlink(path);
        await fileIo.rename(tmp, path);
      } catch (err2) {
        LogManager.logError(`本地数据改名失败 ${path}: ${err2}`);
      }
    }
  }

  private async loadCollects(): Promise<VodCollect[]> {
    const out: VodCollect[] = [];
    for (const o of await this.readArray(COLLECTS_FILE)) {
      out.push(VodCollect.fromJson(o));
    }
    return out;
  }

  private async loadRecords(): Promise<VodRecord[]> {
    const out: VodRecord[] = [];
    for (const o of await this.readArray(RECORDS_FILE)) {
      out.push(VodRecord.fromJson(o));
    }
    return out;
  }

  /** 读 json 数组；文件不存在 / 内容坏了都返回空数组（对齐 iOS 的 `try?` 静默失败）。 */
  private async readArray(name: string): Promise<JsonObject[]> {
    const path: string = this.pathOf(name);
    const out: JsonObject[] = [];
    try {
      if (!fileIo.accessSync(path)) {
        return out;
      }
      const size: number = fileIo.statSync(path).size;
      if (size === 0) {
        return out;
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
        return out;
      }
      // 只解 read 长度：短读时缓冲区尾部还是 0，直接整块解会在 json 末尾拖一串空字节导致解析失败。
      const bytes: Uint8Array = new Uint8Array(buf).subarray(0, read);
      const text: string = util.TextDecoder.create('utf-8', { fatal: false, ignoreBOM: true }).decodeToString(bytes);
      const v: Object | null = parseAny(text);
      if (v === null || !Array.isArray(v)) {
        return out;
      }
      for (const it of v as Object[]) {
        if (it !== null && typeof it === 'object' && !Array.isArray(it)) {
          out.push(it as JsonObject);
        }
      }
    } catch (err) {
      LogManager.logError(`本地数据读取失败 ${name}: ${err}`);
    }
    return out;
  }
}

/** 全局单例，对齐 iOS `DataStore.shared`。 */
export const DataStore: DataStoreImpl = new DataStoreImpl();
