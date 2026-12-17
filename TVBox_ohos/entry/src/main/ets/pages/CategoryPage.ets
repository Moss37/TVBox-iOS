import { FileCategory, MovieVideo, SortData, SourceBean } from '../services/Models';
import { CategoryResult, SourceService } from '../services/SourceService';
import { DownloadManager } from '../services/Downloads';
import { ExtractOutcome, FileActions } from '../services/FileActions';
import { AppTheme } from '../common/Theme';
import {
  CategoryRouteParam,
  DetailRouteParam,
  DownloadRouteParam,
  SearchRouteParam,
  ViewerRouteParam
} from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { EmptyState } from '../components/EmptyState';
import { LoadingOverlay } from '../components/LoadingOverlay';
import { PosterCard } from '../components/PosterCard';

@Component
struct CategoryPage {
  @Prop source: SourceBean = new SourceBean();
  @Prop sort: SortData = new SortData('');
  @Prop titleText: string = '';
  @State private items: MovieVideo[] = [];
  @State private currentPage: number = 0;
  @State private hasMore: boolean = true;
  @State private loading: boolean = false;
  @State private errorMessage: string = '';
  @State private failedPage: number = 0;
  /** 待确认下载的条目（压缩包 / 无法解析的电子书）；null 表示不显示确认弹层。 */
  @State private pendingDownload: MovieVideo | null = null;
  /** 已下载文件的操作菜单：条目 + 本地绝对路径；null 表示不显示菜单。 */
  @State private menuFile: MovieVideo | null = null;
  @State private menuPath: string = '';
  @State private extracting: boolean = false;
  private active: boolean = false;
  private loadEpoch: number = 0;

  aboutToAppear(): void {
    this.active = true;
    this.loadPage(1);
  }

  aboutToDisappear(): void {
    this.active = false;
    this.loadEpoch = this.loadEpoch + 1;
  }

  private loadPage(page: number): void {
    if (this.loading || (page > 1 && !this.hasMore)) {
      return;
    }
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.loading = true;
    this.errorMessage = '';
    this.failedPage = 0;
    SourceService.getCategoryList(this.source, this.sort, page).then(
      (result: CategoryResult): void => {
        if (!this.active || epoch !== this.loadEpoch) {
          return;
        }
        const merged: MovieVideo[] = page === 1 ? result.videos.slice() :
          this.mergeItems(this.items, result.videos);
        const added: number = merged.length - (page === 1 ? 0 : this.items.length);
        this.items = merged;
        this.currentPage = page;
        this.hasMore = result.pagecount > 0 ? page < result.pagecount :
          result.videos.length > 0 && added > 0;
        this.loading = false;
      }).catch((_err: Object): void => {
        if (!this.active || epoch !== this.loadEpoch) {
          return;
        }
        this.loading = false;
        this.failedPage = page;
        this.errorMessage = '分类加载失败，请检查网络或内容源后重试';
      });
  }

  private mergeItems(current: MovieVideo[], batch: MovieVideo[]): MovieVideo[] {
    const out: MovieVideo[] = current.slice();
    for (const video of batch) {
      const exists: boolean = out.some((item: MovieVideo): boolean =>
        item.sourceKey === video.sourceKey && item.id === video.id &&
          item.name === video.name && item.tag === video.tag);
      if (!exists) {
        out.push(video);
      }
    }
    return out;
  }

  private retryFailedPage(): void {
    const page: number = this.failedPage > 0 ? this.failedPage : 1;
    this.loadPage(page);
  }

  private isDirectoryMode(): boolean {
    return this.items.some((video: MovieVideo): boolean => video.isDirectoryItem);
  }

  /**
   * 目录条目点按，对齐 iOS `CategoryListViewController.didSelectRowAt`
   * （`TVBoxShared/ViewControllers/CategoryListViewController.swift:146-167`）。
   * 关键是**顺序**：文件夹 → 空 id/msearch → 已下载 → 按类型分派，
   * 已下载的文件不直接进查看器/下载页，而是先弹操作菜单。
   */
  private openItem(video: MovieVideo): void {
    // 非目录模式（普通分类的海报网格）点按恒进详情页：iOS 那边是另一个控制器，不参与查看器分派。
    // 少了这道闸，名字里没有可识别扩展名的普通影视条目会被 `other` 分支当成文件弹下载确认。
    if (!this.isDirectoryMode()) {
      RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video));
      return;
    }
    const id: string = video.id.trim();
    if (video.tag === 'folder' || video.tag === 'cover') {
      RouterModule.push(RouteName.CATEGORY, new CategoryRouteParam(
        this.source, new SortData(id, video.name, '1'), video.name));
      return;
    }
    if (id.length === 0 || id.toLowerCase().startsWith('msearch:')) {
      RouterModule.push(RouteName.SEARCH, new SearchRouteParam(video.name));
      return;
    }
    const downloaded: string = DownloadManager.existingDownload(video.name);
    if (downloaded.length > 0) {
      this.menuFile = video;
      this.menuPath = downloaded;
      return;
    }
    this.openFile(video);
  }

  /**
   * 按 `fileCategory` 分派，逐分支对齐 iOS `openFile(_:)`（同文件 :169-198）：
   * 音频/图片带上「同类文件列表 + 当前下标」进去左右翻页；压缩包与无法解析的电子书走下载确认。
   */
  private openFile(video: MovieVideo): void {
    switch (video.fileCategory) {
      case FileCategory.Video:
        RouterModule.push(RouteName.DETAIL, new DetailRouteParam(video));
        return;
      case FileCategory.Audio:
        RouterModule.push(RouteName.VIEWER, this.viewerParam(video, FileCategory.Audio));
        return;
      case FileCategory.Image:
        RouterModule.push(RouteName.VIEWER, this.viewerParam(video, FileCategory.Image));
        return;
      case FileCategory.Ebook:
        // iOS：能直接解析（txt/epub/pdf）才进阅读器，mobi/azw3/azw 等转下载。
        // 鸿蒙侧 epub/pdf 属 H2-11b，进阅读器后由正文页给「改为下载」的出口。
        if (video.isReadableEbook) {
          RouterModule.push(RouteName.VIEWER, this.viewerParam(video, FileCategory.Ebook));
        } else {
          this.pendingDownload = video;
        }
        return;
      case FileCategory.Code:
      case FileCategory.Office:
        RouterModule.push(RouteName.VIEWER, this.viewerParam(video, video.fileCategory));
        return;
      default:
        this.pendingDownload = video;
        return;
    }
  }

  /** `playlist` = 同类文件（对齐 iOS 的 `items.filter { $0.fileCategory == … }`），下标按 id 定位。 */
  private viewerParam(video: MovieVideo, category: FileCategory): ViewerRouteParam {
    const same: MovieVideo[] = this.items.filter((item: MovieVideo): boolean =>
      item.fileCategory === category);
    const playlist: MovieVideo[] = same.length > 0 ? same : [video];
    let index: number = playlist.findIndex((item: MovieVideo): boolean => item.id === video.id);
    if (index < 0) {
      index = 0;
    }
    return new ViewerRouteParam(this.source, video, playlist, index);
  }

  private confirmDownload(): void {
    const video: MovieVideo | null = this.pendingDownload;
    this.pendingDownload = null;
    if (video === null) {
      return;
    }
    RouterModule.push(RouteName.DOWNLOAD, new DownloadRouteParam(this.source, video));
  }

  /** iOS 的 `previewable` 判定：这些类型在已下载菜单里给「打开」。 */
  private isPreviewable(video: MovieVideo): boolean {
    switch (video.fileCategory) {
      case FileCategory.Video:
      case FileCategory.Audio:
      case FileCategory.Image:
      case FileCategory.Code:
      case FileCategory.Office:
        return true;
      case FileCategory.Ebook:
        return video.isReadableEbook;
      default:
        return false;
    }
  }

  private menuOpen(): void {
    const video: MovieVideo | null = this.menuFile;
    this.closeMenu();
    if (video !== null) {
      this.openFile(video);
    }
  }

  private menuExtract(): void {
    const path: string = this.menuPath;
    this.closeMenu();
    this.extracting = true;
    FileActions.extractLocalFile(path).then((outcome: ExtractOutcome): void => {
      if (!this.active) {
        return;
      }
      this.extracting = false;
      if (outcome.ok) {
        this.feedback(`已解压到「下载/${FileActions.baseName(this.itemNameOf(path))}/」`);
        return;
      }
      this.feedback(`解压失败：${outcome.detail}`);
    }).catch((error: Object): void => {
      if (!this.active) {
        return;
      }
      this.extracting = false;
      this.feedback(`解压失败：${FileActions.messageOf(error)}`);
    });
  }

  private itemNameOf(path: string): string {
    return path.substring(path.lastIndexOf('/') + 1);
  }

  private menuShare(): void {
    const path: string = this.menuPath;
    const video: MovieVideo | null = this.menuFile;
    this.closeMenu();
    FileActions.shareLocalFile(path, video === null ? 'TVBox' : video.name, (message: string): void => {
      if (this.active) {
        this.feedback(message);
      }
    });
  }

  private menuRedownload(): void {
    const video: MovieVideo | null = this.menuFile;
    this.closeMenu();
    if (video !== null) {
      RouterModule.push(RouteName.DOWNLOAD, new DownloadRouteParam(this.source, video));
    }
  }

  private closeMenu(): void {
    this.menuFile = null;
    this.menuPath = '';
  }

  private feedback(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2200 });
    } catch (_error) {
    }
  }

  private fileIcon(video: MovieVideo): string {
    switch (video.fileCategory) {
      case FileCategory.Folder: return '▰';
      case FileCategory.Video: return '▶';
      case FileCategory.Audio: return '♫';
      case FileCategory.Image: return '▧';
      case FileCategory.Ebook: return '▤';
      case FileCategory.Archive: return '▣';
      case FileCategory.Code: return '</>';
      case FileCategory.Office: return '▥';
      default: return '□';
    }
  }

  private fileColor(video: MovieVideo): string {
    switch (video.fileCategory) {
      case FileCategory.Folder: return '#F2B837';
      case FileCategory.Video: return AppTheme.WARM;
      case FileCategory.Audio: return '#FF5AA5';
      case FileCategory.Image: return AppTheme.ACCENT;
      case FileCategory.Ebook: return '#5B9DFF';
      case FileCategory.Archive: return '#B58962';
      default: return AppTheme.TEXT_MUTED;
    }
  }

  private metadata(video: MovieVideo): string {
    const date: string = video.last.split(' ')[0];
    const size: string = this.formatBytes(video.size);
    if (date.length > 0 && size.length > 0) {
      return `${date}  ${size}`;
    }
    return date.length > 0 ? date : size;
  }

  private formatBytes(bytes: number): string {
    if (bytes <= 0) {
      return '';
    }
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${(bytes / 1024).toFixed(1)} KB`;
    }
    if (bytes < 1024 * 1024 * 1024) {
      return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
    }
    return `${(bytes / 1024 / 1024 / 1024).toFixed(1)} GB`;
  }

  @Builder
  private directoryList() {
    List({ space: 2 }) {
      ForEach(this.items, (video: MovieVideo) => {
        ListItem() {
          Row({ space: 13 }) {
            Text(this.fileIcon(video))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.fileColor(video))
              .width(34)
              .textAlign(TextAlign.Center)
            Text(video.name)
              .fontSize(15)
              .fontColor(AppTheme.TEXT)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.metadata(video))
              .fontSize(12)
              .fontColor(AppTheme.TEXT_MUTED)
              .maxLines(1)
          }
          .width('100%')
          .height(58)
          .padding({ left: 12, right: 12 })
          .backgroundColor(AppTheme.SURFACE)
          .borderRadius(5)
          .focusable(true)
          .onClick((): void => this.openItem(video))
        }
      }, (video: MovieVideo): string =>
        `${video.id}::${video.name}::${video.tag}`)
      if (this.errorMessage.length > 0) {
        ListItem() {
          Row({ space: 12 }) {
            Text(this.errorMessage)
              .fontSize(12)
              .fontColor(AppTheme.DANGER)
              .layoutWeight(1)
            Button('重试')
              .fontColor(AppTheme.ACCENT_DARK)
              .backgroundColor(AppTheme.ACCENT)
              .onClick((): void => this.retryFailedPage())
          }
          .width('100%')
          .padding(12)
        }
      } else if (this.hasMore && this.items.length > 0) {
        ListItem() {
          Button(this.loading ? '加载中…' : '加载更多')
            .width('100%')
            .enabled(!this.loading)
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.loadPage(this.currentPage + 1))
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  private posterGrid() {
    Grid() {
      ForEach(this.items, (video: MovieVideo) => {
        GridItem() {
          PosterCard({
            imageUrl: video.pic,
            title: video.name,
            note: video.note,
            onActivate: (): void => this.openItem(video)
          })
        }
      }, (video: MovieVideo): string =>
        `${video.sourceKey}::${video.id}::${video.name}::${video.pic}`)
      if (this.errorMessage.length > 0) {
        GridItem() {
          Column({ space: 10 }) {
            Text(this.errorMessage)
              .fontSize(12)
              .fontColor(AppTheme.DANGER)
              .textAlign(TextAlign.Center)
              .maxLines(3)
            Button('重试')
              .fontColor(AppTheme.ACCENT_DARK)
              .backgroundColor(AppTheme.ACCENT)
              .onClick((): void => this.retryFailedPage())
          }
          .width('100%')
          .aspectRatio(0.62)
          .padding(12)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(AppTheme.SURFACE)
          .borderRadius(AppTheme.CARD_RADIUS)
        }
      } else if (this.hasMore && this.items.length > 0) {
        GridItem() {
          Button(this.loading ? '加载中…' : '加载更多')
            .width('100%')
            .aspectRatio(0.62)
            .enabled(!this.loading)
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.loadPage(this.currentPage + 1))
        }
      }
    }
    .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
    .columnsGap(14)
    .rowsGap(16)
    .width('100%')
    .layoutWeight(1)
  }

  /** 下载确认，对齐 iOS `presentDownloadConfirm`（`CategoryListViewController.swift:274-285`）。 */
  @Builder
  private downloadConfirmation() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        Text('下载文件')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
        Text(`「${this.pendingDownload === null ? '' : (this.pendingDownload as MovieVideo).name}」\n` +
          '该文件类型暂不支持在线预览，是否下载到本机？')
          .fontSize(13)
          .fontColor(AppTheme.TEXT_MUTED)
          .textAlign(TextAlign.Center)
        Row({ space: 10 }) {
          Button('取消')
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => {
              this.pendingDownload = null;
            })
          Button('下载')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.confirmDownload())
        }
      }
      .padding(24)
      .width(360)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
  }

  /**
   * 已下载文件的操作菜单，对齐 iOS `presentDownloadedFileMenu`（同文件 :201-230）：
   * 可预览才给「打开」；只有 .zip/.gz/.gzip 给「解压」；分享与重新下载恒有。
   */
  @Builder
  private downloadedFileMenu() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 10 }) {
        Text(this.menuFile === null ? '' : (this.menuFile as MovieVideo).name)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('该文件已下载到本机')
          .fontSize(12)
          .fontColor(AppTheme.TEXT_MUTED)

        if (this.menuFile !== null && this.isPreviewable(this.menuFile as MovieVideo)) {
          Button('打开')
            .width('100%')
            .fontColor(AppTheme.ACCENT_DARK)
            .backgroundColor(AppTheme.ACCENT)
            .onClick((): void => this.menuOpen())
        }
        if (this.menuFile !== null && FileActions.isExtractable((this.menuFile as MovieVideo).name)) {
          Button(this.extracting ? '解压中…' : '解压')
            .width('100%')
            .enabled(!this.extracting)
            .fontColor(AppTheme.TEXT)
            .backgroundColor(AppTheme.SURFACE_RAISED)
            .onClick((): void => this.menuExtract())
        }
        Button('分享')
          .width('100%')
          .fontColor(AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .onClick((): void => this.menuShare())
        Button('重新下载')
          .width('100%')
          .fontColor(AppTheme.TEXT)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .onClick((): void => this.menuRedownload())
        Button('取消')
          .width('100%')
          .fontColor(AppTheme.TEXT_MUTED)
          .backgroundColor(AppTheme.SURFACE_RAISED)
          .onClick((): void => this.closeMenu())
      }
      .padding(20)
      .width(340)
      .backgroundColor(AppTheme.SURFACE)
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.SCRIM)
  }

  build() {
    NavDestination() {
      Stack() {
        Column({ space: 14 }) {
          Row({ space: 14 }) {
            Button('返回')
              .fontColor(AppTheme.TEXT)
              .backgroundColor(AppTheme.SURFACE_RAISED)
              .onClick((): void => {
                RouterModule.pop();
              })
            Column({ space: 3 }) {
              Text(this.titleText.length > 0 ? this.titleText : this.sort.name)
                .fontSize(25)
                .fontWeight(FontWeight.Bold)
                .fontColor(AppTheme.TEXT)
                .maxLines(1)
              Text(this.source.name)
                .fontSize(12)
                .fontColor(AppTheme.TEXT_MUTED)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')

          if (this.errorMessage.length > 0 && this.items.length === 0) {
            EmptyState({
              title: '加载失败',
              detail: this.errorMessage,
              showAction: true,
              actionText: '重试',
              onAction: (): void => this.retryFailedPage()
            })
            .layoutWeight(1)
          } else if (this.items.length > 0) {
            if (this.isDirectoryMode()) {
              this.directoryList()
            } else {
              this.posterGrid()
            }
          } else if (!this.loading) {
            EmptyState({ title: '暂无数据', detail: '当前分类没有可显示的内容' })
              .layoutWeight(1)
          }
        }
        .width('100%')
        .height('100%')
        .padding(AppTheme.PAGE_PADDING)
        .backgroundColor(AppTheme.BG)

        if (this.loading && this.items.length === 0) {
          LoadingOverlay({ message: `正在加载 ${this.titleText.length > 0 ? this.titleText : this.sort.name}…` })
        }

        if (this.pendingDownload !== null) {
          this.downloadConfirmation()
        }

        if (this.menuFile !== null) {
          this.downloadedFileMenu()
        }

        if (this.extracting) {
          LoadingOverlay({ message: '正在解压…' })
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Component
struct CategoryPageHost {
  @Prop param: Object = new Object();

  build() {
    if (CategoryRouteParam.from(this.param) !== null) {
      CategoryPage({
        source: (CategoryRouteParam.from(this.param) as CategoryRouteParam).source,
        sort: (CategoryRouteParam.from(this.param) as CategoryRouteParam).sort,
        titleText: (CategoryRouteParam.from(this.param) as CategoryRouteParam).title
      })
    } else {
      NavDestination() {
        EmptyState({ title: '页面参数无效', detail: '无法打开该分类，请返回后重试' })
      }
      .hideTitleBar(true)
      .backgroundColor(AppTheme.BG)
    }
  }
}

@Builder
export function categoryPage(param: Object) {
  CategoryPageHost({ param: param })
}
