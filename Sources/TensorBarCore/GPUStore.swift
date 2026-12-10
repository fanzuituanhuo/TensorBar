import Foundation
import Observation

@MainActor
@Observable
public final class GPUStore {
    public static let availableRefreshIntervals: [Int] = [5, 10, 15, 30, 60]

    private static let serversStorageKey = "tensorbar.servers.v1"
    private static let refreshIntervalStorageKey = "tensorbar.refreshIntervalSeconds.v1"
    private static let themeStorageKey = "tensorbar.theme.v1"
    private static let showWelcomeOnLaunchStorageKey = "tensorbar.showWelcomeOnLaunch.v1"
    private static let maxHistoryRetentionSeconds: TimeInterval = 24 * 60 * 60

    public private(set) var servers: [ServerConfig] = []
    public private(set) var snapshots: [ServerSnapshot] = []
    public private(set) var refreshIntervalSeconds: Int = 15
    public private(set) var theme: AppTheme = .system
    public private(set) var showWelcomeOnLaunch: Bool = true
    public private(set) var isRefreshing: Bool = false
    public private(set) var availableSSHHosts: [String] = []

    /// In-memory time-series history keyed by server ID -> GPU history key -> samples.
    /// The history key is the GPU UUID (see `GPUInfo.historyKey`) so index reordering
    /// never mixes two physical cards into one curve.
    private var metricHistory: [UUID: [String: [GPUMetricSample]]] = [:]

    private let collector: any GPUCollector
    private let userDefaults: UserDefaults
    private var pollingTask: Task<Void, Never>?
    private var latestRequestGeneration: [UUID: UInt64] = [:]
    private var inFlightTasks: [UUID: Task<Void, Never>] = [:]

    public init(
        collector: any GPUCollector = SSHGPUCollector(),
        userDefaults: UserDefaults = .standard,
        sshHostsProvider: () -> [String] = { SSHConfigParser.loadLocalSSHHosts() }
    ) {
        self.collector = collector
        self.userDefaults = userDefaults
        self.availableSSHHosts = sshHostsProvider()

        loadPreferences()
        syncSnapshotsWithServers()
    }

    // MARK: - Computed Summaries

    public var enabledSnapshots: [ServerSnapshot] {
        snapshots.filter { $0.config.isEnabled }
    }

    public var liveEnabledSnapshots: [ServerSnapshot] {
        enabledSnapshots.filter { !$0.isStale }
    }

    public var totalGPUCount: Int {
        liveEnabledSnapshots.reduce(0) { $0 + $1.totalCount }
    }

    public var freeGPUCount: Int {
        liveEnabledSnapshots.reduce(0) { $0 + $1.freeCount }
    }

    public var unknownGPUCount: Int {
        liveEnabledSnapshots.reduce(0) { $0 + $1.unknownGPUCount }
    }

    /// A complete summary requires every enabled host to be online with full VRAM
    /// readings. Checking only hosts that happen to have readings would call the
    /// missing VRAM of an offline peer "complete".
    public var isMemorySummaryComplete: Bool {
        guard !enabledSnapshots.isEmpty else { return false }
        return enabledSnapshots.allSatisfy(\.isMemorySummaryComplete)
    }

    public var measuredFreeMemoryGiB: Double {
        liveEnabledSnapshots.reduce(0) { $0 + $1.measuredMemoryFreeGiB }
    }

    public var measuredTotalMemoryGiB: Double {
        liveEnabledSnapshots.reduce(0) { $0 + $1.measuredMemoryTotalGiB }
    }

    public var hasAnyConnectedServer: Bool {
        enabledSnapshots.contains { $0.state.isConnected }
    }

    public var hasAnyError: Bool {
        enabledSnapshots.contains { $0.state.errorMessage != nil }
    }

    public var lastUpdatedAt: Date? {
        enabledSnapshots.compactMap { $0.state.lastUpdated }.max()
    }

    /// Concise text displayed directly in the macOS menu bar.
    public var menuBarText: String {
        if enabledSnapshots.isEmpty {
            return "GPU"
        }
        if totalGPUCount > 0 {
            return "\(freeGPUCount)/\(totalGPUCount) GPU"
        }
        if isRefreshing || enabledSnapshots.contains(where: { $0.state.isLoading }) {
            return "…"
        }
        return "--"
    }

    /// Returns samples for the selected range. Callers should pass the same `now`
    /// they use for the chart's x-axis domain, otherwise the plotted window and
    /// the "start … now" labels drift apart.
    public func history(
        for serverID: UUID,
        gpuID: String,
        range: ChartTimeRange,
        now: Date = Date()
    ) -> [GPUMetricSample] {
        guard let samples = metricHistory[serverID]?[gpuID], !samples.isEmpty else {
            return []
        }
        let cutoff = now.addingTimeInterval(-range.durationSeconds)
        return samples.filter { $0.timestamp >= cutoff && $0.timestamp <= now }
    }

    public func setTheme(_ newTheme: AppTheme) {
        theme = newTheme
        userDefaults.set(newTheme.rawValue, forKey: Self.themeStorageKey)
    }

    public func setShowWelcomeOnLaunch(_ enabled: Bool) {
        showWelcomeOnLaunch = enabled
        userDefaults.set(enabled, forKey: Self.showWelcomeOnLaunchStorageKey)
    }

    // MARK: - Polling Lifecycle

    public func startPolling() {
        guard pollingTask == nil else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshAll()
                let interval = max(self.refreshIntervalSeconds, 5)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func restartPollingIfNeeded() {
        guard pollingTask != nil else { return }
        stopPolling()
        startPolling()
    }

    // MARK: - Refreshing

    public func refreshAll() async {
        let targets = servers.filter(\.isEnabled)
        guard !targets.isEmpty else { return }

        let tasks = targets.map { startRefreshTask(for: $0) }
        for task in tasks {
            await task.value
        }
    }

    public func refresh(serverID: UUID) async {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        let task = startRefreshTask(for: server)
        await task.value
    }

    @discardableResult
    private func startRefreshTask(for server: ServerConfig) -> Task<Void, Never> {
        let serverID = server.id
        let generation = nextGeneration(for: serverID)

        inFlightTasks[serverID]?.cancel()
        markLoading(serverID: serverID)

        let collector = self.collector
        let task = Task { [weak self] in
            let outcome: Result<GPUCollectionResult, Error>
            do {
                let result = try await collector.collect(from: server)
                outcome = .success(result)
            } catch is CancellationError {
                self?.finishInFlight(serverID: serverID, generation: generation)
                return
            } catch {
                outcome = .failure(error)
            }

            guard let self else { return }
            defer { self.finishInFlight(serverID: serverID, generation: generation) }

            // Drop stale results from superseded requests or removed/disabled servers.
            guard self.latestRequestGeneration[serverID] == generation,
                  let currentServer = self.servers.first(where: { $0.id == serverID }),
                  currentServer.isEnabled
            else {
                return
            }

            self.apply(result: outcome, for: serverID)
        }

        inFlightTasks[serverID] = task
        isRefreshing = !inFlightTasks.isEmpty
        return task
    }

    private func nextGeneration(for serverID: UUID) -> UInt64 {
        let next = (latestRequestGeneration[serverID] ?? 0) &+ 1
        latestRequestGeneration[serverID] = next
        return next
    }

    private func finishInFlight(serverID: UUID, generation: UInt64) {
        if latestRequestGeneration[serverID] == generation {
            inFlightTasks[serverID] = nil
        }
        isRefreshing = !inFlightTasks.isEmpty
    }

    // MARK: - Server Management

    @discardableResult
    public func addServer(name: String, sshHost: String, port: Int? = nil) -> Bool {
        guard case .success(let destination) = SSHDestination.parse(host: sshHost, port: port) else {
            return false
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = ServerConfig(
            name: trimmedName.isEmpty ? destination.host : trimmedName,
            sshHost: destination.host,
            port: destination.port,
            isEnabled: true
        )

        servers.append(config)
        saveServers()
        syncSnapshotsWithServers()

        Task {
            await refresh(serverID: config.id)
        }
        return true
    }

    public func removeServer(id: UUID) {
        _ = nextGeneration(for: id)
        inFlightTasks[id]?.cancel()
        inFlightTasks[id] = nil
        isRefreshing = !inFlightTasks.isEmpty

        servers.removeAll { $0.id == id }
        metricHistory[id] = nil
        saveServers()
        syncSnapshotsWithServers()
    }

    public func toggleServer(id: UUID) {
        guard let idx = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[idx].isEnabled.toggle()
        saveServers()
        syncSnapshotsWithServers()

        if servers[idx].isEnabled {
            Task {
                await refresh(serverID: id)
            }
        } else {
            _ = nextGeneration(for: id)
            inFlightTasks[id]?.cancel()
            inFlightTasks[id] = nil
            isRefreshing = !inFlightTasks.isEmpty
        }
    }

    public func setRefreshInterval(_ seconds: Int) {
        let clamped = max(seconds, 5)
        refreshIntervalSeconds = clamped
        userDefaults.set(clamped, forKey: Self.refreshIntervalStorageKey)
        restartPollingIfNeeded()
    }

    public func reloadSSHHosts() {
        availableSSHHosts = SSHConfigParser.loadLocalSSHHosts()
    }

    // MARK: - Internal Helpers

    private func markLoading(serverID: UUID) {
        guard let idx = snapshots.firstIndex(where: { $0.id == serverID }) else { return }
        let existingGPUs = snapshots[idx].state.gpus
        let existingProcesses = snapshots[idx].state.processes
        let existingProcessQueryStatus = snapshots[idx].state.processQueryStatus
        let existingLastUpdated = snapshots[idx].state.lastUpdated
        let wasStale = snapshots[idx].state.isStale
        snapshots[idx].state = .loading(
            previousGPUs: existingGPUs.isEmpty ? nil : existingGPUs,
            previousProcesses: existingProcesses,
            previousProcessQueryStatus: existingProcessQueryStatus,
            lastUpdatedAt: existingLastUpdated,
            wasStale: wasStale
        )
    }

    private func apply(result: Result<GPUCollectionResult, Error>, for serverID: UUID) {
        guard let idx = snapshots.firstIndex(where: { $0.id == serverID }) else { return }
        switch result {
        case .success(let collection):
            snapshots[idx].state = .connected(
                gpus: collection.gpus,
                processes: collection.processes,
                processQueryStatus: collection.processQueryStatus,
                updatedAt: collection.collectedAt,
                latencyMs: collection.latencyMs
            )
            recordHistory(collection, for: serverID)
        case .failure(let error):
            let previous = snapshots[idx].state.gpus
            let previousProcesses = snapshots[idx].state.processes
            let previousProcessQueryStatus = snapshots[idx].state.processQueryStatus
            let previousLastUpdated = snapshots[idx].state.lastUpdated
            snapshots[idx].state = .error(
                message: error.localizedDescription,
                lastKnownGPUs: previous.isEmpty ? nil : previous,
                lastKnownProcesses: previousProcesses,
                lastKnownProcessQueryStatus: previousProcessQueryStatus,
                lastUpdatedAt: previousLastUpdated,
                failedAt: Date()
            )
        }
    }

    private func syncSnapshotsWithServers() {
        let existingByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0.state) })
        snapshots = servers.map { server in
            ServerSnapshot(config: server, state: existingByID[server.id] ?? .idle)
        }
    }

    private func recordHistory(_ collection: GPUCollectionResult, for serverID: UUID) {
        let cutoff = collection.collectedAt.addingTimeInterval(-Self.maxHistoryRetentionSeconds)
        var serverSeries = metricHistory[serverID] ?? [:]

        for gpu in collection.gpus {
            // Skip history points for GPUs that omit utilization/VRAM; charting a
            // fabricated zero would misreport an unknown reading as idle.
            guard let utilizationPercent = gpu.utilizationPercent,
                  let memoryRatio = gpu.memoryRatio,
                  let memoryUsedGiB = gpu.memoryUsedGiB
            else { continue }

            var samples = serverSeries[gpu.historyKey] ?? []
            samples.append(
                GPUMetricSample(
                    timestamp: collection.collectedAt,
                    utilizationPercent: utilizationPercent,
                    memoryRatio: memoryRatio,
                    memoryUsedGiB: memoryUsedGiB,
                    temperatureC: gpu.temperatureC,
                    powerDrawW: gpu.powerDrawW
                )
            )
            if samples.count > 120 {
                samples.removeAll { $0.timestamp < cutoff }
            }
            serverSeries[gpu.historyKey] = samples
        }

        metricHistory[serverID] = serverSeries
    }

    private func loadPreferences() {
        let savedInterval = userDefaults.integer(forKey: Self.refreshIntervalStorageKey)
        if savedInterval >= 5 {
            refreshIntervalSeconds = savedInterval
        }

        if let rawTheme = userDefaults.string(forKey: Self.themeStorageKey),
           let decodedTheme = AppTheme(rawValue: rawTheme) {
            theme = decodedTheme
        }

        if userDefaults.object(forKey: Self.showWelcomeOnLaunchStorageKey) != nil {
            showWelcomeOnLaunch = userDefaults.bool(forKey: Self.showWelcomeOnLaunchStorageKey)
        }

        if let data = userDefaults.data(forKey: Self.serversStorageKey),
           let decoded = try? JSONDecoder().decode([ServerConfig].self, from: data) {
            servers = decoded
        } else if availableSSHHosts.contains("nct4090") {
            // Auto-configure nct4090 on first launch if present in ~/.ssh/config
            servers = [ServerConfig(name: "nct4090", sshHost: "nct4090")]
            saveServers()
        }
    }

    private func saveServers() {
        if let data = try? JSONEncoder().encode(servers) {
            userDefaults.set(data, forKey: Self.serversStorageKey)
        }
    }
}
