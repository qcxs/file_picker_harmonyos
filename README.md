# file_picker_harmonyos

`file_picker` **13.x** 的鸿蒙（HarmonyOS / OpenHarmony）平台实现。

上游 `file_picker` 至今（已核实 13.4.1）只声明 android / ios / linux / macos / web / windows，
鸿蒙上默认的 `MethodChannelFilePicker` 会直接抛 `UnimplementedError`；社区 fork
（`file_picker_ohos` 1.0.1 / `br_v10.3.8_ohos`）仍停留在 10.x 的旧 API，无法用于 13.x。
本包按 13.x 的 `FilePickerPlatform` 接口重写，**Dart 侧实现 + ArkTS 原生选择器**。

## 能力

| 方法 | 鸿蒙实现 |
|---|---|
| `pickFile` / `pickFiles` | 图片/视频 → `photoAccessHelper.PhotoViewPicker`；音频 → `AudioViewPicker`；其它 → `DocumentViewPicker`（`custom` 走扩展名过滤）。选中项复制进 `{cacheDir}/file_picker` 后返回真实路径 + 名称 + 大小 |
| `saveFile` | `DocumentViewPicker.save()` 选位置，按传入的 `bytes` 写入，返回目标 URI；取消返回 `null` |
| `getDirectoryPath` | `DocumentSelectOptions.selectMode = FOLDER` |
| `clearTemporaryFiles` | 删除 `{cacheDir}/file_picker` |

`PlatformFile` 用 `XFile` 按需读字节（`readAsBytes` / `readAsByteStream` / `length`），不做一次性读入。

## 接入

```yaml
# pubspec.yaml
dependencies:
  file_picker: ^13.3.2
  file_picker_harmonyos:
    path: ../file_picker_harmonyos      # 或 git: url + ref
```

不需要 `dependency_overrides`：本包通过 `dartPluginClass` 在引擎启动时把
`FilePickerPlatform.instance` 换成鸿蒙实现，业务代码仍写 `FilePicker.pickFiles(...)`。
其他平台由 `file_picker` 自带的 `android_file_picker` / `file_picker_darwin` / … 接管，互不影响。

## 注意

- **har 的 ABI**：`ohos/build-profile.json5` 显式声明 `abiFilters: ["arm64-v8a","x86_64"]`
  （真机 + 模拟器）。hvigor 的原生库默认只出 arm64，且必须写在
  `buildOption.externalNativeOptions.abiFilters`，写成 `buildOption.nativeLib.abiFilters` 会 schema 校验失败。
- **`initialDirectory`**：按 13.x 语义当“保存对话框初始位置”，不是“源文件路径”
  （旧 10.x OH fork 的畸形约定在这里不存在）。
- **通道**：`mtbbs/file_picker`（历史命名，与宿主无关，可自行修改）。
- 已在 Flutter-OH `oh-3.44.9-dev` + HarmonyOS API 26 模拟器上验证：通道连通、
  拉起系统相册、取消返回空列表；选图后上传与各导出路径待真机回归。

## 与其他方案的关系

| 方案 | 状态 |
|---|---|
| `file_picker` 上游 | 13.4.1 仍无 ohos 平台 |
| pub `file_picker_ohos` 1.0.1（2024-12） | 10.x 旧 API，`sdk: >=2.19.6 <3.0.0`，Dart 3 无法解析 |
| `file_selector_harmonyos` | 官方 `file_selector` 家族的 OH 实现，与 `file_picker` API 不兼容 |
| **本包** | 13.x `FilePickerPlatform` 的 OH 实现 |

官方支持 ohos 后本包即可归档。

## 许可

MIT（`file_picker_platform_interface` 为其各自许可）。
