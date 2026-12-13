# TensorBar Roadmap

**TensorBar — Your compute, at a glance.**

> **A native macOS workspace for remote computing.**  
> 一个面向科研人员的原生 macOS 远程计算工作台。

TensorBar 正在从单纯的「GPU 状态监控器」演进为覆盖 **Observe → Operate → Experiment** 全流程闭环的远程计算工作台，并始终坚持：**原生 Swift、低资源占用、核心采集免装远端 Agent、凭证与配置保留在本地。**

---

## 三大核心方向（The Closed Loop）

1. **Observe（观测）**：随时知道每台服务器、每张卡和每个训练进程正在发生什么。
2. **Operate（操作）**：不必切去打开十几个终端，就能完成文件传输、端口转发、Tmux 与环境管理等高频操作。
3. **Experiment（实验）**：围绕深度学习训练任务本身，跟踪 GPU 占用、实时日志、指标与 Checkpoint。

---

## 已落地基础（Current Foundation）

- **Observe · 多机并行 SSH 采集**：基于 `~/.ssh/config` 与 `nvidia-smi` + `ps` 的免装代理采集，支持自定义端口、IPv6 与 `Stale` 容错缓存。
- **Observe · 菜单栏与三栏工作区**：菜单栏实时空闲卡摘要、Overview 总览、单机多卡详情、Swift Charts 历史曲线及 Process Inspector（敏感参数自动脱敏）。
- **Observe · GPU Watch**：GPU 空闲、可用显存阈值、我的进程释放/退出通知（含 `livePIDs` 精确区分、PID 复用防误报、免打扰时段与点击跳转）。
- **Operate · 快捷联动**：一键复制 UUID 安全的 `CUDA_VISIBLE_DEVICES=...`，以及 Quick SSH 终端拉起。

---

## 重点演进方向（Feature Pillars）

### 1. Observe · 算力智能与集群视角

- **GPU Intelligence（GPU 智能）**
  - 按显存需求与卡数筛选可用 GPU（如 `2 × ≥ 20 GB`）
  - 订阅空闲通知与**幽灵占卡 / 进程假死检测**（PID 存活但利用率长期为 0%）
  - 长期占用历史统计与进程归属分析
- **Cluster Overview（集群资源池）**
  - 将多台服务器视为一个统一的算力资源池
  - 跨主机一键匹配最符合当前实验需求的空闲节点与卡号

### 2. Operate · 零终端日常运维

- **Remote Finder（远程文件浏览器）**
  - 类 macOS Finder 的双栏/列表远程文件浏览
  - 支持拖拽上传下载、文本/图片/日志快速预览与 Checkpoint 管理
- **SSH Workspace（SSH 工作区）**
  - 内置轻量终端与 Tmux 会话可视化管理（新建、Attach、关闭）
  - 常用命令收藏夹与远端 Conda / uv / venv 环境管理
- **Port Forwarding Manager（端口转发管理）**
  - 图形化一键建立与监控 SSH Tunnel
  - 集中管理 Jupyter、TensorBoard、vLLM / WebUI 等远程 Web 服务映射

### 3. Experiment · 深度学习实验管理

- **Experiment Manager（实验管理器）**
  - 由 Agent 或终端启动训练，TensorBar 提供 GPU 状态和可复制的 `CUDA_VISIBLE_DEVICES`
  - 实时查看远端训练日志、训练进度、Loss 曲线与 Checkpoint 产出
  - 个人实验运行流水账（记录历史命令、主机、卡号、时长与峰值显存）

---

## 技术选型

| 模块 | 技术 |
| --- | --- |
| 编程语言 | Swift 6 |
| 界面框架 | SwiftUI + AppKit |
| 菜单栏 | `MenuBarExtra` |
| 图表 | Swift Charts |
| 并发 | Swift Concurrency |
| 远程连接 | OpenSSH（`BatchMode=yes` / SFTP / Tunnel） |
| NVIDIA GPU 指标 | `nvidia-smi` + `ps` |
| 本地存储 | UserDefaults / 本地持久化存储 |
| 构建与打包 | Swift Package Manager + `.app` Bundle |
| 开源许可证 | MIT |

---

## 参考开源项目

| 项目 | 参考内容 |
| --- | --- |
| [Stats](https://github.com/exelban/stats) | macOS 菜单栏交互与系统监控设计 |
| [nvitop](https://github.com/XuehaiPan/nvitop) | NVIDIA GPU 监控与进程信息展示 |
| [nvtop](https://github.com/Syllo/nvtop) | 多卡资源视图与任务管理 |
