# Kap2

面向 macOS 的菜单栏录屏工具，使用 Tauri 2、React 和 TypeScript。当前仓库是开发基线。

## 开发

目标平台为 Apple Silicon 和 macOS 15 或更高版本。安装 Node.js、Rust 和 Apple Command Line Tools 后运行：

```sh
npm ci
npm run tauri dev
npm run tauri build -- --bundles app
```

## 首个里程碑

从菜单栏框选屏幕区域，使用 ScreenCaptureKit 录制并生成可播放的 MP4。以签名安装包进行真机验证，记录连续三次成功、拒绝授权后恢复和重复停止。
