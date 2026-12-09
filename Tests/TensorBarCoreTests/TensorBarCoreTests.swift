import Foundation
import Testing
@testable import TensorBarCore

@Suite("NvidiaSMIParser & GPUInfo")
struct NvidiaSMIParserTests {
    @Test("Parses 8x RTX 4090 CSV output and classifies availability")
    func parsesMultiGPUOutput() throws {
        let sample = """
        0, NVIDIA GeForce RTX 4090, 0, 18, 24564, 33, 19.42, 450.00
        1, NVIDIA GeForce RTX 4090, 98, 22410, 24564, 72, 412.50, 450.00
        2, NVIDIA GeForce RTX 4090, 25, 4200, 24564, 48, 95.10, 450.00
        3, NVIDIA GeForce RTX 4090, 2, 512, 24564, 35, 22.00, 450.00
        """

        let gpus = try NvidiaSMIParser.parse(sample)
        #expect(gpus.count == 4)

        #expect(gpus[0].index == 0)
        #expect(gpus[0].shortName == "RTX 4090")
        #expect(gpus[0].availability == .available)
        #expect(gpus[0].isAvailable == true)
        #expect(gpus[0].temperatureC == 33)
        #expect(gpus[0].powerDrawW == 19.42)

        #expect(gpus[1].availability == .busy)
        #expect(gpus[1].isAvailable == false)

        #expect(gpus[2].availability == .light)
        #expect(gpus[2].isAvailable == false)

        #expect(gpus[3].availability == .available)
        #expect(gpus[3].isAvailable == true)
    }

    @Test("Handles N/A fields and SSH banner noise")
    func handlesNotAvailableAndBannerNoise() throws {
        let sample = """
        Welcome to Lab Ubuntu 22.04 LTS
        Last login: Thu Dec 10 05:00:00 2026
        0, NVIDIA A100-SXM4-80GB, 5, 1024, 81920, [N/A], [Not Supported], [N/A]
        """

        let gpus = try NvidiaSMIParser.parse(sample)
        #expect(gpus.count == 1)
        #expect(gpus[0].shortName == "A100-SXM4-80GB")
        #expect(gpus[0].temperatureC == nil)
        #expect(gpus[0].powerDrawW == nil)
        #expect(gpus[0].powerLimitW == nil)
        #expect(gpus[0].isAvailable == true)
    }

    @Test("Throws on empty or unparseable output")
    func throwsOnInvalidOutput() {
        #expect(throws: NvidiaSMIParserError.emptyOutput) {
            _ = try NvidiaSMIParser.parse("   \n  ")
        }
        #expect(throws: NvidiaSMIParserError.noValidGPULines) {
            _ = try NvidiaSMIParser.parse("NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver.")
        }
    }
}

@Suite("SSHConfigParser")
struct SSHConfigParserTests {
    @Test("Extracts concrete hosts and ignores wildcards and comments")
    func parsesSSHConfigHosts() {
        let config = """
        # Lab servers
        Host nct4090
            HostName 10.10.1.5
            User alice

        Host lab-a100 lab-h100 # inline comment
            HostName 10.10.1.6

        Host *.internal !bastion *
            ServerAliveInterval 60

        Host=nct4090
            Port 2222
        """

        let hosts = SSHConfigParser.parseHosts(from: config)
        #expect(hosts == ["nct4090", "lab-a100", "lab-h100"])
    }
}

private struct MockCollector: GPUCollector {
    let handler: @Sendable (ServerConfig) async throws -> GPUCollectionResult

    func collect(from server: ServerConfig) async throws -> GPUCollectionResult {
        try await handler(server)
    }
}

private enum MockError: Error, LocalizedError {
    case unreachable
    var errorDescription: String? { "连接超时" }
}

@Suite("GPUStore")
@MainActor
struct GPUStoreTests {
    @Test("Refreshes servers, computes free count, and preserves stale GPUs on error")
    func refreshAndStaleFallback() async {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let shouldFail = LockedFlag(false)
        let collector = MockCollector { _ in
            if shouldFail.get() {
                throw MockError.unreachable
            }
            return GPUCollectionResult(
                gpus: [
                    GPUInfo(index: 0, name: "NVIDIA GeForce RTX 4090", utilizationPercent: 0, memoryUsedMiB: 20, memoryTotalMiB: 24564),
                    GPUInfo(index: 1, name: "NVIDIA GeForce RTX 4090", utilizationPercent: 95, memoryUsedMiB: 20000, memoryTotalMiB: 24564),
                    GPUInfo(index: 2, name: "NVIDIA GeForce RTX 4090", utilizationPercent: 3, memoryUsedMiB: 400, memoryTotalMiB: 24564)
                ],
                latencyMs: 820
            )
        }

        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { ["nct4090"] }
        )

        // Auto-configured nct4090 from sshHostsProvider
        #expect(store.servers.count == 1)
        #expect(store.servers[0].sshHost == "nct4090")

        await store.refreshAll()

        #expect(store.totalGPUCount == 3)
        #expect(store.freeGPUCount == 2)
        #expect(store.menuBarText == "2/3 GPU")
        #expect(store.snapshots[0].cudaVisibleDevicesCommand == "CUDA_VISIBLE_DEVICES=0,2")

        let history = store.history(for: store.servers[0].id, gpuIndex: 1, range: .fiveMinutes)
        #expect(history.count == 1)
        #expect(history[0].utilizationPercent == 95)

        store.setTheme(.dark)
        #expect(store.theme == .dark)

        let firstSyncTime = store.snapshots[0].state.lastUpdated
        #expect(firstSyncTime != nil)

        // Simulate transient SSH error:
        // - Historical GPUs & last successful timestamp are retained for reference
        // - Host is marked stale/unknown and excluded from free counts, menu bar text, and copy commands
        shouldFail.set(true)
        await store.refreshAll()

        #expect(store.hasAnyError == true)
        #expect(store.snapshots[0].isStale == true)
        #expect(store.snapshots[0].state.errorMessage == "连接超时")
        #expect(store.snapshots[0].state.lastUpdated == firstSyncTime)
        #expect(store.snapshots[0].gpus.count == 3)
        #expect(store.snapshots[0].availableGPUs.isEmpty)
        #expect(store.snapshots[0].freeCount == 0)
        #expect(store.snapshots[0].totalCount == 0)
        #expect(store.snapshots[0].cudaVisibleDevicesCommand == nil)
        #expect(store.freeGPUCount == 0)
        #expect(store.totalGPUCount == 0)
        #expect(store.menuBarText == "--")
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool) { self.value = initial }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}
