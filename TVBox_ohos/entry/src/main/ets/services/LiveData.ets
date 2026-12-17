import { HawkConfig, LiveChannelGroup, LiveChannelItem } from './Models';
import { Prefs } from './Preferences';
import { parseAny } from './Json';

/** 与线路无关的频道收藏；键使用来源名+频道名，避免同名频道互相覆盖。 */
export class LiveFavoriteStore {
  static all(): string[] {
    const raw: string = Prefs.getString(HawkConfig.LIVE_FAVORITES);
    if (raw.length === 0) {
      return [];
    }
    const value: Object | null = parseAny(raw);
    if (!Array.isArray(value)) {
      return [];
    }
    const out: string[] = [];
    for (const item of value as Object[]) {
      if (typeof item === 'string' && !out.includes(item as string)) {
        out.push(item as string);
      }
    }
    return out;
  }

  static key(sourceName: string, channelName: string): string {
    return `${sourceName.trim()}${channelName.trim()}`;
  }

  // ArkTS 禁止在静态方法里用 this（arkts-no-standalone-this），一律显式写类名。
  static contains(sourceName: string, channelName: string): boolean {
    return LiveFavoriteStore.all().includes(LiveFavoriteStore.key(sourceName, channelName));
  }

  static toggle(sourceName: string, channelName: string): boolean {
    const key: string = LiveFavoriteStore.key(sourceName, channelName);
    const values: string[] = LiveFavoriteStore.all();
    const index: number = values.indexOf(key);
    const selected: boolean = index < 0;
    if (selected) {
      values.push(key);
    } else {
      values.splice(index, 1);
    }
    Prefs.setString(HawkConfig.LIVE_FAVORITES, JSON.stringify(values));
    return selected;
  }
}

/** 深复制解析器单例里的直播列表，供 @State 保存稳定快照。 */
export function copyLiveChannel(channel: LiveChannelItem): LiveChannelItem {
  const copy: LiveChannelItem = new LiveChannelItem();
  copy.channelName = channel.channelName;
  copy.channelIndex = channel.channelIndex;
  copy.channelUrls = channel.channelUrls.slice();
  copy.lineUserAgents = channel.lineUserAgents.slice();
  copy.lineEpgUrls = channel.lineEpgUrls.slice();
  copy.lineSourceNames = channel.lineSourceNames.slice();
  copy.linePlayerTypes = channel.linePlayerTypes.slice();
  copy.sourceIndex = Math.max(0, Math.min(channel.sourceIndex, Math.max(0, copy.channelUrls.length - 1)));
  copy.logo = channel.logo;
  return copy;
}

export function copyLiveGroups(groups: LiveChannelGroup[]): LiveChannelGroup[] {
  const out: LiveChannelGroup[] = [];
  for (const group of groups) {
    const copy: LiveChannelGroup = new LiveChannelGroup();
    copy.groupName = group.groupName;
    copy.groupIndex = group.groupIndex;
    copy.isPassword = group.isPassword;
    copy.channels = group.channels.map((channel: LiveChannelItem): LiveChannelItem => copyLiveChannel(channel));
    out.push(copy);
  }
  return out;
}
