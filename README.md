# Kap2

面向 macOS 的菜单栏录屏工具，使用 Tauri 2 和 Swift ScreenCaptureKit。

## 使用

1. 在菜单栏点 **Kap2 → 框选并录制**，按系统提示允许录制屏幕。
2. 在一个显示器上拖出区域，松开开始录制。按 Esc 可取消框选。
3. 菜单栏显示 **● Kap2** 时正在录制。选择 **停止录制 / 取消框选** 后，文件保存到 `~/Movies/Kap2`，并在 Finder 中选中。

拒绝授权后，可从 Kap2 的提示打开系统设置，开启权限并重启应用。

## 录制声音

在 Kap2 控制面板分别选择「系统声音」和「麦克风」，随后开始框选录制。设置会保留，并同时适用于菜单栏发起的录制。麦克风使用系统默认输入。若系统拒绝麦克风权限，可以关闭麦克风后继续录制屏幕和所选系统声音。

## 开发

目标平台为 Apple Silicon 和 macOS 15 或更高版本。安装 Node.js、Rust 和包含 macOS 15 或更高版本 SDK 的 Apple Command Line Tools 后运行：

```sh
npm ci
npm run tauri dev
npm run tauri build -- --bundles app
```

Swift 采集代码链接进应用进程。屏幕录制权限应授予打包的 Kap2。若需为同一台开发机做临时签名验证：

```sh
APPLE_SIGNING_IDENTITY=- npm run tauri build -- --bundles app --debug
```

## 里程碑验收

以签名安装包从菜单栏连续录制三次，每次打开新增的 MP4 并播放。另验证首次拒绝权限后可重新授权录制，以及连续执行两次停止只产生一个文件、应用可再次录制。验收记录应注明系统版本、应用提交、签名类型与视频时长和尺寸。
