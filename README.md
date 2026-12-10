<div align="center">

<img src="docs/assets/icon.png" width="108" height="108" alt="TensorBar App Icon" />

# TensorBar

**Your compute, at a glance.**

A native macOS workspace for remote computing.

<p>
  <img src="https://img.shields.io/badge/platform-macOS%2026.4%2B-111827?style=flat-square" alt="Platform macOS 26.4+" />
  <img src="https://img.shields.io/badge/language-Swift%206-F05138?style=flat-square" alt="Language Swift 6" />
  <img src="https://img.shields.io/badge/architecture-Agentless%20SSH-3B82F6?style=flat-square" alt="Architecture Agentless SSH" />
</p>

<p>
  <strong>English</strong> · <a href="README_zh.md">简体中文</a>
</p>

<p>
  <a href="#getting-started">Installation</a> ·
  <a href="#features">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#roadmap">Roadmap</a>
</p>

<br />

<img src="docs/screenshots/workspace-dark.png" alt="TensorBar Three-Column Workspace" width="900" />

</div>

---

## Why TensorBar?

If you train models across lab servers or cloud instances, checking GPU availability usually means keeping half a dozen SSH terminals open or deploying heavy server-side exporters just to see who is on which card.

TensorBar stays out of your way:

- **Zero server setup.** Uses your existing `~/.ssh/config` and `nvidia-smi` — nothing to install or maintain on remote hosts.
- **Menu bar speed, workspace depth.** Glance at free GPUs from the macOS menu bar, or open the three-column workspace for live charts and process inspection.
- **Local-first by design.** Credentials, SSH aliases, and telemetry stay strictly on your Mac.

---

## Features

### Live Menu Bar & Multi-Host Workspace
- **Menu Bar Summary** — Displays live free/total GPU counts (e.g. `3/8 GPU`) with a compact popover for quick status checks.
- **Agentless SSH Collection** — Fetches `nvidia-smi` and `ps` in a single `BatchMode=yes` OpenSSH round-trip. Supports `~/.ssh/config` aliases, custom ports, and IPv6.
- **Card-Level Telemetry** — Classifies GPUs as `Available`, `Light`, `Busy`, or `Unknown`, showing utilization, free/used VRAM, temperature, power draw, and collapsible Swift Charts history.
- **One-Click Workflows** — Copy UUID-safe `CUDA_VISIBLE_DEVICES=...` strings or jump straight into Terminal via Quick SSH.
- **Resilient Polling** — Parallel host refreshes with configurable intervals (5s–60s). Offline or timed-out hosts preserve their last cached readings marked as `Stale`.

### Process Inspector
- **Task-Level Visibility** — Displays script/command names (e.g. `train.py`), `PID`, owner (with `You` badge for your SSH login user), elapsed time, and per-process VRAM bars.
- **Fast Filtering** — Switch between `All Processes`, `My Processes`, and `Selected GPU`.
- **Command Redaction** — Inspect full launch commands in the right-hand Inspector with sensitive flags (`--token`, `API_KEY=`, etc.) automatically redacted before display or copy.

### GPU Watch & Alerts
- **Flexible Rules** — Get notified when GPUs become idle, free VRAM exceeds a threshold (GB), or your own training process releases a GPU / exits (with optional command keyword filters).
- **Debounce & False-Positive Protection** — Confirms rules across N consecutive valid polls and cross-checks full `ps` output (`livePIDs`) to distinguish "released GPU" from "actually exited", including PID reuse handling.
- **Quiet Hours & Deep Links** — Silence banners during scheduled hours while still logging alert history. Clicking a notification jumps directly to the target host and GPU.

---

## Screenshots

| Dark Mode · GPU Inspector | Light Mode · Host Inspector |
| :---: | :---: |
| <img src="docs/screenshots/workspace-dark.png" alt="TensorBar Dark Mode with GPU Inspector" width="440" /> | <img src="docs/screenshots/workspace-light.jpg" alt="TensorBar Light Mode with Host Inspector" width="440" /> |

> **Tip:** You can preview the entire UI offline with sanitized mock data using `--demo` mode (see below).

---

## Getting Started

### Requirements
- **macOS 26.4** or later
- **Swift 6.0** toolchain
- Remote Linux NVIDIA GPU hosts accessible via passwordless OpenSSH (`BatchMode=yes`)

### Build & Install `.app` (Recommended)

> Building as a `.app` bundle is recommended so macOS notifications (`UNUserNotificationCenter`) and the app icon work properly.

```bash
git clone https://github.com/fanzuituanhuo/TensorBar.git
cd TensorBar

./scripts/build-app.sh
rm -rf /Applications/TensorBar.app && cp -R dist/TensorBar.app /Applications/TensorBar.app
open /Applications/TensorBar.app
```

### Run via SwiftPM

```bash
swift run TensorBar
```

### Demo Mode (Offline Preview)

Launch with isolated mock hosts (`lab-4090-01` and `cluster-a100`), processes, chart history, and sample alerts without reading `~/.ssh/config` or touching your real preferences:

```bash
open -n /Applications/TensorBar.app --args --demo
# or
TENSORBAR_DEMO=1 /Applications/TensorBar.app/Contents/MacOS/TensorBar
```

### Run Tests

```bash
swift test
```

---

## Architecture

TensorBar separates core SSH collection, parsing, and state management (`TensorBarCore`) from the native SwiftUI + AppKit interface (`TensorBar`).

```
┌──────────────────────────────────┐
│  MenuBarExtra & 3-Column UI      │  SwiftUI · AppKit · Swift Charts
└────────────────┬─────────────────┘
                 │ observes
┌────────────────▼─────────────────┐
│  GPUStore & GPUWatchEngine       │  Single-source snapshots · In-memory history · Rules
└────────────────┬─────────────────┘
                 │ polls in parallel
┌────────────────▼─────────────────┐
│  SSHGPUCollector & Parser        │  OpenSSH (BatchMode=yes) → nvidia-smi + ps
└──────────────────────────────────┘
```

- **`TensorBarCore`** — `GPUStore`, `SSHGPUCollector`, `NvidiaSMIParser`, `SSHConfigParser`, `GPUWatchEngine`, `CommandRedactor`, and `DemoMode`.
- **`TensorBar`** — Menu bar popover, three-column `NavigationSplitView` workspace, Process Inspector, and native notification bridge.

---

## Roadmap

TensorBar is evolving from a GPU monitor into a complete **Observe → Operate → Experiment** workspace for remote computing:

### Shipped
- [x] **Observe** — Agentless multi-host SSH polling (`~/.ssh/config`), menu bar summary, three-column workspace, Process Inspector, and GPU Watch alerts.

### Next
- [ ] **Observe · GPU Intelligence & Cluster Overview** — Pool all hosts into one compute view, match GPUs by VRAM/count requirements, and detect zombie/hung processes.
- [ ] **Operate · Remote Finder** — Finder-style remote file browser with drag-and-drop transfers, quick preview, and checkpoint management.
- [ ] **Operate · SSH Workspace** — Built-in terminal, Tmux session manager, saved commands, and Conda environment management.
- [ ] **Operate · Port Forwarding Manager** — Visual SSH tunnel manager for Jupyter, TensorBoard, and remote web services.
- [ ] **Experiment · Experiment Manager** — Launch runs on selected GPUs, stream live logs, track training progress/loss, and manage checkpoints.

See [ROADMAP.md](ROADMAP.md) for the full product roadmap.

---

## Contributing

Contributions, bug reports, and feature ideas are welcome!

1. Fork the repository and create a feature branch.
2. Run `swift test` to make sure all core tests pass.
3. Open a Pull Request with a clear summary of the problem and change.

---

## License

MIT License — see [LICENSE](LICENSE) for details *(add a `LICENSE` file if you haven't yet)*.

<div align="center">
  <sub>Built with Swift. Designed for researchers.</sub>
</div>
