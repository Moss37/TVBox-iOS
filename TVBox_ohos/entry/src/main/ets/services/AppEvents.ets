/**
 * services/AppEvents.ets — 应用内事件总线，对齐 iOS `NotificationCenter` + `Notification+Config.swift`。
 *
 * 与 Apple 端同名的配置/直播事件保持相同字符串；首页推荐变更是 HarmonyOS 设置页专用事件：
 *   .configDidReload      → 'tvbox.configDidReload'
 *   .liveChannelsDidLoad → 'tvbox.liveChannelsDidLoad'
 *   首页推荐变更          → 'tvbox.homeRecommendationDidChange'
 * 三个事件都不带载荷；真要带载荷时可增加 JSON 字符串字段。
 *
 * 传输走 @kit.BasicServicesKit 的 emitter，而不是纯内存回调表，原因有两点：
 *   1. emitter 支持同进程跨 ArkTS 线程投递 —— 以后直播解析挪到 taskpool 也不用改调用方；
 *   2. 投递是异步入队的，配置对象改完再发事件时不会被观察者同步回调打断（iOS 的 post 是同步的，
 *      这是一处有意的平台差异；依赖"post 返回后观察者已跑完"的写法在这里不成立，但两端都没有这种写法）。
 *
 * 每个事件名只向 emitter 注册一个分发器，N 个订阅者由本文件自己扇出。这样退订只需从自己的表里删，
 * 不必依赖 emitter.off(eventId, callback) 的回调身份比较（ArkTS 里闭包身份很容易在重建组件时失配）。
 */

import { emitter } from '@kit.BasicServicesKit';

/** 配置（点播接口/多仓）重新加载完成，成败都会发 —— 对齐 iOS `.configDidReload`。 */
export const CONFIG_DID_RELOAD: string = 'tvbox.configDidReload';
/** 首页推荐方式改变；与配置加载结果分开，避免管理页把设置变更误判为切换完成。 */
export const HOME_RECOMMENDATION_DID_CHANGE: string = 'tvbox.homeRecommendationDidChange';
/**
 * 直播频道解析完成 —— 对齐 iOS `.liveChannelsDidLoad`。
 * 单独一个事件的原因同 iOS：parseLives 在配置加载后才异步跑完，
 * CONFIG_DID_RELOAD 发出时 liveChannelGroupList 还是空的。
 */
export const LIVE_CHANNELS_DID_LOAD: string = 'tvbox.liveChannelsDidLoad';
/** 动态壁纸切换或重置完成，通知各页面刷新背景图层。 */
export const WALLPAPER_DID_CHANGE: string = 'tvbox.wallpaperDidChange';

/** 订阅句柄，对齐 iOS `addObserver(forName:…)` 返回的 token。退订时必须回传。 */
export type EventToken = number;

/** 事件回调。无参：本项目的事件都不带载荷。 */
export type EventHandler = () => void;

class AppEventsImpl {
  /** 事件名 → (token → 回调)。用 Map 而非数组：退订是按 token 删，避免数组下标随删除漂移。 */
  private handlers: Map<string, Map<number, EventHandler>> = new Map<string, Map<number, EventHandler>>();
  private nextToken: number = 1;
  /** 已向 emitter 注册过分发器的事件名。分发器注册后不再注销（生命周期 = 整个应用）。 */
  private bridged: Set<string> = new Set<string>();

  /**
   * 订阅。返回的 token 要保存下来，在组件 aboutToDisappear / 页面销毁时传给 off()，
   * 否则组件重建后旧回调仍在表里，会拿着失效的 this 刷 UI。
   */
  on(event: string, handler: EventHandler): EventToken {
    let m: Map<number, EventHandler> | undefined = this.handlers.get(event);
    if (m === undefined) {
      m = new Map<number, EventHandler>();
      this.handlers.set(event, m);
    }
    const token: number = this.nextToken;
    this.nextToken = token + 1;
    m.set(token, handler);
    this.bridge(event);
    return token;
  }

  /** 只响应一次后自动退订。对齐"首启配置完成即切主界面"这类一次性观察者。 */
  once(event: string, handler: EventHandler): EventToken {
    let token: EventToken = 0;
    token = this.on(event, (): void => {
      this.off(event, token);
      handler();
    });
    return token;
  }

  /** 退订。token 不存在时静默返回（重复退订是安全的）。 */
  off(event: string, token: EventToken): void {
    const m: Map<number, EventHandler> | undefined = this.handlers.get(event);
    if (m === undefined) {
      return;
    }
    m.delete(token);
  }

  /** 广播。无订阅者时是空操作（与 NotificationCenter 一致，不缓存"错过"的事件）。 */
  post(event: string): void {
    emitter.emit(event);
  }

  /** 当前订阅数，仅用于排查泄漏（页面反复进出后数值应回落）。 */
  countOf(event: string): number {
    const m: Map<number, EventHandler> | undefined = this.handlers.get(event);
    return m === undefined ? 0 : m.size;
  }

  private bridge(event: string): void {
    if (this.bridged.has(event)) {
      return;
    }
    this.bridged.add(event);
    emitter.on(event, (): void => {
      this.dispatch(event);
    });
  }

  private dispatch(event: string): void {
    const m: Map<number, EventHandler> | undefined = this.handlers.get(event);
    if (m === undefined || m.size === 0) {
      return;
    }
    // 先快照再逐个调：回调里常见"收到事件就退订"（once）或"顺手订阅另一个事件"，
    // 直接遍历原表会在迭代中改结构。
    const snapshot: EventHandler[] = [];
    m.forEach((h: EventHandler): void => {
      snapshot.push(h);
    });
    for (const h of snapshot) {
      try {
        h();
      } catch (err) {
        // 一个订阅者抛错不能连累后面的（iOS 侧 NotificationCenter 同步抛会直接崩，这里更保守）。
        console.error(`[AppEvents] handler threw on ${event}: ${err}`);
      }
    }
  }
}

/** 全局单例。用法：`const t = AppEvents.on(CONFIG_DID_RELOAD, () => this.reload())` / `AppEvents.post(CONFIG_DID_RELOAD)`。 */
export const AppEvents: AppEventsImpl = new AppEventsImpl();
