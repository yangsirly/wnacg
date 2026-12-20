# wnacg 的 iOS 启动图

这里存放 iOS 启动屏使用的图片，应用内首页由 Flutter 绘制。

更换图片时一并更新 `LaunchImage.png`、`LaunchImage@2x.png` 和 `LaunchImage@3x.png`，保持三档比例和透明边距一致。文件名或倍率变化时同步修改 [Contents.json](Contents.json)。

在 macOS 上打开 `ios/Runner.xcworkspace`，进入 Runner 的资源目录检查 LaunchImage，再冷启动确认启动屏与首帧衔接。此目录不控制 Android 启动屏或桌面图标。

当前仓库以 Android 体验为主，iOS 启动图目前沿用 Flutter 官方模板占位图；平台定位与构建限制见 [项目说明](../../../../README.md)，模板资源与第三方许可见 [第三方组件与许可声明](../../../../THIRD_PARTY_NOTICES.md)。

