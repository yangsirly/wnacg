# 安全与隐私说明

本文档说明当前稳定主线（`main` 分支）客户端侧的安全边界、Android 权限实际用途、隐私处理方式以及安全问题反馈途径。

## 适用范围与状态说明

- 本项目为第三方独立客户端，与任何漫画站点及其运营方均相互独立；站点服务端漏洞、站点账号规则与内容合规问题不在本客户端维护范围内。
- 本文档描述当前源码中的客户端行为，不代表已通过外部安全审计、云端自动化发布验证或正式发布验收。
- 代码来源、当前非商业使用限制与第三方组件许可请见 [PROVENANCE.md](PROVENANCE.md) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 隐私与本地数据边界

### 1. 网络连接与线路校验

- 站点分流仅接受规范化的 HTTPS 来源（见 [lib/configs/host.dart](lib/configs/host.dart) 与 [lib/backend/account.dart](lib/backend/account.dart)），拒绝明文 HTTP、带内嵌凭据、查询参数或非法控制字符的地址。
- Android 端在 [android/app/src/main/AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) 中声明 `android:usesCleartextTraffic="false"`，禁止明文 HTTP 流量。
- 客户端不包含远端广告配置、统计埋点、会员校验或强制更新请求。

### 2. 登录会话与本机数据存储

- 站点登录 Cookie 通过 `flutter_secure_storage` 按规范化 HTTPS 来源（origin 哈希键）加密隔离存放，不跨分流转发，不写入日志。
- Android 端已禁用系统云备份与换机数据迁移（`android:allowBackup="false"`、`android:fullBackupContent="false"` 与 [android/app/src/main/res/xml/data_extraction_rules.xml](android/app/src/main/res/xml/data_extraction_rules.xml)），防止密钥与本机记录被系统自动同步。
- 设置、浏览历史与下载记录保存在独立子目录 `dart_v1/wnacg.db` 中，不会覆盖或删除旧版本未识别的数据文件。
- **已知隐私边界**：本机浏览历史与下载记录不按站点账号隔离，切换或退出站点账号时不会自动清空；共用设备请自行在历史页或下载页清理。首页一键续读不显示书名和封面。

### 3. 登录 WebView 边界

登录 WebView 仅在用户主动触发登录时创建，限制顶层导航为当前分流同源 HTTPS，拦截跨站跳转、弹窗与外部协议，并按“当前分流同源 + 必要登录验证”白名单拦截未授权第三方广告与跟踪子资源（实现见 [lib/screens/site_login_screen.dart](lib/screens/site_login_screen.dart)）。各平台能力边界如下：

- **Android / Windows**：通过请求级拦截放行同源与必要登录验证子资源、阻断未授权第三方请求；受系统 WebView 限制，无法拦截内联脚本、WebSocket、进程级 Service Worker 或同源页面内嵌内容。
- **iOS / macOS**：通过系统内容规则（`contentBlockers`）拦截第三方广告与跟踪子资源；受规则粒度限制，同样无法拦截内联脚本、WebSocket 或同源内嵌内容。
- **Linux**：当前未启用内置登录 WebView。

### 4. AI 操作与防误扣保护

- 阅读器默认展示原图，不预拉取 AI 结果，不自动提交生成任务，也不自动兑换积分或自动投入众筹。
- 提交站点 AI 翻译、AI 上色或参与/发起上色众筹前，客户端展示站点返回的额度与预计消耗信息并要求用户明确二次确认；额度或消耗不明时不提交。

## Android 权限清单与触发时机

客户端全部 Android 权限声明位于 [android/app/src/main/AndroidManifest.xml](android/app/src/main/AndroidManifest.xml)，当前实际触发条件如下：

| 权限 / 属性 | 触发时机与用途 | 拒绝后的影响 |
| --- | --- | --- |
| `INTERNET` | 加载在线列表、详情、图片、收藏与下载时直连选定的 HTTPS 站点 | 无法访问在线内容；已下载内容与本机历史仍可离线查看 |
| `MANAGE_EXTERNAL_STORAGE`（所有文件访问权限，高敏感） | **仅在用户主动导出下载作品**（「我的书架 → 本地下载 → 导出」）选择目标文件夹前触发（见 [lib/screens/exporting_screen.dart](lib/screens/exporting_screen.dart) 与 [lib/backend/export_path_policy.dart](lib/backend/export_path_policy.dart)），**仅适用于已确认的 Android 11 及以上（API ≥ 30）**，用于将 ZIP / CBZ / PDF 写入经校验的 Android 共享存储目录；若无法识别系统版本（`sdkInt <= 0`），按失败关闭处理，**不申请任何存储权限**并直接提示重试；日常浏览、缓存与应用内下载不会请求该权限 | 权限被拒绝或无法确认系统版本时均中止本次外部导出，不影响在线浏览、应用内下载与离线阅读 |
| `READ_EXTERNAL_STORAGE` / `WRITE_EXTERNAL_STORAGE`（限 `maxSdkVersion="29"`）与 `requestLegacyExternalStorage="true"` | 仅在已确认的 Android 10 及以下（`1 ≤ API ≤ 29`）执行上述外部导出流程时申请传统存储读写权限 | 同上，仅中止本次外部导出 |
| `POST_NOTIFICATIONS`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_DATA_SYNC` | 仅用于下载进行中的状态栏常驻进度提醒（见 [lib/configs/download_foreground_notice.dart](lib/configs/download_foreground_notice.dart)）；Android 13 及以上（API ≥ 33）**仅在用户在设置中手动开启「下载时使用常驻提醒」时**请求通知权限；开始或恢复下载时仅静默检查已有权限，不主动弹窗申请，也不改写原开关配置 | 无通知权限时本次跳过状态栏常驻提醒，不影响下载任务本身；在设置中开启被拒时保留原开关状态并提示原因（永久拒绝时提示前往系统设置允许），允许后续再次点选重试 |

> **说明**：自定义主题导入/导出（[lib/configs/custom_theme.dart](lib/configs/custom_theme.dart)）直接调用系统文件或目录选择器，不会单独触发 `MANAGE_EXTERNAL_STORAGE` 申请。

## 安装包签名与构建边界

- 本地开发与自测构建不需要发布签名密钥。[android/app/build.gradle.kts](android/app/build.gradle.kts) 中的 `release` 构建默认使用本地调试签名（`signingConfigs.debug`），仅供本地验证；不要安装来源不明的第三方二次打包文件。
- [.github/workflows/Build.yml](.github/workflows/Build.yml) 上传的 Android 产物明确标注为测试签名包（`app-debugsigned-<Flutter版本>-android.apk`），并非正式发布签名包。私有发布工作流仅在维护者配置外部发布签名密钥与口令后才会进行重签与验签，缺配时不会错发测试签名包。

## 报告安全问题

本仓库当前未设立专门的安全响应邮箱或外部通信频道，请按以下方式谨慎反馈：

1. **优先使用托管平台私密入口**：若仓库托管页面已开启私密漏洞报告（Private Vulnerability Reporting），请优先通过该入口提交。
2. **无私密入口时先提交脱敏摘要**：切勿在公开 Issue 中直接公开可复现利用载荷、Cookie、令牌、账号密码、带签名的图片链接或个人记录。可先提交简短脱敏说明（仅写明受影响模块、风险类型与大致影响范围），待维护者确认后再沟通细节。
3. **测试边界**：请仅在自己有权的设备与离线/可控环境中验证，不要对任何站点发起批量扫描、越权访问或真实扣费测试。
