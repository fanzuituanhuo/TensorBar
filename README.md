<div align="center">

<img src="docs/assets/icon.png" width="108" height="108" alt="TensorBar App Icon" />

# TensorBar

**Your compute, at a glance.**

A native macOS menu bar and desktop app for monitoring remote NVIDIA GPUs over SSH.

<p>
  <img src="https://img.shields.io/badge/platform-macOS%2026.4%2B-111827?style=flat-square" alt="Platform macOS 26.4+" />
  <img src="https://img.shields.io/badge/language-Swift%206-F05138?style=flat-square" alt="Language Swift 6" />
  <img src="https://img.shields.io/badge/architecture-Agentless%20SSH-3B82F6?style=flat-square" alt="Architecture Agentless SSH" />
</p>

<p>
  <strong>English</strong> · <a href="README_zh.md">简体中文</a>
</p>

<p>
  <a href="#features">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#getting-started">Installation</a>
</p>

<br />

<img src="docs/screenshots/workspace-dark.png" alt="TensorBar Three-Column Workspace" width="900" />

</div>

---

## Why TensorBar?

Checking GPU availability across lab servers or cloud instances usually means keeping multiple SSH terminals open to run `nvidia-smi`, or deploying heavy web dashboards on every machine.

TensorBar is built to stay lightweight and out of your way:

- **Zero server setup.** Reuses your existing `~/.ssh/config` and `nvidia-smi` — nothing to install or maintain on remote hosts.
- **Menu bar speed, workspace depth.** Glance at free GPUs from the macOS menu bar, or open the three-column workspace for live charts and process details.
- **Local-first by design.** Your SSH aliases, settings, and telemetry stay strictly on your Mac.

---

## Features

- **Menu Bar Live Summary** — Shows free/total GPUs in the macOS menu bar (e.g. `3/8 GPU`) with a compact popover for quick status checks.
- **Agentless SSH Collection** — Uses your local `~/.ssh/config` and OpenSSH (`BatchMode=yes`) to query `nvidia-smi` and `ps`. No setup required on remote servers; supports custom ports and IPv6.
- **Multi-Host Workspace** — Parallel polling with configurable intervals (5s–60s). Shows per-card utilization, free/used VRAM, temperature, power draw, and collapsible Swift Charts history, keeping cached `Stale` readings when offline.
- **Process Inspector** — Displays running GPU processes, owners (`You` badge for your SSH user), elapsed time, and VRAM usage, with quick filters (`All` / `My` / `Selected GPU`) and automatic redaction of sensitive CLI flags (`--token`, `API_KEY=`, etc.).
- **One-Click Actions** — Copy UUID-safe `CUDA_VISIBLE_DEVICES=...` strings or open an SSH session in Terminal directly from any host or GPU card.
- **GPU Watch Alerts** — Native macOS notifications when GPUs become idle, free VRAM meets a threshold, or your processes release a GPU / exit, with quiet hours and click-to-navigate alert history.

---

## Screenshots

| Dark Mode · GPU Inspector | Light Mode · Host Inspector |
| :---: | :---: |
| <img src="docs/screenshots/workspace-dark.png" alt="TensorBar Dark Mode with GPU Inspector" width="440" /> | <img src="docs/screenshots/workspace-light.jpg" alt="TensorBar Light Mode with Host Inspector" width="440" /> |

---

## Getting Started

### Requirements
- **macOS 26.4** or later
- **Swift 6.0** toolchain
- Remote Linux NVIDIA GPU hosts configured for passwordless OpenSSH (`BatchMode=yes`)

### Build & Install `.app` (Recommended)

> Building as a `.app` bundle is recommended so macOS notifications and the app icon work properly.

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

### Demo Mode

Preview the UI offline with built-in mock servers, processes, charts, and alerts (does not read `~/.ssh/config` or modify your settings):

```bash
open -n /Applications/TensorBar.app --args --demo
```

### Run Tests

```bash
swift test
```

---

## License

MIT License — see [LICENSE](LICENSE).
