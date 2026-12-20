# 第三方组件与许可声明

本文件列出仓库中已核对的第三方组件、模板资源和依赖。每个组件继续适用其原始许可，使用或再分发时请同时保留原始许可文件。项目整体许可证请以仓库后续明确发布的许可文件为准。

## 已随仓库保留原始许可的组件

| 组件 | 版本 | 位置 | 许可 | 原始文件 |
| --- | --- | --- | --- | --- |
| OpenCC 简繁词典 | 1.1.9 | `lib/assets/{ST,TS}{Characters,Phrases}.txt` | Apache-2.0 | [lib/assets/OpenCC-LICENSE.txt](lib/assets/OpenCC-LICENSE.txt) |
| `flutter_search_bar` | 3.0.0 | `third_party/flutter_search_bar/` | BSD 3-Clause | [third_party/flutter_search_bar/LICENSE](third_party/flutter_search_bar/LICENSE) |
| Flutter 官方模板文件和占位资源 | 3.38.4 | 各平台模板文件和标准 Web 图标 | BSD 3-Clause | Flutter SDK `LICENSE` |

OpenCC 和 `flutter_search_bar` 的原始许可文本会随源码保留，应用内的「第三方许可」页面也提供随包附带的相关声明。

## 直接依赖

直接运行依赖由 [pubspec.yaml](pubspec.yaml) 声明，并由 [pubspec.lock](pubspec.lock) 锁定版本。当前包括：

`another_xlider`、`archive`、`clipboard`、`convert`、`crypto`、`cupertino_icons`、`event`、`file_picker`、`flutter_colorpicker`、`flutter_inappwebview`、`flutter_secure_storage`、`flutter_styled_toast`、`flutter_svg`、`html`、`http`、`intl`、`modal_bottom_sheet`、`path`、`path_provider`、`permission_handler`、`photo_view`、`sqflite`、`sqflite_common_ffi`、`window_manager`、`zoomable_positioned_list`。

完整的传递依赖、版本和各自许可应以 `pubspec.lock` 及对应包的许可文件为准。新增或升级依赖时，请在 Pull Request 中说明版本、用途和许可，并补齐应用内或发行包中的许可材料。

## 平台和工具链

- `flutter`、`flutter_test` 和 `integration_test` 来自 Flutter SDK。
- Android、iOS、Windows、macOS、Linux 和 Web 工程骨架遵循对应 Flutter 模板的许可。
- 应用图标由仓库内脚本使用 Python 标准库生成，不包含外部图像素材。
- 构建工具和开发依赖不随 Android APK 一起运行，仍应按各自许可使用。

## 维护规则

1. 不修改第三方许可文件的原文。
2. 新增依赖或资源时同步更新本文件和应用内许可入口。
3. 发布源码包和安装包时保留所有必要的版权、许可和免责声明文本。
4. 无法确认来源或许可的材料不要加入可分发产物，先在 Issue 或 Pull Request 中说明。
