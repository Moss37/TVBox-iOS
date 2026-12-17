import { NetworkManager } from './Http';
import { EpgInfo } from './Models';
import { getArray, getObj, getString, JsonObject, parseObject } from './Json';

const DEFAULT_EPG_URL: string = 'http://epg.51zmt.top:8000/api/diyp/';
const CACHE_TTL_MS: number = 30 * 60 * 1000;
const MAX_CACHE_ENTRIES: number = 64;

export class EpgSnapshot {
  programs: EpgInfo[] = [];
  current: EpgInfo | null = null;
  next: EpgInfo | null = null;
  date: string = '';
}

class EpgCacheEntry {
  programs: EpgInfo[] = [];
  time: number = 0;

  constructor(programs: EpgInfo[], time: number) {
    this.programs = programs;
    this.time = time;
  }
}

/** 独立节目单服务：播放不依赖 EPG 成功；调用方用 request token 拒绝过期结果。 */
class EpgServiceImpl {
  private cache: Map<string, EpgCacheEntry> = new Map<string, EpgCacheEntry>();
  private requestEpoch: number = 0;

  nextRequestToken(): number {
    this.requestEpoch = this.requestEpoch + 1;
    return this.requestEpoch;
  }

  isCurrent(token: number): boolean {
    return token === this.requestEpoch;
  }

  async load(channelName: string, endpoint: string = '', day: Date = new Date()): Promise<EpgSnapshot> {
    const date: string = this.formatSourceDate(day);
    const base: string = endpoint.trim().length > 0 ? endpoint.trim() : DEFAULT_EPG_URL;
    const key: string = `${base}${channelName.trim()}${date}`;
    const now: number = Date.now();
    const cached: EpgCacheEntry | undefined = this.cache.get(key);
    let programs: EpgInfo[];
    if (cached !== undefined && now - cached.time <= CACHE_TTL_MS) {
      programs = cached.programs.map((item: EpgInfo): EpgInfo => this.copyProgram(item));
    } else {
      const text: string = await NetworkManager.getString(this.resolveEndpoint(base, channelName, date),
        { timeoutMs: 15000, retries: 1 });
      programs = this.parsePrograms(text, date);
      this.putCache(key, programs, now);
    }
    return this.snapshot(programs, date, now);
  }

  resolveEndpoint(endpoint: string, channelName: string, date: string): string {
    const name: string = encodeURIComponent(channelName.trim());
    const hasName: boolean = endpoint.includes('{name}');
    const hasDate: boolean = endpoint.includes('{date}');
    let resolved: string = endpoint.split('{name}').join(name).split('{date}').join(date);
    if (!hasName) {
      resolved = this.appendQuery(resolved, 'ch', name);
    }
    if (!hasDate) {
      resolved = this.appendQuery(resolved, 'date', date);
    }
    return resolved;
  }

  private appendQuery(endpoint: string, key: string, encodedValue: string): string {
    const separator: string = endpoint.includes('?') ? '&' : '?';
    return `${endpoint}${separator}${key}=${encodedValue}`;
  }

  parsePrograms(text: string, date: string): EpgInfo[] {
    const root: JsonObject | null = parseObject(text);
    if (root === null) {
      return [];
    }
    let values: Object[] = getArray(root, 'epg_data');
    if (values.length === 0) {
      const data: JsonObject | null = getObj(root, 'data');
      if (data !== null) {
        values = getArray(data, 'epg_data');
        if (values.length === 0) {
          values = getArray(data, 'list');
        }
      }
    }
    if (values.length === 0) {
      values = getArray(root, 'list');
    }
    const programs: EpgInfo[] = [];
    for (const value of values) {
      if (value === null || typeof value !== 'object' || Array.isArray(value)) {
        continue;
      }
      const item: JsonObject = value as JsonObject;
      const title: string = getString(item, 'title', getString(item, 'name')).trim();
      const start: string = this.normalizeTime(getString(item, 'start', getString(item, 'begin')));
      const end: string = this.normalizeTime(getString(item, 'end', getString(item, 'stop')));
      if (title.length === 0 || start.length === 0 || end.length === 0) {
        continue;
      }
      const info: EpgInfo = new EpgInfo();
      info.title = title;
      info.startTime = `${date} ${start}`;
      const startMs: number = this.sourceTimeMs(info.startTime);
      let endDate: string = date;
      if (this.sourceTimeMs(`${date} ${end}`) <= startMs) {
        endDate = this.addSourceDays(date, 1);
      }
      info.endTime = `${endDate} ${end}`;
      programs.push(info);
    }
    return programs.sort((a: EpgInfo, b: EpgInfo): number => a.startTime.localeCompare(b.startTime));
  }

  snapshot(programs: EpgInfo[], date: string, nowMs: number = Date.now()): EpgSnapshot {
    const snapshot: EpgSnapshot = new EpgSnapshot();
    snapshot.programs = programs.map((item: EpgInfo): EpgInfo => this.copyProgram(item));
    snapshot.date = date;
    let currentIndex: number = -1;
    let nextIndex: number = -1;
    for (let index: number = 0; index < programs.length; index++) {
      const start: number = this.sourceTimeMs(programs[index].startTime);
      const end: number = this.sourceTimeMs(programs[index].endTime);
      if (currentIndex < 0 && start <= nowMs && nowMs < end) {
        currentIndex = index;
      }
      if (nextIndex < 0 && start > nowMs) {
        nextIndex = index;
      }
    }
    if (currentIndex >= 0) {
      snapshot.current = this.copyProgram(programs[currentIndex]);
      if (currentIndex + 1 < programs.length) {
        snapshot.next = this.copyProgram(programs[currentIndex + 1]);
      }
    } else if (nextIndex >= 0) {
      snapshot.next = this.copyProgram(programs[nextIndex]);
    }
    return snapshot;
  }

  private putCache(key: string, programs: EpgInfo[], now: number): void {
    this.cache.delete(key);
    this.cache.set(key, new EpgCacheEntry(
      programs.map((item: EpgInfo): EpgInfo => this.copyProgram(item)), now));
    while (this.cache.size > MAX_CACHE_ENTRIES) {
      let first: string = '';
      for (const candidate of this.cache.keys()) {
        first = candidate;
        break;
      }
      if (first.length === 0) {
        break;
      }
      this.cache.delete(first);
    }
  }

  private formatSourceDate(date: Date): string {
    const source: Date = new Date(date.getTime() + (8 * 60 + date.getTimezoneOffset()) * 60000);
    return `${source.getFullYear()}-${this.two(source.getMonth() + 1)}-${this.two(source.getDate())}`;
  }

  private addSourceDays(value: string, days: number): string {
    const parts: string[] = value.split('-');
    if (parts.length !== 3) {
      return value;
    }
    const date: Date = new Date(Date.UTC(parseInt(parts[0], 10), parseInt(parts[1], 10) - 1,
      parseInt(parts[2], 10) + days));
    return `${date.getUTCFullYear()}-${this.two(date.getUTCMonth() + 1)}-${this.two(date.getUTCDate())}`;
  }

  private sourceTimeMs(value: string): number {
    const parts: string[] = value.split(' ');
    if (parts.length < 2) {
      return NaN;
    }
    const date: string[] = parts[0].split('-');
    const time: string[] = parts[1].split(':');
    if (date.length < 3 || time.length < 2) {
      return NaN;
    }
    return Date.UTC(parseInt(date[0], 10), parseInt(date[1], 10) - 1, parseInt(date[2], 10),
      parseInt(time[0], 10) - 8, parseInt(time[1], 10), time.length > 2 ? parseInt(time[2], 10) : 0);
  }

  private normalizeTime(value: string): string {
    const raw: string = value.trim();
    if (raw.length === 0) {
      return '';
    }
    const pieces: string[] = raw.includes(' ') ? raw.split(' ') : [raw];
    const time: string = pieces[pieces.length - 1];
    const parts: string[] = time.split(':');
    if (parts.length < 2) {
      return '';
    }
    const hour: number = parseInt(parts[0], 10);
    const minute: number = parseInt(parts[1], 10);
    const second: number = parts.length > 2 ? parseInt(parts[2], 10) : 0;
    if (isNaN(hour) || isNaN(minute) || isNaN(second) || hour < 0 || hour > 23 ||
      minute < 0 || minute > 59 || second < 0 || second > 59) {
      return '';
    }
    return `${this.two(hour)}:${this.two(minute)}:${this.two(second)}`;
  }

  private copyProgram(item: EpgInfo): EpgInfo {
    const copy: EpgInfo = new EpgInfo();
    copy.title = item.title;
    copy.startTime = item.startTime;
    copy.endTime = item.endTime;
    return copy;
  }

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }
}

export const EpgService: EpgServiceImpl = new EpgServiceImpl();
