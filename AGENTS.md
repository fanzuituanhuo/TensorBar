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
   ./scripts/build-app.sh &&
     rm -rf /Applications/TensorBar.app &&
     cp -R dist/TensorBar.app /Applications/TensorBar.app
   ```

2. 每次改动需运行单元测试确认通过：

   ```bash
   swift test
   ```

## 常用排查命令

### SwiftPM 模块缓存权限

`swift test` 若报 `~/.cache/clang/ModuleCache: Operation not permitted`，本次测试可改用临时模块缓存。

```bash
tensorbar_module_cache="$(mktemp -d /tmp/tensorbar-swift.XXXXXXXX)" &&
  CLANG_MODULE_CACHE_PATH="$tensorbar_module_cache" swift test --disable-sandbox
```

### SSH GPU 与进程采集

在出现问题的主机上分别检查 GPU 指标、计算进程和 PID 对应的用户名。把 `nct4090` 替换为目标 SSH 别名。手动指定端口时，把 `-p 端口号` 放在 `--` 前。

```bash
tensorbar_ssh_host='nct4090'

ssh -o BatchMode=yes -o ConnectTimeout=5 -- "$tensorbar_ssh_host" \
  'nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits'

ssh -o BatchMode=yes -o ConnectTimeout=5 -- "$tensorbar_ssh_host" \
  'nvidia-smi --query-compute-apps=gpu_uuid,pid,process_name,used_memory --format=csv,noheader,nounits'
printf 'compute-apps exit code: %s\n' "$?"

ssh -o BatchMode=yes -o ConnectTimeout=5 -- "$tensorbar_ssh_host" \
  "/bin/sh -c 'ps -eo pid=,user:32= || ps -eo pid=,user='"
```

- 进程查询退出码为 `0` 且没有进程行，表示当前没有活跃计算进程。非零退出时查看标准错误。排查时保留标准错误和退出码。
- SSH 会通过远端用户的登录 shell 启动命令。组合采集命令中的 `2>/dev/null`、`||` 和括号分组交给显式的 `/bin/sh -c` 解释，兼容 `tcsh` 等登录 shell。
- `ConnectTimeout=5` 约束 SSH 连接建立阶段。应用默认给整个 SSH 采集子进程 10 秒，GPU 指标先输出以后，仍需检查后续两步是否拖慢采集。
