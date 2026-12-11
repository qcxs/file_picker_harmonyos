import 'dart:async';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter/services.dart';

/// `file_picker` 13.x 的鸿蒙实现。
///
/// 上游 `file_picker` 不声明 ohos 平台，默认的 `MethodChannelFilePicker`
/// 在鸿蒙上调用会直接抛 `UnimplementedError`；本包通过 `dartPluginClass`
/// 在引擎启动时把 [FilePickerPlatform.instance] 换成自己，业务侧仍然只写
/// `FilePicker.pickFiles(...)`，不感知平台差异。
///
/// 原生实现在同目录 `ohos/`（ArkTS），通道 `mtbbs/file_picker`：
///
/// | 方法 | 入参 | 返回 |
/// |---|---|---|
/// | `pick` | `type` / `allowMultiple` / `allowedExtensions` / `dialogTitle` | `List<{name, path, size}>`，取消为 null |
/// | `save` | `fileName` / `bytes` / `mimeType` | 目标 URI 字符串，取消为 null |
/// | `dir` | `dialogTitle` | 目录 URI 字符串，取消为 null |
/// | `clear` | — | 清掉 `{cacheDir}/file_picker` 下的临时副本 |
///
/// 与旧方案（vendor 社区 10.x fork + API 适配层）的区别：`saveFile` 直接按
/// 13.x 语义收 `bytes`，不再有“`initialDirectory` 是源文件路径”的畸形约定。
final class FilePickerOhos extends FilePickerPlatform {
  /// 由 `dartPluginClass` 在启动时调用。
  static void registerWith() {
    FilePickerPlatform.instance = FilePickerOhos();
  }

  static const MethodChannel _channel = MethodChannel('mtbbs/file_picker');

  Future<List<PlatformFile>> _pick({
    required bool allowMultiple,
    String? dialogTitle,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async {
    final result = await _channel.invokeListMethod<Object?>('pick', {
      'type': type.name,
      'allowMultiple': allowMultiple,
      'allowedExtensions': allowedExtensions,
      'dialogTitle': dialogTitle,
    });
    if (result == null || result.isEmpty) return const <PlatformFile>[];
    final files = <PlatformFile>[];
    for (final item in result) {
      if (item is! Map) continue;
      final file = OhosPlatformFile.fromMap(item);
      if (file != null) files.add(file);
    }
    return files;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final files = await _pick(
      allowMultiple: false,
      dialogTitle: dialogTitle,
      type: type,
      allowedExtensions: allowedExtensions,
    );
    return files.isEmpty ? null : files.first;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    return _pick(
      allowMultiple: true,
      dialogTitle: dialogTitle,
      type: type,
      allowedExtensions: allowedExtensions,
    );
  }

  @override
  Future<List<String>> pickFileAndDirectoryPaths({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async {
    // 鸿蒙不支持“文件与目录混合选择”，退化为只选文件（上游仅 macOS 用到该接口）。
    final files = await _pick(
      allowMultiple: true,
      dialogTitle: dialogTitle,
      type: type,
      allowedExtensions: allowedExtensions,
    );
    return [for (final file in files) ?file.path];
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    return _channel.invokeMethod<String>('dir', {'dialogTitle': dialogTitle});
  }

  @override
  Future<void> clearTemporaryFiles() async {
    await _channel.invokeMethod<void>('clear');
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    // file_picker_platform_interface 4.5.0 新增（已标 @Deprecated，5.0.0 移除）。
    // 本包同时要兼容 4.2.0（无此参数）与 4.5.0（有此参数）：子类多一个可选
    // 命名参数对旧接口仍然合法，所以保持 ^4.2.0 约束、两版都能编译。
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final saved = await _channel.invokeMethod<String>('save', {
      'fileName': fileName,
      'bytes': bytes,
      'mimeType': mimeType,
      'dialogTitle': dialogTitle,
      // 语义与 13.x 一致：保存对话框的初始位置；鸿蒙侧只在它是 URI 时透传
      'initialDirectory': initialDirectory,
      // 鸿蒙侧目前不按扩展名过滤保存对话框，参数照传（原生忽略即无副作用），
      // 保证与 13.x / 4.5.0 的调用面一致。
      'allowedExtensions': allowedExtensions,
    });
    if (saved == null || saved.isEmpty) return null;
    return Uri.tryParse(saved) ?? Uri.file(saved);
  }
}

/// 鸿蒙侧返回的已落盘副本（`{cacheDir}/file_picker/...`）。
final class OhosPlatformFile extends PlatformFile {
  OhosPlatformFile({required this.name, required this.uri, required int? size})
      : _size = size;

  static OhosPlatformFile? fromMap(Map<Object?, Object?> map) {
    final name = map['name'];
    final path = map['path'];
    if (name is! String || path is! String || path.isEmpty) return null;
    final uri = Uri.tryParse(path);
    if (uri == null) return null;
    final size = map['size'];
    return OhosPlatformFile(
      name: name,
      uri: uri,
      size: size is num ? size.toInt() : null,
    );
  }

  @override
  final String name;

  @override
  final Uri uri;

  final int? _size;

  @override
  XFile get xFile => XFile(uri.toFilePath(), name: name);

  @override
  int? lengthSync() => _size;

  @override
  Future<int?> length() async => _size ?? await xFile.length();

  @override
  Future<Uint8List> readAsBytes() => xFile.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() => xFile.openRead();
}
