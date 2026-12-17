/**
 * services/NetworkMonitor.ets — 网络状态监听，对齐 iOS `TVBoxCore/Services/NetworkMonitor.swift`（H1 服务层）。
 *
 * 映射关系：
 *   NWPathMonitor.pathUpdateHandler → connection.createNetConnection() + on('netAvailable'/'netLost'/…)
 *   @Published isConnected          → 同名 getter + AppEvents 事件（另写一份到 AppStorage，方便 UI @StorageLink）
 *   PassthroughSubject networkRestoredPublisher → AppEvents 事件 NETWORK_DID_RESTORE
 *
 * 两点说明：
 *   1. iOS 侧这个类目前**没有任何调用方**（`NetworkMonitor.shared` 全工程 0 引用，连 start 都不会跑），
 *      `connectionType` 也从头到尾没被赋值过，永远是「未知」。这里照着它的意图补全并在 Bootstrap 里真正启动 ——
 *      多出的只是日志和一个可选的「网络恢复」事件，不改变任何既有行为。
 *   2. 需要 ohos.permission.GET_NETWORK_INFO（module.json5 里已声明，system_grant 无需弹窗）。
 */

import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogManager } from './Log';
import { AppEvents } from './AppEvents';

/** 断网后重新连上（对齐 iOS `networkRestoredPublisher`）：可用来自动重试失败的加载。 */
export const NETWORK_DID_RESTORE: string = 'tvbox.networkDidRestore';
/** 在线状态或链路类型发生变化。 */
export const NETWORK_STATE_DID_CHANGE: string = 'tvbox.networkStateDidChange';

/** AppStorage 键，供 ArkUI `@StorageLink('netConnected')` 直接绑定。 */
export const STORAGE_KEY_CONNECTED: string = 'netConnected';
export const STORAGE_KEY_NET_TYPE: string = 'netType';

const TYPE_UNKNOWN: string = '未知';

function bearerName(caps: connection.NetCapabilities): string {
  const types: connection.NetBearType[] = caps.bearerTypes;
  if (types === undefined || types.length === 0) {
    return TYPE_UNKNOWN;
  }
  for (const t of types) {
    if (t === connection.NetBearType.BEARER_WIFI) {
      return 'Wi-Fi';
    }
    if (t === connection.NetBearType.BEARER_CELLULAR) {
      return '蜂窝';
    }
    if (t === connection.NetBearType.BEARER_ETHERNET) {
      return '以太网';
    }
  }
  return TYPE_UNKNOWN;
}

class NetworkMonitorImpl {
  private conn: connection.NetConnection | null = null;
  private connected: boolean = true;
  private type: string = TYPE_UNKNOWN;
  /** 本次进程内是否曾经掉线过，对齐 iOS `wasDisconnected`。 */
  private everDisconnected: boolean = false;

  get isConnected(): boolean {
    return this.connected;
  }

  get connectionType(): string {
    return this.type;
  }

  get wasDisconnected(): boolean {
    return this.everDisconnected;
  }

  /** 幂等。Bootstrap 启动时调一次即可。 */
  start(): void {
    if (this.conn !== null) {
      return;
    }
    const c: connection.NetConnection = connection.createNetConnection();
    this.conn = c;
    c.on('netAvailable', (): void => {
      this.apply(true, this.type);
      this.probeType();
    });
    c.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
      this.apply(true, bearerName(info.netCap));
    });
    c.on('netLost', (): void => {
      this.apply(false, TYPE_UNKNOWN);
    });
    c.on('netUnavailable', (): void => {
      this.apply(false, TYPE_UNKNOWN);
    });
    c.register((err: BusinessError): void => {
      if (err !== undefined && err !== null && err.code !== 0) {
        LogManager.logError(`网络监听注册失败: ${err.code} ${err.message}`);
      }
    });
    // 注册回调只在「变化」时触发，初始态要主动问一次，否则开机就断网时 connected 会一直停在 true。
    this.probeInitial();
  }

  stop(): void {
    const c: connection.NetConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.conn = null;
    c.unregister((err: BusinessError): void => {
      if (err !== undefined && err !== null && err.code !== 0) {
        LogManager.logError(`网络监听注销失败: ${err.code} ${err.message}`);
      }
    });
  }

  private probeInitial(): void {
    connection.hasDefaultNet().then((has: boolean): void => {
      this.apply(has, this.type);
      if (has) {
        this.probeType();
      }
    }).catch((err: Object): void => {
      LogManager.logDebug(`网络初始态查询失败: ${err}`);
    });
  }

  private probeType(): void {
    connection.getDefaultNet().then((h: connection.NetHandle): void => {
      connection.getNetCapabilities(h).then((caps: connection.NetCapabilities): void => {
        this.apply(this.connected, bearerName(caps));
      }).catch((err: Object): void => {
        LogManager.logDebug(`网络能力查询失败: ${err}`);
      });
    }).catch((err: Object): void => {
      LogManager.logDebug(`默认网络查询失败: ${err}`);
    });
  }

  private apply(connected: boolean, type: string): void {
    const wasConnected: boolean = this.connected;
    const changed: boolean = wasConnected !== connected || this.type !== type;
    if (!changed) {
      return;
    }
    this.connected = connected;
    this.type = type;
    if (!connected) {
      this.everDisconnected = true;
    }
    if (wasConnected !== connected) {
      LogManager.logInfo(`网络状态: ${wasConnected ? '在线' : '离线'} → ${connected ? '在线' : '离线'}`);
    }
    try {
      AppStorage.setOrCreate(STORAGE_KEY_CONNECTED, connected);
      AppStorage.setOrCreate(STORAGE_KEY_NET_TYPE, type);
    } catch (err) {
      // AppStorage 只在 UI 线程可用；万一被别的线程引用到，不该因此崩掉监听。
    }
    AppEvents.post(NETWORK_STATE_DID_CHANGE);
    // 只在「离线 → 在线」时发恢复事件，对齐 iOS `if connected && !self.isConnected { send() }`。
    if (connected && !wasConnected) {
      AppEvents.post(NETWORK_DID_RESTORE);
    }
  }
}

/** 全局单例，对齐 iOS `NetworkMonitor.shared`。 */
export const NetworkMonitor: NetworkMonitorImpl = new NetworkMonitorImpl();
