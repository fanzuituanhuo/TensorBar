# TensorBar

**TensorBar — Your Compute, at a Glance.**

轻量级原生 macOS 菜单栏与桌面端远程 GPU 监控应用。免装远端 Agent，直接通过本机 OpenSSH 实时查看实验室/集群的 GPU 状态、计算进程，并在显存释放或任务退出时推送系统通知。

## 核心功能

### 实时监控与工作区
- **菜单栏实时摘要**：状态栏常驻显示当前空闲卡数 / 总卡数（如 `3/8 GPU`），点击弹出轻量面板快速查看。
- **免装代理 SSH 采集**：通过本机 OpenSSH（`BatchMode=yes`）单次往返采集 `nvidia-smi` 与 `ps` 信息，支持从 `~/.ssh/config` 一键导入别名（如 `lab-4090-01`），也支持自定义端口与 IPv6。
- **单卡状态与剩余显存**：直观区分 `Available / Light / Busy / Unknown`，同时展示算力利用率、已用/总显存与可用显存（`free`）、温度、功耗及可折叠的历史利用率曲线。
- **一键复制与快捷终端**：一键复制 `CUDA_VISIBLE_DEVICES=...`（全部空闲卡或指定卡），或直接拉起终端 SSH 连接主机。
- **多服务器管理**：支持多台主机并行刷新与独立启停、自定义刷新间隔（5s–60s）；离线或超时时保留上次缓存读数并清晰标注 `Stale`。

### GPU 进程与 Process Inspector
- **任务级进程列表**：展示每个计算进程的脚本/命令名（如 `train.py`）、`PID`、用户（按用户区分色点，当前 SSH 登录用户带 `You` 标记）、运行时长（`Elapsed`）与显存占用条。
- **快捷筛选**：支持 `All Processes`、`My Processes`、`Selected GPU` 三个视图一键切换。
- **右侧上下文 Inspector**：根据选择在 **Host / GPU / Process** 视图间切换；点击进程可直接查看完整启动命令（自动对 `--token`、`API_KEY=` 等敏感参数脱敏）并一键复制。

### GPU Watch（原生通知与告警历史）
- **自定义规则**：支持配置多条独立规则，涵盖 **GPU 空闲**、**可用显存 ≥ 指定 GB**、**我的进程退出 / 释放 GPU**，可按主机、指定 GPU 或命令关键词过滤。
- **防抖与抗误报**：仅在状态变化并连续满足 N 次有效刷新后触发；通过远端完整 `ps` 列表区分“释放 GPU”与“进程退出”，释放 GPU 后继续跟踪同一进程，等 `ps` 确认其真正退出时再通知一次，并处理 PID 复用、未知指标与 SSH 断线等边界。
- **免打扰与通知历史**：支持设置每日免打扰时段（静默记录不弹窗），保留最近告警历史，点击 macOS 通知横幅或历史记录可直接定位到对应主机与 GPU。

## 构建与运行

需要 **macOS 26.4** 或更新版本、Swift 6 工具链，以及已配置免密登录的远程 Linux GPU 主机。

### 方式一：打包并安装 `.app`（推荐，通知功能需从 `.app` 运行）

```bash
./scripts/build-app.sh
rm -rf /Applications/TensorBar.app && cp -R dist/TensorBar.app /Applications/TensorBar.app
open /Applications/TensorBar.app
```

### 方式二：直接用 SwiftPM 运行

```bash
swift run TensorBar
```

### 演示模式（用于预览与脱敏截图）

使用内置模拟数据离线启动，不读取 `~/.ssh/config`，不发起 SSH 连接，也不会修改真实配置：

```bash
open -n /Applications/TensorBar.app --args --demo
# 或
TENSORBAR_DEMO=1 /Applications/TensorBar.app/Contents/MacOS/TensorBar
```

### 运行单元测试

```bash
swift test
```
