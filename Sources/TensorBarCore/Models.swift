import Foundation

public enum GPUAvailability: String, Sendable, Equatable, Codable {
    case available
    case light
    case busy
    /// One or more core metrics (utilization, VRAM) are unavailable, so the GPU
    /// cannot be classified as idle.
    case unknown

    public var label: String {
        switch self {
        case .available: return "空闲"
        case .light: return "轻载"
        case .busy: return "占用"
        case .unknown: return "未知"
        }
    }
}

public struct GPUInfo: Identifiable, Sendable, Equatable, Codable {
    public let index: Int
    public let uuid: String?
    public let name: String
    /// `nil` when nvidia-smi reports N/A for utilization or VRAM. The device is
    /// still tracked so it contributes to the total GPU count.
    public let utilizationPercent: Int?
    public let memoryUsedMiB: Int?
    public let memoryTotalMiB: Int?
    public let temperatureC: Int?
    public let powerDrawW: Double?
    public let powerLimitW: Double?

    public var id: Int { index }

    public init(
        index: Int,
        uuid: String? = nil,
        name: String,
        utilizationPercent: Int? = nil,
        memoryUsedMiB: Int? = nil,
        memoryTotalMiB: Int? = nil,
        temperatureC: Int? = nil,
        powerDrawW: Double? = nil,
        powerLimitW: Double? = nil
    ) {
        self.index = index
        let trimmedUUID = uuid?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.uuid = (trimmedUUID?.isEmpty == false) ? trimmedUUID : nil
        self.name = name
        self.utilizationPercent = utilizationPercent
        self.memoryUsedMiB = memoryUsedMiB
        self.memoryTotalMiB = memoryTotalMiB
        self.temperatureC = temperatureC
        self.powerDrawW = powerDrawW
        self.powerLimitW = powerLimitW
    }

    /// Stable identifier for CUDA_VISIBLE_DEVICES: prefers GPU UUID to avoid CUDA/NVML index order mismatch.
    public var cudaDeviceIdentifier: String {
        uuid ?? String(index)
    }

    /// Stable key for time-series history. Uses the UUID so a driver restart or
    /// device reordering cannot graft another card's samples onto this index.
    /// Falls back to a tagged index only when the driver reports no UUID.
    public var historyKey: String {
        uuid ?? "index:\(index)"
    }

    public var cudaVisibleDevicesCommand: String {
        "CUDA_VISIBLE_DEVICES=\(cudaDeviceIdentifier)"
    }

    /// VRAM usage fraction, or `nil` when used/total readings are unavailable.
    public var memoryRatio: Double? {
        guard let memoryUsedMiB,
              let memoryTotalMiB,
              memoryTotalMiB > 0
        else { return nil }
        return min(max(Double(memoryUsedMiB) / Double(memoryTotalMiB), 0), 1)
    }

    public var memoryUsedGiB: Double? {
        memoryUsedMiB.map { Double($0) / 1024.0 }
    }

    public var memoryTotalGiB: Double? {
        memoryTotalMiB.map { Double($0) / 1024.0 }
    }

    /// Unused VRAM in GiB; nil when used or total is unknown.
    public var memoryFreeGiB: Double? {
        guard let used = memoryUsedGiB, let total = memoryTotalGiB else { return nil }
        return max(0, total - used)
    }

    public var shortName: String {
        var result = name
        let prefixes = [
            "NVIDIA GeForce ",
            "NVIDIA ",
            "Tesla ",
            "Quadro "
        ]
        for prefix in prefixes where result.hasPrefix(prefix) {
            result.removeFirst(prefix.count)
            break
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Availability heuristic tuned for lab GPU sharing:
    /// - available: < 10% VRAM and < 15% compute utilization
    /// - light: < 35% VRAM and < 40% compute utilization
    /// - busy: everything else
    /// - unknown: utilization or VRAM is missing, so idle status cannot be claimed
    public var availability: GPUAvailability {
        guard let utilizationPercent,
              let memoryRatio
        else {
            return .unknown
        }
        if memoryRatio < 0.10 && utilizationPercent < 15 {
            return .available
        }
        if memoryRatio < 0.35 && utilizationPercent < 40 {
            return .light
        }
        return .busy
    }

    public var isAvailable: Bool {
        availability == .available
    }
}

public struct GPUProcessInfo: Identifiable, Sendable, Equatable, Codable {
    public let pid: Int
    public let gpuUUID: String?
    public let gpuIndex: Int?
    public let username: String?
    public let processName: String
    public let usedMemoryMiB: Int?
    /// Seconds since the process started (`ps etimes`); nil when the host's `ps` cannot report it.
    public let elapsedSeconds: Int?
    /// Full command line with secret-looking values redacted; nil when unavailable.
    public let command: String?
    /// Whether the process belongs to the SSH login user; nil when either side is unknown.
    public let isOwnedByLoginUser: Bool?
    /// Normalized `LC_ALL=C ps -o lstart=` timestamp for process identity verification.
    public let startTimeToken: String?

    public var id: String {
        let gpuKey = gpuUUID ?? gpuIndex.map(String.init) ?? "unknown"
        return "\(gpuKey)-\(pid)"
    }

    public init(
        pid: Int,
        gpuUUID: String? = nil,
        gpuIndex: Int? = nil,
        username: String? = nil,
        processName: String,
        usedMemoryMiB: Int? = nil,
        elapsedSeconds: Int? = nil,
        command: String? = nil,
        isOwnedByLoginUser: Bool? = nil,
        startTimeToken: String? = nil
    ) {
        self.pid = pid
        let trimmedUUID = gpuUUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.gpuUUID = (trimmedUUID?.isEmpty == false) ? trimmedUUID : nil
        self.gpuIndex = gpuIndex
        let trimmedUser = username?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = (trimmedUser?.isEmpty == false) ? trimmedUser : nil
        self.processName = processName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.usedMemoryMiB = usedMemoryMiB
        self.elapsedSeconds = elapsedSeconds.flatMap { $0 >= 0 ? $0 : nil }
        let trimmedCommand = command?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.command = (trimmedCommand?.isEmpty == false) ? trimmedCommand : nil
        self.isOwnedByLoginUser = isOwnedByLoginUser
        let trimmedStart = startTimeToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.startTimeToken = (trimmedStart?.isEmpty == false) ? trimmedStart : nil
    }

    /// Compact run time such as `42m`, `2h 34m`, `3d 4h`.
    public var elapsedLabel: String? {
        guard let seconds = elapsedSeconds else { return nil }
        let minutes = seconds / 60
        if minutes < 1 { return "\(seconds)s" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return String(format: "%dh %02dm", hours, minutes % 60) }
        return "\(hours / 24)d \(hours % 24)h"
    }

    /// Primary label for lists: the script a `python` / `torchrun` style command runs,
    /// falling back to the executable name.
    public var displayName: String {
        guard let command else { return shortProcessName }
        let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
        let interpreters = ["python", "python3", "torchrun", "accelerate", "deepspeed", "uv", "poetry", "conda", "bash", "sh"]
        guard let first = tokens.first else { return shortProcessName }
        let exe = (first as NSString).lastPathComponent
        let isInterpreter = interpreters.contains(exe) || exe.hasPrefix("python")
        guard isInterpreter else { return exe }
        var skipNext = false
        for token in tokens.dropFirst() {
            if skipNext { skipNext = false; continue }
            if token == "-m" || token == "-c" { skipNext = false; continue }
            if token.hasPrefix("-") { continue }
            return (token as NSString).lastPathComponent
        }
        return exe
    }

    public var usedMemoryGiB: Double? {
        usedMemoryMiB.map { Double($0) / 1024.0 }
    }

    /// Short display name for the process executable (strips leading path components).
    public var shortProcessName: String {
        guard !processName.isEmpty else { return "unknown" }
        let lastComponent = (processName as NSString).lastPathComponent
        return lastComponent.isEmpty ? processName : lastComponent
    }
}

/// Whether the compute-process listing in a collection actually ran.
/// `nvidia-smi --query-compute-apps` is best-effort: an empty list only means
/// "no processes" when the query itself succeeded.
public enum GPUProcessQueryStatus: String, Sendable, Equatable, Codable {
    case available
    case unavailable

    public var isAvailable: Bool { self == .available }
}

public struct ServerConfig: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public var name: String
    public var sshHost: String
    public var port: Int?
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        sshHost: String,
        port: Int? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sshHost = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.isEnabled = isEnabled
    }

    public var displayName: String {
        name.isEmpty ? sshHost : name
    }
}

/// Result of adding a server. The effective SSH port is resolved before saving,
/// so a slow `ssh -G` never blocks the caller and duplicates are matched against
/// the port OpenSSH will actually use.
public enum AddServerOutcome: Sendable, Equatable {
    case added(ServerConfig)
    case duplicate
    case invalid
    /// `ssh -G` timed out or failed; the caller should keep the form and retry.
    case unresolvedPort

    public var isAdded: Bool {
        if case .added = self { return true }
        return false
    }
}

public struct ServerSample: Sendable, Equatable {
    public let gpus: [GPUInfo]
    public let processes: [GPUProcessInfo]
    public let processQueryStatus: GPUProcessQueryStatus
    /// PIDs reported as alive by `ps` on the host; `nil` when `ps` output was unavailable.
    public let livePIDs: Set<Int>?
    /// Host boot identifier (e.g. `/proc/sys/kernel/random/boot_id` or `btime:<epoch>`).
    public let hostBootID: String?
    /// Normalized `lstart` timestamp per live PID when `ps` reported `lstart`.
    public let liveProcessStartTimes: [Int: String]?
    public let updatedAt: Date
    public let latencyMs: Int

    public init(
        gpus: [GPUInfo],
        processes: [GPUProcessInfo] = [],
        processQueryStatus: GPUProcessQueryStatus = .available,
        livePIDs: Set<Int>? = nil,
        hostBootID: String? = nil,
        liveProcessStartTimes: [Int: String]? = nil,
        updatedAt: Date = Date(),
        latencyMs: Int
    ) {
        self.gpus = gpus
        self.processes = processes
        self.processQueryStatus = processQueryStatus
        self.livePIDs = livePIDs
        self.hostBootID = hostBootID
        self.liveProcessStartTimes = liveProcessStartTimes
        self.updatedAt = updatedAt
        self.latencyMs = latencyMs
    }
}

public enum ServerState: Sendable, Equatable {
    case idle
    case loading(wasStale: Bool = false)
    case connected
    case error(message: String, failedAt: Date)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var isStale: Bool {
        switch self {
        case .error:
            return true
        case .loading(let wasStale):
            return wasStale
        case .idle, .connected:
            return false
        }
    }

    public var errorMessage: String? {
        if case .error(let message, _) = self { return message }
        return nil
    }
}

public struct ServerSnapshot: Identifiable, Sendable, Equatable {
    public var config: ServerConfig
    public var state: ServerState
    public var lastSample: ServerSample?

    public var id: UUID { config.id }

    public init(
        config: ServerConfig,
        state: ServerState = .idle,
        lastSample: ServerSample? = nil
    ) {
        self.config = config
        self.state = state
        self.lastSample = lastSample
    }

    /// Raw GPU list (may contain cached readings when `isStale` is true).
    public var gpus: [GPUInfo] { lastSample?.gpus ?? [] }

    /// Compute processes reported by nvidia-smi (may contain cached readings when `isStale` is true).
    public var processes: [GPUProcessInfo] { lastSample?.processes ?? [] }

    /// `.unavailable` means the last compute-process query failed or never ran,
    /// so an empty `processes` list is unknown rather than "no processes".
    public var processQueryStatus: GPUProcessQueryStatus {
        lastSample?.processQueryStatus ?? .available
    }

    /// Timestamp of the last successful collection, preserved across retries and errors.
    public var lastUpdated: Date? { lastSample?.updatedAt }

    /// Latency of the most recent live collection (`nil` when not currently connected).
    public var latencyMs: Int? {
        state.isConnected ? lastSample?.latencyMs : nil
    }

    /// True when the latest collection failed (or is retrying after failure) and any retained sample is stale cache.
    public var isStale: Bool { state.isStale }

    public var availableGPUs: [GPUInfo] {
        guard !isStale else { return [] }
        return gpus.filter(\.isAvailable)
    }

    public var freeCount: Int {
        availableGPUs.count
    }

    public var totalCount: Int {
        guard !isStale else { return 0 }
        return gpus.count
    }

    /// GPUs whose utilization or VRAM is missing. They stay in `totalCount` but are not free.
    public var unknownGPUCount: Int {
        guard !isStale else { return 0 }
        return gpus.filter { $0.availability == .unknown }.count
    }

    public var cudaVisibleDevicesCommand: String? {
        guard !isStale else { return nil }
        let freeIdentifiers = availableGPUs.map(\.cudaDeviceIdentifier)
        guard !freeIdentifiers.isEmpty else { return nil }
        return "CUDA_VISIBLE_DEVICES=\(freeIdentifiers.joined(separator: ","))"
    }

    /// True when any GPU is missing VRAM telemetry, making the totals partial.
    public var hasUnknownMemoryMetrics: Bool {
        gpus.contains { $0.memoryRatio == nil }
    }

    /// False when the host is stale, has no GPUs, or any card is missing used or total VRAM.
    public var isMemorySummaryComplete: Bool {
        guard !isStale, !gpus.isEmpty else { return false }
        return !hasUnknownMemoryMetrics
    }

    public var totalMemoryUsedGiB: Double {
        gpus.reduce(0) { $0 + ($1.memoryUsedGiB ?? 0) }
    }

    public var totalMemoryGiB: Double {
        gpus.reduce(0) { $0 + ($1.memoryTotalGiB ?? 0) }
    }

    /// Total VRAM of cards that reported both used and total. Incomplete cards are omitted.
    public var measuredMemoryTotalGiB: Double {
        guard !isStale else { return 0 }
        return gpus.reduce(0) { partial, gpu in
            guard gpu.memoryUsedGiB != nil, let total = gpu.memoryTotalGiB else { return partial }
            return partial + total
        }
    }

    /// Free VRAM of cards that reported both used and total. Missing used memory is not treated as zero.
    public var measuredMemoryFreeGiB: Double {
        guard !isStale else { return 0 }
        return gpus.reduce(0) { partial, gpu in
            guard let used = gpu.memoryUsedGiB, let total = gpu.memoryTotalGiB else { return partial }
            return partial + max(0, total - used)
        }
    }

    public var totalMemoryFreeGiB: Double {
        measuredMemoryFreeGiB
    }

    public var averageTemperatureC: Int? {
        let temps = gpus.compactMap(\.temperatureC)
        guard !temps.isEmpty else { return nil }
        return Int((Double(temps.reduce(0, +)) / Double(temps.count)).rounded())
    }

    public var totalPowerDrawW: Double? {
        let powers = gpus.compactMap(\.powerDrawW)
        guard !powers.isEmpty else { return nil }
        return powers.reduce(0, +)
    }
}

public enum OverviewSummary {
    public static func availabilitySubtitle(freeCount: Int, totalCount: Int, unknownCount: Int) -> String {
        if totalCount == 0 {
            return "Status unknown"
        }
        if unknownCount > 0 {
            let unknownText = unknownCount == 1 ? "1 unknown" : "\(unknownCount) unknown"
            if freeCount > 0 {
                return "Ready for training · \(unknownText)"
            }
            return unknownText
        }
        return freeCount > 0 ? "Ready for training" : "All devices busy"
    }

    public static func memorySubtitle(totalGiB: Double, hasGPUs: Bool, isComplete: Bool) -> String {
        guard hasGPUs else { return "No live readings" }
        let completeness = isComplete ? "complete" : "incomplete"
        return String(format: "of %.0f GB total · \(completeness)", totalGiB)
    }

    public static func serverCaption(freeCount: Int, totalCount: Int, unknownCount: Int) -> String {
        let base = "· \(freeCount)/\(totalCount) available"
        guard unknownCount > 0 else { return base }
        let unknownText = unknownCount == 1 ? "1 unknown" : "\(unknownCount) unknown"
        return "\(base) · \(unknownText)"
    }
}

public struct GPUMetricSample: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let utilizationPercent: Int
    public let memoryRatio: Double
    public let memoryUsedGiB: Double
    public let temperatureC: Int?
    public let powerDrawW: Double?

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        utilizationPercent: Int,
        memoryRatio: Double,
        memoryUsedGiB: Double,
        temperatureC: Int? = nil,
        powerDrawW: Double? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.utilizationPercent = utilizationPercent
        self.memoryRatio = memoryRatio
        self.memoryUsedGiB = memoryUsedGiB
        self.temperatureC = temperatureC
        self.powerDrawW = powerDrawW
    }
}

public enum ChartTimeRange: String, CaseIterable, Identifiable, Sendable {
    case fiveMinutes = "5M"
    case oneHour = "1H"
    case twentyFourHours = "24H"

    public var id: String { rawValue }

    public var durationSeconds: TimeInterval {
        switch self {
        case .fiveMinutes: return 5 * 60
        case .oneHour: return 60 * 60
        case .twentyFourHours: return 24 * 60 * 60
        }
    }

    public var startLabel: String {
        switch self {
        case .fiveMinutes: return "5 min ago"
        case .oneHour: return "60 min ago"
        case .twentyFourHours: return "24 hr ago"
        }
    }
}

public enum AppTheme: String, CaseIterable, Identifiable, Sendable, Codable {
    case system
    case dark
    case light

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深色"
        case .light: return "浅色"
        }
    }
}

/// Stable GPU selection keyed by `GPUInfo.cudaDeviceIdentifier` (UUID when available).
public enum GPUDeviceSelection {
    public struct Reconciliation: Sendable, Equatable {
        public let selectedIDs: Set<String>
        public let matchedIndexes: Set<Int>
        public let didInvalidate: Bool
    }

    public static func toggle(selectedIDs: Set<String>, deviceID: String, multiSelect: Bool) -> Set<String> {
        var next = selectedIDs
        if multiSelect {
            if next.contains(deviceID) {
                next.remove(deviceID)
            } else {
                next.insert(deviceID)
            }
        } else {
            if next == [deviceID] {
                next.removeAll()
            } else {
                next = [deviceID]
            }
        }
        return next
    }

    /// Re-maps selected device identifiers to the current GPU indexes.
    /// If any selected device disappeared or was replaced, clears the selection and sets `didInvalidate`.
    public static func reconcile(selectedIDs: Set<String>, gpus: [GPUInfo]) -> Reconciliation {
        guard !selectedIDs.isEmpty else {
            return Reconciliation(selectedIDs: [], matchedIndexes: [], didInvalidate: false)
        }
        let matched = gpus.filter { selectedIDs.contains($0.cudaDeviceIdentifier) }
        if matched.count != selectedIDs.count {
            return Reconciliation(selectedIDs: [], matchedIndexes: [], didInvalidate: true)
        }
        return Reconciliation(
            selectedIDs: selectedIDs,
            matchedIndexes: Set(matched.map(\.index)),
            didInvalidate: false
        )
    }
}
