import Foundation

public enum RemoteProcessSignal: String, Sendable, Equatable, Codable, CaseIterable {
    case term = "TERM"
    case kill = "KILL"

    public var label: String {
        switch self {
        case .term: return "Stop (SIGTERM)"
        case .kill: return "Force Kill (SIGKILL)"
        }
    }
}

/// Identifies a specific remote process instance across PID reuse and host reboots.
public struct RemoteProcessIdentity: Sendable, Equatable, Codable {
    public let pid: Int
    /// Non-nil when the process is the verified leader of an isolated process group (`pgid == pid`).
    /// When set, signals are sent to the entire process group (`-pgid`) after identity verification.
    public let processGroupID: Int?
    /// Inherited by workers so the group can be verified after its leader exits.
    public let groupToken: String?
    /// Host boot identifier (`/proc/sys/kernel/random/boot_id` or `btime:<epoch>`).
    public let bootID: String?
    /// Kernel start ticks from `/proc/<pid>/stat` field 22 (immutable within a boot).
    public let procStartTicks: String?
    /// Normalized `LC_ALL=C ps -o lstart=` timestamp.
    public let startTimeToken: String?

    public init(
        pid: Int,
        processGroupID: Int? = nil,
        bootID: String? = nil,
        procStartTicks: String? = nil,
        startTimeToken: String? = nil,
        groupToken: String? = nil
    ) {
        self.pid = pid
        if let pgid = processGroupID, pgid == pid, pgid > 0 {
            self.processGroupID = pgid
        } else {
            self.processGroupID = nil
        }
        self.groupToken = self.processGroupID == nil ? nil : groupToken
        let trimmedBoot = bootID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bootID = (trimmedBoot?.isEmpty == false) ? trimmedBoot : nil
        let trimmedTicks = procStartTicks?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.procStartTicks = (trimmedTicks?.isEmpty == false) ? trimmedTicks : nil
        let trimmedStart = startTimeToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.startTimeToken = (trimmedStart?.isEmpty == false) ? trimmedStart : nil
    }

    public var hasVerifiableStartTime: Bool {
        procStartTicks != nil || startTimeToken != nil
    }

    public var canVerifyProcess: Bool {
        hasVerifiableStartTime || groupToken != nil
    }
}

public enum RemoteJobLaunchState: String, Sendable, Equatable, Codable {
    /// Launch request has been persisted locally and SSH is currently in flight.
    case launching
    /// SSH failed or timed out before confirmation; remote host may have already started this job ID.
    case unconfirmed
    /// Remote host confirmed the launch and returned the process PID / identity.
    case confirmed
}

public enum RemoteJobStatus: Equatable, Sendable {
    case launching
    case unconfirmed
    case running
    case succeeded
    case failed(exitCode: Int, stage: String?)
    case interrupted
    case unknown

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .interrupted:
            return true
        case .launching, .unconfirmed, .running, .unknown:
            return false
        }
    }

    public var label: String {
        switch self {
        case .launching:
            return "Launching…"
        case .unconfirmed:
            return "Unconfirmed"
        case .running:
            return "Running"
        case .succeeded:
            return "Succeeded"
        case .failed(let code, let stage):
            if stage == "setup" {
                return "Setup failed (\(code))"
            }
            return "Failed (exit \(code))"
        case .interrupted:
            return "Interrupted"
        case .unknown:
            return "Unknown"
        }
    }
}

public struct RemoteJobRequest: Sendable, Equatable {
    public var jobID: UUID
    public var name: String
    public var gpuIdentifiers: [String]
    public var gpuIndexes: [Int]
    public var workingDirectory: String
    public var setupCommand: String
    public var command: String
    public var logPath: String

    public init(
        jobID: UUID = UUID(),
        name: String = "",
        gpuIdentifiers: [String] = [],
        gpuIndexes: [Int] = [],
        workingDirectory: String = "",
        setupCommand: String = "",
        command: String,
        logPath: String = ""
    ) {
        self.jobID = jobID
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.gpuIdentifiers = gpuIdentifiers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.gpuIndexes = gpuIndexes
        let cleanedWorkingDir = workingDirectory.trimmingCharacters(in: .newlines)
        self.workingDirectory = cleanedWorkingDir.trimmingCharacters(in: .whitespaces).isEmpty ? "" : cleanedWorkingDir
        self.setupCommand = setupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        self.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        self.logPath = logPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var displayName: String {
        if !name.isEmpty { return name }
        let firstLine = command.components(separatedBy: .newlines).first ?? command
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 48 { return trimmed }
        return String(trimmed.prefix(45)) + "…"
    }

    public static func defaultLogPath(name: String, command: String, now: Date = Date()) -> String {
        let rawBase = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? command : name
        let slug = sanitizeSlug(rawBase)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        return "~/tensorbar-logs/\(slug)-\(stamp).log"
    }

    private static func sanitizeSlug(_ text: String) -> String {
        let lower = text.lowercased()
        var result = ""
        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            let isAlnum = (48...57).contains(scalar.value) || (97...122).contains(scalar.value)
            if isAlnum {
                result.append(Character(scalar))
                lastWasDash = false
            } else if !lastWasDash && !result.isEmpty {
                result.append("-")
                lastWasDash = true
            }
            if result.count >= 24 { break }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "job" : trimmed
    }
}

public struct RemoteJobLaunchResult: Sendable, Equatable {
    public let pid: Int
    public let processGroupID: Int?
    public let groupToken: String?
    public let groupIsRunning: Bool?
    public let logPath: String
    public let bootID: String?
    public let procStartTicks: String?
    public let startTimeToken: String?
    public let exitCode: Int?
    public let failureStage: String?
    public let finishedAt: Date?

    public init(
        pid: Int,
        processGroupID: Int? = nil,
        logPath: String,
        bootID: String? = nil,
        procStartTicks: String? = nil,
        startTimeToken: String? = nil,
        exitCode: Int? = nil,
        failureStage: String? = nil,
        groupToken: String? = nil,
        groupIsRunning: Bool? = nil,
        finishedAt: Date? = nil
    ) {
        self.pid = pid
        if let pgid = processGroupID, pgid == pid, pgid > 0 {
            self.processGroupID = pgid
        } else {
            self.processGroupID = nil
        }
        self.logPath = logPath
        self.groupToken = self.processGroupID == nil ? nil : groupToken
        self.groupIsRunning = self.groupToken == nil ? nil : groupIsRunning
        let trimmedBoot = bootID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bootID = (trimmedBoot?.isEmpty == false) ? trimmedBoot : nil
        let trimmedTicks = procStartTicks?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.procStartTicks = (trimmedTicks?.isEmpty == false) ? trimmedTicks : nil
        let trimmedStart = startTimeToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.startTimeToken = (trimmedStart?.isEmpty == false) ? trimmedStart : nil
        self.exitCode = exitCode
        let trimmedStage = failureStage?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.failureStage = (trimmedStage?.isEmpty == false) ? trimmedStage : nil
        self.finishedAt = finishedAt
    }
}

public struct RemoteJobRecord: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let serverID: UUID
    public var pid: Int?
    public var processGroupID: Int?
    public var groupToken: String?
    public var groupIsRunning: Bool?
    public var launchState: RemoteJobLaunchState
    public var lastError: String?
    public var bootID: String?
    public var procStartTicks: String?
    public var startTimeToken: String?
    public var exitCode: Int?
    public var failureStage: String?
    public var finishedAt: Date?
    /// `true` once we queried the remote `.exit` file after observing the process gone.
    public var outcomeChecked: Bool
    public let name: String
    public let gpuIdentifiers: [String]
    public let gpuIndexes: [Int]
    public let workingDirectory: String
    public let setupCommand: String
    public let command: String
    public var logPath: String
    public let startedAt: Date

    public init(
        id: UUID = UUID(),
        serverID: UUID,
        pid: Int? = nil,
        processGroupID: Int? = nil,
        launchState: RemoteJobLaunchState = .confirmed,
        lastError: String? = nil,
        bootID: String? = nil,
        procStartTicks: String? = nil,
        startTimeToken: String? = nil,
        exitCode: Int? = nil,
        failureStage: String? = nil,
        groupToken: String? = nil,
        groupIsRunning: Bool? = nil,
        finishedAt: Date? = nil,
        outcomeChecked: Bool = false,
        name: String,
        gpuIdentifiers: [String] = [],
        gpuIndexes: [Int] = [],
        workingDirectory: String = "",
        setupCommand: String = "",
        command: String,
        logPath: String,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.serverID = serverID
        self.pid = pid
        if let pid, let pgid = processGroupID, pgid == pid, pgid > 0 {
            self.processGroupID = pgid
        } else {
            self.processGroupID = nil
        }
        self.launchState = launchState
        let trimmedError = lastError?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lastError = (trimmedError?.isEmpty == false) ? trimmedError : nil
        self.groupToken = self.processGroupID == nil ? nil : groupToken
        self.groupIsRunning = self.groupToken == nil ? nil : groupIsRunning
        let trimmedBoot = bootID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bootID = (trimmedBoot?.isEmpty == false) ? trimmedBoot : nil
        let trimmedTicks = procStartTicks?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.procStartTicks = (trimmedTicks?.isEmpty == false) ? trimmedTicks : nil
        let trimmedStart = startTimeToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.startTimeToken = (trimmedStart?.isEmpty == false) ? trimmedStart : nil
        self.exitCode = exitCode
        let trimmedStage = failureStage?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.failureStage = (trimmedStage?.isEmpty == false) ? trimmedStage : nil
        self.finishedAt = finishedAt
        self.outcomeChecked = outcomeChecked
        self.name = name
        self.gpuIdentifiers = gpuIdentifiers
        self.gpuIndexes = gpuIndexes
        self.workingDirectory = workingDirectory
        self.setupCommand = setupCommand
        self.command = command
        self.logPath = logPath
        self.startedAt = startedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, serverID, pid, processGroupID, launchState, lastError
        case bootID, procStartTicks, startTimeToken, groupToken, groupIsRunning
        case exitCode, failureStage, finishedAt, outcomeChecked
        case name, gpuIdentifiers, gpuIndexes, workingDirectory, setupCommand, command, logPath, startedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        serverID = try container.decode(UUID.self, forKey: .serverID)
        pid = try container.decodeIfPresent(Int.self, forKey: .pid)
        processGroupID = try container.decodeIfPresent(Int.self, forKey: .processGroupID)
        launchState = try container.decodeIfPresent(RemoteJobLaunchState.self, forKey: .launchState)
            ?? (pid != nil ? .confirmed : .unconfirmed)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        groupToken = try container.decodeIfPresent(String.self, forKey: .groupToken)
        groupIsRunning = try container.decodeIfPresent(Bool.self, forKey: .groupIsRunning)
        bootID = try container.decodeIfPresent(String.self, forKey: .bootID)
        procStartTicks = try container.decodeIfPresent(String.self, forKey: .procStartTicks)
        startTimeToken = try container.decodeIfPresent(String.self, forKey: .startTimeToken)
        exitCode = try container.decodeIfPresent(Int.self, forKey: .exitCode)
        failureStage = try container.decodeIfPresent(String.self, forKey: .failureStage)
        finishedAt = try container.decodeIfPresent(Date.self, forKey: .finishedAt)
        outcomeChecked = try container.decodeIfPresent(Bool.self, forKey: .outcomeChecked) ?? false
        name = try container.decode(String.self, forKey: .name)
        gpuIdentifiers = try container.decodeIfPresent([String].self, forKey: .gpuIdentifiers) ?? []
        gpuIndexes = try container.decodeIfPresent([Int].self, forKey: .gpuIndexes) ?? []
        workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
        setupCommand = try container.decodeIfPresent(String.self, forKey: .setupCommand) ?? ""
        command = try container.decode(String.self, forKey: .command)
        logPath = try container.decode(String.self, forKey: .logPath)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
    }

    public var processIdentity: RemoteProcessIdentity? {
        guard launchState == .confirmed, let pid else { return nil }
        return RemoteProcessIdentity(
            pid: pid,
            processGroupID: processGroupID,
            bootID: bootID,
            procStartTicks: procStartTicks,
            startTimeToken: startTimeToken,
            groupToken: groupToken
        )
    }

    public var hasVerifiableIdentity: Bool {
        processIdentity?.canVerifyProcess == true
    }

    public func retryRequest() -> RemoteJobRequest {
        RemoteJobRequest(
            jobID: id,
            name: name,
            gpuIdentifiers: gpuIdentifiers,
            gpuIndexes: gpuIndexes,
            workingDirectory: workingDirectory,
            setupCommand: setupCommand,
            command: command,
            logPath: logPath
        )
    }

    public func isRunning(in snapshot: ServerSnapshot) -> Bool? {
        guard launchState == .confirmed, let sample = snapshot.lastSample, !snapshot.isStale else { return nil }
        if let expectedBoot = bootID, let currentBoot = sample.hostBootID, expectedBoot != currentBoot {
            return false
        }
        if groupToken != nil {
            if groupIsRunning == false { return false }
            if groupIsRunning == true { return true }
            if exitCode == nil, isLeaderRunning(in: snapshot) == true { return true }
            return nil
        }
        if exitCode != nil { return false }
        return isLeaderRunning(in: snapshot)
    }

    func isLeaderRunning(in snapshot: ServerSnapshot) -> Bool? {
        guard launchState == .confirmed, let pid, !snapshot.isStale, let sample = snapshot.lastSample else { return nil }
        if let expectedBoot = bootID, let currentBoot = sample.hostBootID, expectedBoot != currentBoot {
            return false
        }

        if let startTimes = sample.liveProcessStartTimes {
            guard let currentStart = startTimes[pid] else {
                return false
            }
            guard let expectedStart = startTimeToken else {
                return nil
            }
            return currentStart == expectedStart
        }

        if let livePIDs = sample.livePIDs {
            if !livePIDs.contains(pid) {
                return false
            }
            // Without start-time readings from `ps`, we cannot rule out PID reuse.
            return nil
        }

        return nil
    }

    /// Semantic lifecycle status distinguishing success, failure, interruption, and unknown states.
    public func status(in snapshot: ServerSnapshot) -> RemoteJobStatus {
        switch launchState {
        case .launching:
            return .launching
        case .unconfirmed:
            return .unconfirmed
        case .confirmed:
            let running = isRunning(in: snapshot)
            if running == true { return .running }
            if groupToken != nil, groupIsRunning != false, running == nil { return .unknown }
            if let exitCode {
                if failureStage == "signal" { return .interrupted }
                return exitCode == 0 ? .succeeded : .failed(exitCode: exitCode, stage: failureStage)
            }
            return running == false && outcomeChecked ? .interrupted : .unknown
        }
    }

    /// Matches a live GPU process only when confirmed and PID, boot ID (if known), and start time agree.
    public func matches(process: GPUProcessInfo, hostBootID: String?) -> Bool {
        guard launchState == .confirmed, let pid, process.pid == pid else { return false }
        if let expectedBoot = bootID, let currentBoot = hostBootID, expectedBoot != currentBoot {
            return false
        }
        guard let expectedStart = startTimeToken, let currentStart = process.startTimeToken else {
            return false
        }
        return expectedStart == currentStart
    }
}

public enum RemoteActionError: Error, LocalizedError, Sendable, Equatable {
    case invalidHost
    case invalidPort
    case invalidPID
    case unverifiableProcessIdentity
    case processIdentityMismatch
    case processNotFound
    case jobLaunchInProgress
    case logFileUnavailable(reason: String)
    case workingDirectoryUnavailable(path: String)
    case emptyCommand
    case emptyLogPath
    case timedOut(seconds: Int)
    case processLaunchFailed(String)
    case sshFailed(exitCode: Int32, stderr: String)
    case missingPID(output: String)

    /// True when the error proves the remote host definitely did NOT start the background job.
    public var isDefinitePreLaunchFailure: Bool {
        switch self {
        case .invalidHost, .invalidPort, .emptyCommand, .emptyLogPath,
             .logFileUnavailable, .workingDirectoryUnavailable:
            return true
        case .invalidPID, .unverifiableProcessIdentity, .processIdentityMismatch,
             .processNotFound, .jobLaunchInProgress, .timedOut,
             .processLaunchFailed, .sshFailed, .missingPID:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "SSH 主机配置无效"
        case .invalidPort:
            return "SSH 端口配置无效"
        case .invalidPID:
            return "无效的进程 PID"
        case .unverifiableProcessIdentity:
            return "缺少进程启动时间校验信息，为避免误杀复用 PID，已取消发送信号"
        case .processIdentityMismatch:
            return "进程身份校验失败（原进程已退出或主机已重启，PID 可能已被复用），已取消发送信号"
        case .processNotFound:
            return "进程已不存在（可能已结束）"
        case .jobLaunchInProgress:
            return "远端正在启动同一任务，请稍后重试同步状态"
        case .logFileUnavailable(let reason):
            if reason == "directory" {
                return "日志路径指向一个目录，无法写入，任务未启动"
            }
            return "日志文件无法打开或没有写入权限，任务未启动"
        case .workingDirectoryUnavailable(let path):
            return "工作目录不存在或无法进入（\(path)），任务未启动"
        case .emptyCommand:
            return "请输入要执行的命令"
        case .emptyLogPath:
            return "日志文件路径不能为空"
        case .timedOut(let seconds):
            return "远程操作超时（\(seconds)s）"
        case .processLaunchFailed(let reason):
            return "无法启动 ssh：\(reason)"
        case .sshFailed(let exitCode, let stderr):
            let cleaned = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = cleaned.lowercased()
            if lower.contains("permission denied") {
                return "权限不足或 SSH 认证失败"
            }
            if lower.contains("operation not permitted") {
                return "权限不足：无法操作该进程（可能属于其他用户）"
            }
            if lower.contains("no such process") {
                return "进程已不存在（可能已结束）"
            }
            if lower.contains("no such file or directory") {
                return "目标目录或日志文件不存在"
            }
            if !cleaned.isEmpty {
                return cleaned.components(separatedBy: .newlines).first ?? cleaned
            }
            return "远程命令执行失败（退出码 \(exitCode)）"
        case .missingPID:
            return "命令已下发，但未能获取后台进程 PID"
        }
    }
}

public protocol RemoteCommandExecutor: Sendable {
    func launchNohupJob(_ request: RemoteJobRequest, on server: ServerConfig) async throws -> RemoteJobLaunchResult
    func queryJobRecord(jobID: UUID, on server: ServerConfig) async throws -> RemoteJobLaunchResult?
    func killProcess(identity: RemoteProcessIdentity, signal: RemoteProcessSignal, on server: ServerConfig) async throws
    func fetchLogTail(path: String, lines: Int, on server: ServerConfig) async throws -> String
}

public struct SSHRemoteExecutor: RemoteCommandExecutor {
    public static let pidMarker = "__TENSORBAR_PID__="
    public static let pgidMarker = "__TENSORBAR_PGID__="
    static let groupTokenMarker = "__TENSORBAR_GROUP_TOKEN__="
    static let groupRunningMarker = "__TENSORBAR_GROUP_RUNNING__="
    public static let bootMarker = "__TENSORBAR_BOOT__="
    public static let ticksMarker = "__TENSORBAR_TICKS__="
    public static let lstartMarker = "__TENSORBAR_LSTART__="
    public static let logMarker = "__TENSORBAR_LOG__="
    public static let exitCodeMarker = "__TENSORBAR_EXIT_CODE__="
    public static let finishedAtMarker = "__TENSORBAR_FINISHED_AT__="
    public static let stageMarker = "__TENSORBAR_STAGE__="

    static let identityMismatchMarker = "__TENSORBAR_IDENTITY_MISMATCH__"
    static let noSuchProcessMarker = "__TENSORBAR_NO_SUCH_PROCESS__"
    static let jobLockedMarker = "__TENSORBAR_JOB_LOCKED__"
    static let jobNotFoundMarker = "__TENSORBAR_JOB_NOT_FOUND__"
    static let logOpenFailedMarker = "__TENSORBAR_LOG_OPEN_FAILED__"
    static let workdirFailedMarker = "__TENSORBAR_WORKDIR_FAILED__"

    static let identityMismatchExitCode: Int32 = 66
    static let noSuchProcessExitCode: Int32 = 67
    static let jobLockedExitCode: Int32 = 68
    static let logOpenFailedExitCode: Int32 = 69
    static let workdirFailedExitCode: Int32 = 70

    public let sshExecutablePath: String
    public let connectTimeoutSeconds: Int
    public let commandTimeoutSeconds: Int

    public init(
        sshExecutablePath: String = "/usr/bin/ssh",
        connectTimeoutSeconds: Int = 5,
        commandTimeoutSeconds: Int = 15
    ) {
        self.sshExecutablePath = sshExecutablePath
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.commandTimeoutSeconds = commandTimeoutSeconds
    }

    public func launchNohupJob(_ request: RemoteJobRequest, on server: ServerConfig) async throws -> RemoteJobLaunchResult {
        guard !request.command.isEmpty else {
            throw RemoteActionError.emptyCommand
        }
        let resolvedLogPath = request.logPath.isEmpty
            ? RemoteJobRequest.defaultLogPath(name: request.name, command: request.command)
            : request.logPath
        let remoteCommand = Self.buildLaunchCommand(request: request, logPath: resolvedLogPath)
        let output: String
        do {
            output = try await runSSH(remoteCommand: remoteCommand, on: server)
        } catch RemoteActionError.sshFailed(let exitCode, let stderr) {
            if exitCode == Self.jobLockedExitCode || stderr.contains(Self.jobLockedMarker) {
                throw RemoteActionError.jobLaunchInProgress
            }
            if exitCode == Self.logOpenFailedExitCode || stderr.contains(Self.logOpenFailedMarker) {
                let reason = stderr.contains("\(Self.logOpenFailedMarker):directory") ? "directory" : "unwritable"
                throw RemoteActionError.logFileUnavailable(reason: reason)
            }
            if exitCode == Self.workdirFailedExitCode || stderr.contains(Self.workdirFailedMarker) {
                throw RemoteActionError.workingDirectoryUnavailable(path: request.workingDirectory)
            }
            throw RemoteActionError.sshFailed(exitCode: exitCode, stderr: stderr)
        }
        guard let parsed = Self.parseLaunchMetadata(from: output) else {
            throw RemoteActionError.missingPID(output: output)
        }
        return RemoteJobLaunchResult(
            pid: parsed.pid,
            processGroupID: parsed.processGroupID,
            logPath: parsed.logPath ?? resolvedLogPath,
            bootID: parsed.bootID,
            procStartTicks: parsed.procStartTicks,
            startTimeToken: parsed.startTimeToken,
            exitCode: parsed.exitCode,
            failureStage: parsed.failureStage,
            groupToken: parsed.groupToken,
            groupIsRunning: parsed.groupIsRunning,
            finishedAt: parsed.finishedAt
        )
    }

    public func queryJobRecord(jobID: UUID, on server: ServerConfig) async throws -> RemoteJobLaunchResult? {
        let remoteCommand = Self.buildQueryJobCommand(jobID: jobID)
        let output = try await runSSH(remoteCommand: remoteCommand, on: server)
        if output.contains(Self.jobNotFoundMarker) {
            return nil
        }
        guard let parsed = Self.parseLaunchMetadata(from: output) else {
            return nil
        }
        return RemoteJobLaunchResult(
            pid: parsed.pid,
            processGroupID: parsed.processGroupID,
            logPath: parsed.logPath ?? "",
            bootID: parsed.bootID,
            procStartTicks: parsed.procStartTicks,
            startTimeToken: parsed.startTimeToken,
            exitCode: parsed.exitCode,
            failureStage: parsed.failureStage,
            groupToken: parsed.groupToken,
            groupIsRunning: parsed.groupIsRunning,
            finishedAt: parsed.finishedAt
        )
    }

    public func killProcess(
        identity: RemoteProcessIdentity,
        signal: RemoteProcessSignal,
        on server: ServerConfig
    ) async throws {
        guard identity.pid > 0 else {
            throw RemoteActionError.invalidPID
        }
        guard identity.canVerifyProcess else {
            throw RemoteActionError.unverifiableProcessIdentity
        }
        let remoteCommand = Self.buildKillCommand(identity: identity, signal: signal)
        do {
            _ = try await runSSH(remoteCommand: remoteCommand, on: server)
        } catch RemoteActionError.sshFailed(let exitCode, let stderr) {
            if exitCode == Self.identityMismatchExitCode || stderr.contains(Self.identityMismatchMarker) {
                throw RemoteActionError.processIdentityMismatch
            }
            if exitCode == Self.noSuchProcessExitCode || stderr.contains(Self.noSuchProcessMarker) {
                throw RemoteActionError.processNotFound
            }
            throw RemoteActionError.sshFailed(exitCode: exitCode, stderr: stderr)
        }
    }

    public func fetchLogTail(path: String, lines: Int = 120, on server: ServerConfig) async throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RemoteActionError.emptyLogPath
        }
        let clampedLines = min(max(lines, 1), 2000)
        let remoteCommand = Self.buildLogTailCommand(path: trimmed, lines: clampedLines)
        return try await runSSH(remoteCommand: remoteCommand, on: server)
    }

    // MARK: - Command Builders (POSIX /bin/sh wrapper for tcsh/zsh/bash login shell compatibility)

    /// Expands a leading `~` or `~/` using `$HOME`, while single-quoting all literal characters.
    static func posixPathExpression(_ path: String) -> String {
        if path == "~" {
            return "\"$HOME\""
        }
        if path.hasPrefix("~/") {
            let suffix = String(path.dropFirst(2))
            return "\"$HOME\"/" + SSHDestination.posixSingleQuoted(suffix)
        }
        return SSHDestination.posixSingleQuoted(path)
    }

    private static let readBootIDSnippet =
        "_tb_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d ' \\t\\r\\n'); [ -z \"$_tb_boot\" ] && _tb_boot=$(awk '/^btime /{print \"btime:\"$2; exit}' /proc/stat 2>/dev/null || true)"

    /// Only the detached wrapper that publishes the launch record can run training.
    static func buildLaunchCommand(request: RemoteJobRequest, logPath: String) -> String {
        let jobKey = request.jobID.uuidString.lowercased()
        let quotedJobKey = SSHDestination.posixSingleQuoted(jobKey)

        // Build inner wrapper script that runs inside the isolated process group.
        var innerLines: [String] = [
            "_tb_exit_file=\"$HOME/.tensorbar/jobs/\"\(quotedJobKey)\".exit\"",
            "_tb_stage=\(request.setupCommand.isEmpty ? "command" : "setup")",
            "_tb_wrote_exit=0",
            "_tb_record_exit() { _tb_rc=$?; [ \"$_tb_wrote_exit\" -eq 1 ] && return; _tb_wrote_exit=1; _tb_tmp=\"${_tb_exit_file}.tmp.$$\"; printf '\(exitCodeMarker)%s\\n\(finishedAtMarker)%s\\n\(stageMarker)%s\\n' \"$_tb_rc\" \"$(date +%s 2>/dev/null || echo 0)\" \"$_tb_stage\" > \"$_tb_tmp\" && mv -f \"$_tb_tmp\" \"$_tb_exit_file\"; }",
            "trap '_tb_record_exit' EXIT",
            // Bash can run EXIT with status zero when TERM interrupts a foreground command.
            "trap '_tb_stage=signal; exit 143' TERM"
        ]
        if !request.gpuIdentifiers.isEmpty {
            let value = request.gpuIdentifiers.joined(separator: ",")
            innerLines.append("export CUDA_VISIBLE_DEVICES=\(SSHDestination.posixSingleQuoted(value))")
        }
        if !request.setupCommand.isEmpty {
            innerLines.append("eval \(SSHDestination.posixSingleQuoted(request.setupCommand))")
            innerLines.append("_tb_setup_rc=$?")
            innerLines.append("if [ \"$_tb_setup_rc\" -ne 0 ]; then printf '[TensorBar] Environment setup failed (exit %s); skipping command.\\n' \"$_tb_setup_rc\" >&2; exit \"$_tb_setup_rc\"; fi")
        }
        innerLines.append("_tb_stage=command")
        innerLines.append("( trap - EXIT; eval \(SSHDestination.posixSingleQuoted(request.command)) )")
        innerLines.append("_tb_cmd_rc=$?")
        innerLines.append("exit \"$_tb_cmd_rc\"")
        let innerScript = innerLines.joined(separator: "\n")

        let startupScript = """
            META_FILE=$1
            LOG_FILE=$2
            RUNNER=$3
            \(readBootIDSnippet)
            _tb_pgid=
            _tb_ticks=
            _tb_stat=$(cat "/proc/$$/stat" 2>/dev/null)
            if [ -n "$_tb_stat" ]; then
                _tb_rest=${_tb_stat##*) }
                _tb_pgid=$(printf '%s\\n' "$_tb_rest" | awk '{print $3}')
                _tb_ticks=$(printf '%s\\n' "$_tb_rest" | awk '{print $20}')
            elif [ "$4" = isolated ]; then
                _tb_pgid=$$
            fi
            _tb_lstart=$(LC_ALL=C ps -o lstart= -p "$$" 2>/dev/null | awk '{$1=$1; print}')
            _tb_candidate=$(mktemp "$META_FILE.XXXXXXXX") || exit 1
            trap 'rm -f -- "$_tb_candidate"' EXIT
            _tb_token=
            if [ "$_tb_pgid" = "$$" ]; then
                _tb_token=${_tb_candidate##*/}
            else
                _tb_pgid=
            fi
            printf '\(pidMarker)%s\\n\(pgidMarker)%s\\n\(bootMarker)%s\\n\(ticksMarker)%s\\n\(lstartMarker)%s\\n\(groupTokenMarker)%s\\n\(logMarker)%s\\n' "$$" "$_tb_pgid" "$_tb_boot" "$_tb_ticks" "$_tb_lstart" "$_tb_token" "$LOG_FILE" > "$_tb_candidate" || exit 1
            if [ -d "$META_FILE" ] || ! ln "$_tb_candidate" "$META_FILE" 2>/dev/null; then
                [ -f "$META_FILE" ] && exit 0
                printf '[TensorBar] Could not publish the job launch record.\\n' >&2
                exit 1
            fi
            rm -f -- "$_tb_candidate"
            export TENSORBAR_JOB_TOKEN="$_tb_token"
            exec "$RUNNER" -c \(SSHDestination.posixSingleQuoted(innerScript))
            """
        let quotedStartup = SSHDestination.posixSingleQuoted(startupScript)
        let logExpr = posixPathExpression(logPath)

        var outerParts: [String] = [
            "JOB_DIR=\"$HOME/.tensorbar/jobs\"",
            "META_FILE=\"$JOB_DIR/\"\(quotedJobKey)\".meta\"",
            "EXIT_FILE=\"$JOB_DIR/\"\(quotedJobKey)\".exit\"",
            "mkdir -p -- \"$JOB_DIR\" || exit 1",
            "_tb_reply() { cat \"$META_FILE\" || exit 1; if [ -f \"$EXIT_FILE\" ]; then cat \"$EXIT_FILE\" || exit 1; fi; exit 0; }",
            "[ -f \"$META_FILE\" ] && _tb_reply"
        ]

        // Change to working directory before resolving relative log paths.
        if !request.workingDirectory.isEmpty {
            outerParts.append("if ! cd -- \(posixPathExpression(request.workingDirectory)) 2>/dev/null; then printf '\(workdirFailedMarker)\\n' >&2; exit \(workdirFailedExitCode); fi")
        }

        // Resolve log path to an absolute canonical path and synchronously open fd 3 before spawning.
        outerParts.append("RAW_LOG=\(logExpr)")
        outerParts.append("case \"$RAW_LOG\" in */) printf '\(logOpenFailedMarker):directory\\n' >&2; exit \(logOpenFailedExitCode) ;; esac")
        outerParts.append("if [ -d \"$RAW_LOG\" ]; then printf '\(logOpenFailedMarker):directory\\n' >&2; exit \(logOpenFailedExitCode); fi")
        outerParts.append("LOG_DIR=$(dirname -- \"$RAW_LOG\")")
        outerParts.append("LOG_BASE=$(basename -- \"$RAW_LOG\")")
        outerParts.append("if ! mkdir -p -- \"$LOG_DIR\" 2>/dev/null; then printf '\(logOpenFailedMarker):unwritable\\n' >&2; exit \(logOpenFailedExitCode); fi")
        outerParts.append("ABS_LOG_DIR=$(cd -- \"$LOG_DIR\" 2>/dev/null && pwd -P)")
        outerParts.append("if [ -z \"$ABS_LOG_DIR\" ]; then printf '\(logOpenFailedMarker):unwritable\\n' >&2; exit \(logOpenFailedExitCode); fi")
        outerParts.append("if [ \"$ABS_LOG_DIR\" = \"/\" ]; then LOG_FILE=\"/$LOG_BASE\"; else LOG_FILE=\"$ABS_LOG_DIR/$LOG_BASE\"; fi")
        outerParts.append("if [ -d \"$LOG_FILE\" ]; then printf '\(logOpenFailedMarker):directory\\n' >&2; exit \(logOpenFailedExitCode); fi")
        outerParts.append("if ! ( : >> \"$LOG_FILE\" ) 2>/dev/null; then printf '\(logOpenFailedMarker):unwritable\\n' >&2; exit \(logOpenFailedExitCode); fi")
        outerParts.append("exec 3>>\"$LOG_FILE\"")

        // The detached wrapper owns publication even when the SSH shell is interrupted.
        outerParts.append("RUNNER=/bin/sh; [ -x /bin/bash ] && RUNNER=/bin/bash")
        let startupArgs = "\"$RUNNER\" -c \(quotedStartup) tensorbar \"$META_FILE\" \"$LOG_FILE\" \"$RUNNER\""
        outerParts.append("if command -v setsid >/dev/null 2>&1; then nohup setsid \(startupArgs) isolated </dev/null >&3 2>&1 3>&- & elif command -v python3 >/dev/null 2>&1; then nohup python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \(startupArgs) isolated </dev/null >&3 2>&1 3>&- & else nohup \(startupArgs) shared </dev/null >&3 2>&1 3>&- & fi")
        outerParts.append("_tb_child=$!; exec 3>&-")
        outerParts.append("_tb_try=0; while [ \"$_tb_try\" -lt 5 ]; do [ -f \"$META_FILE\" ] && _tb_reply; kill -0 \"$_tb_child\" 2>/dev/null || break; sleep 1; _tb_try=$((_tb_try + 1)); done")
        outerParts.append("[ -f \"$META_FILE\" ] && _tb_reply")
        outerParts.append("printf '\(jobLockedMarker)\\n' >&2; exit \(jobLockedExitCode)")

        let outerScript = outerParts.joined(separator: "; ")
        return "/bin/sh -c \(SSHDestination.posixSingleQuoted(outerScript))"
    }

    // Return 0 for a verified member, 1 for an empty group, or 2 if membership cannot be verified.
    private static let groupProbe = """
        _tb_probe_group() {
            _tb_processes=$(LC_ALL=C ps -eo pid=,pgid=,stat= 2>/dev/null) || return 2
            [ -n "$_tb_processes" ] || return 2
            _tb_members=$(printf '%s\\n' "$_tb_processes" | awk -v pgid="$1" '$2 == pgid && $3 !~ /^Z/ {print $1}')
            [ -n "$_tb_members" ] || return 1
            for _tb_member in $_tb_members; do
                if (
                    cd "/proc/$_tb_member" 2>/dev/null &&
                    grep -zFxq -- "TENSORBAR_JOB_TOKEN=$2" environ 2>/dev/null &&
                    _tb_stat=$(cat stat 2>/dev/null) &&
                    printf '%s\\n' "${_tb_stat##*) }" |
                        awk -v pgid="$1" '$1 !~ /^[ZX]/ && $3 == pgid && $4 == pgid {found=1} END {exit !found}'
                ); then
                    return 0
                fi
            done
            return 2
        }
        """

    static func buildQueryJobCommand(jobID: UUID) -> String {
        let quotedJobKey = SSHDestination.posixSingleQuoted(jobID.uuidString.lowercased())
        let script = """
            JOB_DIR="$HOME/.tensorbar/jobs"
            META_FILE="$JOB_DIR/"\(quotedJobKey)".meta"
            EXIT_FILE="$JOB_DIR/"\(quotedJobKey)".exit"
            if [ ! -f "$META_FILE" ]; then printf '\(jobNotFoundMarker)\n'; exit 0; fi
            _tb_meta=$(cat "$META_FILE") || exit 1
            printf '%s\n' "$_tb_meta"
            _tb_exit_read=0
            _tb_read_exit() {
                if [ "$_tb_exit_read" -eq 0 ] && [ -f "$EXIT_FILE" ]; then
                    cat "$EXIT_FILE" || return 1
                    _tb_exit_read=1
                fi
            }
            _tb_read_exit || exit 1

            _tb_meta_value() {
                printf '%s\n' "$_tb_meta" | awk -v key="$1" 'index($0, key) == 1 {print substr($0, length(key) + 1); exit}'
            }
            _tb_pgid=$(_tb_meta_value '\(pgidMarker)')
            _tb_token=$(_tb_meta_value '\(groupTokenMarker)')
            [ -n "$_tb_pgid" ] && [ -n "$_tb_token" ] || exit 0

            _tb_expected_boot=$(_tb_meta_value '\(bootMarker)')
            \(readBootIDSnippet)
            if [ -n "$_tb_expected_boot" ] && [ -n "$_tb_boot" ] && [ "$_tb_expected_boot" != "$_tb_boot" ]; then
                _tb_read_exit || exit 1
                printf '\(groupRunningMarker)0\n'
                exit 0
            fi
            \(groupProbe)
            _tb_probe_group "$_tb_pgid" "$_tb_token"
            case $? in
                0) printf '\(groupRunningMarker)1\n' ;;
                1)
                    # The exit file we checked before probing may have been written
                    # while the probe ran. Once the group is gone, its leader has
                    # already flushed that record, so read it again before reporting
                    # "exited without an exit code".
                    _tb_read_exit || exit 1
                    printf '\(groupRunningMarker)0\n'
                    ;;
            esac
            """
        return "/bin/sh -c \(SSHDestination.posixSingleQuoted(script))"
    }

    static func buildKillCommand(identity: RemoteProcessIdentity, signal: RemoteProcessSignal) -> String {
        let pid = identity.pid
        var parts: [String] = []

        // 1. Verify host boot ID when available
        if let expectedBoot = identity.bootID {
            parts.append(readBootIDSnippet)
            parts.append("if [ \"$_tb_boot\" != \(SSHDestination.posixSingleQuoted(expectedBoot)) ]; then printf '\(identityMismatchMarker):boot\\n' >&2; exit \(identityMismatchExitCode); fi")
        }

        if let pgid = identity.processGroupID, let token = identity.groupToken {
            parts.append(groupProbe)
            parts.append("_tb_probe_group \(pgid) \(SSHDestination.posixSingleQuoted(token))")
            parts.append("case $? in 0) kill -\(signal.rawValue) -\(pgid); exit $? ;; 1) printf '\(noSuchProcessMarker)\\n' >&2; exit \(noSuchProcessExitCode) ;; esac")
            if !identity.hasVerifiableStartTime {
                parts.append("printf '\(identityMismatchMarker):group\\n' >&2; exit \(identityMismatchExitCode)")
                let script = parts.joined(separator: "; ")
                return "/bin/sh -c \(SSHDestination.posixSingleQuoted(script))"
            }
        }

        // 2. Verify process exists before checking start time
        let missingLeaderMarker = identity.groupToken == nil ? noSuchProcessMarker : identityMismatchMarker
        let missingLeaderExitCode = identity.groupToken == nil ? noSuchProcessExitCode : identityMismatchExitCode
        parts.append("if ! ps -p \(pid) >/dev/null 2>&1; then printf '\(missingLeaderMarker)\\n' >&2; exit \(missingLeaderExitCode); fi")

        // 3. Verify immutable kernel start ticks (preferred) or `ps lstart`
        if let expectedTicks = identity.procStartTicks {
            parts.append("_tb_stat=$(cat \"/proc/\(pid)/stat\" 2>/dev/null || true)")
            parts.append("if [ -z \"$_tb_stat\" ]; then if ! ps -p \(pid) >/dev/null 2>&1; then printf '\(noSuchProcessMarker)\\n' >&2; exit \(noSuchProcessExitCode); fi; printf '\(identityMismatchMarker):ticks_unreadable\\n' >&2; exit \(identityMismatchExitCode); fi")
            parts.append("_tb_rest=${_tb_stat##*) }; _tb_ticks=$(printf '%s\\n' \"$_tb_rest\" | awk '{print $20}'); _tb_stat_pgid=$(printf '%s\\n' \"$_tb_rest\" | awk '{print $3}')")
            parts.append("if [ \"$_tb_ticks\" != \(SSHDestination.posixSingleQuoted(expectedTicks)) ]; then printf '\(identityMismatchMarker):ticks\\n' >&2; exit \(identityMismatchExitCode); fi")
        } else if let expectedStart = identity.startTimeToken {
            parts.append("_tb_lstart=$(LC_ALL=C ps -o lstart= -p \(pid) 2>/dev/null | awk '{$1=$1; print}')")
            parts.append("if [ -z \"$_tb_lstart\" ]; then printf '\(noSuchProcessMarker)\\n' >&2; exit \(noSuchProcessExitCode); fi")
            parts.append("if [ \"$_tb_lstart\" != \(SSHDestination.posixSingleQuoted(expectedStart)) ]; then printf '\(identityMismatchMarker):lstart\\n' >&2; exit \(identityMismatchExitCode); fi")
        }

        // 4. Identity verified — if this job owns an isolated process group, verify PGID and signal the entire group.
        if let pgid = identity.processGroupID, pgid == pid {
            parts.append("_tb_pgid=\"${_tb_stat_pgid:-}\"; [ -z \"$_tb_pgid\" ] && _tb_pgid=$(ps -o pgid= -p \(pid) 2>/dev/null | tr -d ' \\t\\r\\n')")
            parts.append("if [ \"$_tb_pgid\" = \"\(pgid)\" ]; then kill -\(signal.rawValue) -\(pgid); else printf '\(identityMismatchMarker):pgid\\n' >&2; exit \(identityMismatchExitCode); fi")
        } else {
            parts.append("kill -\(signal.rawValue) \(pid)")
        }

        let script = parts.joined(separator: "; ")
        return "/bin/sh -c \(SSHDestination.posixSingleQuoted(script))"
    }

    static func buildLogTailCommand(path: String, lines: Int) -> String {
        let script = "tail -n \(lines) -- \(posixPathExpression(path))"
        return "/bin/sh -c \(SSHDestination.posixSingleQuoted(script))"
    }

    struct ParsedLaunchMetadata: Equatable {
        let pid: Int
        let processGroupID: Int?
        let groupToken: String?
        let groupIsRunning: Bool?
        let bootID: String?
        let procStartTicks: String?
        let startTimeToken: String?
        let logPath: String?
        let exitCode: Int?
        let failureStage: String?
        let finishedAt: Date?
    }

    static func parseLaunchMetadata(from stdout: String) -> ParsedLaunchMetadata? {
        var pid: Int?
        var pgid: Int?
        var groupToken: String?
        var groupIsRunning: Bool?
        var bootID: String?
        var procStartTicks: String?
        var startTimeToken: String?
        var logPath: String?
        var exitCode: Int?
        var failureStage: String?
        var finishedAt: Date?

        for line in stdout.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if pid == nil, trimmed.hasPrefix(pidMarker) {
                let raw = String(trimmed.dropFirst(pidMarker.count))
                if let parsed = Int(raw), parsed > 0 { pid = parsed }
            } else if pgid == nil, trimmed.hasPrefix(pgidMarker) {
                let raw = String(trimmed.dropFirst(pgidMarker.count))
                if let parsed = Int(raw), parsed > 0 { pgid = parsed }
            } else if groupToken == nil, trimmed.hasPrefix(groupTokenMarker) {
                let raw = String(trimmed.dropFirst(groupTokenMarker.count))
                if !raw.isEmpty { groupToken = raw }
            } else if groupIsRunning == nil, trimmed.hasPrefix(groupRunningMarker) {
                let raw = String(trimmed.dropFirst(groupRunningMarker.count))
                if raw == "1" { groupIsRunning = true }
                if raw == "0" { groupIsRunning = false }
            } else if bootID == nil, trimmed.hasPrefix(bootMarker) {
                let raw = String(trimmed.dropFirst(bootMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { bootID = raw }
            } else if procStartTicks == nil, trimmed.hasPrefix(ticksMarker) {
                let raw = String(trimmed.dropFirst(ticksMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { procStartTicks = raw }
            } else if startTimeToken == nil, trimmed.hasPrefix(lstartMarker) {
                let raw = String(trimmed.dropFirst(lstartMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { startTimeToken = raw }
            } else if logPath == nil, trimmed.hasPrefix(logMarker) {
                let raw = String(trimmed.dropFirst(logMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { logPath = raw }
            } else if exitCode == nil, trimmed.hasPrefix(exitCodeMarker) {
                let raw = String(trimmed.dropFirst(exitCodeMarker.count))
                if let parsed = Int(raw) { exitCode = parsed }
            } else if failureStage == nil, trimmed.hasPrefix(stageMarker) {
                let raw = String(trimmed.dropFirst(stageMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { failureStage = raw }
            } else if finishedAt == nil, trimmed.hasPrefix(finishedAtMarker) {
                let raw = String(trimmed.dropFirst(finishedAtMarker.count))
                if let epoch = TimeInterval(raw), epoch > 0 {
                    finishedAt = Date(timeIntervalSince1970: epoch)
                }
            }
        }

        guard let pid else { return nil }
        let verifiedPGID = (pgid == pid) ? pgid : nil
        return ParsedLaunchMetadata(
            pid: pid,
            processGroupID: verifiedPGID,
            groupToken: verifiedPGID == nil ? nil : groupToken,
            groupIsRunning: verifiedPGID == nil ? nil : groupIsRunning,
            bootID: bootID,
            procStartTicks: procStartTicks,
            startTimeToken: startTimeToken,
            logPath: logPath,
            exitCode: exitCode,
            failureStage: failureStage,
            finishedAt: finishedAt
        )
    }

    // MARK: - SSH Execution

    func sshArguments(for server: ServerConfig, remoteCommand: String) throws -> [String] {
        let destination: SSHDestination
        switch SSHDestination.parse(host: server.sshHost, port: server.port) {
        case .success(let value):
            destination = value
        case .failure(.invalidPort):
            throw RemoteActionError.invalidPort
        case .failure:
            throw RemoteActionError.invalidHost
        }

        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(connectTimeoutSeconds)",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=1",
            "-o", "LogLevel=ERROR"
        ]
        args.append(contentsOf: destination.optionTerminatedArguments)
        args.append(remoteCommand)
        return args
    }

    private func runSSH(remoteCommand: String, on server: ServerConfig) async throws -> String {
        let args = try sshArguments(for: server, remoteCommand: remoteCommand)
        let run: SubprocessRunResult
        do {
            run = try await SubprocessRunner.run(
                executablePath: sshExecutablePath,
                arguments: args,
                timeout: .seconds(commandTimeoutSeconds)
            )
        } catch let error as SubprocessLaunchError {
            throw RemoteActionError.processLaunchFailed(error.reason)
        }

        if run.timedOut {
            throw RemoteActionError.timedOut(seconds: commandTimeoutSeconds)
        }
        guard run.output.exitCode == 0 else {
            throw RemoteActionError.sshFailed(exitCode: run.output.exitCode, stderr: run.output.stderr)
        }
        return run.output.stdout
    }
}
