<div align="center">

<img src="docs/assets/icon.png" width="108" height="108" alt="TensorBar App Icon" />

# TensorBar

**Your compute, at a glance.**

面向科研人员的原生 macOS 远程计算工作台。

<p>
  <img src="https://img.shields.io/badge/platform-macOS%2026.4%2B-111827?style=flat-square" alt="Platform macOS 26.4+" />
  <img src="https://img.shields.io/badge/language-Swift%206-F05138?style=flat-square" alt="Language Swift 6" />
  <img src="https://img.shields.io/badge/architecture-Agentless%20SSH-3B82F6?style=flat-square" alt="Architecture Agentless SSH" />
</p>

<p>
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p>
  <a href="#快速开始">安装运行</a> ·
  <a href="#核心功能">核心功能</a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#路线图">路线图</a>
</p>

<br />

<img src="docs/screenshots/workspace-dark.png" alt="TensorBar 三栏工作区" width="900" />

</div>

---

## 为什么做 TensorBar？

在多台实验室服务器或云主机上跑实验时，查一下还有没有空卡，往往要开一堆终端反复敲 `watch -n 1 nvidia-smi`，或者在每台机器上折腾部署一套服务端监控。

TensorBar 希望把这件事变得像看系统时间一样简单：

- **零远端部署。** 直接复用你本机的 `~/.ssh/config` 和远端 `nvidia-smi`，服务器上不需要装任何 Agent。
- **菜单栏的轻快，工作区的深度。** 平时在顶部菜单栏一眼扫过空闲卡数，需要排查时点开三栏工作区看曲线和进程。
- **数据留在本地。** 所有 SSH 别名、配置和采样历史都只保存在你的 Mac 上。

---

## 核心功能

### 菜单栏摘要与多主机工作区
- **菜单栏实时状态**：常驻显示空闲卡数 / 总卡数（如 `3/8 GPU`），点击弹出轻量面板快速查看各主机状态。
- **免装代理 SSH 采集**：通过本机 OpenSSH（`BatchMode=yes`）单次往返采集 `nvidia-smi` 与 `ps`，支持 `~/.ssh/config` 一键导入、自定义端口与 IPv6。
- **单卡状态与历史曲线**：清晰区分 `Available` / `Light` / `Busy` / `Unknown`，展示算力利用率、可用/已用显存、温度、功耗及可折叠的 Swift Charts 历史曲线。
- **一键快捷操作**：一键复制 UUID 安全的 `CUDA_VISIBLE_DEVICES=...`，或直接拉起终端 SSH 登录目标主机。
- **高可靠并行轮询**：多主机并行刷新（5s–60s 可调）；离线或超时时保留上次缓存读数并明确标注 `Stale`。

### 进程检查器（Process Inspector）
- **任务级进程列表**：展示脚本/命令名（如 `train.py`）、`PID`、所属用户（当前 SSH 登录用户带 `You` 标记）、运行时长（`Elapsed`）与显存占用条。
- **快捷筛选**：支持 `All Processes`、`My Processes`、`Selected GPU` 一键切换。
- **敏感参数自动脱敏**：在右侧 Inspector 查看完整启动命令时，自动对 `--token`、`API_KEY=` 等敏感参数脱敏后展示或复制。

### GPU Watch（原生通知与告警历史）
- **灵活规则**：支持 **GPU 空闲**、**可用显存 ≥ 指定 GB**、**我的进程释放 GPU / 退出**，可按主机、指定卡或命令关键词过滤。
- **防抖与抗误报**：连续 N 次有效刷新确认后才触发；结合完整 `ps` 列表（`livePIDs`）区分「释放 GPU」与「进程真正退出」，并处理 PID 复用等边界。
- **免打扰与点击直达**：支持设定每日免打扰时段（静默记录历史不弹窗），点击系统通知或历史条目可直接跳转到对应主机和 GPU。

---

## 界面预览

| 深色模式 · GPU Inspector | 浅色模式 · Host Inspector |
| :---: | :---: |
| <img src="docs/screenshots/workspace-dark.png" alt="TensorBar 深色模式与 GPU Inspector" width="440" /> | <img src="docs/screenshots/workspace-light.jpg" alt="TensorBar 浅色模式与 Host Inspector" width="440" /> |

> **提示：** 可使用内置 `--demo` 模式离线启动脱敏演示数据预览完整界面（见下文）。

---

## 快速开始

### 环境要求
- **macOS 26.4** 或更新版本
- **Swift 6.0** 工具链
- 已配置免密登录（`BatchMode=yes`）的远程 Linux NVIDIA GPU 主机

### 打包并安装 `.app`（推荐）

> 建议以 `.app` 形态运行，以确保系统通知（`UNUserNotificationCenter`）与应用图标正常工作。

```bash
git clone https://github.com/fanzuituanhuo/TensorBar.git
cd TensorBar

./scripts/build-app.sh
rm -rf /Applications/TensorBar.app && cp -R dist/TensorBar.app /Applications/TensorBar.app
open /Applications/TensorBar.app
```

### 使用 SwiftPM 直接运行

```bash
swift run TensorBar
```

### 演示模式（离线预览与截图）

使用内置模拟主机（`lab-4090-01`、`cluster-a100`）、进程、曲线与告警历史离线启动，不读取 `~/.ssh/config`，也不会修改真实配置：

```bash
open -n /Applications/TensorBar.app --args --demo
# 或
TENSORBAR_DEMO=1 /Applications/TensorBar.app/Contents/MacOS/TensorBar
```

### 运行单元测试

```bash
swift test
```

---

## 技术架构

TensorBar 将核心 SSH 采集、解析与状态管理（`TensorBarCore`）与原生 SwiftUI + AppKit 界面（`TensorBar`）清晰解耦：

```
┌──────────────────────────────────┐
│  MenuBarExtra & 三栏桌面工作区     │  SwiftUI · AppKit · Swift Charts
└────────────────┬─────────────────┘
                 │ 响应式观测
┌────────────────▼─────────────────┐
│  GPUStore & GPUWatchEngine       │  单一快照数据源 · 内存曲线历史 · 告警引擎
└────────────────┬─────────────────┘
                 │ 并行轮询
┌────────────────▼─────────────────┐
│  SSHGPUCollector & Parser        │  OpenSSH (BatchMode=yes) → nvidia-smi + ps
└──────────────────────────────────┘
```

- **`TensorBarCore`**：`GPUStore`、`SSHGPUCollector`、`NvidiaSMIParser`、`SSHConfigParser`、`GPUWatchEngine`、`CommandRedactor` 与 `DemoMode`。
- **`TensorBar`**：菜单栏弹窗、三栏 `NavigationSplitView` 工作区、Process Inspector 与系统通知桥接。

---

## 路线图

TensorBar 正在从单纯的 GPU 监控器演进为覆盖 **Observe（观测）→ Operate（操作）→ Experiment（实验）** 闭环的远程计算工作台：

### 已完成
- [x] **Observe** — 基于 `~/.ssh/config` 的免装代理并行采集、菜单栏摘要、三栏工作区、Process Inspector（命令脱敏）与 GPU Watch 告警。

### 规划中
- [ ] **Observe · GPU Intelligence & Cluster Overview** — 将多台服务器视为统一算力资源池，按显存与卡数智能匹配 GPU，并识别幽灵占卡 / 假死进程。
- [ ] **Operate · Remote Finder** — 类 Finder 的远程文件浏览器，支持拖拽上传下载、文件预览与 Checkpoint 管理。
- [ ] **Operate · SSH Workspace** — 内置终端、Tmux 会话管理、常用命令收藏与 Conda 环境管理。
- [ ] **Operate · Port Forwarding Manager** — 图形化 SSH Tunnel 管理，一键映射 Jupyter、TensorBoard 与远程 Web 服务。
- [ ] **Experiment · Experiment Manager** — 一键启动训练并指定 GPU，查看实时日志、训练进度、Loss 曲线与 Checkpoint。

完整规划见 [ROADMAP.md](ROADMAP.md)。

---

## 参与贡献

欢迎提交 Issue、功能建议或 Pull Request：

1. Fork 本仓库并创建你的功能分支。
2. 修改后运行 `swift test` 确保全部单元测试通过。
3. 提交 PR 并简明描述解决的问题与改动范围。

---

## 开源协议

基于 MIT License 开源 — 详见 [LICENSE](LICENSE) *(若尚未创建，可在 GitHub 网页端顺手添加)*。

<div align="center">
  <sub>Built with Swift. Designed for researchers.</sub>
</div>
