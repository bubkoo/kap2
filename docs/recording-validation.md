# 录屏里程碑验证

## 当前证据

- 主机为 Apple Silicon，macOS 26.5.2。
- Swift 6 以 `arm64-apple-macosx15.0` 为目标通过类型检查。
- `APPLE_SIGNING_IDENTITY=- npm run tauri build -- --bundles app --debug` 成功输出 arm64 应用。
- `codesign --verify --strict` 通过。使用本地临时签名。
- 从签名包启动后，深色控制面板可见。点击「框选并录制」后，应用显示录屏权限说明和打开系统设置的入口。

## 待真机验证

- 从系统明确拒绝后改为允许，重启 Kap2，再次发起录屏。
- 从菜单栏连续完成三次框选录制。核对每次新增的 MP4 可以解码播放，且画面对应所选区域。
- 连续调用停止两次，只生成一个文件，随后可以再录。
