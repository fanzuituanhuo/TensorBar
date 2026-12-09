# TensorBar 路线图

**TensorBar — Your Compute, at a Glance.**

面向 AI 开发者和科研人员的轻量级、开源、原生 macOS 菜单栏监控应用，统一查看本地与远程计算资源。

设计原则为原生 Swift、低资源占用、基础远程监控免装代理、模块化，以及数据与认证信息保留在本地。

## 技术选型

| 模块 | 技术 |
| --- | --- |
| 编程语言 | Swift |
| 界面框架 | SwiftUI + AppKit |
| 菜单栏 | `MenuBarExtra` |
| 图表 | Swift Charts |
| 并发 | Swift Concurrency |
| 远程连接 | OpenSSH |
| NVIDIA GPU 指标 | `nvidia-smi` |
| Apple Silicon 指标 | Mach / IOKit / IOReport |
| 本地存储 | SwiftData / UserDefaults |
| 安全 | Keychain |
| 构建 | Xcode + Swift Package Manager |
| 开源许可证 | MIT（建议） |

## Phase 1 · Remote GPU

MVP，优先满足远程 GPU 监控需求。

- 多服务器管理与 SSH 连接
- GPU 利用率与显存占用
- GPU 温度与功耗
- GPU 进程及所属用户（权限允许时）
- macOS 菜单栏实时状态显示
- 自定义数据刷新频率
- 断线重连与异常处理

已通过 `nct4090` 验证非交互式 SSH 采集。一次 `nvidia-smi` 查询约 0.83 秒，返回 8 张 RTX 4090 的利用率、显存、温度和功耗。GPU 进程及所属用户的可见性待验证。

## Phase 2 · Local System

实现类似 Stats 的基础本地监控。

- CPU 利用率及频率
- Apple Silicon GPU 监控
- 统一内存及 Swap
- 电池、温度与功耗
- 网络及磁盘状态
- 历史数据与实时曲线

## Phase 3 · Smart Assistant

在实时监控基础上加入通知、快捷操作和资源总览。

- GPU 空闲自动通知
- 显存释放及训练进程退出通知
- Quick SSH 快速连接
- GPU 使用率历史统计
- WidgetKit 桌面小组件
- 多服务器资源总览

## Phase 4 · AI & Research

长期可选拓展方向。

- MLX / Ollama 本地模型监控
- TensorBoard / WandB 集成
- 训练进度及 Loss 曲线
- Slurm 作业队列监控
- 实验结果及监控数据导出

## 参考开源项目

| 项目 | 参考内容 |
| --- | --- |
| [Stats](https://github.com/exelban/stats) | macOS 系统监控与 UI |
| [macmon](https://github.com/vladkens/macmon) | Apple Silicon 数据采集 |
| [nvitop](https://github.com/XuehaiPan/nvitop) | NVIDIA GPU 监控 |
| [nvtop](https://github.com/Syllo/nvtop) | GPU 数据展示与进程管理 |
