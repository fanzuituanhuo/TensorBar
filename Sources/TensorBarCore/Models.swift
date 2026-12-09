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

public enum ServerState: Sendable, Equatable {
    case idle
    case loading(previousGPUs: [GPUInfo]?, lastUpdatedAt: Date?, wasStale: Bool)
    case connected(gpus: [GPUInfo], updatedAt: Date, latencyMs: Int)
    case error(message: String, lastKnownGPUs: [GPUInfo]?, lastUpdatedAt: Date?, failedAt: Date)

    public var gpus: [GPUInfo] {
        switch self {
        case .idle:
            return []
        case .loading(let previous, _, _):
            return previous ?? []
        case .connected(let gpus, _, _):
            return gpus
        case .error(_, let lastKnown, _, _):
            return lastKnown ?? []
        }
    }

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
        case .loading(_, _, let wasStale):
            return wasStale
        case .idle, .connected:
            return false
        }
    }

    public var errorMessage: String? {
        if case .error(let message, _, _, _) = self { return message }
        return nil
    }

    public var lastUpdated: Date? {
        switch self {
        case .idle:
            return nil
        case .loading(_, let lastUpdatedAt, _):
            return lastUpdatedAt
        case .connected(_, let updatedAt, _):
            return updatedAt
        case .error(_, _, let lastUpdatedAt, _):
            return lastUpdatedAt
        }
    }

    public var latencyMs: Int? {
        if case .connected(_, _, let latencyMs) = self { return latencyMs }
        return nil
    }
}

public struct ServerSnapshot: Identifiable, Sendable, Equatable {
    public let config: ServerConfig
    public var state: ServerState

    public var id: UUID { config.id }

    public init(config: ServerConfig, state: ServerState = .idle) {
        self.config = config
        self.state = state
    }

    /// Raw GPU list (may contain cached readings when `isStale` is true).
    public var gpus: [GPUInfo] { state.gpus }

    /// True when the latest collection failed and any retained GPUs are stale cache.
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
