import Foundation

public enum GPUWatchEventKind: String, Codable, CaseIterable, Sendable, Equatable {
    case gpuIdle
    case vramFree
    case processExit
}

/// One user-defined GPU Watch rule: a trigger, the hosts/GPUs it watches, and debounce.
public struct GPUWatchRule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    public var kind: GPUWatchEventKind
    /// `nil` watches every host.
    public var serverID: UUID?
    /// Empty watches every GPU on the matched hosts.
    public var gpuIndexes: [Int]
    /// Used by `.vramFree`.
    public var vramFreeThresholdGiB: Int
    /// Used by `.processExit`; empty matches every process owned by the login user.
    public var commandKeyword: String
    /// Consecutive refreshes a condition must hold before it fires.
    public var confirmSamples: Int

    public static let confirmSampleRange = 1...5
    public static let vramThresholdRange = 1...160

    public init(
        id: UUID = UUID(),
        isEnabled: Bool = true,
        kind: GPUWatchEventKind,
        serverID: UUID? = nil,
        gpuIndexes: [Int] = [],
        vramFreeThresholdGiB: Int = 20,
        commandKeyword: String = "",
        confirmSamples: Int = 2
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.kind = kind
        self.serverID = serverID
        self.gpuIndexes = Array(Set(gpuIndexes.filter { $0 >= 0 })).sorted()
        self.vramFreeThresholdGiB = min(max(vramFreeThresholdGiB, Self.vramThresholdRange.lowerBound), Self.vramThresholdRange.upperBound)
        self.commandKeyword = commandKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        self.confirmSamples = min(max(confirmSamples, Self.confirmSampleRange.lowerBound), Self.confirmSampleRange.upperBound)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            kind: try c.decode(GPUWatchEventKind.self, forKey: .kind),
            serverID: try c.decodeIfPresent(UUID.self, forKey: .serverID),
            gpuIndexes: try c.decodeIfPresent([Int].self, forKey: .gpuIndexes) ?? [],
            vramFreeThresholdGiB: try c.decodeIfPresent(Int.self, forKey: .vramFreeThresholdGiB) ?? 20,
            commandKeyword: try c.decodeIfPresent(String.self, forKey: .commandKeyword) ?? "",
            confirmSamples: try c.decodeIfPresent(Int.self, forKey: .confirmSamples) ?? 2
        )
    }

    public func applies(toServer id: UUID) -> Bool {
        serverID == nil || serverID == id
    }

    public func watches(gpuIndex: Int) -> Bool {
        gpuIndexes.isEmpty || gpuIndexes.contains(gpuIndex)
    }

    /// Compact index list such as `0–3, 6`.
    public static func formatIndexes(_ indexes: [Int]) -> String {
        let sorted = Array(Set(indexes)).sorted()
        var parts: [String] = []
        var i = 0
        while i < sorted.count {
            var j = i
            while j + 1 < sorted.count, sorted[j + 1] == sorted[j] + 1 { j += 1 }
            parts.append(j - i >= 2 ? "\(sorted[i])–\(sorted[j])" : (i...j).map { String(sorted[$0]) }.joined(separator: ", "))
            i = j + 1
        }
        return parts.joined(separator: ", ")
    }

    func matchesCommand(of process: GPUProcessInfo) -> Bool {
        guard !commandKeyword.isEmpty else { return true }
        let haystack = process.command ?? process.processName
        return haystack.localizedCaseInsensitiveContains(commandKeyword)
    }
}

/// Daily window during which alerts are recorded but no banner is shown.
public struct GPUWatchQuietHours: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// Minutes after local midnight, `0..<1440`.
    public var startMinute: Int
    public var endMinute: Int

    public init(isEnabled: Bool = false, startMinute: Int = 0, endMinute: Int = 8 * 60) {
        self.isEnabled = isEnabled
        self.startMinute = Self.normalize(startMinute)
        self.endMinute = Self.normalize(endMinute)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GPUWatchQuietHours()
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled,
            startMinute: try c.decodeIfPresent(Int.self, forKey: .startMinute) ?? d.startMinute,
            endMinute: try c.decodeIfPresent(Int.self, forKey: .endMinute) ?? d.endMinute
        )
    }

    /// The window may wrap past midnight (22:00–07:00). Equal start and end means an empty window.
    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled, startMinute != endMinute else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if startMinute < endMinute {
            return minute >= startMinute && minute < endMinute
        }
        return minute >= startMinute || minute < endMinute
    }

    private static func normalize(_ minute: Int) -> Int {
        ((minute % 1440) + 1440) % 1440
    }
}

/// User-configurable GPU Watch: a master switch, a list of rules, and quiet hours.
public struct GPUWatchSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var rules: [GPUWatchRule]
    public var quietHours: GPUWatchQuietHours

    public static var defaultRules: [GPUWatchRule] {
        [
            GPUWatchRule(kind: .gpuIdle),
            GPUWatchRule(isEnabled: false, kind: .vramFree),
            GPUWatchRule(kind: .processExit)
        ]
    }

    public init(
        isEnabled: Bool = false,
        rules: [GPUWatchRule] = GPUWatchSettings.defaultRules,
        quietHours: GPUWatchQuietHours = GPUWatchQuietHours()
    ) {
        self.isEnabled = isEnabled
        self.rules = rules
        self.quietHours = quietHours
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, rules, quietHours
        // Version 1 stored one global set of switches.
        case notifyGPUIdle, notifyVRAMFree, vramFreeThresholdGiB, notifyMyProcessExit, confirmSamples
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rules: [GPUWatchRule]
        if let decoded = try c.decodeIfPresent([GPUWatchRule].self, forKey: .rules) {
            rules = decoded
        } else {
            let confirm = try c.decodeIfPresent(Int.self, forKey: .confirmSamples) ?? 2
            rules = [
                GPUWatchRule(
                    isEnabled: try c.decodeIfPresent(Bool.self, forKey: .notifyGPUIdle) ?? true,
                    kind: .gpuIdle,
                    confirmSamples: confirm
                ),
                GPUWatchRule(
                    isEnabled: try c.decodeIfPresent(Bool.self, forKey: .notifyVRAMFree) ?? false,
                    kind: .vramFree,
                    vramFreeThresholdGiB: try c.decodeIfPresent(Int.self, forKey: .vramFreeThresholdGiB) ?? 20,
                    confirmSamples: confirm
                ),
                GPUWatchRule(
                    isEnabled: try c.decodeIfPresent(Bool.self, forKey: .notifyMyProcessExit) ?? true,
                    kind: .processExit,
                    confirmSamples: confirm
                )
            ]
        }
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            rules: rules,
            quietHours: try c.decodeIfPresent(GPUWatchQuietHours.self, forKey: .quietHours) ?? GPUWatchQuietHours()
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(rules, forKey: .rules)
        try c.encode(quietHours, forKey: .quietHours)
    }
}

public struct GPUWatchEvent: Identifiable, Sendable, Equatable {
    public let kind: GPUWatchEventKind
    public let ruleID: UUID
    public let serverID: UUID
    public let gpuIndexes: [Int]
    /// Set for `.processExit`.
    public let pid: Int?
    public let title: String
    public let body: String

    public var id: String { "\(ruleID)-\(serverID)-\(gpuIndexes.map(String.init).joined(separator: ","))-\(body)" }
}

/// A delivered (or quiet-hours-silenced) alert kept for the in-app history.
public struct GPUWatchRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let kind: GPUWatchEventKind
    public let serverID: UUID
    public let serverName: String
    public let gpuIndexes: [Int]
    public let pid: Int?
    public let title: String
    public let body: String
    /// Recorded during quiet hours, so no banner was shown.
    public let wasSilenced: Bool

    public init(
        id: UUID = UUID(),
        date: Date,
        kind: GPUWatchEventKind,
        serverID: UUID,
        serverName: String,
        gpuIndexes: [Int],
        pid: Int? = nil,
        title: String,
        body: String,
        wasSilenced: Bool
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.serverID = serverID
        self.serverName = serverName
        self.gpuIndexes = gpuIndexes
        self.pid = pid
        self.title = title
        self.body = body
        self.wasSilenced = wasSilenced
    }

    public init(event: GPUWatchEvent, serverName: String, date: Date, wasSilenced: Bool) {
        self.init(
            date: date,
            kind: event.kind,
            serverID: event.serverID,
            serverName: serverName,
            gpuIndexes: event.gpuIndexes,
            pid: event.pid,
            title: event.title,
            body: event.body,
            wasSilenced: wasSilenced
        )
    }

    public var target: GPUWatchTarget {
        GPUWatchTarget(serverID: serverID, gpuIndexes: gpuIndexes)
    }
}

/// Where a clicked alert should take the user. Round-trips through notification `userInfo`.
public struct GPUWatchTarget: Equatable, Sendable {
    public let serverID: UUID
    public let gpuIndexes: [Int]

    public init(serverID: UUID, gpuIndexes: [Int]) {
        self.serverID = serverID
        self.gpuIndexes = gpuIndexes
    }

    private static let serverKey = "tensorbar.serverID"
    private static let gpusKey = "tensorbar.gpuIndexes"

    public var userInfo: [String: Any] {
        [Self.serverKey: serverID.uuidString, Self.gpusKey: gpuIndexes]
    }

    public init?(userInfo: [AnyHashable: Any]) {
        guard let raw = userInfo[Self.serverKey] as? String, let id = UUID(uuidString: raw) else { return nil }
        self.serverID = id
        self.gpuIndexes = (userInfo[Self.gpusKey] as? [Int]) ?? []
    }
}

/// Edge-triggered rule evaluation over successive samples. Pure value type so it
/// can be tested without any notification or SSH machinery.
///
/// Rules fire on the transition into a condition, never merely because it holds:
/// a condition must first be observed as *not met* (so launching the app next to
/// an already-idle GPU is silent), then hold for `confirmSamples` refreshes, and
/// then fires once until it has been unmet again. Editing a rule re-baselines it.
public struct GPUWatchEngine: Sendable {
    struct Edge: Sendable {
        var armed = false
        var streak = 0
        var fired = false

        mutating func update(met: Bool, needed: Int) -> Bool {
            if met {
                streak += 1
                if armed, !fired, streak >= needed {
                    fired = true
                    return true
                }
            } else {
                streak = 0
                armed = true
                fired = false
            }
            return false
        }

        /// Unknown telemetry breaks consecutive confirmation while keeping the armed baseline.
        mutating func resetStreak() {
            streak = 0
        }
    }

    struct TrackedProcess: Sendable {
        var process: GPUProcessInfo
        var gpuIndexes: Set<Int>
        var estimatedStartTime: TimeInterval?
        var gpuMisses = 0
        var exitMisses = 0
        /// A "released GPU" alert was already sent; the process is still tracked so
        /// its eventual exit can be reported too.
        var didReportRelease = false
    }

    /// rule -> server -> GPU history key
    private var edges: [UUID: [UUID: [String: Edge]]] = [:]
    /// rule -> server -> pid
    private var tracked: [UUID: [UUID: [Int: TrackedProcess]]] = [:]
    private var knownRules: [UUID: GPUWatchRule] = [:]

    public init() {}

    public mutating func reset(serverID: UUID) {
        for key in edges.keys { edges[key]?[serverID] = nil }
        for key in tracked.keys { tracked[key]?[serverID] = nil }
    }

    /// Breaks consecutive confirmation streaks after a failed SSH refresh while
    /// preserving armed/tracked baselines so recovery resumes cleanly.
    public mutating func recordCollectionFailure(serverID: UUID) {
        for ruleID in edges.keys {
            guard var serverEdges = edges[ruleID]?[serverID] else { continue }
            for gpuKey in serverEdges.keys {
                serverEdges[gpuKey]?.resetStreak()
            }
            edges[ruleID]?[serverID] = serverEdges
        }
        for ruleID in tracked.keys {
            guard var serverTracked = tracked[ruleID]?[serverID] else { continue }
            for pid in serverTracked.keys {
                serverTracked[pid]?.gpuMisses = 0
                serverTracked[pid]?.exitMisses = 0
            }
            tracked[ruleID]?[serverID] = serverTracked
        }
    }

    public mutating func resetAll() {
        edges.removeAll()
        tracked.removeAll()
        knownRules.removeAll()
    }

    /// Call only with a fresh, successful sample. Failed or stale collections must be
    /// skipped by the caller so an offline host never looks like a finished job.
    public mutating func evaluate(
        serverID: UUID,
        serverName: String,
        sample: ServerSample,
        settings: GPUWatchSettings
    ) -> [GPUWatchEvent] {
        guard settings.isEnabled else {
            reset(serverID: serverID)
            return []
        }
        syncRules(settings.rules)

        var events: [GPUWatchEvent] = []
        for rule in settings.rules {
            guard rule.isEnabled, rule.applies(toServer: serverID) else {
                edges[rule.id]?[serverID] = nil
                tracked[rule.id]?[serverID] = nil
                continue
            }
            switch rule.kind {
            case .gpuIdle, .vramFree:
                if let event = evaluateGPURule(rule, serverID: serverID, serverName: serverName, sample: sample) {
                    events.append(event)
                }
            case .processExit:
                events.append(contentsOf: evaluateProcessExit(rule, serverID: serverID, serverName: serverName, sample: sample))
            }
        }
        return events
    }

    /// Drops state for deleted or edited rules so a changed rule starts from a fresh baseline.
    private mutating func syncRules(_ rules: [GPUWatchRule]) {
        let current = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, old) in knownRules where current[id] != old {
            edges[id] = nil
            tracked[id] = nil
        }
        knownRules = current
    }

    private mutating func evaluateGPURule(
        _ rule: GPUWatchRule,
        serverID: UUID,
        serverName: String,
        sample: ServerSample
    ) -> GPUWatchEvent? {
        var ruleEdges = edges[rule.id]?[serverID] ?? [:]
        var fired: [(index: Int, free: Double?)] = []
        let threshold = Double(rule.vramFreeThresholdGiB)

        for gpu in sample.gpus where rule.watches(gpuIndex: gpu.index) {
            var edge = ruleEdges[gpu.historyKey] ?? Edge()
            let met: Bool?
            switch rule.kind {
            case .gpuIdle:
                met = gpu.availability == .unknown ? nil : gpu.isAvailable
            case .vramFree:
                met = gpu.memoryFreeGiB.map { $0 >= threshold }
            case .processExit:
                continue
            }
            if let met {
                if edge.update(met: met, needed: rule.confirmSamples) {
                    fired.append((gpu.index, gpu.memoryFreeGiB))
                }
            } else {
                edge.resetStreak()
            }
            ruleEdges[gpu.historyKey] = edge
        }
        edges[rule.id, default: [:]][serverID] = ruleEdges

        guard !fired.isEmpty else { return nil }
        let sorted = fired.sorted { $0.index < $1.index }
        let indexes = sorted.map(\.index)
        let list = indexes.map(String.init).joined(separator: ", ")
        switch rule.kind {
        case .gpuIdle:
            return GPUWatchEvent(
                kind: .gpuIdle,
                ruleID: rule.id,
                serverID: serverID,
                gpuIndexes: indexes,
                pid: nil,
                title: indexes.count == 1 ? "GPU \(list) is idle" : "GPUs \(list) are idle",
                body: serverName
            )
        case .vramFree:
            let detail = sorted
                .map { String(format: "GPU %d: %.1f GB", $0.index, $0.free ?? 0) }
                .joined(separator: " · ")
            return GPUWatchEvent(
                kind: .vramFree,
                ruleID: rule.id,
                serverID: serverID,
                gpuIndexes: indexes,
                pid: nil,
                title: "≥ \(rule.vramFreeThresholdGiB) GB VRAM free",
                body: "\(serverName) · \(detail)"
            )
        case .processExit:
            return nil
        }
    }

    private mutating func evaluateProcessExit(
        _ rule: GPUWatchRule,
        serverID: UUID,
        serverName: String,
        sample: ServerSample
    ) -> [GPUWatchEvent] {
        // Without a trustworthy process listing, absence proves nothing — reset any
        // consecutive miss streak while preserving the tracked baseline.
        guard sample.processQueryStatus == .available else {
            if var current = tracked[rule.id]?[serverID] {
                for pid in current.keys {
                    current[pid]?.gpuMisses = 0
                    current[pid]?.exitMisses = 0
                }
                tracked[rule.id, default: [:]][serverID] = current
            }
            return []
        }

        var events: [GPUWatchEvent] = []
        var current = tracked[rule.id]?[serverID] ?? [:]
        let byPID = Dictionary(grouping: sample.processes, by: \.pid)
        let needed = rule.confirmSamples

        for (pid, var entry) in current {
            guard let procs = byPID[pid], let latest = procs.first else {
                entry.gpuMisses += 1
                if sample.livePIDs?.contains(pid) == false {
                    entry.exitMisses += 1
                } else {
                    entry.exitMisses = 0
                }

                // Only consecutive complete `ps` listings missing the PID confirm an exit.
                // Keep tracking after a GPU release so the eventual exit is reported too.
                if entry.exitMisses >= needed {
                    events.append(exitEvent(
                        rule: rule,
                        serverID: serverID,
                        serverName: serverName,
                        entry: entry,
                        confirmedExited: true
                    ))
                    current[pid] = nil
                } else if !entry.didReportRelease && entry.gpuMisses >= needed {
                    entry.didReportRelease = true
                    events.append(exitEvent(
                        rule: rule,
                        serverID: serverID,
                        serverName: serverName,
                        entry: entry,
                        confirmedExited: false
                    ))
                    current[pid] = entry
                } else {
                    current[pid] = entry
                }
                continue
            }
            // Owner change or start-time/elapsed-time regression means the PID was reused;
            // temporarily missing ownership (e.g. a failed ps lookup) keeps the tracked entry intact.
            switch processIdentity(of: entry, against: latest, observedAt: sample.updatedAt) {
            case .replaced:
                events.append(exitEvent(
                    rule: rule,
                    serverID: serverID,
                    serverName: serverName,
                    entry: entry,
                    confirmedExited: true
                ))
                current[pid] = nil
                continue
            case .unknownOwner:
                entry.gpuMisses = 0
                entry.exitMisses = 0
                entry.didReportRelease = false
                entry.gpuIndexes = Set(procs.compactMap(\.gpuIndex))
                current[pid] = entry
                continue
            case .same:
                entry.gpuMisses = 0
                entry.exitMisses = 0
                entry.didReportRelease = false
                entry.process = latest
                entry.gpuIndexes = Set(procs.compactMap(\.gpuIndex))
                if entry.estimatedStartTime == nil, let elapsed = latest.elapsedSeconds {
                    entry.estimatedStartTime = sample.updatedAt.timeIntervalSince1970 - Double(elapsed)
                }
                current[pid] = entry
            }
        }

        for (pid, procs) in byPID where current[pid] == nil {
            guard let mine = procs.first(where: { $0.isOwnedByLoginUser == true }),
                  rule.matchesCommand(of: mine)
            else { continue }
            let gpus = Set(procs.compactMap(\.gpuIndex))
            if !rule.gpuIndexes.isEmpty, !gpus.contains(where: rule.watches(gpuIndex:)) { continue }
            let start = mine.elapsedSeconds.map { sample.updatedAt.timeIntervalSince1970 - Double($0) }
            current[pid] = TrackedProcess(process: mine, gpuIndexes: gpus, estimatedStartTime: start)
        }

        tracked[rule.id, default: [:]][serverID] = current
        return events
    }

    private enum ProcessIdentityMatch {
        case same
        case unknownOwner
        case replaced
    }

    private func processIdentity(
        of tracked: TrackedProcess,
        against candidate: GPUProcessInfo,
        observedAt: Date
    ) -> ProcessIdentityMatch {
        if candidate.isOwnedByLoginUser == false { return .replaced }
        if let prevUser = tracked.process.username,
           let nowUser = candidate.username,
           prevUser != nowUser {
            return .replaced
        }
        if let before = tracked.process.elapsedSeconds, let now = candidate.elapsedSeconds {
            if now + 5 < before { return .replaced }
            if let prevStart = tracked.estimatedStartTime {
                let candidateStart = observedAt.timeIntervalSince1970 - Double(now)
                if abs(candidateStart - prevStart) > 15 { return .replaced }
            }
        }
        if candidate.isOwnedByLoginUser == nil { return .unknownOwner }
        return .same
    }

    private func exitEvent(
        rule: GPUWatchRule,
        serverID: UUID,
        serverName: String,
        entry: TrackedProcess,
        confirmedExited: Bool
    ) -> GPUWatchEvent {
        let p = entry.process
        var detail = "\(serverName) · PID \(p.pid)"
        if !entry.gpuIndexes.isEmpty {
            detail += " · GPU " + entry.gpuIndexes.sorted().map(String.init).joined(separator: ",")
        }
        if let ran = p.elapsedLabel { detail += " · ran \(ran)" }
        let title = confirmedExited
            ? "Your process \(p.displayName) exited"
            : "Your process \(p.displayName) released GPU"
        return GPUWatchEvent(
            kind: .processExit,
            ruleID: rule.id,
            serverID: serverID,
            gpuIndexes: entry.gpuIndexes.sorted(),
            pid: p.pid,
            title: title,
            body: detail
        )
    }
}

/// Picks a column count for the GPU card grid that keeps rows balanced
/// (8 cards → 4 + 4, 6 → 3 + 3) and degrades to fewer columns when narrow.
public enum GPUGridLayout {
    public static func columnCount(
        itemCount: Int,
        availableWidth: Double,
        minItemWidth: Double,
        spacing: Double
    ) -> Int {
        let fit = max(1, Int((availableWidth + spacing) / (minItemWidth + spacing)))
        guard itemCount > 0 else { return fit }
        let preferredMax: Int
        if itemCount <= 5 {
            preferredMax = itemCount
        } else if itemCount <= 10 {
            preferredMax = (itemCount + 1) / 2
        } else {
            preferredMax = 4
        }
        let cap = max(1, min(fit, preferredMax))
        var best = cap
        var bestRows = Int.max
        var bestEmpty = Int.max
        for columns in stride(from: cap, through: 1, by: -1) {
            let rows = (itemCount + columns - 1) / columns
            let empty = rows * columns - itemCount
            if rows < bestRows || (rows == bestRows && empty < bestEmpty) {
                best = columns
                bestRows = rows
                bestEmpty = empty
            }
        }
        return best
    }
}
