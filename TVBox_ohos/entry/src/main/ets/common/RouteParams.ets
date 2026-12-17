import { Episode, MovieVideo, SortData, SourceBean } from '../services/Models';
import { PlayQualityOption } from '../services/SourceService';

/** 搜索页参数；keyword 为空时只打开搜索界面。 */
export class SearchRouteParam {
  keyword: string;

  constructor(keyword: string = '') {
    this.keyword = keyword;
  }

  static from(param: Object): SearchRouteParam {
    return param instanceof SearchRouteParam ? param as SearchRouteParam : new SearchRouteParam();
  }
}

/** 普通影视详情页参数。 */
export class DetailRouteParam {
  video: MovieVideo;

  constructor(video: MovieVideo) {
    this.video = video;
  }

  static from(param: Object): DetailRouteParam | null {
    return param instanceof DetailRouteParam ? param as DetailRouteParam : null;
  }
}

/** 点播播放器参数；支持详情页无缝携带已解析流、进度、多画质、弹幕与完整剧集列表进入全屏。 */
export class PlayerRouteParam {
  video: MovieVideo;
  flag: string;
  episode: Episode;
  episodeIndex: number;
  episodes: Episode[];
  preResolvedUrl: string;
  preResolvedHeaders: Record<string, string>;
  qualities: PlayQualityOption[];
  danmakuUrl: string;
  resumeMs: number;

  constructor(video: MovieVideo, flag: string, episode: Episode, episodeIndex: number,
    episodes: Episode[] = [], preResolvedUrl: string = '', preResolvedHeaders: Record<string, string> = {},
    qualities: PlayQualityOption[] = [], danmakuUrl: string = '', resumeMs: number = 0) {
    this.video = video;
    this.flag = flag;
    this.episode = episode;
    this.episodeIndex = episodeIndex;
    this.episodes = episodes;
    this.preResolvedUrl = preResolvedUrl;
    this.preResolvedHeaders = preResolvedHeaders;
    this.qualities = qualities;
    this.danmakuUrl = danmakuUrl;
    this.resumeMs = resumeMs;
  }

  static from(param: Object): PlayerRouteParam | null {
    return param instanceof PlayerRouteParam ? param as PlayerRouteParam : null;
  }
}

/** 分类与目录浏览共用参数。 */
export class CategoryRouteParam {
  source: SourceBean;
  sort: SortData;
  title: string;

  constructor(source: SourceBean, sort: SortData, title: string = '') {
    this.source = source;
    this.sort = sort;
    this.title = title.length > 0 ? title : sort.name;
  }

  static from(param: Object): CategoryRouteParam | null {
    if (param instanceof CategoryRouteParam) {
      return param as CategoryRouteParam;
    }
    return null;
  }
}

/**
 * 文件查看器参数。必须带 source：文件真实地址要靠 `SourceService.resolveFileURL(source, video)` 现取
 * （对齐 iOS 的 openFile(_:) —— 查看器只收 source + video，地址在页面内解析）。
 * playlist/index 供图片浏览器与音频播放器左右翻页，对齐 iOS 传入同类文件列表 + 当前下标。
 */
export class ViewerRouteParam {
  source: SourceBean;
  video: MovieVideo;
  playlist: MovieVideo[];
  index: number;

  constructor(source: SourceBean, video: MovieVideo, playlist: MovieVideo[] = [], index: number = 0) {
    this.source = source;
    this.video = video;
    this.playlist = playlist.length > 0 ? playlist : [video];
    this.index = Math.max(0, Math.min(index, this.playlist.length - 1));
  }

  static from(param: Object): ViewerRouteParam | null {
    return param instanceof ViewerRouteParam ? param as ViewerRouteParam : null;
  }
}

/** 下载页参数。下载地址同样在页面内解析，错在下载时才提示。 */
export class DownloadRouteParam {
  source: SourceBean;
  video: MovieVideo;

  constructor(source: SourceBean, video: MovieVideo) {
    this.source = source;
    this.video = video;
  }

  static from(param: Object): DownloadRouteParam | null {
    return param instanceof DownloadRouteParam ? param as DownloadRouteParam : null;
  }
}
