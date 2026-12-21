# 公开发布准备

本文只描述从私有 `main` 准备公开源码和 Android Release 的流程。当前仓库仍然是私有的，本文不表示已经取得所有代码授权，也不授予项目整体许可证。

## 当前阻塞

- `PROVENANCE.md` 记录的早期代码来源和授权链仍需由维护者核实。
- `THIRD_PARTY_NOTICES.md` 还需要完成直接依赖和原生依赖的许可证复核。
- 公开安装包必须使用独立保管的正式发布密钥。当前本地验收包使用测试密钥，不能上传为公开安装包。
- 公开前应使用 `scripts/prepare_public_source.ps1` 生成干净源码包，并由另一位审阅者检查清单和链接。

## 源码包

在准备公开的提交上运行：

```powershell
pwsh -NoProfile -File .\scripts\prepare_public_source.ps1 -Commit HEAD
```

脚本只写入被 Git 忽略的 `build/public-release/`，会排除本地协作文档、设备验收记录、构建产物和当前尚未审阅的自动发布工作流。它会检查必需入口文件、仓库内 Markdown 相对链接，并写出源码包、文件清单和 SHA-256。脚本失败时不会生成可交付包。

## GitHub Release

首个公开版本应先创建 Draft Release，上传经过正式签名的 ARM64 APK、SHA-256 清单和变更说明，完成人工检查后再点击发布。不要把 Source code 压缩包当作 APK，也不要让工作流自动公开 Release、自动向社区发消息或静默复用旧资产。

当前源码构建版本为 **1.0.2**，对应 Android `versionCode` **65**（公开首版为 **1.0.0** / `versionCode` **56**）。`v1.0.2+65` 的正式 GitHub Release 尚未发布，当前不记录该版本的正式 APK 文件名或 SHA-256 校验值；发布后以实际 Draft Release 上传的 ARM64 APK、源码包和 `SHA256SUMS.txt` 为准。Android 的 `versionCode` 需要保持递增。因为已有安装使用过 `55`，若仍使用同一包名和签名，后续公开版本必须使用 `56` 或更高，否则 Android 会把它判定为降级包。只有另起包名并接受无法覆盖旧安装时，才可以把 `versionCode` 重置为 `1`。

## 应用内更新

第一版已在「设置 → 软件版本」接入手动更新。客户端请求公开 GitHub Releases API，只接受非草稿、非预发布版本，寻找文件名包含 `arm64` 或 `arm64-v8a` 的正式 APK，以及同名 `.sha256`、`.sha256sum` 或标准 `SHA256SUMS` 校验文件，下载到应用专用目录后校验哈希，再通过 Android 系统安装确认页面调起安装。首次安装更新需要用户允许该应用请求安装未知来源应用。应用不会在启动时联网，也不会后台轮询。

Release 的 tag 建议使用 `v1.0.2+65` 这种形式，把展示版本和 Android build number 一起写入，确保同一展示版本的后续构建也能被正确比较。

当前私有发布工作流已经按完整版本号生成 tag，Android 只构建 `arm64-v8a`，资产名格式为 `wnacg-v<version>-arm64.apk`（例如 `wnacg-v1.0.2+65-arm64.apk`），并在同一 Draft Release 上传 `SHA256SUMS.txt`。工作流仍需维护者手动触发和配置正式签名密钥，发布前还要由维护者人工检查并点击发布。

更新实现会限制 GitHub 仓库和 Release 资产路径，拒绝其他主机的下载地址。下载失败、代理不可用、权限被拒绝、文件过大、校验不一致或系统签名不一致时停止安装并保留当前版本。

应用内更新仍需要维护者发布正式签名 APK、更新 SHA-256 和 Release 说明。GitHub 只提供托管和下载，不替项目保管 Android 发布密钥，也不能替客户端验证一个没有签名和哈希的文件。

## 生成正式 Android 签名

发布密钥只生成一次，之后所有同包名的正式版本都必须继续使用它。不要使用仓库内的 `debug.keystore`，不要把 keystore、密码、Base64 文件或密码写入 Git。

在 Windows PowerShell 中运行下面的命令。`keytool` 会交互式询问 keystore 密码、密钥密码和证书信息：

```powershell
$keystore = Join-Path $env:USERPROFILE 'wnacg-release.jks'
& keytool -genkeypair -v -storetype JKS `
  -keystore $keystore `
  -alias wnacg-release `
  -keyalg RSA -keysize 4096 -validity 10000
```

生成后应把 JKS 文件复制到至少两个离线安全位置。丢失它会导致以后无法更新同包名应用。建议单独记录下面三项，密码不要写进项目文件：

- keystore 文件路径
- keystore 密码
- alias `wnacg-release` 及密钥密码

GitHub Actions 使用以下仓库 Secret 和 Variable：

```powershell
$base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($keystore))
$base64 | gh secret set KEY_FILE_BASE64 --repo yangsirly/wnacg
gh secret set KEY_PASSWORD --repo yangsirly/wnacg
gh secret set KEY_STORE_PASSWORD --repo yangsirly/wnacg
gh variable set KEY_ALIAS --body 'wnacg-release' --repo yangsirly/wnacg
```

执行 `gh secret set KEY_PASSWORD` 和 `gh secret set KEY_STORE_PASSWORD` 时，按提示输入密码。不要把密码放进 `--body`、PowerShell 历史或聊天记录。完成后在 GitHub 的 **Settings → Secrets and variables → Actions** 中只核对名称，不查看或复制 Secret 内容。

配置完成后，在 GitHub 的 **Actions → Release → Run workflow** 手动运行。工作流会先完成分析和测试，再构建 ARM64 APK，使用这些 Secret 签名，并拒绝 Debug 证书。首次运行建议保留 Draft Release，下载 APK 后用 `apksigner verify --print-certs` 核对证书摘要，再人工点击发布。

当前手机上的 +55 使用 Debug 证书。Android 不允许新的正式证书直接覆盖这个安装。首次公开安装需要先卸载开发包，或者把公开版换成全新的 application ID。卸载会删除应用私有数据，需先导出可恢复的本地数据。之后所有正式版本都必须使用同一份正式 keystore，不能重新生成一份替代它。
