import { FileCategory } from '../services/Models';
import { ViewerRouteParam } from '../common/RouteParams';
import { AppTheme } from '../common/Theme';
import { EmptyState } from '../components/EmptyState';
import { AudioViewerBody } from './AudioViewerBody';
import { ImageViewerBody } from './ImageViewerBody';
import { TextViewerBody } from './TextViewerBody';

/**
 * 文件查看器路由（`viewer`）。对齐 iOS 的 `openFile(_:)` 分派
 * （`TVBoxShared/ViewControllers/CategoryListViewController.swift:169-198`）：
 * 同一个入口按 `fileCategory` 选查看器，参数是 `(source, video, playlist, index)`。
 *
 * iOS 是「push 不同类型的 ViewController」，这里落成一个 NavDestination 内换正文组件 ——
 * 路由名与参数契约因此保持稳定，`CategoryPage` 不必知道一共有几种查看器。
 *
 * `.epub/.pdf/.office` 也走文本正文，由 `TextViewerBody` 给出「本轮暂不支持 + 改为下载」，
 * 与 iOS 的「ebook 不可读 → 下载确认」是同一种体验：不静默失败、不留死路。
 */
@Component
struct FileViewerPage {
  @Prop param: Object = new Object();

  private route(): ViewerRouteParam | null {
    return ViewerRouteParam.from(this.param);
  }

  build() {
    NavDestination() {
      if (this.route() === null) {
        EmptyState({ title: '页面参数无效', detail: '无法打开该文件，请返回后重试' })
      } else if ((this.route() as ViewerRouteParam).video.fileCategory === FileCategory.Audio) {
        AudioViewerBody({
          source: (this.route() as ViewerRouteParam).source,
          playlist: (this.route() as ViewerRouteParam).playlist,
          initialIndex: (this.route() as ViewerRouteParam).index
        })
      } else if ((this.route() as ViewerRouteParam).video.fileCategory === FileCategory.Image) {
        ImageViewerBody({
          source: (this.route() as ViewerRouteParam).source,
          playlist: (this.route() as ViewerRouteParam).playlist,
          initialIndex: (this.route() as ViewerRouteParam).index
        })
      } else {
        TextViewerBody({
          source: (this.route() as ViewerRouteParam).source,
          video: (this.route() as ViewerRouteParam).video
        })
      }
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Component
struct InvalidViewerPage {
  build() {
    NavDestination() {
      EmptyState({ title: '页面参数无效', detail: '无法打开该文件，请返回后重试' })
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}

@Component
struct FileViewerPageHost {
  @Prop param: Object = new Object();

  build() {
    if (ViewerRouteParam.from(this.param) !== null) {
      FileViewerPage({ param: this.param })
    } else {
      InvalidViewerPage()
    }
  }
}

@Builder
export function fileViewerPage(param: Object) {
  FileViewerPageHost({ param: param })
}
