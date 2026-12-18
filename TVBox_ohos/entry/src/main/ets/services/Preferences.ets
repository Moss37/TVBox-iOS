/**
 * services/Preferences.ets — HawkConfig 键值持久化 + 同步内存缓存。
 *
 * iOS 用 UserDefaults 直接散读散写；HarmonyOS 无同名同步 API，故封装：
 *   - 启动时 init() 一次性 getAll() 预载进内存 Map（供 ArkUI build() 同步读）；
 *   - 写入时先更新内存缓存（后续同步读立即可见），再 fire-and-forget 异步 put()+flush() 落盘。
 * 默认值在各读取点通过 def 参数给出，与 iOS 调用点一致
 * （UserDefaults.integer/bool 缺省即 0/false；play_type_* 默认 0=system，home_rec 默认 0，
 *  search_view 默认 0，live_connect_timeout 由调用点传 10）。
 *
 * @ohos.data.preferences 仅支持 number/string/boolean/Array<...>，不支持任意字典；
 * 故 api_history_names 这类 [String:String] 由 ApiConfig 以 JSON 字符串经 getString/setString 存取。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const STORE_NAME: string = 'tvbox_prefs';
/** 配置历史地址列表键（iOS 用字面量 "api_history"，不在 HawkConfig 内）。 */
const API_HISTORY_KEY: string = 'api_history';
/** 配置历史上限（对齐 iOS ApiConfig.recordApiHistory 的 cap 20）。 */
const API_HISTORY_CAP: number = 20;

class PreferencesStore {
  private store: preferences.Preferences | null = null;
  private backupFilePath: string = '';
  private cache: Map<string, Object> = new Map<string, Object>();
  private initPromise: Promise<void> | null = null;

  /** 启动早期调用一次（EntryAbility.onCreate），await 完成后 UI 才能同步读到持久值。幂等。 */
  init(context: common.UIAbilityContext): Promise<void> {
    if (this.initPromise !== null) {
      return this.initPromise;
    }
    this.initPromise = this.doInit(context);
    return this.initPromise;
  }

  private async doInit(context: common.UIAbilityContext): Promise<void> {
    this.backupFilePath = `${context.filesDir}/${STORE_NAME}.json`;
    this.loadFromJsonBackup();
    try {
      const opts: preferences.Options = { name: STORE_NAME };
      const s = await preferences.getPreferences(context, opts);
      this.store = s;
      const all: Object = await s.getAll();
      const rec = all as Record<string, Object>;
      for (const k of Object.keys(rec)) {
        if (!this.cache.has(k)) {
          this.cache.set(k, rec[k]);
        }
      }
      hilog.info(0x0000, 'TVBoxPrefs', 'init loaded keys=%{public}d play_type=%{public}d live=%{public}s',
        this.cache.size, this.getInt('play_type', 0), this.getString('live_api_url', ''));
    } catch (err) {
      hilog.error(0x0000, 'TVBoxPrefs', 'init failed: %{public}s', `${err}`);
    }
  }

  private loadFromJsonBackup(): void {
    if (this.backupFilePath.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(this.backupFilePath)) {
        return;
      }
      const stat = fileIo.statSync(this.backupFilePath);
      if (stat.size <= 0 || stat.size > 4 * 1024 * 1024) {
        return;
      }
      const file = fileIo.openSync(this.backupFilePath, fileIo.OpenMode.READ_ONLY);
      try {
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        const readLen: number = fileIo.readSync(file.fd, buf);
        if (readLen > 0) {
          const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
          const text: string = decoder.decodeToString(new Uint8Array(buf, 0, readLen));
          const parsed: Object = JSON.parse(text) as Object;
          if (parsed !== null && typeof parsed === 'object') {
            const rec = parsed as Record<string, Object>;
            for (const k of Object.keys(rec)) {
              const val: Object | undefined = rec[k];
              if (val !== undefined && val !== null) {
                this.cache.set(k, val);
              }
            }
          }
        }
      } finally {
        fileIo.closeSync(file);
      }
    } catch (err) {
      hilog.error(0x0000, 'TVBoxPrefs', 'loadFromJsonBackup failed: %{public}s', `${err}`);
    }
  }

  private saveJsonBackupSync(): void {
    if (this.backupFilePath.length === 0) {
      return;
    }
    try {
      const obj: Record<string, Object> = {};
      this.cache.forEach((v: Object, k: string): void => {
        obj[k] = v;
      });
      const content: string = JSON.stringify(obj);
      const file = fileIo.openSync(
        this.backupFilePath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY
      );
      try {
        fileIo.writeSync(file.fd, content);
        fileIo.fsyncSync(file.fd);
      } finally {
        fileIo.closeSync(file);
      }
    } catch (err) {
      hilog.error(0x0000, 'TVBoxPrefs', 'saveJsonBackupSync failed: %{public}s', `${err}`);
    }
  }

  // MARK: - 同步读（从内存缓存）

  getString(key: string, def: string = ''): string {
    const v = this.cache.get(key);
    if (typeof v === 'string') {
      return v as string;
    }
    if (typeof v === 'number') {
      return (v as number).toString();
    }
    if (typeof v === 'boolean') {
      return (v as boolean).toString();
    }
    return def;
  }

  getInt(key: string, def: number = 0): number {
    const v = this.cache.get(key);
    if (typeof v === 'number') {
      return Math.trunc(v as number);
    }
    if (typeof v === 'string') {
      const n: number = parseInt(v as string, 10);
      return isNaN(n) ? def : n;
    }
    return def;
  }

  getBool(key: string, def: boolean = false): boolean {
    const v = this.cache.get(key);
    if (typeof v === 'boolean') {
      return v as boolean;
    }
    if (typeof v === 'number') {
      return (v as number) !== 0;
    }
    if (typeof v === 'string') {
      return v === 'true' || v === '1';
    }
    return def;
  }

  getStringArray(key: string): string[] {
    const v = this.cache.get(key);
    if (Array.isArray(v)) {
      const out: string[] = [];
      for (const it of v as Object[]) {
        if (typeof it === 'string') {
          out.push(it as string);
        } else if (typeof it === 'number') {
          out.push((it as number).toString());
        }
      }
      return out;
    }
    return [];
  }

  has(key: string): boolean {
    return this.cache.has(key);
  }

  // MARK: - 写（先更新缓存，再异步落盘）

  setString(key: string, value: string): void {
    this.cache.set(key, value);
    this.persist(key, value);
  }

  setInt(key: string, value: number): void {
    const n: number = Math.trunc(value);
    this.cache.set(key, n);
    this.persist(key, n);
  }

  setBool(key: string, value: boolean): void {
    this.cache.set(key, value);
    this.persist(key, value);
  }

  setStringArray(key: string, value: string[]): void {
    this.cache.set(key, value);
    this.persist(key, value);
  }

  remove(key: string): void {
    this.cache.delete(key);
    this.saveJsonBackupSync();
    const s = this.store;
    if (s === null) {
      return;
    }
    try {
      s.deleteSync(key);
      s.flush().catch((err: Object) => {
        hilog.error(0x0000, 'TVBoxPrefs', 'flush after delete failed key=%{public}s: %{public}s', key, `${err}`);
      });
    } catch (err) {
      hilog.error(0x0000, 'TVBoxPrefs', 'deleteSync failed key=%{public}s: %{public}s', key, `${err}`);
    }
  }

  private persist(key: string, value: preferences.ValueType): void {
    this.saveJsonBackupSync();
    const s = this.store;
    if (s === null) {
      return;
    }
    try {
      s.putSync(key, value);
      s.flush().catch((err: Object) => {
        hilog.error(0x0000, 'TVBoxPrefs', 'flush failed key=%{public}s: %{public}s', key, `${err}`);
      });
    } catch (err) {
      hilog.error(0x0000, 'TVBoxPrefs', 'putSync failed key=%{public}s: %{public}s', key, `${err}`);
    }
  }

  // MARK: - 配置历史（对齐 iOS ApiConfig.recordApiHistory：去重 + 前置插入 + cap 20）

  apiHistory(): string[] {
    return this.getStringArray(API_HISTORY_KEY);
  }

  recordApiHistory(url: string): void {
    let h: string[] = this.getStringArray(API_HISTORY_KEY);
    h = h.filter((u: string) => u !== url);
    h.unshift(url);
    if (h.length > API_HISTORY_CAP) {
      h = h.slice(0, API_HISTORY_CAP);
    }
    this.setStringArray(API_HISTORY_KEY, h);
  }

  /** 只移除历史地址；不改当前 api_url、多仓线路或名称映射。 */
  removeApiHistory(url: string): void {
    const key: string = url.trim();
    if (key.length === 0) {
      return;
    }
    this.setStringArray(API_HISTORY_KEY,
      this.getStringArray(API_HISTORY_KEY).filter((item: string): boolean => item !== key));
  }
}

/** 全局单例。用法：await Prefs.init(context) 于启动早期；此后 Prefs.getString(HawkConfig.API_URL) 同步读。 */
export const Prefs: PreferencesStore = new PreferencesStore();
