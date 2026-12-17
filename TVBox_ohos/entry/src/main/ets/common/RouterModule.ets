/**
 * common/RouterModule.ets — 全局页面栈门面（对齐 iOS 的 UINavigationController / Mac 的 RootViewController.stack）。
 *
 * 为什么不用 `@ohos.router`：router 只能跳 main_pages.json 里注册的 @Entry 页，参数只能是可序列化对象，
 * 且与 Navigation 的转场/返回手势不共栈。TVBox 二级页很多（详情/播放/目录/查看器/设置…），
 * 统一走 `Navigation` + `NavPathStack`：整个应用只有一个 @Entry（pages/Index），
 * 其余页面都是 `NavDestination`，**不需要写进 main_pages.json**。
 *
 * 分工：
 *   - 本文件持有唯一的 `NavPathStack` 与「路由名 → NavDestination 构造器」注册表；
 *   - `pages/PageRegistry.ets` 显式 import 已实现页面并在启动时统一注册；
 *   - `pages/Index.ets` 只负责唯一的 Navigation、根内容切换与按名字分派构造器。
 *
 * 集中注册避免“页面文件没被 import → 顶层自注册代码永远不执行”的静默白屏。
 * `NavPathStack` / `WrappedBuilder` / `wrapBuilder` 是 ArkUI 的 ambient 声明，.ets 里无需 import。
 */

/** 路由名常量。字符串值即 `pushPath({name})` 的 name，改名要连带改各页面的自注册。 */
export class RouteName {
  static readonly SEARCH: string = 'search';
  static readonly CATEGORY: string = 'category';
  static readonly DETAIL: string = 'detail';
  static readonly PLAYER: string = 'player';
  static readonly LIVE: string = 'live';
  static readonly COLLECT: string = 'collect';
  static readonly HISTORY: string = 'history';
  static readonly SETTINGS: string = 'settings';
  static readonly CONFIG_HISTORY: string = 'configHistory';
  static readonly REPO: string = 'repo';
  static readonly LOG: string = 'log';
  /** 文件查看器：图片 / 文本与源码 / 音频 共用一个路由，正文按 FileCategory 分派。 */
  static readonly VIEWER: string = 'viewer';
  /** 下载页：目录型源里压缩包等「不支持在线预览」的类型走这里。 */
  static readonly DOWNLOAD: string = 'download';
}

/** 无参路由的占位参数：ArkTS 不允许把 undefined 传给 `WrappedBuilder.builder()`。 */
export class EmptyParam {}

export class RouterModule {
  /**
   * 全进程唯一的页面栈。冷启动即新建，`pages/Index` 直接把它交给 `Navigation`，
   * 所以任何地方（含非 UI 的服务层）都能 push，不必层层传 @Provide/@Consume。
   */
  private static readonly stack: NavPathStack = new NavPathStack();
  private static readonly builders: Map<string, WrappedBuilder<[Object]>> = new Map<string, WrappedBuilder<[Object]>>();
  private static readonly emptyParam: EmptyParam = new EmptyParam();

  static getStack(): NavPathStack {
    return RouterModule.stack;
  }

  // MARK: - 注册表

  /** 页面自注册。重复注册以后者为准（热重载/改名时不至于卡死在旧构造器上）。 */
  static register(name: string, builder: WrappedBuilder<[Object]>): void {
    RouterModule.builders.set(name, builder);
  }

  static hasBuilder(name: string): boolean {
    return RouterModule.builders.has(name);
  }

  /** 取构造器。调用前必须先 `hasBuilder` —— 未注册就抛，好过在页面上得到一片空白。 */
  static builderOf(name: string): WrappedBuilder<[Object]> {
    const b: WrappedBuilder<[Object]> | undefined = RouterModule.builders.get(name);
    if (b === undefined) {
      throw new Error(`RouterModule: 路由 "${name}" 未注册`);
    }
    return b;
  }

  // MARK: - 栈操作

  static push(name: string, param?: Object): void {
    RouterModule.stack.pushPath({ name: name, param: param ?? RouterModule.emptyParam });
  }

  /** 替换栈顶（对齐 iOS 的 setViewControllers：如「详情 → 播放器」不想留下中间页时用）。 */
  static replace(name: string, param?: Object): void {
    RouterModule.stack.replacePath({ name: name, param: param ?? RouterModule.emptyParam });
  }

  /** 返回一层。栈空时返回 false，调用方可据此决定是否退出应用。 */
  static pop(): boolean {
    if (RouterModule.stack.size() <= 0) {
      return false;
    }
    RouterModule.stack.pop();
    return true;
  }

  /** 回到指定页（不存在则不动）。 */
  static popTo(name: string): void {
    if (RouterModule.stack.getIndexByName(name).length > 0) {
      RouterModule.stack.popToName(name);
    }
  }

  /** 清空到根（首页）。换配置/换源后要用，否则栈里留着旧源的详情页。 */
  static popToRoot(): void {
    RouterModule.stack.clear();
  }

  static depth(): number {
    return RouterModule.stack.size();
  }

  /** 栈顶路由名；栈空（停在首页）返回空串。 */
  static topName(): string {
    const names: string[] = RouterModule.stack.getAllPathName();
    return names.length > 0 ? names[names.length - 1] : '';
  }
}
