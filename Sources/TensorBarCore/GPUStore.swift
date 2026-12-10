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
    private static let watchSettingsStorageKey = "tensorbar.watch.v1"
    private static let watchHistoryStorageKey = "tensorbar.watch.history.v1"
    private static let maxHistoryRetentionSeconds: TimeInterval = 24 * 60 * 60
    public static let maxWatchHistoryCount = 50

    public private(set) var servers: [ServerConfig] = []
    public private(set) var snapshots: [ServerSnapshot] = []
    public private(set) var refreshIntervalSeconds: Int = 15
    public private(set) var theme: AppTheme = .system
    public private(set) var showWelcomeOnLaunch: Bool = true
    public private(set) var isRefreshing: Bool = false
    public private(set) var availableSSHHosts: [String] = []
    public private(set) var watchSettings = GPUWatchSettings()
    /// Newest first, capped at `maxWatchHistoryCount`.
    public private(set) var watchHistory: [GPUWatchRecord] = []
    /// Alerts recorded since the history was last viewed.
    public private(set) var unreadWatchCount: Int = 0

    /// Called on the main actor with alerts that should be shown as banners.
    /// Alerts produced during quiet hours are only recorded in `watchHistory`.
    public var onWatchAlerts: (@MainActor ([GPUWatchRecord]) -> Void)?
    private var watchEngine = GPUWatchEngine()
    private let clock: @Sendable () -> Date

    /// In-memory time-series history keyed by server ID -> GPU history key -> samples.
    /// The history key is the GPU UUID (see `GPUInfo.historyKey`) so index reordering
    /// never mixes two physical cards into one curve.
    var metricHistory: [UUID: [String: [GPUMetricSample]]] = [:]

    private let collector: any GPUCollector
    private let userDefaults: UserDefaults
    private let sshPortResolver: @Sendable (String) async throws -> Int
    /// Effective ports learned while adding a server. Kept for cheap duplicate
    /// hints; failures are never cached, so a retry probes again.
    private var resolvedDefaultPorts: [String: Int] = [:]
    private var pollingTask: Task<Void, Never>?
    private var latestRequestGeneration: [UUID: UInt64] = [:]
    private var inFlightTasks: [UUID: Task<Void, Never>] = [:]

    public init(
        collector: any GPUCollector = SSHGPUCollector(),
        userDefaults: UserDefaults = .standard,
        sshHostsProvider: () -> [String] = { SSHConfigParser.loadLocalSSHHosts() },
        sshPortResolver: @escaping @Sendable (String) async throws -> Int = { host in
            try await SSHConfigParser.resolveEffectivePortAsync(for: host)
        },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.collector = collector
        self.userDefaults = userDefaults
        self.sshPortResolver = sshPortResolver
        self.clock = clock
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
        enabledSnapshots.compactMap(\.lastUpdated).max()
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

    /// Mean utilization across all GPUs of a host. Every GPU of one collection shares
    /// the same timestamp, so samples are grouped by it.
    public func hostAverageHistory(
        for serverID: UUID,
        range: ChartTimeRange,
        now: Date = Date()
    ) -> [GPUMetricSample] {
        guard let series = metricHistory[serverID], !series.isEmpty else { return [] }
        let cutoff = now.addingTimeInterval(-range.durationSeconds)
        let points = series.values.joined().filter { $0.timestamp >= cutoff && $0.timestamp <= now }
        return Dictionary(grouping: points, by: \.timestamp)
            .map { timestamp, group in
                let count = Double(group.count)
                return GPUMetricSample(
                    timestamp: timestamp,
                    utilizationPercent: Int((Double(group.reduce(0) { $0 + $1.utilizationPercent }) / count).rounded()),
                    memoryRatio: group.reduce(0) { $0 + $1.memoryRatio } / count,
                    memoryUsedGiB: group.reduce(0) { $0 + $1.memoryUsedGiB }
                )
            }
            .sorted { $0.timestamp < $1.timestamp }
    }

    public func setTheme(_ newTheme: AppTheme) {
        theme = newTheme
        userDefaults.set(newTheme.rawValue, forKey: Self.themeStorageKey)
    }

    public func setWatchSettings(_ settings: GPUWatchSettings) {
        let wasEnabled = watchSettings.isEnabled
        watchSettings = settings
        if let data = try? JSONEncoder().encode(settings) {
            userDefaults.set(data, forKey: Self.watchSettingsStorageKey)
        }
        // Re-baseline whenever rules are turned on so old state never fires.
        if !settings.isEnabled || !wasEnabled {
            watchEngine.resetAll()
        }
    }

    public func addWatchRule(_ rule: GPUWatchRule) {
        var next = watchSettings
        next.rules.append(rule)
        setWatchSettings(next)
    }

    public func updateWatchRule(_ rule: GPUWatchRule) {
        guard let idx = watchSettings.rules.firstIndex(where: { $0.id == rule.id }) else { return }
        var next = watchSettings
        next.rules[idx] = rule
        setWatchSettings(next)
    }

    public func removeWatchRule(id: UUID) {
        var next = watchSettings
        next.rules.removeAll { $0.id == id }
        setWatchSettings(next)
    }

    public func markWatchHistorySeen() {
        unreadWatchCount = 0
    }

    public func clearWatchHistory() {
        watchHistory = []
        unreadWatchCount = 0
        userDefaults.removeObject(forKey: Self.watchHistoryStorageKey)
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

    /// Cheap, cache-only duplicate hint for list filtering. A host whose
    /// effective port has not been resolved yet counts as distinct; `addServer`
    /// does the authoritative check after resolving the port off the main thread.
    public func containsServer(matching destination: SSHDestination) -> Bool {
        let targetHost = SSHDestination.canonicalHost(destination.host)
        let targetEndpoint = cachedEndpoint(for: destination)
        return servers.contains { server in
            guard case .success(let existing) = SSHDestination.parse(host: server.sshHost, port: server.port),
                  SSHDestination.canonicalHost(existing.host) == targetHost
            else {
                return false
            }
            // Two port-less entries are the same alias regardless of its configured port.
            if destination.port == nil, existing.port == nil {
                return true
            }
            guard let targetEndpoint, let existingEndpoint = cachedEndpoint(for: existing) else {
                return false
            }
            return targetEndpoint.port == existingEndpoint.port
        }
    }

    private func cachedEffectivePort(for destination: SSHDestination) -> Int? {
        if let explicitPort = destination.port {
            return explicitPort
        }
        return resolvedDefaultPorts[SSHDestination.canonicalHost(destination.host)]
    }

    private func cachedEndpoint(for destination: SSHDestination) -> SSHDestination.Endpoint? {
        guard let port = cachedEffectivePort(for: destination) else {
            return nil
        }
        return destination.endpoint(defaultPort: port)
    }

    public func containsServer(sshHost: String, port: Int? = nil) -> Bool {
        guard case .success(let destination) = SSHDestination.parse(host: sshHost, port: port) else {
            return false
        }
        return containsServer(matching: destination)
    }

    /// Resolves the effective port (when omitted) before checking for duplicates
    /// and saving. Resolution runs off the main actor under a deadline, so the
    /// UI stays responsive and the surrounding task can cancel it.
    ///
    /// Deduplication and insertion run together on the main actor with no awaits
    /// in between, so concurrent add requests for the same target cannot race.
    @discardableResult
    public func addServer(name: String, sshHost: String, port: Int? = nil) async throws -> AddServerOutcome {
        guard case .success(let destination) = SSHDestination.parse(host: sshHost, port: port) else {
            return .invalid
        }
        guard let effectivePort = try await resolveEffectivePort(for: destination) else {
            return .unresolvedPort
        }

        let targetHost = SSHDestination.canonicalHost(destination.host)
        while true {
            try Task.checkCancellation()

            var unresolvedExisting: SSHDestination?
            var isDuplicate = false

            for server in servers {
                guard case .success(let existing) = SSHDestination.parse(host: server.sshHost, port: server.port),
                      SSHDestination.canonicalHost(existing.host) == targetHost
                else {
                    continue
                }
                if let existingPort = cachedEffectivePort(for: existing) {
                    if existingPort == effectivePort {
                        isDuplicate = true
                        break
                    }
                } else {
                    unresolvedExisting = existing
                    break
                }
            }

            if isDuplicate {
                return .duplicate
            }

            if let unresolvedExisting {
                guard (try await resolveEffectivePort(for: unresolvedExisting)) != nil else {
                    return .unresolvedPort
                }
                continue
            }

            // Re-check cancellation right before mutating state so a task cancelled
            // while resolution was finishing never writes a server.
            try Task.checkCancellation()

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
            return .added(config)
        }
    }

    /// Returns the effective port, or `nil` when resolution failed. Only
    /// `CancellationError` propagates, so callers can keep the form untouched.
    private func resolveEffectivePort(for destination: SSHDestination) async throws -> Int? {
        if let explicitPort = destination.port {
            return explicitPort
        }
        let cacheKey = SSHDestination.canonicalHost(destination.host)
        if let cachedPort = resolvedDefaultPorts[cacheKey] {
            return cachedPort
        }
        do {
            let resolved = try await sshPortResolver(destination.host)
            let effectivePort = (1...65_535).contains(resolved) ? resolved : 22
            resolvedDefaultPorts[cacheKey] = effectivePort
            return effectivePort
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    public func removeServer(id: UUID) {
        _ = nextGeneration(for: id)
        inFlightTasks[id]?.cancel()
        inFlightTasks[id] = nil
        isRefreshing = !inFlightTasks.isEmpty

        servers.removeAll { $0.id == id }
        metricHistory[id] = nil
        watchEngine.reset(serverID: id)
        if watchSettings.rules.contains(where: { $0.serverID == id }) {
            var next = watchSettings
            next.rules.removeAll { $0.serverID == id }
            setWatchSettings(next)
        }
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
        resolvedDefaultPorts.removeAll()
        availableSSHHosts = SSHConfigParser.loadLocalSSHHosts()
    }

    // MARK: - Internal Helpers

    private func markLoading(serverID: UUID) {
        guard let idx = snapshots.firstIndex(where: { $0.id == serverID }) else { return }
        snapshots[idx].state = .loading(wasStale: snapshots[idx].state.isStale)
    }

    private func apply(result: Result<GPUCollectionResult, Error>, for serverID: UUID) {
        guard let idx = snapshots.firstIndex(where: { $0.id == serverID }) else { return }
        switch result {
        case .success(let collection):
            snapshots[idx].lastSample = ServerSample(
                gpus: collection.gpus,
                processes: collection.processes,
                processQueryStatus: collection.processQueryStatus,
                livePIDs: collection.livePIDs,
                updatedAt: collection.collectedAt,
                latencyMs: collection.latencyMs
            )
            snapshots[idx].state = .connected
            recordHistory(collection, for: serverID)
            evaluateWatch(serverID: serverID, idx: idx)
        case .failure(let error):
            snapshots[idx].state = .error(
                message: error.localizedDescription,
                failedAt: Date()
            )
            watchEngine.recordCollectionFailure(serverID: serverID)
        }
    }

    private func evaluateWatch(serverID: UUID, idx: Int) {
        guard let sample = snapshots[idx].lastSample else { return }
        guard watchSettings.isEnabled else {
            watchEngine.reset(serverID: serverID)
            return
        }
        let serverName = snapshots[idx].config.displayName
        let events = watchEngine.evaluate(
            serverID: serverID,
            serverName: serverName,
            sample: sample,
            settings: watchSettings
        )
        guard !events.isEmpty else { return }
        let now = clock()
        let silenced = watchSettings.quietHours.contains(now)
        let records = events.map {
            GPUWatchRecord(event: $0, serverName: serverName, date: now, wasSilenced: silenced)
        }
        recordWatchAlerts(records)
        if !silenced { onWatchAlerts?(records) }
    }

    func recordWatchAlerts(_ records: [GPUWatchRecord]) {
        watchHistory = Array((records.reversed() + watchHistory).prefix(Self.maxWatchHistoryCount))
        unreadWatchCount = min(unreadWatchCount + records.count, Self.maxWatchHistoryCount)
        if let data = try? JSONEncoder().encode(watchHistory) {
            userDefaults.set(data, forKey: Self.watchHistoryStorageKey)
        }
    }

    func applyDemoSnapshots(_ items: [(ServerConfig, GPUCollectionResult)]) {
        servers = items.map(\.0)
        snapshots = items.map { server, collection in
            ServerSnapshot(
                config: server,
                state: .connected,
                lastSample: ServerSample(
                    gpus: collection.gpus,
                    processes: collection.processes,
                    processQueryStatus: collection.processQueryStatus,
                    livePIDs: collection.livePIDs,
                    updatedAt: collection.collectedAt,
                    latencyMs: collection.latencyMs
                )
            )
        }
    }

    private func syncSnapshotsWithServers() {
        let existingByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, ($0.state, $0.lastSample)) })
        snapshots = servers.map { server in
            let existing = existingByID[server.id]
            return ServerSnapshot(
                config: server,
                state: existing?.0 ?? .idle,
                lastSample: existing?.1
            )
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

        if let data = userDefaults.data(forKey: Self.watchSettingsStorageKey),
           let decoded = try? JSONDecoder().decode(GPUWatchSettings.self, from: data) {
            watchSettings = decoded
        }

        if let data = userDefaults.data(forKey: Self.watchHistoryStorageKey),
           let decoded = try? JSONDecoder().decode([GPUWatchRecord].self, from: data) {
            watchHistory = Array(decoded.prefix(Self.maxWatchHistoryCount))
        }

        if let data = userDefaults.data(forKey: Self.serversStorageKey),
           let decoded = try? JSONDecoder().decode([ServerConfig].self, from: data) {
            servers = decoded
        }
    }

    private func saveServers() {
        if let data = try? JSONEncoder().encode(servers) {
            userDefaults.set(data, forKey: Self.serversStorageKey)
        }
    }
}
