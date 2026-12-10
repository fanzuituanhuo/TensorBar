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

    private final class ProcessState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var pendingResult: Result<CommandRunResult, Error>?
        private var continuation: CheckedContinuation<CommandRunResult, Error>?

        /// Registers the continuation. If a result (for example cancellation) was
        /// recorded before registration, it is delivered immediately.
        func setContinuation(_ continuation: CheckedContinuation<CommandRunResult, Error>) {
            lock.lock()
            if finished, let result = pendingResult {
                pendingResult = nil
                lock.unlock()
                continuation.resume(with: result)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func resumeOnce(with result: Result<CommandRunResult, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            if let continuation {
                self.continuation = nil
                lock.unlock()
                continuation.resume(with: result)
            } else {
                pendingResult = result
                lock.unlock()
            }
        }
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

    /// Waits until stdout EOF, stderr EOF, and process termination have all been observed.
    private final class CompletionGate: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        private var exitCode: Int32 = 0
        private let onComplete: @Sendable (Int32) -> Void

        init(signals: Int, onComplete: @escaping @Sendable (Int32) -> Void) {
            self.remaining = signals
            self.onComplete = onComplete
        }

        func signal(exitCode: Int32? = nil) {
            lock.lock()
            if let exitCode {
                self.exitCode = exitCode
            }
            remaining -= 1
            let shouldFinish = remaining == 0
            let code = self.exitCode
            lock.unlock()
            if shouldFinish {
                onComplete(code)
            }
        }
    }

    /// Lets the cancellation handler stop readers that are created later in `runProcess`.
    private final class ReaderStopBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stop: (@Sendable () -> Void)?
        private var fired = false

        func set(_ stop: @escaping @Sendable () -> Void) {
            lock.lock()
            self.stop = stop
            let shouldStop = fired
            lock.unlock()
            if shouldStop { stop() }
        }

        func call() {
            lock.lock()
            fired = true
            let stop = stop
            lock.unlock()
            stop?()
        }
    }

    /// Holds the timeout task so it can be cancelled from the completion gate
    /// (or from the cancellation handler) regardless of declaration order.
    private final class TimeoutTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private var fired = false

        func set(_ task: Task<Void, Never>) {
            lock.lock()
            self.task = task
            let shouldCancel = fired
            lock.unlock()
            if shouldCancel { task.cancel() }
        }

        func cancel() {
            lock.lock()
            fired = true
            let task = task
            lock.unlock()
            task?.cancel()
        }
    }

    /// Serializes cancellation/timeout against process startup. A launch that loses
    /// the race is never performed, so cancellation before startup cannot spawn ssh.
    private final class LaunchGate: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var launched = false

        /// Marks the process as aborted. Returns whether the process had already launched,
        /// in which case the caller is responsible for terminating it.
        func stop() -> Bool {
            lock.lock()
            stopped = true
            let launched = launched
            lock.unlock()
            return launched
        }

        /// Runs `body` unless stopped. Returns false when the launch was skipped.
        func launch(_ body: () throws -> Void) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return false }
            try body()
            launched = true
            return true
        }
    }

    /// Closes the parent's write ends exactly once, even when cleanup paths race.
    private final class PipeWriteEnds: @unchecked Sendable {
        private let lock = NSLock()
        private let handles: [FileHandle]
        private var closed = false

        init(_ handles: [FileHandle]) {
            self.handles = handles
        }

        func close() {
            lock.lock()
            guard !closed else {
                lock.unlock()
                return
            }
            closed = true
            let handles = handles
            lock.unlock()
            for handle in handles {
                try? handle.close()
            }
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
        private var didFinish = false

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
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            lock.lock()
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
            let source = source
            lock.unlock()
            source?.cancel()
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
            lock.unlock()
            readerLease.end()
            onEOF()
        }
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Int,
        readerLease: SSHReaderLease
    ) async throws -> CommandRunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let state = ProcessState()
        let timeoutBox = TimeoutTaskBox()
        let launchGate = LaunchGate()
        let readerStop = ReaderStopBox()
        let writeEnds = PipeWriteEnds([
            stdoutPipe.fileHandleForWriting,
            stderrPipe.fileHandleForWriting
        ])
        let stdoutCapture = CapturedStream(maxBytes: CollectedOutputBuffer.maxBytes)
        let stderrCapture = CapturedStream(maxBytes: CollectedOutputBuffer.maxBytes)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.setContinuation(continuation)

                let gate = CompletionGate(signals: 3) { exitCode in
                    // Only once exit + both pipe EOFs are observed is the command truly
                    // finished. Until then the timeout must stay armed so a grandchild
                    // holding the pipe write ends cannot hang the collection forever.
                    timeoutBox.cancel()
                    state.resumeOnce(with: .success(CommandRunResult(
                        output: ProcessOutput(
                            exitCode: exitCode,
                            stdout: stdoutCapture.text(),
                            stderr: stderrCapture.text()
                        ),
                        timedOut: false
                    )))
                }

                let stdoutDrainer = PipeDrainer(
                    handle: stdoutPipe.fileHandleForReading,
                    capture: stdoutCapture,
                    readerLease: readerLease,
                    onEOF: { gate.signal() }
                )
                let stderrDrainer = PipeDrainer(
                    handle: stderrPipe.fileHandleForReading,
                    capture: stderrCapture,
                    readerLease: readerLease,
                    onEOF: { gate.signal() }
                )
                let stopReaders: @Sendable () -> Void = {
                    stdoutDrainer.stop()
                    stderrDrainer.stop()
                }

                let timeoutTask = Task {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    // Record the timed-out output before stopping readers so a later EOF
                    // cannot replace it with a completed run. Stopping the launch gate
                    // also prevents a still-pending startup.
                    launchGate.stop()
                    // Capture whatever has already been drained. GPU telemetry is printed
                    // first, so a hung supplemental query can still yield a usable snapshot.
                    state.resumeOnce(with: .success(CommandRunResult(
                        output: ProcessOutput(
                            exitCode: -1,
                            stdout: stdoutCapture.text(),
                            stderr: stderrCapture.text()
                        ),
                        timedOut: true
                    )))
                    stopReaders()
                    if process.isRunning {
                        process.terminate()
                    }
                }
                timeoutBox.set(timeoutTask)

                process.terminationHandler = { proc in
                    gate.signal(exitCode: proc.terminationStatus)
                }

                // Start before launch so a chatty child cannot fill a pipe before anyone reads it.
                stdoutDrainer.start()
                stderrDrainer.start()
                readerStop.set(stopReaders)

                // Cancellation may have been observed before this closure reached the
                // launch point (including before the continuation was registered).
                if Task.isCancelled {
                    launchGate.stop()
                    state.resumeOnce(with: .failure(CancellationError()))
                    timeoutBox.cancel()
                    stopReaders()
                    writeEnds.close()
                    return
                }

                do {
                    let launched = try launchGate.launch {
                        try process.run()
                        // Drop the parent's write ends so the drainers observe EOF after the child exits.
                        writeEnds.close()
                    }
                    if !launched {
                        // Cancellation or timeout won the race and already recorded the
                        // terminal result; only local resources need winding down.
                        timeoutBox.cancel()
                        stopReaders()
                        writeEnds.close()
                    }
                } catch {
                    timeoutBox.cancel()
                    state.resumeOnce(with: .failure(SSHCollectorError.processLaunchFailed(error.localizedDescription)))
                    stopReaders()
                    writeEnds.close()
                }
            }
        } onCancel: {
            let launched = launchGate.stop()
            timeoutBox.cancel()
            state.resumeOnce(with: .failure(CancellationError()))
            readerStop.call()
            if launched, process.isRunning {
                process.terminate()
            }
            writeEnds.close()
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
