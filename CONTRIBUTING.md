# 贡献指南

欢迎参与维护和改进本项目。提交问题或代码前，请先了解以下范围、分支约定与本地验证步骤。

## 贡献前提与红线

- **独立第三方定位**：本项目与任何漫画站点及其运营方均相互独立，不接入推广外链、广告位、追踪脚本或远端营销配置。
- **来源与使用限制**：根目录当前无整体开源许可文件，改动与分发边界以 [PROVENANCE.md](PROVENANCE.md) 为准。请勿自行添加未经核实的开源协议声明或品牌归属声明。
- **不接受的改动**：客户端会员墙、赞助解锁、广告入口、强制更新、未经二次确认的 AI 额度自动消耗或自动积分兑换，以及任何包含真实用户数据或凭据的文件。
- **严禁提交敏感信息**：不要向仓库提交签名密钥（如 `*.jks`、`*.keystore`、`key.properties`）、安装包产物、真实 Cookie、账号密码、个人浏览历史、收藏列表或本机绝对路径。

## 单主线与统一应用

- 仅在 `main` 维护统一应用，以 Android 体验为先。不新增副本、分支或 worktree，不再采用双分支同步流程，详见 [维护约定](docs/BRANCHES.md)。
- 保留官网常规浏览、账号、收藏管理、站点 AI、下载与离线能力。可选功能从「设置 → 实验室」进入，不改变常规功能的账号、额度与确认规则。发现采集默认关闭，需用户主动开启；其他可选推荐流程由用户主动发起。
- 我的书架顶栏只用一个收藏夹选择器切换与管理，另设阅读历史、我的清单与下载入口。历史仅在打开阅读器时记录，支持阅读进度筛选。我的清单包含稍后再看、标签整理及已有导入与分享。
- 改动保持聚焦并保留现有内容；提交前请自行复核变更。

## 首次本地开发准备

本地开发、静态分析、离线测试与自测打包**无需站点账号，也无需配置任何发布签名密钥**。

1. 安装 Flutter `3.38.4`（见 [.fvmrc](.fvmrc)，含 Dart `^3.10.3`，见 [pubspec.yaml](pubspec.yaml)）、JDK 17 或兼容版本（见 [android/app/build.gradle.kts](android/app/build.gradle.kts)）及 Android SDK。无需 Rust 工具链。
2. 运行 `flutter doctor` 确认 Android 工具链就绪，再运行 `flutter pub get` 拉取依赖。
3. 遵循 [analysis_options.yaml](analysis_options.yaml) 中的 `flutter_lints` 规则；仅格式化自己修改的 Dart 文件（`dart format <改动的文件>`），保持改动聚焦。
4. 如改动词典、第三方组件或依赖，请保留原许可文件（如 [lib/assets/OpenCC-LICENSE.txt](lib/assets/OpenCC-LICENSE.txt) 与 [third_party/jm_metadata/](third_party/jm_metadata/)），同步更新 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，并在涉及随包许可资产时同步核对 [pubspec.yaml](pubspec.yaml) 与 [lib/configs/third_party_licenses.dart](lib/configs/third_party_licenses.dart)。

## 本地验证与定向测试

日常修改优先验证受影响模块，重大整合或发布前再执行全量离线回归。以下命令按授权范围执行。所有自动化测试必须使用离线脱敏样本或模拟桩，禁止使用真实账号凭据、个人书架数据，也禁止触发真实站点写入、AI 扣费或众筹投入。

```sh
# 静态分析（与工作流门禁一致，拦全部错误与警告；如需查看全部 info 提示可去掉 --no-fatal-infos）
flutter analyze --no-fatal-infos

# 1. 启动、导航与主界面
flutter test test/offline_startup_test.dart test/home_and_nav_test.dart test/app_navigation_flow_test.dart

# 2. 详情页、预览、标签与标题交互
flutter test test/comic_detail_overview_layout_test.dart test/comic_detail_tag_chip_test.dart test/comic_detail_selectable_title_test.dart test/frontend_detail_preview_test.dart

# 3. 列表、排行书签与分页
flutter test test/pager_test.dart test/frontend_rank_state_test.dart test/feed_prefetch_test.dart

# 4. 阅读器、手势与失败回退
flutter test test/reader_flow_test.dart test/reader_numbered_failure_test.dart test/reader_press_zoom_test.dart test/directional_reader_type_test.dart

# 5. 账号会话隔离、登录页策略与收藏兼容
flutter test test/account_test.dart test/site_login_screen_test.dart test/site_login_android_wiring_test.dart test/favorites_compat_test.dart

# 6. AI 翻译/上色状态、额度提示与众筹保护
flutter test test/ai_test.dart test/ai_quota_test.dart test/ai_color_pool_test.dart test/ai_reader_test.dart

# 7. 下载、导出、历史与缓存
flutter test test/downloads_test.dart test/export_test.dart test/history_test.dart test/cache_test.dart

# 8. 通知提醒、导出路径与设置页随包许可
flutter test test/download_foreground_notice_test.dart test/export_path_policy_test.dart test/settings_licenses_and_session_test.dart
```

### Android 原生单元测试说明

[android/.gitignore](android/.gitignore) 忽略了 `gradlew`、`gradlew.bat`、`gradle-wrapper.jar` 与 `local.properties`。因此从干净源码开始时，**必须先执行一次 Flutter Android 配置或构建**（例如 `flutter build apk --config-only --debug --flavor stable`），让 Flutter 自动生成 Gradle 包装脚本与本地属性文件后，再在 `android` 目录运行原生单测：

```sh
# Linux / macOS（在先完成一次 flutter build apk --config-only --debug --flavor stable 之后）
chmod +x android/gradlew
cd android && ./gradlew testStableDebugUnitTest

# Windows PowerShell（在先完成一次 flutter build apk --config-only --debug --flavor stable 之后）
Set-Location android
.\gradlew.bat testStableDebugUnitTest
```

如本机内存较小，可在个人用户级 Gradle 配置目录（`GRADLE_USER_HOME`）中下调堆内存上限，无需改动仓库跟踪的 [android/gradle.properties](android/gradle.properties)。

提交说明中请明确区分「离线单测/组件测」与「真机/真实站点实测」，未完成真机或发布包验证的事项请如实标明。

## 工作流现状与发布限制

- [.github/workflows/CI.yml](.github/workflows/CI.yml) 会在推送至 `main` 或手动触发（`workflow_dispatch`）时**自动运行**：在 `ubuntu-latest` 上并行执行 `static-and-hygiene`（敏感签名文件检查，拦截被跟踪的 `*.jks` / `*.keystore` / `key.properties`、`scripts/github_release.sh` 的 `bash -n` 与 `shellcheck` 检查，以及 `flutter analyze --no-fatal-infos`）、2 分片 `flutter-test` 矩阵（全量离线 `flutter test`，无跳过文件）、`python-tests`（固定版本 `ruff check` 以及若存在则运行 `test/github_release_test.py` 与 `server/cloud_sync` 测试）以及 `android-unit-tests`（Android 原生单元测试 `./gradlew testStableDebugUnitTest` 与 Android Lint `./gradlew lintStableDebug`），并通过 `ci-pass` 汇总状态供分支保护使用。该工作流仅使用离线检查，不需要站点凭据或发布签名密钥。
- [.github/workflows/Build.yml](.github/workflows/Build.yml) 仅支持手动触发（`workflow_dispatch`），用于多平台开发/测试构建：先通过共享校验工作流并行运行前置门禁任务 `static-and-hygiene`、`python-tests`、`android-unit-tests` 和全量 2 分片 `flutter-test` 矩阵，再并行构建五平台产物（在 Android 任务构建后运行 `./gradlew testStableDebugUnitTest` 并上传测试签名包 `app-debugsigned-<Flutter版本>-android.apk`，macOS 校验并打包通用双架构镜像 `macos-universal.dmg`）。
- 私有发布工作流 `Release.yml` 同样仅支持手动触发（`workflow_dispatch`），先通过共享校验工作流并行运行前置只读门禁 `static-and-hygiene`、`python-tests`、`android-unit-tests` 和全量 2 分片 `flutter-test` 矩阵，构建阶段在 Android 构建后运行 `./gradlew testStableDebugUnitTest`，上传阶段汇总五平台产物生成统一 `SHA256SUMS.txt`。这些内部发布文件不包含在公开源码包中。
- **发布前提与凭据边界**：`Release.yml` 的 Android 正式重签依赖维护者在仓库外部配置的发布签名密钥、口令与别名，Linux 正式 AppImage 打包依赖外部配置的固定版本打包工具地址与 SHA-256 校验值；上述配置仅用于受控发布，**本地开发与 PR 验证不需要这些配置**。
- 自动 CI 仅覆盖离线分析与单元测试，**不代表已完成真机验证或五平台发布打包**。提交 Pull Request 时仍请如实列出本机已运行的检查命令及未验证范围。

## 提交 Issue 与 Pull Request

- **缺陷报告**：写明当前版本（见 [pubspec.yaml](pubspec.yaml)）、系统与设备架构、稳定复现步骤、预期与实际现象；贴图或日志前请先去除账号、Cookie 与个人记录。
- **Pull Request**：说明改动动机、涉及文件、本机实测命令与结果，以及已知限制。
- **安全与隐私问题**：请先阅读 [SECURITY.md](SECURITY.md)，避免在公开讨论区贴出敏感利用细节。
