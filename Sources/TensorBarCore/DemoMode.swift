import Foundation

/// Provides an isolated, offline demo `GPUStore` for screenshots and UI previews
/// without reading `~/.ssh/config`, touching `UserDefaults.standard`, or running SSH.
public struct DemoGPUCollector: GPUCollector {
    private let servers: [ServerConfig]

    public init(servers: [ServerConfig]) {
        self.servers = servers
    }

    public func collect(from server: ServerConfig) async throws -> ServerSample {
        if server.sshHost == "cluster-a100" {
            return Self.clusterA100Sample()
        }
        return Self.lab4090Sample()
    }

    private static func lab4090Sample() -> ServerSample {
        let gpus: [GPUInfo] = [
            GPUInfo(index: 0, uuid: "GPU-DEMO-4090-00", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 94, memoryUsedMiB: 19840, memoryTotalMiB: 24564, temperatureC: 72, powerDrawW: 388, powerLimitW: 450),
            GPUInfo(index: 1, uuid: "GPU-DEMO-4090-01", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 87, memoryUsedMiB: 16420, memoryTotalMiB: 24564, temperatureC: 69, powerDrawW: 352, powerLimitW: 450),
            GPUInfo(index: 2, uuid: "GPU-DEMO-4090-02", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 22, memoryUsedMiB: 6240, memoryTotalMiB: 24564, temperatureC: 48, powerDrawW: 124, powerLimitW: 450),
            GPUInfo(index: 3, uuid: "GPU-DEMO-4090-03", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 0, memoryUsedMiB: 18, memoryTotalMiB: 24564, temperatureC: 34, powerDrawW: 26, powerLimitW: 450),
            GPUInfo(index: 4, uuid: "GPU-DEMO-4090-04", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 98, memoryUsedMiB: 22100, memoryTotalMiB: 24564, temperatureC: 76, powerDrawW: 418, powerLimitW: 450),
            GPUInfo(index: 5, uuid: "GPU-DEMO-4090-05", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 2, memoryUsedMiB: 24, memoryTotalMiB: 24564, temperatureC: 35, powerDrawW: 28, powerLimitW: 450),
            GPUInfo(index: 6, uuid: "GPU-DEMO-4090-06", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 64, memoryUsedMiB: 11200, memoryTotalMiB: 24564, temperatureC: 61, powerDrawW: 265, powerLimitW: 450),
            GPUInfo(index: 7, uuid: "GPU-DEMO-4090-07", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 0, memoryUsedMiB: 16, memoryTotalMiB: 24564, temperatureC: 33, powerDrawW: 24, powerLimitW: 450)
        ]

        let processes: [GPUProcessInfo] = [
            GPUProcessInfo(
                pid: 2595313, gpuUUID: "GPU-DEMO-4090-00", gpuIndex: 0,
                username: "researcher", processName: "/opt/conda/bin/python", usedMemoryMiB: 11680,
                elapsedSeconds: 9240, command: "python train.py --config configs/qwen_sft.yaml --epochs 5 --wandb-key=***",
                isOwnedByLoginUser: true
            ),
            GPUProcessInfo(
                pid: 2595300, gpuUUID: "GPU-DEMO-4090-00", gpuIndex: 0,
                username: "alice", processName: "/usr/bin/python3", usedMemoryMiB: 7980,
                elapsedSeconds: 2520, command: "python3 evaluate.py --checkpoint ckpt/step_4000 --batch-size 32",
                isOwnedByLoginUser: false
            ),
            GPUProcessInfo(
                pid: 2892998, gpuUUID: "GPU-DEMO-4090-01", gpuIndex: 1,
                username: "researcher", processName: "/opt/conda/bin/python", usedMemoryMiB: 16240,
                elapsedSeconds: 18720, command: "python train_diffusion.py --resolution 1024 --lr 1e-4",
                isOwnedByLoginUser: true
            ),
            GPUProcessInfo(
                pid: 2127720, gpuUUID: "GPU-DEMO-4090-02", gpuIndex: 2,
                username: "bob", processName: "/opt/conda/bin/python", usedMemoryMiB: 6120,
                elapsedSeconds: 4080, command: "python main.py --mode eval --dataset mmlu",
                isOwnedByLoginUser: false
            ),
            GPUProcessInfo(
                pid: 3104812, gpuUUID: "GPU-DEMO-4090-04", gpuIndex: 4,
                username: "charlie", processName: "/opt/conda/bin/python", usedMemoryMiB: 21950,
                elapsedSeconds: 41400, command: "torchrun --nproc_per_node=1 pretrain.py --seq-len 8192",
                isOwnedByLoginUser: false
            ),
            GPUProcessInfo(
                pid: 3180221, gpuUUID: "GPU-DEMO-4090-06", gpuIndex: 6,
                username: "alice", processName: "/opt/conda/bin/python", usedMemoryMiB: 11040,
                elapsedSeconds: 6180, command: "python serve_vllm.py --model llama-3-8b --port 8000",
                isOwnedByLoginUser: false
            )
        ]

        return ServerSample(
            gpus: gpus,
            processes: processes,
            processQueryStatus: .available,
            latencyMs: 18
        )
    }

    private static func clusterA100Sample() -> ServerSample {
        let gpus: [GPUInfo] = [
            GPUInfo(index: 0, uuid: "GPU-DEMO-A100-00", name: "NVIDIA A100-SXM4-80GB", utilizationPercent: 91, memoryUsedMiB: 69120, memoryTotalMiB: 81920, temperatureC: 64, powerDrawW: 340, powerLimitW: 400),
            GPUInfo(index: 1, uuid: "GPU-DEMO-A100-01", name: "NVIDIA A100-SXM4-80GB", utilizationPercent: 89, memoryUsedMiB: 68800, memoryTotalMiB: 81920, temperatureC: 63, powerDrawW: 332, powerLimitW: 400),
            GPUInfo(index: 2, uuid: "GPU-DEMO-A100-02", name: "NVIDIA A100-SXM4-80GB", utilizationPercent: 4, memoryUsedMiB: 512, memoryTotalMiB: 81920, temperatureC: 36, powerDrawW: 58, powerLimitW: 400),
            GPUInfo(index: 3, uuid: "GPU-DEMO-A100-03", name: "NVIDIA A100-SXM4-80GB", utilizationPercent: 0, memoryUsedMiB: 12, memoryTotalMiB: 81920, temperatureC: 33, powerDrawW: 49, powerLimitW: 400)
        ]

        let processes: [GPUProcessInfo] = [
            GPUProcessInfo(
                pid: 941205, gpuUUID: "GPU-DEMO-A100-00", gpuIndex: 0,
                username: "researcher", processName: "/opt/conda/bin/python", usedMemoryMiB: 68900,
                elapsedSeconds: 52200, command: "deepspeed train_llm.py --zero-stage 2 --grad-accum 8",
                isOwnedByLoginUser: true
            ),
            GPUProcessInfo(
                pid: 941206, gpuUUID: "GPU-DEMO-A100-01", gpuIndex: 1,
                username: "researcher", processName: "/opt/conda/bin/python", usedMemoryMiB: 68580,
                elapsedSeconds: 52200, command: "deepspeed train_llm.py --zero-stage 2 --grad-accum 8",
                isOwnedByLoginUser: true
            )
        ]

        return ServerSample(
            gpus: gpus,
            processes: processes,
            processQueryStatus: .available,
            latencyMs: 24
        )
    }
}

extension GPUStore {
    /// Creates an isolated demo store pre-populated with sanitized servers, GPUs,
    /// processes, and utilization history for screenshots.
    public static func makeDemo() -> GPUStore {
        let suiteName = "com.tensorbar.demo.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let servers = [
            ServerConfig(name: "lab-4090-01", sshHost: "lab-4090-01"),
            ServerConfig(name: "cluster-a100", sshHost: "cluster-a100")
        ]

        let store = GPUStore(
            collector: DemoGPUCollector(servers: servers),
            remoteExecutor: DemoRemoteExecutor(),
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        store.setShowWelcomeOnLaunch(false)
        let items = servers.map { ($0, DemoGPUCollector.sample(for: $0)) }
        store.applyDemoSnapshots(items)
        store.seedDemoHistory()
        store.seedDemoWatchHistory()
        store.seedDemoProjectJobs()
        return store
    }

    func seedDemoWatchHistory(now: Date = Date()) {
        guard snapshots.count >= 2 else { return }
        let lab = snapshots[0].config
        let a100 = snapshots[1].config
        // Oldest first; `recordWatchAlerts` keeps the newest on top.
        recordWatchAlerts([
            GPUWatchRecord(
                date: now.addingTimeInterval(-6 * 3600), kind: .processExit,
                serverID: a100.id, serverName: a100.displayName, gpuIndexes: [2], pid: 940112,
                title: "Your process train_llm.py exited",
                body: "\(a100.displayName) · PID 940112 · GPU 2 · ran 9h 12m",
                wasSilenced: true
            ),
            GPUWatchRecord(
                date: now.addingTimeInterval(-42 * 60), kind: .vramFree,
                serverID: a100.id, serverName: a100.displayName, gpuIndexes: [3],
                title: "≥ 60 GB VRAM free",
                body: "\(a100.displayName) · GPU 3: 80.0 GB",
                wasSilenced: false
            ),
            GPUWatchRecord(
                date: now.addingTimeInterval(-8 * 60), kind: .gpuIdle,
                serverID: lab.id, serverName: lab.displayName, gpuIndexes: [5, 7],
                title: "GPUs 5, 7 are idle",
                body: lab.displayName,
                wasSilenced: false
            )
        ])
    }

    func seedDemoHistory(now: Date = Date()) {
        let wave: [Int] = [62, 68, 74, 71, 80, 85, 88, 84, 90, 92, 95, 91, 94]
        for snapshot in snapshots {
            let sample = DemoGPUCollector.sample(for: snapshot.config)
            var series: [String: [GPUMetricSample]] = [:]
            for gpu in sample.gpus {
                let base = gpu.utilizationPercent ?? 0
                let ratio = gpu.memoryRatio ?? 0
                let usedGiB = gpu.memoryUsedGiB ?? 0
                let samples = wave.enumerated().map { idx, point -> GPUMetricSample in
                    let offset = TimeInterval(-(wave.count - 1 - idx) * 300)
                    let value = base == 0 ? 0 : max(0, min(100, base + (point - 82)))
                    return GPUMetricSample(
                        timestamp: now.addingTimeInterval(offset),
                        utilizationPercent: value,
                        memoryRatio: ratio,
                        memoryUsedGiB: usedGiB
                    )
                }
                series[gpu.historyKey] = samples
            }
            metricHistory[snapshot.id] = series
        }
    }
}

private extension DemoGPUCollector {
    static func sample(for server: ServerConfig) -> ServerSample {
        server.sshHost == "cluster-a100" ? clusterA100Sample() : lab4090Sample()
    }
}
