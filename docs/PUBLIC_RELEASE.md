# 发布、安装与源码核验

## 查找正式发行版

Android 正式发行版以[最新 GitHub Release](https://github.com/yangsirly/wnacg/releases/latest)为准。仓库 `main` 分支是持续变化的源码，`pubspec.yaml` 中的版本号说明源码版本，不代表对应版本已经发布。正式 APK、源码与测试构建产物不是同一类文件，不要把测试包当作正式更新包。

Release tag 使用 `v<semver>+<build>` 标识版本和构建号。正式 ARM64 APK 使用 `wnacg-v<semver>-arm64.apk` 命名，例如 `wnacg-v1.2.3-arm64.apk`。`SHA256SUMS.txt` 只将实际上传的文件名对应到其 SHA-256 值。它不以 tag 作为文件名，也不表示必须额外上传 `.idsig` 文件。`.idsig` 不是 APK。历史 APK 资产可能在文件名中带构建号，应以 Release 页面实际列出的文件为准。

## 校验与安装

1. 从正式 Release 页面下载 APK 和 `SHA256SUMS.txt`，确认两者属于同一 Release，并核对 tag、说明和文件名。
2. 按清单中 APK 的准确文件名核对 SHA-256。哈希可帮助发现文件损坏或不匹配，但不能单独证明 APK 的来源或签名身份。需要进一步确认时，应将 APK 签名证书与可信的正式版本或其他可信来源提供的信息比对。
3. 使用 Android 系统安装确认完成安装。Android 可能要求允许所用安装程序安装未知来源应用。应用内手动更新也会先核验下载文件的哈希，再请求系统安装确认。
4. 原位更新前，确认新 APK 与已安装应用的 application ID 相同、签名证书一致，且 Android `versionCode` 更高。条件不满足时，Android 不会将其作为正常覆盖更新安装。不要用测试构建替代正式资产。

## 核验源码与许可信息

将 Release 对应的源码 tag 或提交与公开源码进行比对。当前 `main` 分支会变化，不能单独作为某个发行版的固定源码记录。核对 `pubspec.yaml` 中的源码版本，并结合 Release 说明和资产校验清单检查。

在使用或再分发源码前，应检查来源记录和适用的组件许可。仓库没有声明适用于整个项目的单一许可证。请查看 [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) 及第三方组件各自附带的许可文件。声明文件不能替代对各组件及源码贡献授权情况的核实。如有来源或许可疑问，应先解决再分发。
