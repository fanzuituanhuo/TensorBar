# AGENTS.md

## 版本信息

- **应用名称**：TensorBar
- **当前版本**：`0.1.0`（Build `1`，定义于 `scripts/build-app.sh` 的 `CFBundleShortVersionString` / `CFBundleVersion`）
- **Bundle ID**：`com.tensorbar.app`
- **Swift 工具链**：Swift 6.0（`Package.swift`）
- **最低系统版本**：macOS 26.4

> 升级版本号时，需同步更新 `scripts/build-app.sh` 中的 `CFBundleShortVersionString` / `CFBundleVersion` 以及本文件。

## 构建与打包规范（必须遵守）

1. **每次代码修改后，不能只运行 `swift build` 就结束**——必须重新打包 `.app` 并覆盖安装到 `/Applications/TensorBar.app`，确保用户直接打开「应用程序」中的 TensorBar 即为最新版本：

   ```bash
   ./scripts/build-app.sh
   rm -rf /Applications/TensorBar.app && cp -R dist/TensorBar.app /Applications/TensorBar.app
   ```

2. 每次改动需运行单元测试确认通过：

   ```bash
   swift test
   ```
