import { MovieVideo, SourceBean } from '../services/Models';
import { SourceService } from '../services/SourceService';
import { describeError, HttpOptions, NetworkManager } from '../services/Http';
import { HighlightToken, SourceHighlighter } from '../services/SourceHighlighter';
import { DownloadRouteParam } from '../common/RouteParams';
import { RouteName, RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { LoadingOverlay } from '../components/LoadingOverlay';
import { EmptyState } from '../components/EmptyState';

/**
 * 文本 / 源码阅读器正文，对齐 iOS `EbookReaderViewController`
 * （`TVBox/ViewControllers/FileViewerControllers.swift:811-1026` 里的纯文本与源码两条分支）。
 *
 * 本轮（H2-11a）只覆盖 iOS 分派链里的两条：`.txt` 纯文本、以及 `isCodeFile` 源码高亮。
 * PDF / EPUB / Office 在 iOS 走 PDFKit / DTCoreText / 自研 ooxml，鸿蒙侧要另配方案，属 H2-11b；
 * 这里**不做静默降级**，直接给出「改为下载」的去处，避免又出现一条点进去啥也没有的死路。
 *
 * 主题按 iOS 阅读器一致：白底黑字，头部返回键与标题也是黑色。
 * 编码不用自己写：`NetworkManager.getString` 内部已按「声明 charset → utf-8 → gbk → 宽松 utf-8」
 * 严格回退（`Http.ets:369 decodeBody`），正好覆盖 iOS 那份 CFStringEncoding GB18030 兜底。
 */

/** iOS 默认 17 号，±2 一档，夹在 12..28（`applyFontSize` :933-935）。 */
const DEFAULT_FONT_SIZE: number = 17;
const MIN_FONT_SIZE: number = 12;
const MAX_FONT_SIZE: number = 28;
const FONT_STEP: number = 2;
/** 阅读器白底主题：iOS 的 textView 就是白底黑字，高亮配色也是为白底选的。 */
const PAPER_BG: string = '#FFFFFF';
const INK: string = '#000000';

@Component
export struct TextViewerBody {
  @Prop source: SourceBean = new SourceBean();
  @Prop video: MovieVideo = new MovieVideo();

  @State private text: string = '';
  @State private tokens: HighlightToken[] = [];
  @State private fontSize: number = DEFAULT_FONT_SIZE;
  @State private loading: boolean = false;
  @State private errorMessage: string = '';
  /** iOS 的 isReadableEbook 之外，以及在 .epub/.pdf 上，本轮都落到「不支持」提示。 */
  @State private unsupported: boolean = false;

  private onStage: boolean = false;
  private loadEpoch: number = 0;

  aboutToAppear(): void {
    this.onStage = true;
    this.beginLoad();
  }

  aboutToDisappear(): void {
    this.onStage = false;
    this.loadEpoch = this.loadEpoch + 1;
  }

  /** 扩展名（含点，小写）：`.epub`、`.tar.gz` 之类只取最后一个点后的段，与 iOS 的 pathExtension 一致。 */
  private fileExtension(): string {
    const name: string = this.video.name;
    const dot: number = name.lastIndexOf('.');
    if (dot < 0 || dot === name.length - 1) {
      return '';
    }
    return name.substring(dot + 1).toLowerCase();
  }

  /**
   * 本轮不做、但 iOS 能读的格式。`.epub`/`.pdf` 在 iOS 走 EPUB 解析与 PDFKit；
   * Office（docx/pptx/xlsx/pages…）走自研 ooxml 文本抽取 —— 都要在 H2-11b 补。
   */
  private isDeferredFormat(): boolean {
    const ext: string = this.fileExtension();
    return ext === 'epub' || ext === 'pdf' || this.video.isOfficeFile;
  }

  private beginLoad(): void {
    if (this.isDeferredFormat()) {
      this.unsupported = true;
      return;
    }
    const epoch: number = this.loadEpoch + 1;
    this.loadEpoch = epoch;
    this.loading = true;
    this.errorMessage = '';
    this.fetchText(epoch);
  }

  private async fetchText(epoch: number): Promise<void> {
    try {
      const resolved = await SourceService.resolveFileURL(this.source, this.video);
      const options: HttpOptions = { headers: resolved.headers };
      const content: string = await NetworkManager.getString(resolved.url, options);
      if (!this.onStage || epoch !== this.loadEpoch) {
        return;
      }
      this.text = content;
      this.applyHighlight();
      this.loading = false;
    } catch (error) {
      if (!this.onStage || epoch !== this.loadEpoch) {
        return;
      }
      this.loading = false;
      const message: string = describeError(error as Object);
      this.errorMessage = message.length > 0 ? `读取失败：${message}` : '读取失败';
    }
  }

  /**
   * 只有源码才上色（对齐 iOS：`video.isCodeFile` 才走 SourceHighlighter，普通 txt 是纯黑文本）。
   * `highlight` 返回 null 表示「不识别该语言 / 超长 / 片段过碎」，此时保持纯文本。
   */
  private applyHighlight(): void {
    if (!this.video.isCodeFile) {
      this.tokens = [];
      return;
    }
    const highlighted: HighlightToken[] | null = SourceHighlighter.highlight(this.text, this.fileExtension());
    this.tokens = highlighted === null ? [] : highlighted;
  }

  private changeFontSize(delta: number): void {
    const next: number = Math.min(MAX_FONT_SIZE, Math.max(MIN_FONT_SIZE, this.fontSize + delta));
    if (next === this.fontSize) {
      return;
    }
    this.fontSize = next;
  }

  private goDownload(): void {
    RouterModule.replace(RouteName.DOWNLOAD, new DownloadRouteParam(this.source, this.video));
  }

  @Builder
  private header() {
    Row({ space: 14 }) {
      Button('返回')
        .fontColor(INK)
        .backgroundColor('#E8E8ED')
        .onClick((): void => {
          RouterModule.pop();
        })
      Text(this.video.name)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(INK)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Button('A-')
        .fontColor(INK)
        .backgroundColor('#E8E8ED')
        .enabled(this.fontSize > MIN_FONT_SIZE)
        .onClick((): void => this.changeFontSize(-FONT_STEP))
      Button('A+')
        .fontColor(INK)
        .backgroundColor('#E8E8ED')
        .enabled(this.fontSize < MAX_FONT_SIZE)
        .onClick((): void => this.changeFontSize(FONT_STEP))
    }
    .width('100%')
    .height(AppTheme.HEADER_HEIGHT)
    .padding({ left: AppTheme.PAGE_PADDING, right: AppTheme.PAGE_PADDING })
    .backgroundColor(PAPER_BG)
  }

  /** 纯文本：等宽、可选中复制。 */
  @Builder
  private plainText() {
    Text(this.text)
      .fontSize(this.fontSize)
      .fontColor(INK)
      .textAlign(TextAlign.Start)
      .width('100%')
      .copyOption(CopyOptions.LocalDevice)
  }

  /**
   * 高亮文本：`Text` 内嵌 `Span`，逐段上色。
   * ArkTS 里 `ForEach` 放在 `Text` 内是首次使用（全工程无先例）；若上机后发现渲染异常，
   * 退回 `plainText()` 即可 —— 高亮只是增强，不影响能否阅读。
   */
  @Builder
  private highlightedText() {
    Text() {
      ForEach(this.tokens, (token: HighlightToken) => {
        Span(token.text)
          .fontColor(SourceHighlighter.colorOf(token.kind))
      }, (token: HighlightToken, index: number): string => `${index}::${token.kind}`)
    }
    .fontSize(this.fontSize)
    .fontFamily('monospace')
    .textAlign(TextAlign.Start)
    .width('100%')
    .copyOption(CopyOptions.LocalDevice)
  }

  build() {
    Column() {
      this.header()

      Stack() {
        Column() {
          if (this.unsupported) {
            EmptyState({
              title: '本轮暂不支持该格式',
              detail: 'PDF / EPUB / Office 阅读器排在 H2-11b，可先下载到本地再打开',
              showAction: true,
              actionText: '改为下载',
              onAction: (): void => this.goDownload()
            })
            .layoutWeight(1)
          } else if (this.errorMessage.length > 0) {
            EmptyState({
              title: '打开失败',
              detail: this.errorMessage,
              showAction: true,
              actionText: '重试',
              onAction: (): void => this.beginLoad()
            })
            .layoutWeight(1)
          } else if (this.text.length > 0) {
            Scroll() {
              Column() {
                if (this.tokens.length > 0) {
                  this.highlightedText()
                } else {
                  this.plainText()
                }
              }
              .width('100%')
              .padding({ top: 12, left: 16, right: 16, bottom: 24 })
            }
            .scrollBar(BarState.Auto)
            .width('100%')
            .layoutWeight(1)
            .align(Alignment.TopStart)
          }
        }
        .width('100%')
        .height('100%')

        if (this.loading) {
          LoadingOverlay({ message: '正在读取…' })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(PAPER_BG)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER_BG)
  }
}
