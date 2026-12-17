/**
 * services/SourceError.ets — 源层错误类型，对齐 iOS
 * `TVBoxCore/Services/SourceService.swift` 里的 `enum SourceError`（H1-4）。
 *
 * 为什么单独一个文件：`SourceService` 要 import `WebDAVSpider`（分发时要判本地/网盘源），
 * 而 `WebDAVSpider` 又要抛同一套错误。若把 SourceError 放在 SourceService 里，
 * 两个模块就形成 import 环 —— ArkTS 的模块初始化顺序下，环里被后初始化的那个
 * `class X extends Error` 在 `extends` 求值时可能拿到 undefined，直接崩在启动期。
 * 拆成这个零依赖的叶子模块，两边都单向依赖它，环就消失了。
 *
 * ArkTS 没有带载荷的 enum，用「静态工厂 + kind 字段」表达三种 case，
 * `message` 直接写成中文文案（UI 会原样显示，与 iOS 的 errorDescription 一致）。
 */

export enum SourceErrorKind {
  /** api 为空：源配置缺 api 字段。 */
  EmptyApi,
  /** api 非法：不是 http(s) 也不是已知的 csp_ 名。 */
  InvalidApi,
  /** 响应解析失败。 */
  Parse,
}

export class SourceError extends Error {
  readonly kind: SourceErrorKind;

  constructor(kind: SourceErrorKind, message: string) {
    super(message);
    this.kind = kind;
    this.name = 'SourceError';
  }

  /** 对齐 iOS `.emptyApi`。 */
  static emptyApi(): SourceError {
    return new SourceError(SourceErrorKind.EmptyApi, '源接口地址为空');
  }

  /** 对齐 iOS `.invalidApi(String)`。 */
  static invalidApi(api: string): SourceError {
    return new SourceError(SourceErrorKind.InvalidApi, `源接口地址无效: ${api}`);
  }

  /** 对齐 iOS `.parse(String)`。 */
  static parse(detail: string): SourceError {
    return new SourceError(SourceErrorKind.Parse, detail);
  }
}
