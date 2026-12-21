# wnacg

面向 Android 的轻量漫画阅读器，重点是稳定阅读、快速加载和清晰的本地管理。应用通过用户选择的 HTTPS 站点访问公开内容，支持在线阅读、离线下载和站点账号功能。

## 主要功能

- 首页、更新、排行和我的书架四个入口
- 分类浏览、关键词搜索、榜单浏览和站点收藏夹管理
- 详情页封面、标签、章节和预览图
- 竖向连续阅读与横向逐页阅读，分别记忆阅读方向和阅读模式
- 长按临时放大、双指缩放、页码进度、音量键翻页和下一章衔接
- 阅读历史只记录真正打开阅读器的作品
- 稍后再看、阅读清单、下载管理和本地备份
- 批量下载、断点恢复以及 ZIP、CBZ、PDF 导出
- 站点已有的 AI 翻译与 AI 上色结果查看
- 上色众筹的额度和预计消耗提示，提交前需要手动确认

## 阅读和加载体验

应用优先加载当前内容，并根据网络环境预取后续列表和图片。网络失败时会自动进行有限次数的重试，同时保留页码和当前阅读位置。缓存、下载和阅读历史保存在本机，退出账号不会自动删除这些本地数据。

阅读器默认使用适合手机的竖向连续模式。横向模式默认逐页翻页。两种方向的模式设置独立保存，可以在阅读设置中调整动画、预加载和图片质量。

## 实验室功能

在「设置 → 实验室」中可以按需开启以下功能：

- 阅读偏好和标签反馈
- 发现筛选规则
- 画师关注
- 推荐列表和阅读清单分享
- 其他正在验证的本地功能

实验功能默认关闭，不影响基础浏览、阅读、下载和站点收藏。

## 数据与隐私

- 网络请求只发送到应用内选择的 HTTPS 站点
- 不包含广告位、统计埋点、远端营销配置或客户端会员墙
- 登录会话按站点来源隔离保存在系统安全存储中，不写入日志
- 阅读历史、设置、下载记录和缓存保存在本机应用目录
- 本地备份使用 JSON 文件导出，不包含账号凭据、站点收藏、下载文件或缓存
- 应用不会自动上传本地备份，也不会在后台扫描账号内容

## 安装与更新

当前公开版本为 **v1.0.2+64**，Android 包名为 `opensource.wnacg`，提供 ARM64 安装包。

- [GitHub Release v1.0.2+64](https://github.com/yangsirly/wnacg/releases/tag/v1.0.2%2B64)
- [直接下载 ARM64 APK](https://github.com/yangsirly/wnacg/releases/download/v1.0.2%2B64/wnacg-v1.0.2%2B64-arm64.apk)
- [下载源码压缩包](https://github.com/yangsirly/wnacg/releases/download/v1.0.2%2B64/wnacg-source-v1.0.2+64.zip)
- [SHA-256 校验文件](https://github.com/yangsirly/wnacg/releases/download/v1.0.2%2B64/SHA256SUMS.txt)

当前 APK 文件为 `wnacg-v1.0.2+64-arm64.apk`，SHA-256 为 `e1aaa690e17585dec7d277a4fa77e2247c461aa6d0fbf329fba504c500193299`。

应用内可以在「设置 → 软件版本」手动检查 GitHub Releases。应用只会下载已发布的 ARM64 APK，校验 SHA-256 后调起 Android 系统安装确认，不会静默安装。覆盖更新要求安装包使用同一签名。

## 从源码运行

需要 Flutter SDK、Android SDK 和对应的 Android 构建工具。准备好环境后，在仓库根目录执行：

```powershell
flutter pub get
flutter analyze
flutter build apk --release --target-platform android-arm64
```

公开版本的构建产物以 GitHub Release 为准。本地构建包可能使用开发环境签名，不应直接用于覆盖正式安装包。

## 许可与第三方组件

本仓库暂未声明统一的整体开源许可证。仓库中的第三方组件、Flutter 模板资源和相关许可文件以 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 及各组件随附的原始许可文件为准。提交代码前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)，安全问题请参考 [SECURITY.md](SECURITY.md)。

