# 发布与应用内更新

## 当前公开版本

当前公开版本为 **v1.0.0+56**，Android 包名为 `opensource.wnacg`，提供 ARM64 APK。

- [Release 页面](https://github.com/yangsirly/wnacg/releases/tag/v1.0.0%2B56)
- [ARM64 APK](https://github.com/yangsirly/wnacg/releases/download/v1.0.0%2B56/wnacg-v1.0.0%2B56-arm64.apk)
- [源码压缩包](https://github.com/yangsirly/wnacg/releases/download/v1.0.0%2B56/wnacg-source-19578ff98059.zip)
- [SHA-256 清单](https://github.com/yangsirly/wnacg/releases/download/v1.0.0%2B56/SHA256SUMS.txt)

## 发布要求

1. 先完成定向测试、静态分析、Android 构建和 APK 验包。
2. 发布包必须使用独立保管的正式 Android 签名密钥，不能使用调试签名。
3. Release 同时提供 APK、SHA-256 清单和简短变更说明。
4. 发布后核对包名、版本号、ABI、签名摘要、文件哈希和下载链接。
5. 丢失签名密钥后无法覆盖更新同包名应用，密钥和密码不得提交到仓库或上传到 Release。

## 应用内更新

应用在「设置 → 软件版本」提供手动检查。更新器只接受已发布的非草稿、非预发布 Release，下载 ARM64 APK 后校验 SHA-256，再调起 Android 系统安装确认。首次使用可能需要允许应用安装未知来源应用。

应用不会启动时自动联网检查，也不会后台轮询或静默安装。下载失败、代理不可用、文件过大、哈希不一致或系统签名不匹配时会停止安装并保留当前版本。

## 本地构建

```powershell
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release --target-platform android-arm64 --tree-shake-icons
```

本地构建可能使用开发环境签名，只适合开发和测试。正式版本应从 GitHub Release 获取。
