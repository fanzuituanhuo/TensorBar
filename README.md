# TensorBar

**TensorBar — Your Compute, at a Glance.**

轻量级原生 macOS 菜单栏 GPU 监控应用。

## v0.1 功能

不打开终端，就能知道实验室哪张 GPU 可以用：

- **菜单栏实时摘要**：直接显示当前空闲卡数 / 总卡数（如 `3/8`）。
- **免装代理 SSH 采集**：通过本机 OpenSSH（`BatchMode=yes`）调用远程 `nvidia-smi`，支持 `~/.ssh/config` 别名一键导入（如 `nct4090`）。
- **单卡可用状态**：按显存与算力利用率直观标注 `空闲 / 轻载 / 占用`，同时展示显存条、利用率、温度与功耗。
- **一键复制 `CUDA_VISIBLE_DEVICES`**：点击服务器空闲徽章复制全部空闲卡，或点击单张 GPU 行复制对应卡号。
- **多服务器管理与自动刷新**：支持添加/启停多台服务器、自定义刷新频率（5s–60s），断线或超时时保留上次缓存数据并提示重试。

## 构建与运行

需要 macOS 26.4 或更新版本、支持该部署目标的 Xcode / Swift 6 工具链，以及已配置免密登录的 SSH 主机。

### 方式一：打包并打开 `.app`（推荐）

```bash
./scripts/build-app.sh
open dist/TensorBar.app
```

### 方式二：直接用 SwiftPM 运行

```bash
swift run TensorBar
```

### 运行单元测试

```bash
swift test
```
