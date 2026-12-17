import { RouteName, RouterModule } from '../common/RouterModule';
import { categoryPage } from './CategoryPage';
import { collectPage } from './CollectPage';
import { configHistoryPage } from './ConfigHistoryPage';
import { detailPage } from './DetailPage';
import { downloadPage } from './DownloadPage';
import { fileViewerPage } from './FileViewerPage';
import { historyPage } from './HistoryPage';
import { livePage } from './LivePage';
import { logPage } from './LogPage';
import { playerPage } from './PlayerPage';
import { repoPage } from './RepoPage';
import { searchPage } from './SearchPage';
import { settingsPage } from './SettingsPage';

/** 显式集中注册：未 import 的页面文件不会执行，不能依赖模块顶层自注册。 */
export class PageRegistry {
  private static registered: boolean = false;

  static registerAll(): void {
    if (PageRegistry.registered) {
      return;
    }
    RouterModule.register(RouteName.SEARCH, wrapBuilder(searchPage));
    RouterModule.register(RouteName.CATEGORY, wrapBuilder(categoryPage));
    RouterModule.register(RouteName.DETAIL, wrapBuilder(detailPage));
    RouterModule.register(RouteName.PLAYER, wrapBuilder(playerPage));
    RouterModule.register(RouteName.LIVE, wrapBuilder(livePage));
    RouterModule.register(RouteName.COLLECT, wrapBuilder(collectPage));
    RouterModule.register(RouteName.HISTORY, wrapBuilder(historyPage));
    RouterModule.register(RouteName.LOG, wrapBuilder(logPage));
    RouterModule.register(RouteName.REPO, wrapBuilder(repoPage));
    RouterModule.register(RouteName.SETTINGS, wrapBuilder(settingsPage));
    RouterModule.register(RouteName.CONFIG_HISTORY, wrapBuilder(configHistoryPage));
    RouterModule.register(RouteName.VIEWER, wrapBuilder(fileViewerPage));
    RouterModule.register(RouteName.DOWNLOAD, wrapBuilder(downloadPage));
    PageRegistry.registered = true;
  }

  private constructor() {}
}
