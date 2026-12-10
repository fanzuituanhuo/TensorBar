import Darwin
import Foundation

public struct GPUCollectionResult: Sendable, Equatable {
    public let gpus: [GPUInfo]
    public let processes: [GPUProcessInfo]
    public let processQueryStatus: GPUProcessQueryStatus
    public let livePIDs: Set<Int>?
    public let latencyMs: Int
    public let collectedAt: Date

    public init(
        gpus: [GPUInfo],
        processes: [GPUProcessInfo] = [],
        processQueryStatus: GPUProcessQueryStatus = .available,
        livePIDs: Set<Int>? = nil,
        latencyMs: Int,
        collectedAt: Date = Date()
    ) {
        self.gpus = gpus
        self.processes = processes
        self.processQueryStatus = processQueryStatus
        self.livePIDs = livePIDs
        self.latencyMs = latencyMs
        self.collectedAt = collectedAt
    }
}

public protocol GPUCollector: Sendable {
    func collect(from server: ServerConfig) async throws -> GPUCollectionResult
}

public enum SSHCollectorError: Error, LocalizedError, Sendable {
        case invalidHost
        case invalidPort
        case timedOut(seconds: Int)
    case processLaunchFailed(String)
    case sshFailed(exitCode: Int32, stderr: String)
    case parseFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "SSH 主机配置无效"
        case .invalidPort:
            return "SSH 端口配置无效"
        case .timedOut(let seconds):
            return "SSH 连接超时（\(seconds)s）"
        case .processLaunchFailed(let reason):
            return "无法启动 ssh：\(reason)"
        case .sshFailed(let exitCode, let stderr):
            let cleaned = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.lowercased().contains("permission denied") {
                return "SSH 认证失败（请先配置免密登录）"
            }
            if cleaned.lowercased().contains("could not resolve hostname") {
                return "无法解析主机名"
            }
            if cleaned.lowercased().contains("connection refused") {
                return "连接被拒绝"
            }
            if cleaned.lowercased().contains("operation timed out") || cleaned.lowercased().contains("connection timed out") {
                return "SSH 连接超时"
            }
            if cleaned.lowercased().contains("nvidia-smi: command not found") || cleaned.lowercased().contains("nvidia-smi: not found") {
                return "远程主机未找到 nvidia-smi"
            }
            if !cleaned.isEmpty {
                let firstLine = cleaned.components(separatedBy: .newlines).first ?? cleaned
                return firstLine
            }
            return "SSH 退出码 \(exitCode)"
        case .parseFailed(let error):
            return error.localizedDescription
        }
    }
}

public struct SSHGPUCollector: GPUCollector {
    public let sshExecutablePath: String
    public let connectTimeoutSeconds: Int
    public let commandTimeoutSeconds: Int

    public init(
        sshExecutablePath: String = "/usr/bin/ssh",
        connectTimeoutSeconds: Int = 5,
        commandTimeoutSeconds: Int = 10
    ) {
        self.sshExecutablePath = sshExecutablePath
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.commandTimeoutSeconds = commandTimeoutSeconds
    }

    public func collect(from server: ServerConfig) async throws -> GPUCollectionResult {
        try await collect(from: server, readerLease: SSHReaderLease())
    }

    func collect(from server: ServerConfig, readerLease: SSHReaderLease) async throws -> GPUCollectionResult {
        let args = try sshArguments(for: server)

        let start = ContinuousClock.now
        let run: SubprocessRunResult
        do {
            run = try await SubprocessRunner.run(
                executablePath: sshExecutablePath,
                arguments: args,
                timeout: .seconds(commandTimeoutSeconds),
                readerLease: readerLease
            )
        } catch let error as SubprocessLaunchError {
            throw SSHCollectorError.processLaunchFailed(error.reason)
        }
        let elapsed = start.duration(to: ContinuousClock.now)
        let latencyMs = max(
            Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000),
            1
        )

        let snapshot: NvidiaSMISnapshot
        if run.timedOut {
            // Only salvage GPU rows on timeout when the remote script emitted the
            // completion marker after `nvidia-smi --query-gpu` exited 0. A partial
            // GPU list (for example hanging after GPU 0) must still fail as timedOut.
            guard NvidiaSMIParser.hasCompleteGPUSection(run.output.stdout) else {
                throw SSHCollectorError.timedOut(seconds: commandTimeoutSeconds)
            }
            do {
                snapshot = try NvidiaSMIParser.parseSnapshot(run.output.stdout)
            } catch {
                throw SSHCollectorError.timedOut(seconds: commandTimeoutSeconds)
            }
        } else {
            guard run.output.exitCode == 0 else {
                throw SSHCollectorError.sshFailed(exitCode: run.output.exitCode, stderr: run.output.stderr)
            }
            do {
                snapshot = try NvidiaSMIParser.parseSnapshot(run.output.stdout)
            } catch {
                throw SSHCollectorError.parseFailed(error)
            }
        }

        return GPUCollectionResult(
            gpus: snapshot.gpus,
            processes: snapshot.processes,
            processQueryStatus: snapshot.processQueryStatus,
            livePIDs: snapshot.livePIDs,
            latencyMs: latencyMs,
            collectedAt: Date()
        )
    }

    func sshArguments(for server: ServerConfig) throws -> [String] {
        let destination: SSHDestination
        switch SSHDestination.parse(host: server.sshHost, port: server.port) {
        case .success(let value):
            destination = value
        case .failure(.invalidPort):
            throw SSHCollectorError.invalidPort
        case .failure:
            throw SSHCollectorError.invalidHost
        }

        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(connectTimeoutSeconds)",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=1",
            "-o", "LogLevel=ERROR"
        ]
        args.append(contentsOf: destination.optionTerminatedArguments)
        args.append(NvidiaSMIParser.queryCommand)
        return args
    }
}
