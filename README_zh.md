<div align="center">

<img src="docs/assets/icon.png" width="108" height="108" alt="TensorBar App Icon" />

# TensorBar

**Your compute, at a glance.**

原生 macOS 菜单栏与桌面端远程 NVIDIA GPU 监控应用，基于 OpenSSH 免装代理采集。

<p>
  <img src="https://img.shields.io/badge/platform-macOS%2026.4%2B-111827?style=flat-square" alt="Platform macOS 26.4+" />
  <img src="https://img.shields.io/badge/language-Swift%206-F05138?style=flat-square" alt="Language Swift 6" />
  <img src="https://img.shields.io/badge/architecture-Agentless%20SSH-3B82F6?style=flat-square" alt="Architecture Agentless SSH" />
</p>

<p>
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p>
  <a href="#功能介绍">功能介绍</a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#安装与运行">安装与运行</a>
</p>

<br />

<img src="docs/screenshots/workspace-dark.png" alt="TensorBar 三栏工作区" width="900" />

</div>

---

## 为什么需要 TensorBar？

在多台实验室服务器或云主机上跑实验时，查一下还有没有空卡，往往要开一堆终端反复敲 `nvidia-smi`，或者在每台机器上部署一套重型的 Web 监控服务。

TensorBar 希望把这件事做得更轻、更顺手：

- **零远端部署**：直接复用你本机的 `~/.ssh/config` 和远端 `nvidia-smi`，服务器上不需要装任何 Agent。
- **菜单栏的轻快，工作区的深度**：平时在顶部菜单栏一眼扫过空闲卡数，需要排查时再点开三栏工作区看曲线和进程。
- **数据留在本地**：所有 SSH 别名、配置和采样历史都只保存在你的 Mac 上。

---

## 功能介绍

- **菜单栏实时摘要**：状态栏常驻显示空闲卡数 / 总卡数（如 `3/8 GPU`），点击弹出轻量面板快速查看各主机状态。
- **免装代理 SSH 采集**：直接复用本机 `~/.ssh/config` 和 OpenSSH（`BatchMode=yes`）单次采集 `nvidia-smi` 与 `ps`，远端服务器无需安装任何服务，支持自定义端口与 IPv6。
- **多主机三栏工作区**：多机并行刷新（5s–60s 可调），展示单卡利用率、可用/已用显存、温度、功耗与可折叠历史曲线；断线或超时时保留上次缓存并标注 `Stale`。
- **进程检查器（Process Inspector）**：查看计算进程、所属用户（当前登录用户带 `You` 标记）、运行时长与显存占用，支持 `All` / `My` / `Selected GPU` 筛选，查看或复制完整命令时自动脱敏 `--token`、`API_KEY=` 等敏感参数。
- **一键快捷操作**：一键复制 UUID 安全的 `CUDA_VISIBLE_DEVICES=...`，或直接拉起终端 SSH 连接目标主机。
- **GPU Watch 系统通知**：支持 GPU 空闲、可用显存达标、我的进程释放 GPU / 退出等告警规则，支持免打扰时段与点击通知直达对应主机和 GPU。

---

## 界面预览

| 深色模式 · GPU Inspector | 浅色模式 · Host Inspector |
| :---: | :---: |
| <img src="docs/screenshots/workspace-dark.png" alt="TensorBar 深色模式与 GPU Inspector" width="440" /> | <img src="docs/screenshots/workspace-light.jpg" alt="TensorBar 浅色模式与 Host Inspector" width="440" /> |

---

## 安装与运行

### 环境要求
- **macOS 26.4** 或更新版本
- **Swift 6.0** 工具链
- 已配置免密登录（`BatchMode=yes`）的远程 Linux NVIDIA GPU 主机

### 打包并安装 `.app`（推荐）

> 建议以 `.app` 形态运行，以确保系统通知与应用图标正常工作。

```bash
git clone https://github.com/fanzuituanhuo/TensorBar.git
cd TensorBar

./scripts/build-app.sh
rm -rf /Applications/TensorBar.app && cp -R dist/TensorBar.app /Applications/TensorBar.app
open /Applications/TensorBar.app
```

### 使用 SwiftPM 运行

```bash
swift run TensorBar
```

### 演示模式

使用内置模拟数据离线预览界面（不读取 `~/.ssh/config`，也不会修改真实配置）：

```bash
open -n /Applications/TensorBar.app --args --demo
```

### 运行单元测试

```bash
swift test
```

---

## 开源协议

基于 MIT License 开源 — 详见 [LICENSE](LICENSE)。
