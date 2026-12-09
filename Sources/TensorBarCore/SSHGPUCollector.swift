import Foundation

public struct GPUCollectionResult: Sendable, Equatable {
    public let gpus: [GPUInfo]
    public let latencyMs: Int
    public let collectedAt: Date

    public init(gpus: [GPUInfo], latencyMs: Int, collectedAt: Date = Date()) {
        self.gpus = gpus
        self.latencyMs = latencyMs
        self.collectedAt = collectedAt
    }
}

public protocol GPUCollector: Sendable {
    func collect(from server: ServerConfig) async throws -> GPUCollectionResult
}

public enum SSHCollectorError: Error, LocalizedError, Sendable {
    case invalidHost
    case timedOut(seconds: Int)
    case processLaunchFailed(String)
    case sshFailed(exitCode: Int32, stderr: String)
    case parseFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "SSH 主机配置无效"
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
        let host = server.sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw SSHCollectorError.invalidHost
        }

        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(connectTimeoutSeconds)",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=1",
            "-o", "LogLevel=ERROR"
        ]

        if let port = server.port, port > 0 {
            args.append(contentsOf: ["-p", String(port)])
        }

        args.append(host)
        args.append(NvidiaSMIParser.queryCommand)

        let start = ContinuousClock.now
        let output = try await runProcess(
            executablePath: sshExecutablePath,
            arguments: args,
            timeoutSeconds: commandTimeoutSeconds
        )
        let elapsed = start.duration(to: ContinuousClock.now)
        let latencyMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)

        guard output.exitCode == 0 else {
            throw SSHCollectorError.sshFailed(exitCode: output.exitCode, stderr: output.stderr)
        }

        do {
            let gpus = try NvidiaSMIParser.parse(output.stdout)
            return GPUCollectionResult(gpus: gpus, latencyMs: max(latencyMs, 1), collectedAt: Date())
        } catch {
            throw SSHCollectorError.parseFailed(error)
        }
    }

    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private final class ProcessState: @unchecked Sendable {
        private let lock = NSLock()
        private var didResume = false
        var continuation: CheckedContinuation<ProcessOutput, Error>?

        func resumeOnce(with result: Result<ProcessOutput, Error>) {
            lock.lock()
            guard !didResume, let cont = continuation else {
                lock.unlock()
                return
            }
            didResume = true
            continuation = nil
            lock.unlock()

            switch result {
            case .success(let value):
                cont.resume(returning: value)
            case .failure(let error):
                cont.resume(throwing: error)
            }
        }
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Int
    ) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let state = ProcessState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.continuation = continuation

                let timeoutTask = Task {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    if process.isRunning {
                        process.terminate()
                    }
                    state.resumeOnce(with: .failure(SSHCollectorError.timedOut(seconds: timeoutSeconds)))
                }

                process.terminationHandler = { proc in
                    timeoutTask.cancel()
                    let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
                    let stderr = String(data: stderrData, encoding: .utf8) ?? ""
                    state.resumeOnce(with: .success(ProcessOutput(
                        exitCode: proc.terminationStatus,
                        stdout: stdout,
                        stderr: stderr
                    )))
                }

                do {
                    try process.run()
                } catch {
                    timeoutTask.cancel()
                    state.resumeOnce(with: .failure(SSHCollectorError.processLaunchFailed(error.localizedDescription)))
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
            state.resumeOnce(with: .failure(CancellationError()))
        }
    }
}
