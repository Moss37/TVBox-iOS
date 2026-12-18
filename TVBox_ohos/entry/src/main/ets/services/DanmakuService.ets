/**
 * services/DanmakuService.ets — 弹幕配置持久化与弹幕 XML/JSON 解析，对齐 iOS 2.0 `DanmakuSettings` + `DanmakuOverlayView`。
 */

import { Prefs } from './Preferences';
import { NetworkManager, describeError } from './Http';
import { LogManager } from './Log';
import { parseObject, parseAny, getString, getArray, JsonObject } from './Json';

const KEY_DANMAKU_ENABLED: string = 'danmaku_enabled';
const KEY_DANMAKU_FONT_SIZE: string = 'danmaku_font_size';
const KEY_DANMAKU_SPEED: string = 'danmaku_speed';
const KEY_DANMAKU_ALPHA: string = 'danmaku_alpha';
const KEY_DANMAKU_AREA: string = 'danmaku_area';

export class DanmakuItem {
  timeSec: number = 0;
  text: string = '';
  color: string = '#FFFFFF';
  mode: number = 1; // 1=滚动, 4=底部, 5=顶部

  constructor(timeSec: number, text: string, color: string = '#FFFFFF', mode: number = 1) {
    this.timeSec = timeSec;
    this.text = text;
    this.color = color;
    this.mode = mode;
  }
}

function colorIntToHex(n: number): string {
  if (isNaN(n) || n <= 0) {
    return '#FFFFFF';
  }
  const masked: number = n & 0xFFFFFF;
  let hex: string = masked.toString(16).toUpperCase();
  while (hex.length < 6) {
    hex = `0${hex}`;
  }
  return `#${hex}`;
}

function decodeXmlEntities(s: string): string {
  return s
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, '\'');
}

class DanmakuServiceImpl {
  get enabled(): boolean {
    return Prefs.getBool(KEY_DANMAKU_ENABLED, true);
  }

  set enabled(v: boolean) {
    Prefs.setBool(KEY_DANMAKU_ENABLED, v);
  }

  /** 弹幕字号（vp，默认 18，范围 14~28）。 */
  get fontSize(): number {
    const v: number = Prefs.getInt(KEY_DANMAKU_FONT_SIZE, 18);
    return Math.max(14, Math.min(28, v));
  }

  set fontSize(v: number) {
    Prefs.setInt(KEY_DANMAKU_FONT_SIZE, Math.max(14, Math.min(28, Math.round(v))));
  }

  /** 滚动速度倍率（默认 1.0，存百分比 60~160）。 */
  get speed(): number {
    const pct: number = Prefs.getInt(KEY_DANMAKU_SPEED, 100);
    return Math.max(60, Math.min(160, pct)) / 100;
  }

  set speed(v: number) {
    const pct: number = Math.max(60, Math.min(160, Math.round(v * 100)));
    Prefs.setInt(KEY_DANMAKU_SPEED, pct);
  }

  /** 透明度（默认 0.85，存百分比 30~100）。 */
  get alpha(): number {
    const pct: number = Prefs.getInt(KEY_DANMAKU_ALPHA, 85);
    return Math.max(30, Math.min(100, pct)) / 100;
  }

  set alpha(v: number) {
    const pct: number = Math.max(30, Math.min(100, Math.round(v * 100)));
    Prefs.setInt(KEY_DANMAKU_ALPHA, pct);
  }

  /** 显示区域占比（默认 0.5，存百分比 25~100）。 */
  get areaRatio(): number {
    const pct: number = Prefs.getInt(KEY_DANMAKU_AREA, 50);
    return Math.max(25, Math.min(100, pct)) / 100;
  }

  set areaRatio(v: number) {
    const pct: number = Math.max(25, Math.min(100, Math.round(v * 100)));
    Prefs.setInt(KEY_DANMAKU_AREA, pct);
  }

  /** 从弹幕 URL 拉取并解析 B 站 XML 或常见 JSON 弹幕列表，按时间升序返回。 */
  async fetchDanmaku(url: string): Promise<DanmakuItem[]> {
    const trimmed: string = url.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return [];
    }
    try {
      const raw: string = await NetworkManager.getString(trimmed, { retries: 1 });
      const items: DanmakuItem[] = this.parse(raw);
      items.sort((a: DanmakuItem, b: DanmakuItem): number => a.timeSec - b.timeSec);
      LogManager.logDebug(`[Danmaku] 拉取完成: ${items.length} 条`);
      return items;
    } catch (err) {
      LogManager.logDebug(`[Danmaku] 拉取失败: ${describeError(err as Object)}`);
      return [];
    }
  }

  parse(raw: string): DanmakuItem[] {
    const t: string = raw.trim();
    if (t.length === 0) {
      return [];
    }
    if (t.startsWith('<')) {
      return this.parseBiliXml(t);
    }
    return this.parseJson(t);
  }

  private parseBiliXml(xml: string): DanmakuItem[] {
    const out: DanmakuItem[] = [];
    let cursor: number = 0;
    while (cursor < xml.length && out.length < 10000) {
      const start: number = xml.indexOf('<d ', cursor);
      if (start < 0) {
        break;
      }
      const pAttr: number = xml.indexOf('p="', start);
      const tagEnd: number = xml.indexOf('>', start);
      if (tagEnd < 0) {
        break;
      }
      const closeTag: number = xml.indexOf('</d>', tagEnd);
      if (closeTag < 0) {
        break;
      }
      if (pAttr > start && pAttr < tagEnd) {
        const pEnd: number = xml.indexOf('"', pAttr + 3);
        if (pEnd > pAttr + 3 && pEnd < tagEnd) {
          const pVal: string = xml.substring(pAttr + 3, pEnd);
          const parts: string[] = pVal.split(',');
          const timeSec: number = parseFloat(parts[0] ?? '0');
          const mode: number = parseInt(parts[1] ?? '1', 10);
          const colorInt: number = parseInt(parts[3] ?? '16777215', 10);
          const text: string = decodeXmlEntities(xml.substring(tagEnd + 1, closeTag)).trim();
          if (!isNaN(timeSec) && text.length > 0) {
            out.push(new DanmakuItem(timeSec, text, colorIntToHex(colorInt), isNaN(mode) ? 1 : mode));
          }
        }
      }
      cursor = closeTag + 4;
    }
    return out;
  }

  private parseJson(jsonText: string): DanmakuItem[] {
    const out: DanmakuItem[] = [];
    const obj: JsonObject | null = parseObject(jsonText);
    let list: Object[] = [];
    if (obj !== null) {
      list = getArray(obj, 'danmuku').length > 0 ? getArray(obj, 'danmuku') : getArray(obj, 'data');
    } else {
      const anyVal: Object | null = parseAny(jsonText);
      if (Array.isArray(anyVal)) {
        list = anyVal as Object[];
      }
    }
    for (const entry of list) {
      if (out.length >= 10000) {
        break;
      }
      if (Array.isArray(entry)) {
        const arr: Object[] = entry as Object[];
        if (arr.length >= 5) {
          const timeSec: number = parseFloat(`${arr[0]}`);
          const text: string = `${arr[4]}`.trim();
          const colorStr: string = `${arr[2] ?? '#FFFFFF'}`;
          const color: string = colorStr.startsWith('#') ? colorStr : '#FFFFFF';
          if (!isNaN(timeSec) && text.length > 0) {
            out.push(new DanmakuItem(timeSec, text, color, 1));
          }
        }
      } else if (typeof entry === 'object' && entry !== null) {
        const rec = entry as JsonObject;
        const timeSec: number = parseFloat(getString(rec, 'time', '0'));
        const text: string = (getString(rec, 'text') || getString(rec, 'content')).trim();
        const color: string = getString(rec, 'color', '#FFFFFF');
        if (!isNaN(timeSec) && text.length > 0) {
          out.push(new DanmakuItem(timeSec, text, color.startsWith('#') ? color : '#FFFFFF', 1));
        }
      }
    }
    return out;
  }
}

export const DanmakuService: DanmakuServiceImpl = new DanmakuServiceImpl();
