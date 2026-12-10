import Darwin
import Foundation

public struct GPUCollectionResult: Sendable, Equatable {
    public let gpus: [GPUInfo]
    public let processes: [GPUProcessInfo]
    public let processQueryStatus: GPUProcessQueryStatus
    public let latencyMs: Int
    public let collectedAt: Date

    public init(
        gpus: [GPUInfo],
        processes: [GPUProcessInfo] = [],
        processQueryStatus: GPUProcessQueryStatus = .available,
        latencyMs: Int,
        collectedAt: Date = Date()
    ) {
        self.gpus = gpus
        self.processes = processes
        self.processQueryStatus = processQueryStatus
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
        let run = try await runProcess(
            executablePath: sshExecutablePath,
            arguments: args,
            timeoutSeconds: commandTimeoutSeconds,
            readerLease: readerLease
        )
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

    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private struct CommandRunResult: Sendable {
        let output: ProcessOutput
        let timedOut: Bool
    }

    private final class CapturedStream: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let maxBytes: Int

        init(maxBytes: Int) {
            self.maxBytes = maxBytes
        }

        func append(_ chunk: Data) {
            lock.lock()
            CollectedOutputBuffer.append(chunk, to: &data, maxBytes: maxBytes)
            lock.unlock()
        }

        func text() -> String {
            lock.lock()
            let snapshot = data
            lock.unlock()
            return String(decoding: snapshot, as: UTF8.self)
        }
    }

    /// Drains a pipe without parking a thread until EOF.
    /// `stop()` cancels the dispatch source so a grandchild holding the write end cannot
    /// keep a reader alive after timeout or cancellation.
    private final class PipeDrainer: @unchecked Sendable {
        private let handle: FileHandle
        private let capture: CapturedStream
        private let onEOF: @Sendable () -> Void
        private let readerLease: SSHReaderLease
        private let queue = DispatchQueue(label: "tensorbar.ssh-pipe")
        private let lock = NSLock()
        private var source: DispatchSourceRead?
        private var stopped = false
        private var didFinish = false
        private var handleClosed = false

        init(
            handle: FileHandle,
            capture: CapturedStream,
            readerLease: SSHReaderLease,
            onEOF: @escaping @Sendable () -> Void
        ) {
            self.handle = handle
            self.capture = capture
            self.readerLease = readerLease
            self.onEOF = onEOF
        }

        func start() {
            lock.lock()
            if stopped {
                lock.unlock()
                closeHandleOnce()
                return
            }
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            self.source = source
            lock.unlock()

            readerLease.begin()
            source.setEventHandler { [self] in
                self.drain()
            }
            source.setCancelHandler { [self] in
                self.finish()
            }
            source.resume()
        }

        func stop() {
            lock.lock()
            stopped = true
            let source = source
            lock.unlock()
            if let source {
                source.cancel()
            } else {
                closeHandleOnce()
            }
        }

        private func drain() {
            let fd = handle.fileDescriptor
            while true {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                let count = buffer.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.read(fd, base, raw.count)
                }
                if count > 0 {
                    capture.append(Data(buffer.prefix(count)))
                    continue
                }
                if count == 0 {
                    stop()
                    return
                }
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                stop()
                return
            }
        }

        private func finish() {
            lock.lock()
            if didFinish {
                lock.unlock()
                return
            }
            didFinish = true
            self.source = nil
            lock.unlock()
            closeHandleOnce()
            readerLease.end()
            onEOF()
        }

        private func closeHandleOnce() {
            lock.lock()
            if handleClosed {
                lock.unlock()
                return
            }
            handleClosed = true
            lock.unlock()
            try? handle.close()
        }
    }

    /// Owns the full lifecycle of a single subprocess invocation (launch, pipe draining,
    /// timeout, cancellation, and result delivery) under one lock and one shared cleanup path.
    private final class ProcessSession: @unchecked Sendable {
        private let process: Process
        private let writeEnds: [FileHandle]
        private let stdoutCapture: CapturedStream
        private let stderrCapture: CapturedStream
        private let timeoutSeconds: Int
        private let readerLease: SSHReaderLease
        private let stdoutReadHandle: FileHandle
        private let stderrReadHandle: FileHandle

        private let lock = NSLock()
        private var finished = false
        private var launched = false
        private var writeEndsClosed = false
        private var remainingSignals = 3 // stdout EOF + stderr EOF + process exit
        private var exitCode: Int32 = 0
        private var continuation: CheckedContinuation<CommandRunResult, Error>?
        private var pendingResult: Result<CommandRunResult, Error>?
        private var timeoutTask: Task<Void, Never>?
        private var drainers: [PipeDrainer] = []

        init(
            executablePath: String,
            arguments: [String],
            timeoutSeconds: Int,
            readerLease: SSHReaderLease
        ) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            self.process = process
            self.writeEnds = [
                stdoutPipe.fileHandleForWriting,
                stderrPipe.fileHandleForWriting
            ]
            self.stdoutReadHandle = stdoutPipe.fileHandleForReading
            self.stderrReadHandle = stderrPipe.fileHandleForReading
            self.stdoutCapture = CapturedStream(maxBytes: CollectedOutputBuffer.maxBytes)
            self.stderrCapture = CapturedStream(maxBytes: CollectedOutputBuffer.maxBytes)
            self.timeoutSeconds = timeoutSeconds
            self.readerLease = readerLease
        }

        func start(continuation: CheckedContinuation<CommandRunResult, Error>) {
            // 1. Register continuation or deliver an already-recorded terminal result (e.g. early cancel).
            lock.lock()
            if finished, let result = pendingResult {
                pendingResult = nil
                lock.unlock()
                continuation.resume(with: result)
                return
            }
            self.continuation = continuation
            lock.unlock()

            if Task.isCancelled {
                cancel()
                return
            }

            // 2. Wire pipe drainers and process termination handler before launch so a
            //    chatty child cannot fill a pipe before anyone reads it.
            //    Use weak self in callbacks so drainers/process cannot retain the session.
            let stdoutDrainer = PipeDrainer(
                handle: stdoutReadHandle,
                capture: stdoutCapture,
                readerLease: readerLease,
                onEOF: { [weak self] in self?.recordSignal() }
            )
            let stderrDrainer = PipeDrainer(
                handle: stderrReadHandle,
                capture: stderrCapture,
                readerLease: readerLease,
                onEOF: { [weak self] in self?.recordSignal() }
            )

            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            self.drainers = [stdoutDrainer, stderrDrainer]
            lock.unlock()

            process.terminationHandler = { [weak self] proc in
                self?.recordSignal(exitCode: proc.terminationStatus)
            }

            stdoutDrainer.start()
            stderrDrainer.start()

            // 3. Arm timeout deadline. If the session finished while setting up, cancel immediately.
            let deadlineSeconds = self.timeoutSeconds
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(deadlineSeconds))
                guard !Task.isCancelled else { return }
                self?.handleTimeout()
            }
            lock.lock()
            if finished {
                lock.unlock()
                timeout.cancel()
                return
            }
            self.timeoutTask = timeout
            lock.unlock()

            if Task.isCancelled {
                cancel()
                return
            }

            // 4. Serialize launch against cancellation/timeout so a losing launch never spawns ssh.
            let handlesToClose: [FileHandle]
            do {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                do {
                    try process.run()
                } catch {
                    lock.unlock()
                    finish(
                        with: .failure(SSHCollectorError.processLaunchFailed(error.localizedDescription)),
                        terminateProcess: false
                    )
                    return
                }
                launched = true
                if !writeEndsClosed {
                    writeEndsClosed = true
                    handlesToClose = writeEnds
                } else {
                    handlesToClose = []
                }
                lock.unlock()
            }

            // Drop the parent's write ends so the drainers observe EOF after the child exits.
            for handle in handlesToClose {
                try? handle.close()
            }
        }

        func cancel() {
            finish(with: .failure(CancellationError()), terminateProcess: true)
        }

        private func handleTimeout() {
            // Capture whatever has already been drained before stopping readers.
            let result = CommandRunResult(
                output: ProcessOutput(
                    exitCode: -1,
                    stdout: stdoutCapture.text(),
                    stderr: stderrCapture.text()
                ),
                timedOut: true
            )
            finish(with: .success(result), terminateProcess: true)
        }

        private func recordSignal(exitCode: Int32? = nil) {
            lock.lock()
            if let exitCode {
                self.exitCode = exitCode
            }
            remainingSignals -= 1
            let isComplete = (remainingSignals == 0 && !finished)
            let finalCode = self.exitCode
            lock.unlock()

            guard isComplete else { return }
            // Only once exit + both pipe EOFs are observed is the command truly finished.
            let result = CommandRunResult(
                output: ProcessOutput(
                    exitCode: finalCode,
                    stdout: stdoutCapture.text(),
                    stderr: stderrCapture.text()
                ),
                timedOut: false
            )
            finish(with: .success(result), terminateProcess: false)
        }

        /// Single shared cleanup and result-delivery path for normal exit, timeout,
        /// cancellation, and launch failure. Only the first caller wins.
        private func finish(with result: Result<CommandRunResult, Error>, terminateProcess: Bool) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true

            let cont = self.continuation
            self.continuation = nil
            if cont == nil {
                self.pendingResult = result
            }

            let timeout = self.timeoutTask
            self.timeoutTask = nil

            let activeDrainers = self.drainers
            self.drainers = []
            let shouldTerminate = terminateProcess && self.launched

            var handlesToClose: [FileHandle] = []
            if !writeEndsClosed {
                writeEndsClosed = true
                handlesToClose.append(contentsOf: writeEnds)
            }
            // If drainers were never installed (e.g. cancelled before start), close the
            // read ends directly here; otherwise each drainer closes its read end when
            // its dispatch source cancels.
            if activeDrainers.isEmpty {
                handlesToClose.append(stdoutReadHandle)
                handlesToClose.append(stderrReadHandle)
            }
            lock.unlock()

            timeout?.cancel()
            // Deliver the terminal result before stopping readers so any resulting EOF
            // callback observes `finished == true` and cannot overwrite it.
            cont?.resume(with: result)
            for drainer in activeDrainers {
                drainer.stop()
            }
            if shouldTerminate, process.isRunning {
                process.terminate()
            }
            for handle in handlesToClose {
                try? handle.close()
            }
        }
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Int,
        readerLease: SSHReaderLease
    ) async throws -> CommandRunResult {
        let session = ProcessSession(
            executablePath: executablePath,
            arguments: arguments,
            timeoutSeconds: timeoutSeconds,
            readerLease: readerLease
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(continuation: continuation)
            }
        } onCancel: {
            session.cancel()
        }
    }
}

/// Counts in-flight pipe readers for one collection so tests can see that they exit.
final class SSHReaderLease: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0

    func begin() {
        lock.lock()
        active += 1
        lock.unlock()
    }

    func end() {
        lock.lock()
        if active > 0 { active -= 1 }
        lock.unlock()
    }

    var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active == 0
    }
}

enum CollectedOutputBuffer {
    static let maxBytes = 1_048_576

    static func append(_ chunk: Data, to buffer: inout Data, maxBytes: Int = CollectedOutputBuffer.maxBytes) {
        guard !chunk.isEmpty, buffer.count < maxBytes else { return }
        let remaining = maxBytes - buffer.count
        buffer.append(chunk.prefix(remaining))
    }
}
