import { Prefs } from '../services/Preferences';

const SELECTED_SOURCES_KEY: string = 'search_selected_sources';
const HISTORY_KEY: string = 'search_history';
const HISTORY_LIMIT: number = 20;

/** 搜索页四端一致的持久化语义。缺少来源偏好=全选；显式空数组=全不选。 */
export class SearchSpec {
  static readonly KEYS: string[] =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.split('');
  static readonly NO_SOURCE_MESSAGE: string =
    '还没有勾选任何搜索源。打开“指定搜索源”点“全选”即可恢复搜全部源。';

  static reconcileSelection(available: string[]): string[] {
    // 配置尚未加载出候选时不能改持久化值，否则会把原来的部分勾选误归一成全选。
    if (available.length === 0) {
      return [];
    }
    if (!Prefs.has(SELECTED_SOURCES_KEY)) {
      return available.slice();
    }
    const stored: string[] = Prefs.getStringArray(SELECTED_SOURCES_KEY);
    if (stored.length === 0) {
      return [];
    }
    const picked: string[] = available.filter((key: string): boolean =>
      stored.indexOf(key) >= 0);
    if (picked.length === 0 && available.length > 0) {
      Prefs.remove(SELECTED_SOURCES_KEY);
      return available.slice();
    }
    if (picked.length === available.length) {
      Prefs.remove(SELECTED_SOURCES_KEY);
      return available.slice();
    }
    if (picked.length !== stored.length) {
      Prefs.setStringArray(SELECTED_SOURCES_KEY, picked);
    }
    return picked;
  }

  static saveSelection(selected: string[], available: string[]): string[] {
    if (available.length === 0) {
      return [];
    }
    const picked: string[] = available.filter((key: string): boolean =>
      selected.indexOf(key) >= 0);
    if (picked.length === available.length) {
      Prefs.remove(SELECTED_SOURCES_KEY);
    } else {
      Prefs.setStringArray(SELECTED_SOURCES_KEY, picked);
    }
    return picked;
  }

  static sourceButtonTitle(selected: string[], available: string[],
                           sourceName: (key: string) => string): string {
    if (available.length === 0) {
      return '暂无可搜索源';
    }
    if (selected.length === available.length) {
      return '指定搜索源';
    }
    if (selected.length === 0) {
      return '源：未勾选';
    }
    if (selected.length === 1) {
      return `源：${sourceName(selected[0])}`;
    }
    return `源：${selected.length}/${available.length}`;
  }

  static history(): string[] {
    return Prefs.getStringArray(HISTORY_KEY);
  }

  static addHistory(keyword: string): string[] {
    const value: string = keyword.trim();
    if (value.length === 0) {
      return SearchSpec.history();
    }
    let history: string[] = SearchSpec.history().filter(
      (item: string): boolean => item !== value);
    history.unshift(value);
    if (history.length > HISTORY_LIMIT) {
      history = history.slice(0, HISTORY_LIMIT);
    }
    Prefs.setStringArray(HISTORY_KEY, history);
    return history;
  }

  static clearHistory(): void {
    Prefs.remove(HISTORY_KEY);
  }

  private constructor() {}
}
