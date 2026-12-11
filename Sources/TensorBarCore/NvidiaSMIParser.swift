import Foundation

public enum NvidiaSMIParserError: Error, LocalizedError, Equatable, Sendable {
    case emptyOutput
    case noValidGPULines

    public var errorDescription: String? {
        switch self {
        case .emptyOutput:
            return "nvidia-smi 未返回任何数据"
        case .noValidGPULines:
            return "无法解析 nvidia-smi 输出"
        }
    }
}

public struct NvidiaSMISnapshot: Sendable, Equatable {
    public let gpus: [GPUInfo]
    public let processes: [GPUProcessInfo]
    public let processQueryStatus: GPUProcessQueryStatus
    /// PIDs reported as alive by `ps` on the host; `nil` when `ps` output was absent or failed.
    public let livePIDs: Set<Int>?
    /// Host boot identifier (`/proc/sys/kernel/random/boot_id` or `btime:<epoch>`).
    public let hostBootID: String?
    /// Normalized `lstart` start timestamp per live PID when `ps` reported `lstart`.
    public let liveProcessStartTimes: [Int: String]?

    public init(
        gpus: [GPUInfo],
        processes: [GPUProcessInfo] = [],
        processQueryStatus: GPUProcessQueryStatus = .available,
        livePIDs: Set<Int>? = nil,
        hostBootID: String? = nil,
        liveProcessStartTimes: [Int: String]? = nil
    ) {
        self.gpus = gpus
        self.processes = processes
        self.processQueryStatus = processQueryStatus
        self.livePIDs = livePIDs
        self.hostBootID = hostBootID
        self.liveProcessStartTimes = liveProcessStartTimes
    }
}

public enum NvidiaSMIParser {
    static let gpusDoneSectionMarker = "---TENSORBAR_GPUS_DONE---"
    static let appsSectionMarker = "---TENSORBAR_APPS---"
    static let appsStatusSectionMarker = "---TENSORBAR_APPS_STATUS---"
    static let usersSectionMarker = "---TENSORBAR_USERS---"
    static let usersDoneSectionMarker = "---TENSORBAR_USERS_DONE---"

    public static let gpuQueryCommand =
        "nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits"

    public static let computeAppsQueryCommand =
        "nvidia-smi --query-compute-apps=gpu_uuid,pid,process_name,used_memory --format=csv,noheader,nounits"

    /// Deadline for compute-process and username lookups. GPU telemetry is queried
    /// first and is not covered by this limit.
    public static let supplementalQueryTimeoutSeconds = 3

    /// Single-roundtrip SSH command that queries GPU telemetry, then best-effort
    /// compute processes and owners. Supplemental lookups run under their own
    /// deadline so a hung process listing cannot discard already-printed GPU rows.
    ///
    /// The compute-process exit status is echoed as its own section instead of
    /// being swallowed with `|| true`: "the query failed" and "the query
    /// succeeded with no processes" produce the same empty stdout.
    ///
    /// The entire compound script is single-line and passed explicitly to `/bin/sh -c`
    /// so non-POSIX login shells (such as `tcsh`) do not interpret `2>/dev/null`,
    /// `||`, `{ ...; }`, or literal newlines inside single quotes.
    public static var queryCommand: String {
        let supplemental = [
            "printf '\\n\(appsSectionMarker)\\n'",
            "\(computeAppsQueryCommand) 2>/dev/null || _tb_apps_rc=$?",
            "printf '\\n\(appsStatusSectionMarker)\\n%s\\n' \"${_tb_apps_rc:-0}\"",
            "printf '\\n\(usersSectionMarker)\\n'",
            "printf 'ME %s\\n' \"$(id -un 2>/dev/null)\"",
            "_tb_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d ' \\t\\r\\n'); [ -z \"$_tb_boot\" ] && _tb_boot=$(awk '/^btime /{print \"btime:\"$2; exit}' /proc/stat 2>/dev/null || true); [ -n \"$_tb_boot\" ] && printf 'BOOT %s\\n' \"$_tb_boot\"",
            // Zombies have exited even if their parent has not reaped their PID yet.
            "{ if _tb_ps=$(LC_ALL=C ps -eo stat=,pid=,user:32=,etimes=,lstart=,args= 2>/dev/null); then printf '%s\\n' \"$_tb_ps\" | awk '$1 !~ /^Z/ {sub(/^[[:space:]]*[[:alpha:]][^[:space:]]*[[:space:]]+/, \"\"); print}'; else ps -eo pid=,user:32=,etimes=,args= 2>/dev/null || ps -eo pid=,user:32= 2>/dev/null || ps -eo pid=,user= 2>/dev/null; fi; } && printf '\\n\(usersDoneSectionMarker)\\n' || true"
        ].joined(separator: "; ")
        let script = "\(gpuQueryCommand) && printf '\\n\(gpusDoneSectionMarker)\\n' && \(boundedRemoteScript(supplemental, timeoutSeconds: supplementalQueryTimeoutSeconds))"
        return "/bin/sh -c \(SSHDestination.posixSingleQuoted(script))"
    }

    /// Runs `script` under a deadline on the remote host. GPU telemetry is printed
    /// before this wrapper, so killing a stuck process listing keeps those rows.
    static func boundedRemoteScript(_ script: String, timeoutSeconds: Int) -> String {
        let quoted = SSHDestination.posixSingleQuoted(script)
        return """
        { if command -v timeout >/dev/null 2>&1; then \
        timeout \(timeoutSeconds) /bin/sh -c \(quoted) || true; \
        else \
        /bin/sh -c \(quoted) & _tb_cmd=$!; \
        (sleep \(timeoutSeconds); kill $_tb_cmd 2>/dev/null; sleep 1; kill -9 $_tb_cmd 2>/dev/null) & _tb_watch=$!; \
        wait $_tb_cmd >/dev/null 2>&1; \
        kill $_tb_watch 2>/dev/null; \
        wait $_tb_watch >/dev/null 2>&1; \
        true; \
        fi; }
        """
    }

    /// Returns true only when `output` contains the marker emitted immediately
    /// after `nvidia-smi --query-gpu` exits 0, proving the GPU list was not truncated.
    public static func hasCompleteGPUSection(_ output: String) -> Bool {
        output.components(separatedBy: .newlines).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == gpusDoneSectionMarker
        }
    }

    public static func parse(_ output: String) throws -> [GPUInfo] {
        try parseSnapshot(output).gpus
    }

    public static func parseSnapshot(_ output: String) throws -> NvidiaSMISnapshot {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NvidiaSMIParserError.emptyOutput
        }

        let sections = splitSections(trimmed)
        let gpus = try parseGPULines(sections.gpus)
        let processQueryStatus = parseAppsStatus(sections.appsStatus)
        let psInfo = parseUsersSection(sections.users)
        let processes = parseAppsSection(sections.apps, gpus: gpus, psInfo: psInfo)
        let livePIDs = (sections.usersComplete && !psInfo.byPID.isEmpty) ? Set(psInfo.byPID.keys) : nil
        let startTimes: [Int: String]? = {
            guard sections.usersComplete else { return nil }
            var map: [Int: String] = [:]
            for (pid, info) in psInfo.byPID {
                if let token = info.startTimeToken {
                    map[pid] = token
                }
            }
            return map.isEmpty ? nil : map
        }()
        return NvidiaSMISnapshot(
            gpus: gpus,
            processes: processes,
            processQueryStatus: processQueryStatus,
            livePIDs: livePIDs,
            hostBootID: psInfo.hostBootID,
            liveProcessStartTimes: startTimes
        )
    }

    private static func splitSections(
        _ output: String
    ) -> (gpus: String, apps: String, appsStatus: String, users: String, usersComplete: Bool) {
        var gpuLines: [String] = []
        var appLines: [String] = []
        var statusLines: [String] = []
        var userLines: [String] = []
        var usersComplete = false

        enum Section { case gpus, afterGPUs, apps, appsStatus, users, afterUsers }
        var current: Section = .gpus

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLine == gpusDoneSectionMarker {
                current = .afterGPUs
                continue
            }
            if trimmedLine == appsSectionMarker {
                current = .apps
                continue
            }
            if trimmedLine == appsStatusSectionMarker {
                current = .appsStatus
                continue
            }
            if trimmedLine == usersSectionMarker {
                current = .users
                continue
            }
            if trimmedLine == usersDoneSectionMarker {
                usersComplete = true
                current = .afterUsers
                continue
            }
            switch current {
            case .gpus: gpuLines.append(rawLine)
            case .afterGPUs, .afterUsers: break
            case .apps: appLines.append(rawLine)
            case .appsStatus: statusLines.append(rawLine)
            case .users: userLines.append(rawLine)
            }
        }

        return (
            gpus: gpuLines.joined(separator: "\n"),
            apps: appLines.joined(separator: "\n"),
            appsStatus: statusLines.joined(separator: "\n"),
            users: userLines.joined(separator: "\n"),
            usersComplete: usersComplete
        )
    }

    /// Reads the exit status the remote script reported for
    /// `nvidia-smi --query-compute-apps`. A missing status line means the
    /// supplemental section never completed (for example a timeout), which is
    /// just as unknown as a failed query — neither is "no processes".
    private static func parseAppsStatus(_ section: String) -> GPUProcessQueryStatus {
        let firstLine = section
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let firstLine, let exitCode = Int(firstLine) else {
            return .unavailable
        }
        return exitCode == 0 ? .available : .unavailable
    }

    private static func parseGPULines(_ section: String) throws -> [GPUInfo] {
        let lines = section.components(separatedBy: .newlines)
        var gpus: [GPUInfo] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

            let hasUUID = columns.count >= 6 && isGPUUUID(columns[1])
            let offset = hasUUID ? 1 : 0

            // Device identity (index, optional UUID, name) is required so the card is never
            // dropped; utilization/memory readings may legitimately be N/A on some GPUs.
            guard columns.count >= 3 + offset,
                  let index = Int(columns[0]),
                  !columns[1 + offset].isEmpty
            else {
                continue
            }

            let uuid = hasUUID ? columns[1] : nil
            let utilization = parseOptionalInt(columns[2 + offset])
            let memUsed = columns.count > 3 + offset ? parseOptionalInt(columns[3 + offset]) : nil
            let memTotal = columns.count > 4 + offset ? parseOptionalInt(columns[4 + offset]) : nil
            let temp = columns.count > 5 + offset ? parseOptionalInt(columns[5 + offset]) : nil
            let powerDraw = columns.count > 6 + offset ? parseOptionalDouble(columns[6 + offset]) : nil
            let powerLimit = columns.count > 7 + offset ? parseOptionalDouble(columns[7 + offset]) : nil

            gpus.append(
                GPUInfo(
                    index: index,
                    uuid: uuid,
                    name: columns[1 + offset],
                    utilizationPercent: utilization,
                    memoryUsedMiB: memUsed,
                    memoryTotalMiB: memTotal,
                    temperatureC: temp,
                    powerDrawW: powerDraw,
                    powerLimitW: powerLimit
                )
            )
        }

        guard !gpus.isEmpty else {
            throw NvidiaSMIParserError.noValidGPULines
        }

        return gpus.sorted { $0.index < $1.index }
    }

    struct PSInfo: Equatable {
        var user: String
        var elapsedSeconds: Int?
        var startTimeToken: String?
        var command: String?
    }

    struct PSTable: Equatable {
        var loginUser: String?
        var hostBootID: String?
        var byPID: [Int: PSInfo] = [:]
    }

    /// Lines look like `pid user [etimes [Day Mon DD HH:MM:SS YYYY] args...]`; older `ps` builds only give `pid user`.
    /// Leading `ME <name>` and `BOOT <id>` lines carry the SSH login user and host boot identifier.
    private static func parseUsersSection(_ section: String) -> PSTable {
        var table = PSTable()
        for rawLine in section.components(separatedBy: .newlines) {
            let parts = rawLine.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            if parts.count == 2, parts[0] == "ME" {
                table.loginUser = String(parts[1])
                continue
            }
            if parts.count == 2, parts[0] == "BOOT" {
                let boot = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !boot.isEmpty {
                    table.hostBootID = boot
                }
                continue
            }
            guard parts.count >= 2, let pid = Int(parts[0]) else { continue }
            let user = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty else { continue }
            var info = PSInfo(user: user)
            if parts.count >= 3, let etimes = Int(parts[2]) {
                info.elapsedSeconds = etimes
                if parts.count >= 8,
                   isPOSIXLStart(
                       dayOfWeek: parts[3],
                       month: parts[4],
                       day: parts[5],
                       time: parts[6],
                       year: parts[7]
                   ) {
                    info.startTimeToken = parts[3...7].map(String.init).joined(separator: " ")
                    if parts.count == 9 {
                        info.command = CommandRedactor.redact(String(parts[8]))
                    }
                } else if parts.count >= 4 {
                    let cmdStart = parts[3].startIndex
                    let rawCommand = String(rawLine[cmdStart...])
                    info.command = CommandRedactor.redact(rawCommand)
                }
            }
            table.byPID[pid] = info
        }
        return table
    }

    private static let posixWeekdays: Set<Substring> = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private static let posixMonths: Set<Substring> = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private static func isPOSIXLStart(
        dayOfWeek: Substring,
        month: Substring,
        day: Substring,
        time: Substring,
        year: Substring
    ) -> Bool {
        guard posixWeekdays.contains(dayOfWeek),
              posixMonths.contains(month),
              let dayNum = Int(day), (1...31).contains(dayNum),
              year.count == 4, let yearNum = Int(year), (1970...2999).contains(yearNum),
              time.count == 8
        else {
            return false
        }
        let chars = Array(time)
        return chars[2] == ":" && chars[5] == ":"
            && chars[0].isASCII && chars[0].isNumber
            && chars[1].isASCII && chars[1].isNumber
            && chars[3].isASCII && chars[3].isNumber
            && chars[4].isASCII && chars[4].isNumber
            && chars[6].isASCII && chars[6].isNumber
            && chars[7].isASCII && chars[7].isNumber
    }

    private static func parseAppsSection(
        _ section: String,
        gpus: [GPUInfo],
        psInfo: PSTable
    ) -> [GPUProcessInfo] {
        let indexByUUID: [String: Int] = Dictionary(
            gpus.compactMap { gpu in gpu.uuid.map { ($0, gpu.index) } },
            uniquingKeysWith: { first, _ in first }
        )

        var processes: [GPUProcessInfo] = []
        for rawLine in section.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

            // Expected format: gpu_uuid, pid, process_name, used_memory
            // Process names may rarely contain commas, so take first 2 and last 1 columns.
            guard columns.count >= 4,
                  isGPUUUID(columns[0]),
                  let pid = Int(columns[1])
            else {
                continue
            }

            let gpuUUID = columns[0]
            let usedMemoryMiB = parseOptionalInt(columns[columns.count - 1])
            let processName = columns[2..<(columns.count - 1)].joined(separator: ", ")

            let ps = psInfo.byPID[pid]
            var owned: Bool?
            if let loginUser = psInfo.loginUser, let user = ps?.user {
                // `ps user:32` can truncate long names with a trailing `+`.
                let u = user.hasSuffix("+") ? String(user.dropLast()) : user
                owned = user == loginUser || (user.hasSuffix("+") && loginUser.hasPrefix(u))
            }
            processes.append(
                GPUProcessInfo(
                    pid: pid,
                    gpuUUID: gpuUUID,
                    gpuIndex: indexByUUID[gpuUUID],
                    username: ps?.user,
                    processName: processName,
                    usedMemoryMiB: usedMemoryMiB,
                    elapsedSeconds: ps?.elapsedSeconds,
                    command: ps?.command,
                    isOwnedByLoginUser: owned,
                    startTimeToken: ps?.startTimeToken
                )
            )
        }

        return processes.sorted { lhs, rhs in
            let lhsGPU = lhs.gpuIndex ?? Int.max
            let rhsGPU = rhs.gpuIndex ?? Int.max
            if lhsGPU != rhsGPU { return lhsGPU < rhsGPU }
            let lhsMem = lhs.usedMemoryMiB ?? -1
            let rhsMem = rhs.usedMemoryMiB ?? -1
            if lhsMem != rhsMem { return lhsMem > rhsMem }
            return lhs.pid < rhs.pid
        }
    }

    private static func isGPUUUID(_ value: String) -> Bool {
        value.hasPrefix("GPU-") || value.hasPrefix("MIG-")
    }

    private static func parseOptionalInt(_ value: String) -> Int? {
        if isNotAvailable(value) { return nil }
        if let intVal = Int(value) { return intVal }
        if let doubleVal = Double(value) { return Int(doubleVal.rounded()) }
        return nil
    }

    private static func parseOptionalDouble(_ value: String) -> Double? {
        if isNotAvailable(value) { return nil }
        return Double(value)
    }

    private static func isNotAvailable(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.isEmpty || lower.contains("n/a") || lower.contains("not supported")
    }
}
