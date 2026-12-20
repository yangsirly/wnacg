# 贡献指南

感谢你为 wnacg 提交问题、改进建议或代码。请先阅读根目录的 [README.md](README.md)、[SECURITY.md](SECURITY.md) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 项目范围

- 应用以 Android 体验为优先，保持阅读、下载、离线使用和账号功能稳定。
- 广告位、统计埋点、远端营销配置、客户端会员墙和静默扣费不属于项目目标。
- 可选功能放在「设置 → 实验室」，默认关闭，不改变基础功能的权限和确认流程。
- 不要提交真实账号、Cookie、Token、个人书架、阅读历史、下载文件、签名密钥或本机绝对路径。
- 不要提交自动扣除 AI 额度、自动参与众筹、强制更新或绕过站点确认的实现。

## 本地开发

项目使用 Flutter。请根据 [.fvmrc](.fvmrc) 准备对应版本的 Flutter、Dart、JDK 和 Android SDK。

```sh
flutter pub get
flutter analyze --no-fatal-infos
flutter test
```

修改 Dart 文件后只格式化改动文件：

```sh
dart format path/to/changed_file.dart
```

本地构建 Android ARM64 包：

```sh
flutter build apk --release --target-platform android-arm64 --tree-shake-icons
```

本地构建包可能使用开发环境签名，不能当作正式发布包覆盖安装。

## 测试要求

- 测试必须使用离线样本、模拟桩或你本人有权使用的测试账号。
- 不要在测试中提交真实收藏、AI 生成、众筹投入或其他不可逆站点操作。
- 先运行受影响模块的定向测试，再根据改动范围扩大验证。
- 失败测试要保留并修复实现或说明环境原因，不要通过降低断言、吞异常或删除用例制造通过。
- 提交说明中区分离线测试、模拟器测试、真机测试和真实站点测试。

## 代码和界面约定

- 保持单主线维护，实验功能通过设置入口启用，不复制一套应用界面。
- 优先减少无效网络请求、重复图片解码和不必要的 rebuild。
- 触控区域应足够大，加载失败要有明确反馈，异步任务不能静默失败。
- 改动保持聚焦，避免顺手重构无关模块。
- 新增依赖、字体、图片或原生组件时，补充 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和随附许可文件。

## 提交 Issue 和 Pull Request

Issue 请包含版本、设备架构、系统版本、复现步骤、预期结果和实际结果。日志和截图必须先移除账号、Cookie、Token、个人链接及其他私人内容。

Pull Request 请说明改动动机、涉及文件、测试命令、测试结果和已知限制。安全问题请按 [SECURITY.md](SECURITY.md) 的方式反馈，不要在公开 Issue 中发布利用细节。
