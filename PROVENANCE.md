# 代码来源与使用边界

本文记录当前仓库可核实的来源事实、第三方材料与公开分发边界，不授予任何许可，不设定整体开源协议，也不构成法律意见或权利结论。

## 1. 实现沿革与来源边界

本项目基于既有的 WAX Flutter 客户端代码继续开发。本地 Git 历史始于初始提交 `160f422`（提交说明为重命名并初始化 `wnacg`）。该提交仅能作为本地对照基线，无法证明上游完整提交历史、全部原始作者或授权链。

| 模块 | 当前实现与来源概况 |
| --- | --- |
| 核心业务 | 站点访问、HTML 解析、会话、收藏、缓存、历史、下载与导出等逻辑已改写为 Dart，集中在 `lib/backend/`，不再包含旧 Rust 核心与桥接代码。 |
| 客户端界面与配置 | 已对导航、详情、榜单、阅读与设置等模块持续改造，但 `lib/screens/` 与 `lib/configs/` 中仍有部分沿用自初始提交的页面、通用组件和配置（例如部分阅读设置、自定义主题管理与编辑页、计算器伪装页等）。 |
| 平台工程与原生通道 | `android/`、`ios/`、`macos/`、`linux/`、`windows/`、`web/` 包含大量未改动的 Flutter 官方模板骨架，也包含模板渲染文件、沿用或改写的原生入口（如 Android/iOS 原生通道与服务），以及后续新增的 Android 刷新率策略、原生辅助与单元测试。 |
| 启动图标与静态资源 | 跨平台应用启动图标（Android、iOS、macOS、Windows 及用于 Linux 打包的 `lib/assets/icon.png`）已替换为由 [scripts/build_launcher_icons.py](scripts/build_launcher_icons.py) 使用 Python 3 标准库独立绘制的开卷书本图标；无引用的旧 `lib/assets/error.png` 已移除，错误页面改用内置 Material 图标。 |
| 字体 | 仓库不含自定义字体文件，`pubspec.yaml` 未声明自定义 `fonts`；界面依赖系统字体、Flutter SDK 图标字体（`uses-material-design: true`）以及 `cupertino_icons` 包。 |
| 外部站点 | 客户端与所访问站点相互独立，站点账号、内容访问与 AI 额度适用站点自身规则。 |

如需查看当前分支与初始提交的具体差异，可直接在本地执行只读命令 `git diff --stat 160f422 -- lib/ android/ ios/ macos/ linux/ windows/ web/`。代码变动比例不能用来推断原创程度，也不能替代权利核查。

## 2. 模板资源、已知不确定项与平台遗留项

- **已与 Flutter `3.38.4` 官方模板核对的资源**：iOS 启动占位图（`ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage{,@2x,@3x}.png`）、标准 Web 图标（`web/favicon.png`、`web/icons/Icon-192.png`、`web/icons/Icon-512.png`）及各平台未改动的骨架文件，与 Flutter `3.38.4` SDK 模板逐字节一致，适用 Flutter SDK 的 BSD 3-Clause 许可（详情见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）。Android 启动背景（`launch_background.xml`）仅配置纯色背景，未引用图片。
- **尚未离线逐字节确认的资源**：`web/icons/Icon-maskable-192.png` 与 `web/icons/Icon-maskable-512.png` 外观为 Flutter 标志，对应 Flutter `flutter_template_images` 模板槽位；因本地 SDK 仅含空占位模板，离线状态下无法逐字节核实其精确来源。
- **启动图标复现校验**：可在仓库根目录运行 `python scripts/build_launcher_icons.py --check`，按解码像素与 `.ico` 内容核验全部启动图标是否与脚本一致。
- **尚待清理的平台标识与非代码产物**：
  - 各平台应用展示名与包/应用标识当前仍为 `wnacg` / `opensource.wnacg`；macOS `AppInfo.xcconfig` 与 Windows `Runner.rc` 仍保留 `opensource` 模板占位版权信息。
  - `android/app/build.gradle.kts` 的 `release` 构建配置默认使用 `debug` 签名（本地构建及 `Build.yml` 产出的 Android 包为测试签名包）；`Release.yml` 的正式签名与 Linux 打包工具均需由维护者通过仓库密钥/变量显式配置。
  - 初始提交曾带入的旧 Gradle 构建诊断报告与硬编码平台开发团队编号均已从当前工作树移除（仅私有 Git 历史另行留存，不包含在公开源码导出范围中）。

## 3. 原有使用条件与授权缺口

初始提交 `160f422:README.md` 的 “Please follow these rules” 一节对软件及其衍生版本提出以下限制（原文可通过 `git show 160f422:README.md` 查阅）：

- 仅供学习交流，个人或组织不得商用，也不得在应用商店上架。
- 适用范围包括基于该软件继续开发的版本、依赖或复用其代码且具备同类内容或功能的软件，以及直接打包的发行版。
- 不得在其他动漫或漫画应用的聊天或开发社区发布本软件信息或链接，不得向社区或群聊发送安装包（原文提及发布页链接与私聊方式，不构成可公开再分发的独立许可）。
- 涉及地区与年龄限制内容时，使用与传播须自行遵守所在地及接收地规定，并核实内容权利。

**关键授权缺口**：初始 `README.md` 曾指向根目录 `LICENSE`，但仓库初始提交及当前工作线中均不存在该文件，本地也没有可证明上游精确版本、全部权利人或书面再授权的证据。该缺口**不能**推断为自由开源、可公开分发或可商用授权；在补齐有效权利依据前，应继续遵守上述限制，也不得擅自添加整体开源协议。

## 4. 第三方材料与声明

仓库内已核验的第三方组件、模板归属与依赖清单维护在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)：

- **OpenCC `ver.1.1.9` 简繁词典**（Apache-2.0）：词典及原始许可保留在 [lib/assets/OpenCC-LICENSE.txt](lib/assets/OpenCC-LICENSE.txt)，离线同步脚本位于 [scripts/prepare_opencc.ps1](scripts/prepare_opencc.ps1)。
- **`flutter_search_bar` `3.0.0`**（BSD 3-Clause）：随仓库保留在 `third_party/flutter_search_bar/`，原始许可文件见 [third_party/flutter_search_bar/LICENSE](third_party/flutter_search_bar/LICENSE)。
- **Flutter `3.38.4` SDK 与官方模板**（BSD 3-Clause）：见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 第 1 节。
- **应用内离线展示与其余依赖**：应用设置页已提供离线「第三方许可」入口（见 [lib/screens/settings_screen.dart](lib/screens/settings_screen.dart) 与 [lib/configs/third_party_licenses.dart](lib/configs/third_party_licenses.dart)），展示随仓库附带的 OpenCC 与 `flutter_search_bar` 许可原文，并注明不构成本应用整体授权。其余 Dart/Flutter 直接与传递依赖以 [pubspec.yaml](pubspec.yaml) 和 [pubspec.lock](pubspec.lock) 为准，原生构建与辅助脚本依赖见各平台配置；仓库跟踪文件不含这些外部包的完整许可文本，仍待分发前补齐。

## 5. 对外发布前的阻塞项与最小核查步骤（供权利复核方参考）

以下阻塞项均需在对外公开分发安装包或宣布开源协议前，由独立权利复核方与维护者逐项确认：

1. **补齐代码授权链**：查明初始代码精确上游出处、权利人与原始许可文本并取得所需书面许可，或在不复用未授权代码的前提下完成替换；此前不新增根目录整体 `LICENSE`。
2. **完成剩余品牌与模板清理**：在确定独立品牌后，统一替换各平台应用名、包名/应用标识及桌面端占位版权行，核实或替换 `web/icons/Icon-maskable-*.png`，并按发布方式配置正式签名。
3. **补齐并完善第三方声明展示**：在具备依赖解析缓存的构建环境中采集全部直接、传递及原生依赖的完整 `LICENSE`/`NOTICE`，更新 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，并确认随应用内「第三方许可」页面或发行包一并完整提供。
4. **独立复核外部条款与合规边界**：另行核查目标站点条款、名称使用边界与目标地区内容规则，由有资质人员结合实际授权材料判断可分发范围。
