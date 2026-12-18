/**
 * services/Models.ets — 数据模型层，1:1 移植 TVBoxCore/Models/Models.swift。
 *
 * ArkTS 严格模式：无 any、无动态属性访问。Swift 的 Codable 灵活解码由 Json.ets 助手替代：
 *   - String/Int 混用字段 → getString / getInt（自动互转）
 *   - 可选字段（Swift 的 String? / FlexibleInt?）→ getStringOpt / getIntOpt（缺失返回 undefined）
 *   - ext/jar 这类 String-或-对象字段（FlexibleStringOrDict）→ getFlexibleString
 * 手写 fromJson 工厂对应 Swift 的 init(from decoder:)。解析逻辑分散在别处的（如 filters
 * 在 SourceService.parseSortJSON 里手动解析），此处仅保留纯数据类。
 */

import { JsonObject, getString, getInt, getIntOpt, getStringOpt, getFlexibleString,
  getStringArrayOpt, getObjectArray } from './Json';

// MARK: - HawkConfig（持久化键；字面量与 iOS 完全一致）

export class HawkConfig {
  static readonly API_URL: string = 'api_url';
  static readonly LIVE_API_URL: string = 'live_api_url';
  /** 直播源选择所绑定的点播配置（normalizeUrl 后）：切配置后原记住的直播源失效，回落当前配置 lives 第一条。 */
  static readonly LIVE_API_URL_FOR: string = 'live_api_url_for';
  static readonly HOME_API: string = 'home_api';
  static readonly PLAY_TYPE: string = 'play_type';
  static readonly PLAY_TYPE_VOD: string = 'play_type_vod';
  static readonly PLAY_TYPE_LIVE: string = 'play_type_live';
  /** 直播页记住的上次频道名（兼容旧版本与 Android）。 */
  static readonly LIVE_CHANNEL: string = 'live_channel';
  /** 直播页稳定恢复键：分组名 + 频道名，避免不同分组的同名频道互相覆盖。 */
  static readonly LIVE_CHANNEL_ID: string = 'live_channel_id';
  /** 直播画面比例索引（0 默认/1 16:9/2 4:3/3 填充/4 原始/5 裁剪）。 */
  static readonly LIVE_SCALE: string = 'live_scale';
  /** 直播连接超时秒数（默认 10）。 */
  static readonly LIVE_CONNECT_TIMEOUT: string = 'live_connect_timeout';
  /** 换台反转：↑/↓ 方向互换。 */
  static readonly LIVE_CHANNEL_REVERSE: string = 'live_channel_reverse';
  /** 跨选分类：换台越过分组边界时跳下一/上一分类。 */
  static readonly LIVE_CROSS_GROUP: string = 'live_cross_group';
  /** 直播悬浮信息开关：分辨率 / 时间 / FPS / 网速。 */
  static readonly LIVE_SHOW_RESOLUTION: string = 'live_show_resolution';
  static readonly LIVE_SHOW_TIME: string = 'live_show_time';
  static readonly LIVE_SHOW_FPS: string = 'live_show_fps';
  static readonly LIVE_SHOW_NET_SPEED: string = 'live_show_net_speed';
  /** 直播频道收藏，JSON 字符串；独立于点播收藏，避免同名键冲突。 */
  static readonly LIVE_FAVORITES: string = 'live_favorites';
  static readonly PLAY_DECODE_MODE: string = 'play_decode_mode';
  static readonly PLAY_VLC_BUFFER_MODE: string = 'play_vlc_buffer_mode';
  static readonly PLAY_TIME_STEP: string = 'play_time_step';
  static readonly PLAY_SCALE: string = 'play_scale';
  static readonly TIMEOUT_SWITCH_SOURCE: string = 'timeout_switch_source';
  static readonly ALIYUN_TOKEN: string = 'aliyun_token';
  static readonly HISTORY_NUM: string = 'history_num';
  static readonly DOH_URL: string = 'doh_url';
  static readonly SEARCH_VIEW: string = 'search_view';
  static readonly SEARCH_CONCURRENCY: string = 'search_concurrency';
  static readonly HOME_REC: string = 'home_rec';
  static readonly SPIDER_PROXY_URL: string = 'spider_proxy_url';
  /** 默认 Spider 代理地址（LAN IP，改部署只改这一处）。 */
  static readonly SPIDER_PROXY_DEFAULT: string = 'http://192.168.1.19:8090';
  static readonly ALI_TOKEN: string = 'ali_token';
  /** 自定网盘排序的当前选择。 */
  static readonly PAN_SORT_ORDER: string = 'pan_sort_order';
  /** 多仓线路列表（JSON 字符串）。 */
  static readonly MULTI_REPOS: string = 'multi_repos';
  /** 配置历史条目的用户名称覆盖：url → 自定义名称。 */
  static readonly API_HISTORY_NAMES: string = 'api_history_names';
  /** HarmonyOS 单独保存配置解析得到的站点名，清除用户改名后可恢复自动名称。 */
  static readonly API_HISTORY_AUTO_NAMES: string = 'api_history_auto_names';
}

// MARK: - Movie / Movie.Video

export enum FileCategory { Folder, Video, Audio, Ebook, Image, Archive, Code, Office, Other }

/** 对齐 Swift Movie.Video。命名扁平化为 MovieVideo（ArkTS 不便嵌套实例化）。 */
export class MovieVideo {
  id: string = '';
  name: string = '';
  pic: string = '';
  note: string = '';
  year: string = '';
  area: string = '';
  type: string = '';
  director: string = '';
  actor: string = '';
  des: string = '';
  sourceKey: string = '';
  tid: string = '';
  last: string = '';
  dt: string = '';
  /** 目录型源标记：folder=文件夹 / cover=封面 / file=文件；空串=普通视频条目。 */
  tag: string = '';
  /** 目录型源条目的文件大小（字节）；0 表示文件夹或未知。 */
  size: number = 0;

  constructor(id: string = '', name: string = '', pic: string = '', sourceKey: string = '') {
    this.id = id;
    this.name = name;
    this.pic = pic;
    this.sourceKey = sourceKey;
  }

  /** 对齐 Swift init(from decoder:)：CodingKeys 映射 + Int/String 兜底 + "" 缺省。 */
  static fromJson(o: JsonObject): MovieVideo {
    const v = new MovieVideo();
    v.id = getString(o, 'vod_id');
    v.name = getString(o, 'vod_name');
    v.pic = getString(o, 'vod_pic');
    v.note = getString(o, 'vod_remarks');
    v.year = getString(o, 'vod_year');
    v.area = getString(o, 'vod_area');
    v.type = getString(o, 'type_name');
    v.director = getString(o, 'vod_director');
    v.actor = getString(o, 'vod_actor');
    v.des = getString(o, 'vod_content');
    v.tid = getString(o, 'type_id');
    v.last = getString(o, 'vod_time');
    v.dt = getString(o, 'vod_play_from');
    v.sourceKey = getString(o, 'sourceKey');
    v.tag = getString(o, 'vod_tag');
    v.size = getInt(o, 'vod_size', 0);
    return v;
  }

  // 扩展名分类表（对齐 iOS）
  private static readonly mediaExtensions: string[] = ['.mp4', '.mkv', '.ts', '.flv', '.avi', '.mov', '.webm',
    '.wmv', '.rmvb', '.rm', '.mpg', '.mpeg', '.m3u8', '.3gp', '.asf'];
  static readonly audioExtensions: string[] = ['.mp3', '.m4a', '.aac', '.flac', '.wav', '.ogg', '.opus', '.ape',
    '.aiff', '.amr', '.mid', '.midi', '.wma', '.mka'];
  static readonly ebookExtensions: string[] = ['.txt', '.epub', '.mobi', '.azw3', '.azw', '.pdf'];
  static readonly imageExtensions: string[] = ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.heic', '.heif',
    '.bmp', '.tif', '.tiff', '.svg', '.ico'];
  static readonly archiveExtensions: string[] = ['.zip', '.rar', '.7z', '.tar', '.gz', '.gzip', '.bz2', '.xz',
    '.zst', '.tgz'];
  static readonly codeExtensions: string[] = [
    '.html', '.htm', '.xhtml', '.css', '.js', '.mjs', '.cjs', '.ts', '.jsx', '.tsx',
    '.json', '.xml', '.svg', '.yml', '.yaml', '.plist',
    '.swift', '.m', '.mm', '.c', '.h', '.cpp', '.cc', '.cxx', '.hpp', '.hxx',
    '.java', '.kt', '.kts', '.py', '.rb', '.go', '.rs', '.sh', '.bash', '.zsh',
    '.php', '.pl', '.lua', '.r', '.dart', '.scala', '.groovy', '.gradle',
    '.sql', '.properties', '.ini', '.cfg', '.conf', '.url', '.md', '.markdown',
    '.log', '.csv', '.gitignore', '.dockerfile', '.makefile',
    '.nfo'];
  static readonly codeFileNames: string[] = [
    'dockerfile', 'makefile', 'cmakelists.txt', 'podfile', 'cartfile', 'gemfile',
    '.gitignore', '.gitconfig', '.bashrc', '.zshrc', '.profile', '.bash_profile',
    '.vimrc', '.editorconfig'];
  static readonly officeExtensions: string[] = ['.pages', '.numbers', '.key', '.docx', '.pptx', '.xlsx', '.rtf'];

  private static hasSuffixIn(lower: string, exts: string[]): boolean {
    for (const e of exts) {
      if (lower.endsWith(e)) {
        return true;
      }
    }
    return false;
  }

  /** 目录型条目（网盘/Alist）：folder/cover/file。空 tag 是普通视频条目。 */
  get isDirectoryItem(): boolean {
    return this.tag === 'folder' || this.tag === 'cover' || this.tag === 'file';
  }

  /** 文件条目是否媒体文件（文件夹恒为 false）。 */
  get isMediaFile(): boolean {
    if (this.tag === 'folder' || this.tag === 'cover') {
      return false;
    }
    return this.fileCategory === FileCategory.Video;
  }

  /** 文件类型分类：决定图标与点按去向。按扩展名判定，不特判源。 */
  get fileCategory(): FileCategory {
    if (this.tag === 'folder' || this.tag === 'cover') {
      return FileCategory.Folder;
    }
    const lower = this.name.toLowerCase();
    if (MovieVideo.hasSuffixIn(lower, MovieVideo.mediaExtensions)) {
      return FileCategory.Video;
    }
    if (MovieVideo.hasSuffixIn(lower, MovieVideo.audioExtensions)) {
      return FileCategory.Audio;
    }
    if (MovieVideo.hasSuffixIn(lower, MovieVideo.ebookExtensions)) {
      return FileCategory.Ebook;
    }
    if (MovieVideo.hasSuffixIn(lower, MovieVideo.imageExtensions)) {
      return FileCategory.Image;
    }
    if (MovieVideo.hasSuffixIn(lower, MovieVideo.archiveExtensions)) {
      return FileCategory.Archive;
    }
    if (this.isOfficeFile) {
      return FileCategory.Office;
    }
    if (this.isCodeFile) {
      return FileCategory.Code;
    }
    return FileCategory.Other;
  }

  /** 是否可当源代码/文本预览。 */
  get isCodeFile(): boolean {
    const lower = this.name.toLowerCase();
    if (MovieVideo.hasSuffixIn(lower, MovieVideo.codeExtensions)) {
      return true;
    }
    return MovieVideo.codeFileNames.includes(lower);
  }

  /** 办公文档（pages/numbers/key/docx/pptx/xlsx/rtf）。 */
  get isOfficeFile(): boolean {
    const lower = this.name.toLowerCase();
    return MovieVideo.hasSuffixIn(lower, MovieVideo.officeExtensions);
  }

  /** 阅读器能否直接解析：txt / epub / pdf。 */
  get isReadableEbook(): boolean {
    const lower = this.name.toLowerCase();
    return lower.endsWith('.txt') || lower.endsWith('.epub') || lower.endsWith('.pdf');
  }
}

/** 对齐 Swift Movie 容器；实际由 SourceService 手动读取 list/pagecount，此处保留供 UI 分页字段。 */
export class Movie {
  videoList: MovieVideo[] = [];
  pagecount: number = 0;
  page: number = 0;
  total: number = 0;
  limit: number = 0;
}

// MARK: - VodInfo

export class Episode {
  name: string;
  url: string;

  constructor(name: string, url: string) {
    this.name = name;
    this.url = url;
  }
}

export class VodInfo {
  id: string = '';
  name: string = '';
  pic: string = '';
  note: string = '';
  year: string = '';
  area: string = '';
  typeName: string = '';
  director: string = '';
  actor: string = '';
  des: string = '';
  sourceKey: string = '';
  /** detailContent 顶层 msg：非空且≠"数据列表"时按功能卡处理（弹 msg + 退出详情）。 */
  msg: string = '';
  /** 详情接口可选附带的弹幕 URL（vod_danmaku / danmaku / danmuku）。 */
  danmakuUrl: string = '';
  playFlags: string[] = [];
  playUrlMap: Map<string, Episode[]> = new Map<string, Episode[]>();
  playFlag: string = '';
  playIndex: number = 0;

  constructor(id: string = '') {
    this.id = id;
  }

  get currentEpisodes(): Episode[] {
    const eps = this.playUrlMap.get(this.playFlag);
    return eps !== undefined ? eps : [];
  }

  get currentEpisode(): Episode | undefined {
    const eps = this.currentEpisodes;
    if (this.playIndex >= 0 && this.playIndex < eps.length) {
      return eps[this.playIndex];
    }
    return undefined;
  }

  static from(video: MovieVideo, playFrom: string, playUrl: string): VodInfo {
    const info = new VodInfo(video.id);
    info.name = video.name;
    info.pic = video.pic;
    info.note = video.note;
    info.year = video.year;
    info.area = video.area;
    info.typeName = video.type;
    info.director = video.director;
    info.actor = video.actor;
    info.des = video.des.replace(/<[^>]+>/g, '');
    info.sourceKey = video.sourceKey;

    const flags: string[] = playFrom.split('$$$').filter((s: string) => s.length > 0);
    const urls: string[] = playUrl.split('$$$');
    info.playFlags = flags;
    for (let i = 0; i < flags.length; i++) {
      if (i >= urls.length) {
        continue;
      }
      const eps: Episode[] = [];
      for (const item of urls[i].split('#')) {
        const parts: string[] = item.split('$');
        if (parts.length >= 2) {
          eps.push(new Episode(parts[0], parts[1]));
        }
      }
      info.playUrlMap.set(flags[i], eps);
    }
    // 默认选"集数 URL 全是直链媒体"的分组；无直链分组则退回第一个。
    let chosen: string = '';
    for (const flag of flags) {
      const eps = info.playUrlMap.get(flag);
      const list = eps !== undefined ? eps : [];
      if (list.length > 0 && list.every((e: Episode) => VodInfo.isDirectMediaURL(e.url))) {
        chosen = flag;
        break;
      }
    }
    if (chosen === '' && flags.length > 0) {
      chosen = flags[0];
    }
    info.playFlag = chosen;
    return info;
  }

  /** 判断播放 URL 是否直接指向可播放媒体文件（带媒体扩展名）。 */
  static isDirectMediaURL(urlString: string): boolean {
    const stripped: string = urlString.split('?')[0].split('#')[0];
    const ext: string = VodInfo.pathExtension(stripped).toLowerCase();
    const mediaExts: string[] = ['m3u8', 'm3u', 'm4s', 'mp4', 'flv', 'ts',
      'mkv', 'mov', 'avi', 'webm', 'mp3', 'm4a',
      'aac', 'wav', 'flac', 'ogg', 'rmvb', 'mpeg'];
    return mediaExts.includes(ext);
  }

  /** 取最后一个路径分量的扩展名（对齐 NSString.pathExtension；隐藏文件/无点返回 ""）。 */
  private static pathExtension(path: string): string {
    const lastSlash: number = path.lastIndexOf('/');
    const comp: string = lastSlash >= 0 ? path.substring(lastSlash + 1) : path;
    const lastDot: number = comp.lastIndexOf('.');
    if (lastDot <= 0) {
      return '';
    }
    return comp.substring(lastDot + 1);
  }
}

// MARK: - MovieSort（filters 由 SourceService.parseSortJSON 手动解析，此处纯数据类）

export class FilterValue {
  n: string = '';
  v: string = '';

  constructor(n: string = '', v: string = '') {
    this.n = n;
    this.v = v;
  }
}

export class SortFilter {
  key: string = '';
  name: string = '';
  values: FilterValue[] = [];

  constructor(key: string = '', name: string = '', values: FilterValue[] = []) {
    this.key = key;
    this.name = name;
    this.values = values;
  }
}

export class SortData {
  id: string;
  name: string = '';
  flag: string = '';
  filters: SortFilter[] = [];

  constructor(id: string, name: string = '', flag: string = '') {
    this.id = id;
    this.name = name;
    this.flag = flag;
  }

  static home(): SortData {
    return new SortData('home', '推荐', '1');
  }
}

export class MovieSort {
  sortList: SortData[] = [];
}

// MARK: - SourceBean

export class SourceBean {
  key: string = '';
  name: string = '';
  api: string = '';
  searchable: number = 1;
  filterable: number = 1;
  quickSearch: number = 0;
  playerType: number = 0;
  type: number = 1;
  ext: string | undefined = undefined;
  jar: string | undefined = undefined;

  constructor(key: string = '', name: string = '', api: string = '',
    searchable: number = 1, filterable: number = 1, quickSearch: number = 0,
    playerType: number = 0, type: number = 1,
    ext: string | undefined = undefined, jar: string | undefined = undefined) {
    this.key = key;
    this.name = name;
    this.api = api;
    this.searchable = searchable;
    this.filterable = filterable;
    this.quickSearch = quickSearch;
    this.playerType = playerType;
    this.type = type;
    this.ext = ext;
    this.jar = jar;
  }

  get isSearchable(): boolean {
    return this.searchable === 1;
  }

  get isFilterable(): boolean {
    return this.filterable === 1;
  }

  get isSupported(): boolean {
    return this.type === 0 || this.type === 1 || this.type === 3 || this.type === 4;
  }

  get typeDesc(): string {
    switch (this.type) {
      case 0: return 'XML';
      case 1: return 'JSON';
      case 3: return 'JAR';
      case 4: return 'Remote';
      default: return '未知';
    }
  }

  get isHttpApi(): boolean {
    return this.api.startsWith('http://') || this.api.startsWith('https://');
  }
}

// MARK: - Live Models

export class LiveChannelItem {
  channelName: string = '';
  channelIndex: number = 0;
  channelUrls: string[] = [];
  /** 与 channelUrls 按索引对齐的运行时元数据。 */
  lineUserAgents: string[] = [];
  lineEpgUrls: string[] = [];
  lineSourceNames: string[] = [];
  linePlayerTypes: number[] = [];
  sourceIndex: number = 0;
  logo: string = '';

  get sourceNum(): number {
    return this.channelUrls.length;
  }

  get currentUrl(): string | undefined {
    if (this.sourceIndex >= 0 && this.sourceIndex < this.channelUrls.length) {
      return this.channelUrls[this.sourceIndex];
    }
    return this.channelUrls.length > 0 ? this.channelUrls[0] : undefined;
  }

  get currentUserAgent(): string {
    return this.alignedString(this.lineUserAgents);
  }

  get currentEpgUrl(): string {
    return this.alignedString(this.lineEpgUrls);
  }

  get currentSourceName(): string {
    return this.alignedString(this.lineSourceNames);
  }

  get currentPlayerType(): number {
    const index: number = this.safeSourceIndex();
    return index < this.linePlayerTypes.length ? this.linePlayerTypes[index] : 0;
  }

  playbackHeaders(): Record<string, string> {
    const headers: Record<string, string> = {};
    const ua: string = this.currentUserAgent.trim();
    if (ua.length > 0) {
      headers['User-Agent'] = ua;
    }
    return headers;
  }

  private safeSourceIndex(): number {
    return this.sourceIndex >= 0 && this.sourceIndex < this.channelUrls.length ? this.sourceIndex : 0;
  }

  private alignedString(values: string[]): string {
    const index: number = this.safeSourceIndex();
    return index < values.length ? values[index] : '';
  }

  nextSource(): void {
    if (this.channelUrls.length === 0) {
      return;
    }
    this.sourceIndex = (this.sourceIndex + 1) % this.channelUrls.length;
  }
}

export class LiveChannelGroup {
  groupName: string = '';
  groupIndex: number = 0;
  channels: LiveChannelItem[] = [];
  isPassword: boolean = false;
}

export class EpgInfo {
  title: string = '';
  startTime: string = '';
  endTime: string = '';
}

// MARK: - Player Config（枚举原始值与 iOS 一致；ArkTS 枚举无方法，用独立函数）

export enum PlayerEngine { System = 0, FFmpeg = 10, VLC = 10, IJK = 20 }

export function playerEngineTitle(e: PlayerEngine): string {
  switch (e) {
    case PlayerEngine.System: return '系统播放器';
    case PlayerEngine.FFmpeg: return 'FFmpeg播放器';
    case PlayerEngine.IJK: return 'FFmpeg播放器';
    default: return '系统播放器';
  }
}

export function playerEngineFromRaw(raw: number, def: PlayerEngine = PlayerEngine.System): PlayerEngine {
  if (raw === 0) {
    return PlayerEngine.System;
  }
  if (raw === 10 || raw === 20) {
    return PlayerEngine.FFmpeg;
  }
  return def;
}

export const PLAYER_ENGINE_AVAILABLE: PlayerEngine[] = [PlayerEngine.System, PlayerEngine.FFmpeg];

export enum VideoDecodeMode { Auto = 0, Hardware = 1, Software = 2 }

export function videoDecodeModeTitle(m: VideoDecodeMode): string {
  switch (m) {
    case VideoDecodeMode.Auto: return '自动';
    case VideoDecodeMode.Hardware: return '硬解码';
    case VideoDecodeMode.Software: return '软解码';
    default: return '自动';
  }
}

export const VIDEO_DECODE_MODE_AVAILABLE: VideoDecodeMode[] =
  [VideoDecodeMode.Auto, VideoDecodeMode.Hardware, VideoDecodeMode.Software];

export enum VLCBufferMode { LowLatency = 0, Balanced = 1, Smooth = 2 }

export function vlcBufferModeTitle(m: VLCBufferMode): string {
  switch (m) {
    case VLCBufferMode.LowLatency: return '低延迟';
    case VLCBufferMode.Balanced: return '均衡';
    case VLCBufferMode.Smooth: return '流畅优先';
    default: return '均衡';
  }
}

export const VLC_BUFFER_MODE_AVAILABLE: VLCBufferMode[] =
  [VLCBufferMode.LowLatency, VLCBufferMode.Balanced, VLCBufferMode.Smooth];

// MARK: - App Config Models（对应 Swift Codable；FlexibleInt?→getIntOpt，FlexibleStringOrDict?→getFlexibleString）

export class SiteConfig {
  key: string | undefined = undefined;
  name: string | undefined = undefined;
  api: string | undefined = undefined;
  searchable: number | undefined = undefined;
  filterable: number | undefined = undefined;
  quickSearch: number | undefined = undefined;
  playerType: number | undefined = undefined;
  type: number | undefined = undefined;
  ext: string | undefined = undefined;
  jar: string | undefined = undefined;
  playUrl: string | undefined = undefined;
  categories: string[] | undefined = undefined;
  changeable: number | undefined = undefined;

  static fromJson(o: JsonObject): SiteConfig {
    const s = new SiteConfig();
    s.key = getStringOpt(o, 'key');
    s.name = getStringOpt(o, 'name');
    s.api = getStringOpt(o, 'api');
    s.searchable = getIntOpt(o, 'searchable');
    s.filterable = getIntOpt(o, 'filterable');
    s.quickSearch = getIntOpt(o, 'quickSearch');
    s.playerType = getIntOpt(o, 'playerType');
    s.type = getIntOpt(o, 'type');
    s.ext = getFlexibleString(o, 'ext');
    s.jar = getStringOpt(o, 'jar');
    s.playUrl = getStringOpt(o, 'playUrl');
    s.categories = getStringArrayOpt(o, 'categories');
    s.changeable = getIntOpt(o, 'changeable');
    return s;
  }
}

export class ParseConfig {
  name: string | undefined = undefined;
  url: string | undefined = undefined;
  type: number | undefined = undefined;
  ext: string | undefined = undefined;

  static fromJson(o: JsonObject): ParseConfig {
    const p = new ParseConfig();
    p.name = getStringOpt(o, 'name');
    p.url = getStringOpt(o, 'url');
    p.type = getIntOpt(o, 'type');
    p.ext = getFlexibleString(o, 'ext');
    return p;
  }
}

export class LiveChannelConfig {
  name: string | undefined = undefined;
  urls: string[] | undefined = undefined;
  group: string | undefined = undefined;
  logo: string | undefined = undefined;

  static fromJson(o: JsonObject): LiveChannelConfig {
    const c = new LiveChannelConfig();
    c.name = getStringOpt(o, 'name');
    c.urls = getStringArrayOpt(o, 'urls');
    c.group = getStringOpt(o, 'group');
    c.logo = getStringOpt(o, 'logo');
    return c;
  }
}

export class LiveConfig {
  name: string | undefined = undefined;
  url: string | undefined = undefined;
  group: string | undefined = undefined;
  type: number | undefined = undefined;
  ua: string | undefined = undefined;
  epg: string | undefined = undefined;
  logo: string | undefined = undefined;
  playerType: number | undefined = undefined;
  channels: LiveChannelConfig[] | undefined = undefined;

  static fromJson(o: JsonObject): LiveConfig {
    const l = new LiveConfig();
    l.name = getStringOpt(o, 'name');
    l.url = getStringOpt(o, 'url');
    l.group = getStringOpt(o, 'group');
    l.type = getIntOpt(o, 'type');
    l.ua = getStringOpt(o, 'ua');
    l.epg = getStringOpt(o, 'epg');
    l.logo = getStringOpt(o, 'logo');
    l.playerType = getIntOpt(o, 'playerType');
    if (o['channels'] !== undefined) {
      const list: LiveChannelConfig[] = [];
      for (const it of getObjectArray(o, 'channels')) {
        list.push(LiveChannelConfig.fromJson(it));
      }
      l.channels = list;
    }
    return l;
  }
}

export class DoHConfig {
  name: string | undefined = undefined;
  url: string | undefined = undefined;

  static fromJson(o: JsonObject): DoHConfig {
    const d = new DoHConfig();
    d.name = getStringOpt(o, 'name');
    d.url = getStringOpt(o, 'url');
    return d;
  }
}

export class AppConfigData {
  spider: string | undefined = undefined;
  wallpaper: string | undefined = undefined;
  sites: SiteConfig[] | undefined = undefined;
  parses: ParseConfig[] | undefined = undefined;
  lives: LiveConfig[] | undefined = undefined;
  doh: DoHConfig[] | undefined = undefined;
  flags: string[] | undefined = undefined;
  ads: string[] | undefined = undefined;

  get hasUsableContent(): boolean {
    const s = this.sites;
    const l = this.lives;
    const p = this.parses;
    return (s !== undefined && s.length > 0) ||
      (l !== undefined && l.length > 0) ||
      (p !== undefined && p.length > 0);
  }

  static fromJson(o: JsonObject): AppConfigData {
    const c = new AppConfigData();
    c.spider = getStringOpt(o, 'spider');
    c.wallpaper = getStringOpt(o, 'wallpaper');
    if (o['sites'] !== undefined) {
      const arr: SiteConfig[] = [];
      for (const it of getObjectArray(o, 'sites')) {
        arr.push(SiteConfig.fromJson(it));
      }
      c.sites = arr;
    }
    if (o['parses'] !== undefined) {
      const arr: ParseConfig[] = [];
      for (const it of getObjectArray(o, 'parses')) {
        arr.push(ParseConfig.fromJson(it));
      }
      c.parses = arr;
    }
    if (o['lives'] !== undefined) {
      const arr: LiveConfig[] = [];
      for (const it of getObjectArray(o, 'lives')) {
        arr.push(LiveConfig.fromJson(it));
      }
      c.lives = arr;
    }
    if (o['doh'] !== undefined) {
      const arr: DoHConfig[] = [];
      for (const it of getObjectArray(o, 'doh')) {
        arr.push(DoHConfig.fromJson(it));
      }
      c.doh = arr;
    }
    c.flags = getStringArrayOpt(o, 'flags');
    c.ads = getStringArrayOpt(o, 'ads');
    return c;
  }
}

// MARK: - Multi-Repo

export class MultiRepoConfigEntry {
  name: string | undefined = undefined;
  url: string | undefined = undefined;

  static fromJson(o: JsonObject): MultiRepoConfigEntry {
    const e = new MultiRepoConfigEntry();
    e.name = getStringOpt(o, 'name');
    e.url = getStringOpt(o, 'url');
    return e;
  }
}

export class MultiRepoConfigData {
  urls: MultiRepoConfigEntry[] | undefined = undefined;

  get candidateUrls(): string[] {
    const out: string[] = [];
    const list = this.urls !== undefined ? this.urls : [];
    for (const e of list) {
      const u = e.url;
      if (u !== undefined) {
        const t = u.trim();
        if (t.length > 0) {
          out.push(t);
        }
      }
    }
    return out;
  }

  static fromJson(o: JsonObject): MultiRepoConfigData {
    const c = new MultiRepoConfigData();
    if (o['urls'] !== undefined) {
      const arr: MultiRepoConfigEntry[] = [];
      for (const it of getObjectArray(o, 'urls')) {
        arr.push(MultiRepoConfigEntry.fromJson(it));
      }
      c.urls = arr;
    }
    return c;
  }
}

/** 多仓线路条目：name 是弹窗显示名，url 是切过去要加载的配置地址。 */
export class MultiRepoEntry {
  name: string = '';
  url: string = '';

  constructor(name: string = '', url: string = '') {
    this.name = name;
    this.url = url;
  }
}

export class ParseBean {
  name: string = '';
  url: string = '';
  type: number = 0;

  constructor(name: string = '', url: string = '', type: number = 0) {
    this.name = name;
    this.url = url;
    this.type = type;
  }
}
