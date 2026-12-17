import { common } from '@kit.AbilityKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { Paths } from './Paths';
import { ZipUnarchiver } from './Zip';
import { LogManager } from './Log';

/**
 * services/FileActions.ets — 「本地文件」的两个共用动作：分享与解压。
 *
 * 下载页的「解压」按钮和目录页「已下载」菜单的「解压 / 分享」是同一套逻辑，
 * iOS 在两个文件里各写了一份（`FileViewerControllers.swift:1953` 与
 * `CategoryListViewController.swift:232-266`），这里收成一处，避免两边规则漂移。
 *
 * 解压规则对齐 tvOS 的 `TVArchiveExtractor`（`TVDownloadViewController.swift:294-323`），
 * 而不是手机端那份：一律解到 `下载/<去掉扩展名的文件名>/`，重复解压先清旧目录；
 * **gzip 是单文件流**，解出的内容要落成目录里的同名文件 —— 手机端把内容 write 到目录 URL 上
 * 必然抛错（tvOS 源码里已注明这一点），移植时按正确行为实现，不复制这个缺陷。
 */

export class ExtractOutcome {
  ok: boolean = false;
  /** ok=true 时是目标目录的完整路径；否则是失败原因。 */
  detail: string = '';

  constructor(ok: boolean = false, detail: string = '') {
    this.ok = ok;
    this.detail = detail;
  }
}

/** 分享一个已落盘的本地文件；失败通过回调上报（与 LogPage 的分享写法一致）。 */
export type ShareFailureHandler = (message: string) => void;

export class FileActions {
  /** 可解压的类型，对齐 iOS/tvOS 的 `hasSuffix` 判断：.zip / .gz / .gzip。 */
  static isExtractable(name: string): boolean {
    const lower: string = name.toLowerCase();
    return lower.endsWith('.zip') || lower.endsWith('.gz') || lower.endsWith('.gzip');
  }

  /** 去掉最后一次扩展名（对齐 `deletingPathExtension`）。 */
  static baseName(name: string): string {
    const dot: number = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  static shareLocalFile(path: string, title: string, onFailure: ShareFailureHandler): void {
    const context: common.UIAbilityContext | null = Paths.context;
    if (context === null) {
      onFailure('分享服务尚未就绪');
      return;
    }
    if (path.length === 0 || !Paths.exists(path)) {
      onFailure('文件不存在');
      return;
    }
    let uri: string;
    try {
      uri = fileUri.getUriFromPath(path);
    } catch (error) {
      onFailure(`分享失败：${FileActions.messageOf(error as Object)}`);
      return;
    }
    try {
      const record: systemShare.SharedRecord = {
        utd: 'general.file',
        uri: uri,
        title: title,
        label: 'FILE'
      };
      const controller: systemShare.ShareController =
        new systemShare.ShareController(new systemShare.SharedData(record));
      const options: systemShare.ShareControllerOptions = {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      };
      controller.show(context, options).catch((error: Object): void => {
        onFailure(`分享失败：${FileActions.messageOf(error)}`);
      });
    } catch (error) {
      onFailure(`分享失败：${FileActions.messageOf(error as Object)}`);
    }
  }

  /**
   * 解压本地压缩包。**重 IO，会整包读进内存**（对齐 iOS `Data(contentsOf:)`）：
   * 几百 MB 的压缩包会吃满内存，调用方应自己判断是否值得，别在 UI 线程同步等。
   */
  static async extractLocalFile(path: string): Promise<ExtractOutcome> {
    const downloadsDir: string = Paths.downloadsDir;
    if (downloadsDir.length === 0) {
      return new ExtractOutcome(false, '下载目录不可用');
    }
    const name: string = Paths.lastComponent(path);
    const folderName: string = FileActions.baseName(name);
    if (folderName.length === 0) {
      return new ExtractOutcome(false, '压缩包名称无效');
    }
    const destDir: string = `${downloadsDir}/${folderName}`;
    try {
      const data: Uint8Array = await ZipUnarchiver.readFile(path);
      // 重复解压先清旧目录：否则上一次解出的、这次压缩包里已经没有的文件会留在原地。
      FileActions.removeDirectory(destDir);
      Paths.ensureDir(destDir);
      if (name.toLowerCase().endsWith('.zip')) {
        await ZipUnarchiver.unzip(data, destDir);
      } else {
        const out: Uint8Array = ZipUnarchiver.decompressGzip(data);
        await ZipUnarchiver.writeFile(`${destDir}/${folderName}`, out);
      }
      LogManager.action('FileActions', `解压完成: ${folderName}`);
      return new ExtractOutcome(true, destDir);
    } catch (error) {
      const message: string = FileActions.messageOf(error as Object);
      LogManager.logError(`解压失败 ${name}: ${message}`);
      return new ExtractOutcome(false, message.length > 0 ? message : '解压失败');
    }
  }

  /** 删目录（不存在就放过）。删不干净也让后面的 ensureDir 兜底，不因为清理失败就放弃解压。 */
  private static removeDirectory(dir: string): void {
    if (!Paths.exists(dir)) {
      return;
    }
    FileActions.removeRecursively(dir);
  }

  private static removeRecursively(dir: string): void {
    let entries: string[] = [];
    try {
      entries = fileIo.listFileSync(dir);
    } catch (_error) {
      return;
    }
    for (const entry of entries) {
      const child: string = `${dir}/${entry}`;
      try {
        if (fileIo.statSync(child).isDirectory()) {
          FileActions.removeRecursively(child);
        } else {
          fileIo.unlinkSync(child);
        }
      } catch (_error) {
        // 单个条目删不掉不影响其余条目；真删不动会在后续写入时报错，留给上层反馈。
      }
    }
    try {
      fileIo.rmdirSync(dir);
    } catch (_error) {
    }
  }

  static messageOf(error: Object): string {
    return error instanceof Error && error.message.length > 0 ? error.message : `${error}`;
  }
}
