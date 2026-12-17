import { RouterModule } from '../common/RouterModule';
import { AppTheme } from '../common/Theme';
import { AppShell } from './AppShell';
import { PageRegistry } from './PageRegistry';

PageRegistry.registerAll();

/** 全应用唯一的 @Entry / Navigation 宿主。二级页只能提供 NavDestination。 */
@Entry
@Component
struct Index {
  @Provide('pageStack') pageStack: NavPathStack = RouterModule.getStack();

  aboutToAppear(): void {
    RouterModule.popToRoot();
  }

  build() {
    Navigation(this.pageStack) {
      AppShell()
    }
    .navDestination(this.pageMap)
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .hideToolBar(true)
    .backgroundColor(AppTheme.BG)
    .width('100%')
    .height('100%')
  }

  @Builder
  pageMap(name: string, param: Object) {
    if (RouterModule.hasBuilder(name)) {
      RouterModule.builderOf(name).builder(param);
    } else {
      this.notImplemented(name);
    }
  }

  @Builder
  notImplemented(name: string) {
    NavDestination() {
      Column({ space: 14 }) {
        Text('页面正在建设')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT)
        Text(`路由：${name}`)
          .fontSize(13)
          .fontColor(AppTheme.TEXT_MUTED)
        Button('返回')
          .fontColor(AppTheme.ACCENT_DARK)
          .backgroundColor(AppTheme.ACCENT)
          .onClick((): void => {
            RouterModule.pop();
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(AppTheme.BG)
    }
    .hideTitleBar(true)
    .backgroundColor(AppTheme.BG)
  }
}
