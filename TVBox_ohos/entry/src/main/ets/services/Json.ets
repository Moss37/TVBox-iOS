/**
 * services/Json.ets — 轻量 JSON 读取助手。
 *
 * ArkTS 严格模式禁止 any 与动态属性访问，`JSON.parse` 返回 `Object`。
 * 这里统一用 `Record<string, Object>` + 受控类型转换，替代 Swift 的 Codable/灵活解码。
 * 所有 service 的 fromJson 都走这些助手（含 String/Int 混用字段的两种兜底，对齐 iOS Flexible*）。
 */

export type JsonObject = Record<string, Object>;

/** 解析为 JSON 对象；非对象/失败返回 null。 */
export function parseObject(text: string): JsonObject | null {
  try {
    const v: Object = JSON.parse(text);
    if (v !== null && v !== undefined && typeof v === 'object' && !Array.isArray(v)) {
      return v as JsonObject;
    }
  } catch (e) {
  }
  return null;
}

/** 解析为任意 JSON 值（对象或数组）；失败返回 null。 */
export function parseAny(text: string): Object | null {
  try {
    return JSON.parse(text) as Object;
  } catch (e) {
    return null;
  }
}

/** 取子对象。 */
export function getObj(o: JsonObject, key: string): JsonObject | null {
  const v: Object | undefined = o[key];
  if (v !== null && v !== undefined && typeof v === 'object' && !Array.isArray(v)) {
    return v as JsonObject;
  }
  return null;
}

/** 取数组（元素为原始 Object，调用方自行按类型处理）。 */
export function getArray(o: JsonObject, key: string): Object[] {
  const v: Object | undefined = o[key];
  if (Array.isArray(v)) {
    return v as Object[];
  }
  return [];
}

/** 取字符串（number/boolean 自动转字符串，对齐 iOS 的宽松解码）。 */
export function getString(o: JsonObject, key: string, def: string = ''): string {
  const v: Object | undefined = o[key];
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

/** 取整数（string 数字自动 parseInt，对齐 iOS FlexibleInt）。 */
export function getInt(o: JsonObject, key: string, def: number = 0): number {
  const v: Object | undefined = o[key];
  if (typeof v === 'number') {
    return Math.trunc(v as number);
  }
  if (typeof v === 'string') {
    const n: number = parseInt(v as string, 10);
    return isNaN(n) ? def : n;
  }
  return def;
}

/** 取布尔（1/0、"true"/"1" 兜底）。 */
export function getBool(o: JsonObject, key: string, def: boolean = false): boolean {
  const v: Object | undefined = o[key];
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

/** 取字符串数组。 */
export function getStringArray(o: JsonObject, key: string): string[] {
  const arr: Object[] = getArray(o, key);
  const out: string[] = [];
  for (const it of arr) {
    if (typeof it === 'string') {
      out.push(it as string);
    } else if (typeof it === 'number') {
      out.push((it as number).toString());
    }
  }
  return out;
}

/** 取整数，字段缺失/无法解析时返回 undefined（保留 iOS 可选 FlexibleInt? 的"缺省"语义）。 */
export function getIntOpt(o: JsonObject, key: string): number | undefined {
  const v: Object | undefined = o[key];
  if (v === null || v === undefined) {
    return undefined;
  }
  if (typeof v === 'number') {
    return Math.trunc(v as number);
  }
  if (typeof v === 'string') {
    const n: number = parseInt(v as string, 10);
    return isNaN(n) ? undefined : n;
  }
  return undefined;
}

/** 取字符串，字段缺失时返回 undefined（保留 iOS 可选 String? 的"缺省"语义）。 */
export function getStringOpt(o: JsonObject, key: string): string | undefined {
  const v: Object | undefined = o[key];
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'number') {
    return (v as number).toString();
  }
  if (typeof v === 'boolean') {
    return (v as boolean).toString();
  }
  return undefined;
}

/**
 * 取"字符串或对象"字段（对齐 iOS FlexibleStringOrDict）：
 * 字符串原样返回；对象/数组则 JSON.stringify；缺失返回 undefined。
 */
export function getFlexibleString(o: JsonObject, key: string): string | undefined {
  const v: Object | undefined = o[key];
  if (v === null || v === undefined) {
    return undefined;
  }
  if (typeof v === 'string') {
    return v as string;
  }
  if (typeof v === 'object') {
    try {
      return JSON.stringify(v);
    } catch (e) {
      return '{}';
    }
  }
  if (typeof v === 'number') {
    return (v as number).toString();
  }
  return undefined;
}

/** 取对象数组（数组内的 JSON 对象元素，跳过非对象元素）。 */
export function getObjectArray(o: JsonObject, key: string): JsonObject[] {
  const out: JsonObject[] = [];
  for (const it of getArray(o, key)) {
    if (it !== null && it !== undefined && typeof it === 'object' && !Array.isArray(it)) {
      out.push(it as JsonObject);
    }
  }
  return out;
}

/** 取字符串数组，字段缺失/非数组时返回 undefined（保留 iOS 可选 [String]? 的"缺省"语义）。 */
export function getStringArrayOpt(o: JsonObject, key: string): string[] | undefined {
  const v: Object | undefined = o[key];
  if (Array.isArray(v)) {
    return getStringArray(o, key);
  }
  return undefined;
}
