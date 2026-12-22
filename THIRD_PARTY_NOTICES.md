# 第三方组件与依赖声明

本文件汇总并维护仓库内可核实的第三方组件、模板归属与依赖声明，**不构成**本项目整体的开源许可，不作法律结论，也不改变 [PROVENANCE.md](PROVENANCE.md) 记录的原有使用限制。所有原始许可文件均按原样保留，未作改动。

## 1. 本地已核验的第三方组件与官方模板

| 组件 / 材料 | 版本 | 仓库位置 | 许可类型 | 许可来源 | 用途 |
| --- | --- | --- | --- | --- | --- |
| OpenCC 简繁词典 | ver.1.1.9 | `lib/assets/{ST,TS}{Characters,Phrases}.txt` | Apache-2.0 | [lib/assets/OpenCC-LICENSE.txt](lib/assets/OpenCC-LICENSE.txt) | 随应用资源打包，用于 `lib/backend/convert.dart` 简繁转换 |
| `flutter_search_bar` | 3.0.0 | `third_party/flutter_search_bar/` | BSD 3-Clause | [third_party/flutter_search_bar/LICENSE](third_party/flutter_search_bar/LICENSE) | 通过 `pubspec.yaml` 本地路径引用，用于页面搜索栏 |
| Flutter 官方模板文件与占位图 | 3.38.4（`66dd93f9`） | iOS `LaunchImage` 占位图、标准 Web 图标（`favicon.png`、`Icon-192.png`、`Icon-512.png`）及各平台未改动骨架文件 | BSD 3-Clause | Flutter `3.38.4` SDK `LICENSE`（`Copyright 2014 The Flutter Authors`） | 与 Flutter `3.38.4` 模板逐字节一致的工程骨架与占位资源 |

### 须保留的归属与声明说明

- **OpenCC (Open Chinese Convert) `ver.1.1.9`**（上游：`https://github.com/BYVoid/OpenCC`）：依 Apache License 2.0 再分发 `STCharacters.txt`、`TSCharacters.txt`、`STPhrases.txt`、`TSPhrases.txt`。再分发源码或安装包时须保留来源说明与完整 Apache-2.0 文本（见 [lib/assets/OpenCC-LICENSE.txt](lib/assets/OpenCC-LICENSE.txt)）；离线同步脚本见 [scripts/prepare_opencc.ps1](scripts/prepare_opencc.ps1)。
- **`flutter_search_bar` `3.0.0`**（上游：`https://github.com/ArcticZeroo/flutter-search-bar`）：源码与二进制再分发时须完整保留原版权声明、三项再分发条件及免责条款，原文见 [third_party/flutter_search_bar/LICENSE](third_party/flutter_search_bar/LICENSE)：

```text
Copyright (c) 2017, Spencer.
All rights reserved.
Redistribution and use in source and binary forms, with or without modification,
are permitted subject to the conditions and disclaimer in
third_party/flutter_search_bar/LICENSE.
```

> 注：上游原文件 `third_party/flutter_search_bar/LICENSE` 保留了模板占位符 `<organization>` 与 `<COPYRIGHT HOLDER>`，此处按原样引用而不修改原文。

- **Flutter `3.38.4` 官方模板（`66dd93f9a27ffe2a9bfc8297506ce066ff51265f`）**：上述与本地 Flutter `3.38.4` 模板逐字节一致的文件适用 Flutter SDK 的 BSD 3-Clause 许可（`Copyright 2014 The Flutter Authors. All rights reserved.`）。另有 `web/icons/Icon-maskable-192.png` 与 `web/icons/Icon-maskable-512.png` 外观为 Flutter 标志、对应 `.img.tmpl` 模板槽位，但离线状态下无法仅凭本地 SDK 逐字节确认其来源。

## 2. Dart / Flutter 依赖清单（来自 `pubspec.yaml` 与 `pubspec.lock`）

仓库通过 [pubspec.yaml](pubspec.yaml) 声明直接依赖，并在 [pubspec.lock](pubspec.lock) 中锁定全部直接与传递依赖的具体版本。由于 `pubspec.lock` **不包含**各包的许可类型或版权文本，本节仅列出已声明的直接依赖名称；对外分发安装包前，必须在具备依赖缓存的环境中按 [pubspec.lock](pubspec.lock) 逐项采集全部直接与传递依赖的完整 `LICENSE`/`NOTICE`。

- **直接运行依赖（`pub.dev`）**：`another_xlider`、`archive`、`clipboard`、`convert`、`crypto`、`cupertino_icons`、`event`、`file_picker`、`flutter_colorpicker`、`flutter_inappwebview`、`flutter_secure_storage`、`flutter_styled_toast`、`flutter_svg`、`html`、`http`、`intl`、`modal_bottom_sheet`、`path`、`path_provider`、`permission_handler`、`photo_view`、`sqflite`、`sqflite_common_ffi`、`window_manager`、`zoomable_positioned_list`。
- **直接本地路径依赖**：`flutter_search_bar`（见第 1 节）。
- **直接开发依赖（`pub.dev`）**：`flutter_lints`。
- **Flutter SDK 依赖**：`flutter`、`flutter_test`、`integration_test` 及 SDK 传递包（Flutter 版本见 [.fvmrc](.fvmrc)）。
- **传递依赖**：全部锁定包名与版本以 [pubspec.lock](pubspec.lock) 为准。

## 3. 字体、图标与平台/工具链依赖

- **启动图标**：跨平台启动图标与 `lib/assets/icon.png` 均由 [scripts/build_launcher_icons.py](scripts/build_launcher_icons.py) 仅使用 Python 3 标准库独立生成，不含第三方受版权素材。
- **字体**：仓库不含自定义字体文件；打包时涉及的图标字体来自 Flutter SDK（`uses-material-design: true`）与 `cupertino_icons` 包，其许可随上游 SDK 与依赖一并核验。
- **平台构建与原生依赖**：
  - Android 构建配置（[android/settings.gradle.kts](android/settings.gradle.kts)、[android/app/build.gradle.kts](android/app/build.gradle.kts)、[android/gradle/wrapper/gradle-wrapper.properties](android/gradle/wrapper/gradle-wrapper.properties)）声明了 Gradle、Android Gradle Plugin、Kotlin Android Plugin 与仅用于单元测试的 `junit`，以及各 Flutter 插件在构建时引入的原生依赖（仓库未跟踪 Gradle/CocoaPods 锁文件，需按实际构建产物采集）。
  - 桌面端在 `pubspec.yaml` 中配置 `sqlite3` 使用系统库（Windows 指向 `winsqlite3`）。
  - Android 匿名 JM 元数据查询使用 `io.github.jukomu:jmcomic-api`、`jmcomic-core` 与 `jmcomic-android-support` `v1.1.15`（MIT，Copyright (c) 2025 JUKOMU；上游：[JMComic-Api-Java](https://github.com/JUKOMU/JMComic-Api-Java)）。`webp-imageio` 已从 Android 运行依赖排除。传递运行依赖 `jsoup` `1.17.2` 与 `slf4j-api` / `slf4j-nop` `2.0.12` 为 MIT；`commons-lang3` `3.18.0`、OkHttp/Okio `4.12.0`/`3.6.0`、Gson `2.13.2`、Error Prone annotations `2.41.0`、Kotlin stdlib `1.8.21`/`1.9.10`、JetBrains annotations `13.0` 及 Android `desugar_jdk_libs_nio` `2.1.4` 为 Apache-2.0。MIT 文本、Commons Lang NOTICE 与共用 Apache-2.0 文本保留于 [`third_party/jm_metadata/`](third_party/jm_metadata/)，作为应用许可资源随包提供。`HongShi2333/jmcomic-next`（[上游](https://github.com/HongShi2333/jmcomic-next)，GPL-3.0）仅作集成参考，未复制其源码。
  - 初始提交曾误跟踪的旧 Gradle 构建诊断网页已从当前工作树移除，不再进入公开源码导出或运行产物（仅私有 Git 历史另行留存）。
- **辅助脚本与 CI 打包工具（不打入 Android APK）**：
  - [scripts/site_probe/pyproject.toml](scripts/site_probe/pyproject.toml) 与 [scripts/site_probe/uv.lock](scripts/site_probe/uv.lock) 声明了站点探测脚本的 Python 依赖（以 `patchright` 为主及其传递包）。
  - [.github/workflows/Build.yml](.github/workflows/Build.yml) 的 Linux 构建仅使用系统 `tar` 打包，不再下载外部 `appimagetool`。私有发布工作流仅在维护者显式配置固定 HTTPS 地址与 SHA-256 校验值并通过校验后，才在 Linux 发布任务中使用外部 `appimagetool`。该私有工作流不包含在公开源码包中。

## 4. 维护与对外分发前核查步骤

1. **保持原始许可文件不变**：更新 OpenCC 词典或 `third_party/` 组件时，完整保留其原始 `LICENSE`/`NOTICE`。
2. **保持应用内展示同步并补齐剩余依赖许可**：应用设置页（[lib/screens/settings_screen.dart](lib/screens/settings_screen.dart)）已通过 [lib/configs/third_party_licenses.dart](lib/configs/third_party_licenses.dart)（基于 `LicenseRegistry` 与 `showLicensePage`）提供离线「第三方许可」入口，按需加载并展示随包附带的 OpenCC（[lib/assets/OpenCC-LICENSE.txt](lib/assets/OpenCC-LICENSE.txt)）、`flutter_search_bar`（[third_party/flutter_search_bar/LICENSE](third_party/flutter_search_bar/LICENSE)）及上述 JM Android 元数据组件与依赖（[third_party/jm_metadata/](third_party/jm_metadata/)）许可；共用许可按组件名分别关联，Commons Lang NOTICE 单独展示，并注明不构成本应用整体授权。对外分发二进制包前，仍需在具备依赖解析环境的构建流程中补齐其余外部 Dart 与原生依赖的完整许可文本，并在应用内许可页或发行包中完整提供。
3. **变更同步**：每次调整 `pubspec.yaml`、`pubspec.lock`、`third_party/`、`lib/assets/` 或平台构建/打包工具依赖后，同步复核本文件与 [PROVENANCE.md](PROVENANCE.md)。
