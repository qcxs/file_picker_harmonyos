import {
  AbilityPluginBinding,
  BinaryMessenger,
  FlutterPlugin,
  FlutterPluginBinding,
  Log,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { common, UIAbility } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG: string = 'FilePickerOhos';
/** 通道名必须与 Dart 侧 lib/src/file_picker_ohos.dart 一致 */
const CHANNEL: string = 'mtbbs/file_picker';
/** 单次最多选择数量（与旧实现保持一致） */
const MAX_PICK: number = 9;
/** 选中的文件复制到应用缓存的子目录，Dart 侧只认真实文件路径 */
const CACHE_SUBDIR: string = '/file_picker';

/**
 * file_picker 13.x 的鸿蒙原生实现。
 *
 * 设计要点：
 * - 选择：图片/视频走 `photoAccessHelper` 相册选择器，音频走 `AudioViewPicker`，
 *   其它走 `DocumentViewPicker`；选中的是 URI，必须复制到应用沙箱（缓存）后
 *   才能被 Dart 的 `File` / `XFile` 直接读取，因此统一落盘并返回 name/path/size。
 * - 保存：`DocumentViewPicker.save()` 让用户选位置，插件按 Dart 传入的 bytes 写入，
 *   不再有旧 fork「忽略 bytes、复用上次选择结果」的缺陷。
 * - 清理：删除 `{cacheDir}/file_picker`，对应 Dart 的 `clearTemporaryFiles()`。
 */
export default class FilePickerPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private ability: UIAbility | null = null;
  private pluginBinding: FlutterPluginBinding | null = null;

  getUniqueClassName(): string {
    return 'FilePickerPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.pluginBinding = binding;
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.pluginBinding = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding.getAbility();
    const messenger = this.pluginBinding?.getBinaryMessenger() as BinaryMessenger;
    const channel = new MethodChannel(messenger, CHANNEL);
    channel.setMethodCallHandler(this);
    this.channel = channel;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'pick':
        this.pick(call, result);
        break;
      case 'save':
        this.save(call, result);
        break;
      case 'dir':
        this.dir(result);
        break;
      case 'clear':
        result.success(this.clearCache());
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private context(): common.UIAbilityContext | null {
    return this.ability?.context as common.UIAbilityContext ?? null;
  }

  private async pick(call: MethodCall, result: MethodResult): Promise<void> {
    const context = this.context();
    if (context === null) {
      result.error('no_ability', '文件选择器需要前台 Ability', null);
      return;
    }
    const typeArg = call.argument('type') as string | null;
    const type: string = typeArg === null ? 'any' : typeArg;
    const multipleArg = call.argument('allowMultiple') as boolean | null;
    const allowMultiple: boolean = multipleArg === true;
    const exts = call.argument('allowedExtensions') as Array<string> | null;
    try {
      const uris = await this.select(context, type, allowMultiple ? MAX_PICK : 1, exts);
      if (uris.length === 0) {
        // 用户取消：与 file_picker 13.x 的约定一致（取消返回空/ null）
        result.success(null);
        return;
      }
      const files = new Array<Map<string, Object>>();
      for (const uri of uris) {
        const info = this.copyToCache(context, uri);
        if (info !== null) {
          files.push(info);
        }
      }
      result.success(files);
    } catch (e) {
      const err = e as BusinessError;
      Log.e(TAG, 'pick failed: ' + JSON.stringify(err));
      result.error('pick_failed', err.message ?? JSON.stringify(err), null);
    }
  }

  private async select(context: common.UIAbilityContext, type: string, maxSelectNumber: number,
    exts: Array<string> | null): Promise<Array<string>> {
    if (type === 'image' || type === 'video' || type === 'media') {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.maxSelectNumber = maxSelectNumber;
      if (type === 'image') {
        options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      } else if (type === 'video') {
        options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE;
      } else {
        options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
      }
      // photoAccessHelper 的选择器不需要 context（picker.PhotoViewPicker 才需要）
      const photoPicker = new photoAccessHelper.PhotoViewPicker();
      const selected = await photoPicker.select(options);
      return selected.photoUris ?? new Array<string>();
    }
    if (type === 'audio') {
      const options = new picker.AudioSelectOptions();
      options.maxSelectNumber = maxSelectNumber;
      const audioPicker = new picker.AudioViewPicker(context);
      const selected = await audioPicker.select(options);
      return selected ?? new Array<string>();
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = maxSelectNumber;
    if (type === 'custom' && exts !== null && exts.length > 0) {
      const filters = new Array<string>();
      for (const ext of exts) {
        filters.push(ext.startsWith('.') ? ext : '.' + ext);
      }
      options.fileSuffixFilters = filters;
    }
    const documentPicker = new picker.DocumentViewPicker(context);
    const selected = await documentPicker.select(options);
    return selected ?? new Array<string>();
  }

  /** 把选中的 URI 复制到应用缓存，返回 Dart 可直接读的 name/path/size。 */
  private copyToCache(context: common.UIAbilityContext, uri: string): Map<string, Object> | null {
    let source: fs.File | null = null;
    try {
      const dir = context.cacheDir + CACHE_SUBDIR + '/' + Date.now();
      fs.mkdirSync(dir, true);
      const name = this.fileNameOf(uri);
      const target = dir + '/' + name;
      source = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(source.fd);
      fs.copyFileSync(source.fd, target);
      const info = new Map<string, Object>();
      info.set('name', name);
      // Dart 侧按 file:// URI 取路径（PlatformFile.path 只认 file scheme）
      info.set('path', 'file://' + target);
      info.set('size', stat.size);
      return info;
    } catch (e) {
      Log.e(TAG, 'copy to cache failed: ' + uri + ' ' + JSON.stringify(e));
      return null;
    } finally {
      if (source !== null) {
        fs.closeSync(source);
      }
    }
  }

  private fileNameOf(uri: string): string {
    const raw = uri.substring(uri.lastIndexOf('/') + 1);
    if (raw.length === 0) {
      return 'picked_' + Date.now();
    }
    try {
      return decodeURIComponent(raw);
    } catch (e) {
      return raw;
    }
  }

  private async save(call: MethodCall, result: MethodResult): Promise<void> {
    const context = this.context();
    if (context === null) {
      result.error('no_ability', '保存文件需要前台 Ability', null);
      return;
    }
    const fileName = call.argument('fileName') as string | null;
    const bytes = call.argument('bytes') as Uint8Array | null;
    if (fileName === null || fileName.length === 0 || bytes === null) {
      result.error('invalid_args', 'fileName 与 bytes 必填', null);
      return;
    }
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [fileName];
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris = await documentPicker.save(options);
      if (uris === null || uris.length === 0) {
        result.success(null);
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, bytes.buffer);
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      result.success(uris[0]);
    } catch (e) {
      const err = e as BusinessError;
      Log.e(TAG, 'save failed: ' + JSON.stringify(err));
      result.error('save_failed', err.message ?? JSON.stringify(err), null);
    }
  }

  private async dir(result: MethodResult): Promise<void> {
    const context = this.context();
    if (context === null) {
      result.error('no_ability', '选择目录需要前台 Ability', null);
      return;
    }
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.selectMode = picker.DocumentSelectMode.FOLDER;
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris = await documentPicker.select(options);
      result.success(uris !== null && uris.length > 0 ? uris[0] : null);
    } catch (e) {
      const err = e as BusinessError;
      Log.e(TAG, 'dir failed: ' + JSON.stringify(err));
      result.error('dir_failed', err.message ?? JSON.stringify(err), null);
    }
  }

  private clearCache(): boolean {
    const context = this.context();
    if (context === null) {
      return false;
    }
    const dir = context.cacheDir + CACHE_SUBDIR;
    try {
      if (fs.accessSync(dir)) {
        fs.rmdirSync(dir);
      }
      return true;
    } catch (e) {
      Log.w(TAG, 'clear cache failed: ' + JSON.stringify(e));
      return false;
    }
  }
}
