import Darwin
import Foundation
import Testing
@testable import TensorBarCore

@Suite("RemoteJob & SSHRemoteExecutor")
struct RemoteJobTests {
    @Test("POSIX path expression expands leading tilde while preserving quoting")
    func posixPathExpansion() {
        #expect(SSHRemoteExecutor.posixPathExpression("~") == "\"$HOME\"")
        #expect(SSHRemoteExecutor.posixPathExpression("~/tensorbar-logs/my exp.log") == "\"$HOME\"/'tensorbar-logs/my exp.log'")
        #expect(SSHRemoteExecutor.posixPathExpression("/var/tmp/it's.log") == "'/var/tmp/it'\\''s.log'")
    }

    @Test("Query re-reads the exit record written between the initial read and the group probe")
    func reReadsExitRecordAfterGroupProbe() throws {
        let root = try jobTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let jobID = UUID()
        let jobKey = jobID.uuidString.lowercased()
        let jobsDir = root.appendingPathComponent(".tensorbar/jobs")
        try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        try """
            \(SSHRemoteExecutor.pidMarker)4242
            \(SSHRemoteExecutor.pgidMarker)4242
            \(SSHRemoteExecutor.groupTokenMarker)group-token
            \(SSHRemoteExecutor.logMarker)/tmp/recheck.log
            """.write(to: jobsDir.appendingPathComponent("\(jobKey).meta"), atomically: true, encoding: .utf8)

        // A normal training run finishing between the query's first `.exit` read and
        // its group probe must still surface the recorded exit code.
        let shim = root.appendingPathComponent("ps")
        try """
            #!/bin/sh
            printf '\(SSHRemoteExecutor.exitCodeMarker)17\\n\(SSHRemoteExecutor.finishedAtMarker)1765000000\\n\(SSHRemoteExecutor.stageMarker)command\\n' > "$HOME/.tensorbar/jobs/\(jobKey).exit"
            printf '1 1 S\\n'
            """.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)

        let query = runLocalSh(
            "PATH=\"$HOME:$PATH\"; export PATH; " + SSHRemoteExecutor.buildQueryJobCommand(jobID: jobID),
            home: root.path
        )
        #expect(FileManager.default.fileExists(atPath: jobsDir.appendingPathComponent("\(jobKey).exit").path))

        let parsed = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: query.stdout))
        #expect(parsed.groupIsRunning == false)
        #expect(parsed.exitCode == 17)
        #expect(parsed.failureStage == "command")
        #expect(parsed.finishedAt == Date(timeIntervalSince1970: 1_765_000_000))
    }

    @Test("Exit record read failure is retryable before and after the group probe", arguments: [true, false])
    func retriesExitRecordRead(alreadyWritten: Bool) throws {
        let root = try jobTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let jobID = UUID()
        let jobKey = jobID.uuidString.lowercased()
        let jobsDir = root.appendingPathComponent(".tensorbar/jobs")
        try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        try """
            \(SSHRemoteExecutor.pidMarker)4242
            \(SSHRemoteExecutor.pgidMarker)4242
            \(SSHRemoteExecutor.groupTokenMarker)group-token
            """.write(to: jobsDir.appendingPathComponent("\(jobKey).meta"), atomically: true, encoding: .utf8)
        let exitRecord = "\(SSHRemoteExecutor.exitCodeMarker)23\n"
        try exitRecord.write(to: root.appendingPathComponent("exit-record"), atomically: true, encoding: .utf8)
        if alreadyWritten {
            try exitRecord.write(to: jobsDir.appendingPathComponent("\(jobKey).exit"), atomically: true, encoding: .utf8)
        }

        let shims = [
            "cat": """
                #!/bin/sh
                case "$1" in
                    *.exit)
                        if [ ! -f "$HOME/failed-once" ]; then
                            : > "$HOME/failed-once"
                            printf 'injected exit read error\\n' >&2
                            exit 1
                        fi ;;
                esac
                exec /bin/cat "$@"
                """,
            "ps": """
                #!/bin/sh
                /bin/cp "$HOME/exit-record" "$HOME/.tensorbar/jobs/\(jobKey).exit"
                printf '1 1 S\\n'
                """
        ]
        for (name, script) in shims {
            let shim = root.appendingPathComponent(name)
            try script.write(to: shim, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        }

        let command = "PATH=\"$HOME:$PATH\"; export PATH; " + SSHRemoteExecutor.buildQueryJobCommand(jobID: jobID)
        let first = runLocalSh(command, home: root.path)
        #expect(first.exitCode != 0)
        #expect(first.stderr.contains("injected exit read error"))
        #expect(!first.stdout.contains(SSHRemoteExecutor.groupRunningMarker))

        let retry = runLocalSh(command, home: root.path)
        #expect(retry.exitCode == 0)
        let recovered = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: retry.stdout))
        #expect(recovered.exitCode == 23)
        #expect(recovered.groupIsRunning == false)
    }

    @Test("Builds identity-checked kill commands for procStartTicks and lstart fallbacks")
    func buildsIdentityCheckedKillCommands() {
        let withTicks = RemoteProcessIdentity(
            pid: 4242,
            processGroupID: 4242,
            bootID: "boot-uuid-123",
            procStartTicks: "987654",
            startTimeToken: "Fri Dec 11 14:40:12 2026"
        )
        let term = SSHRemoteExecutor.buildKillCommand(identity: withTicks, signal: .term)
        #expect(term.hasPrefix("/bin/sh -c '"))
        #expect(term.contains("boot-uuid-123"))
        #expect(term.contains("/proc/4242/stat"))
        #expect(term.contains("987654"))
        #expect(term.contains("__TENSORBAR_IDENTITY_MISMATCH__"))
        #expect(term.contains("kill -TERM -4242"))

        let withLstartOnly = RemoteProcessIdentity(
            pid: 9999,
            bootID: "btime:1700000000",
            procStartTicks: nil,
            startTimeToken: "Fri Dec 11 14:40:12 2026"
        )
        let kill = SSHRemoteExecutor.buildKillCommand(identity: withLstartOnly, signal: .kill)
        #expect(kill.contains("btime:1700000000"))
        #expect(kill.contains("ps -o lstart= -p 9999"))
        #expect(kill.contains("Fri Dec 11 14:40:12 2026"))
        #expect(kill.contains("kill -KILL 9999"))

        let tail = SSHRemoteExecutor.buildLogTailCommand(path: "~/logs/run 1.log", lines: 120)
        #expect(tail.hasPrefix("/bin/sh -c '"))
        #expect(tail.contains("tail -n 120 -- "))
        #expect(tail.contains("logs/run 1.log"))
    }

    @Test("Refuses to send kill signal when process identity lacks verifiable start time")
    func refusesUnverifiableKill() async {
        let executor = SSHRemoteExecutor(sshExecutablePath: "/nonexistent/ssh")
        let server = ServerConfig(name: "node1", sshHost: "node1")
        let unverifiable = RemoteProcessIdentity(pid: 1234, bootID: "boot-1", procStartTicks: nil, startTimeToken: nil)

        do {
            try await executor.killProcess(identity: unverifiable, signal: .term, on: server)
            Issue.record("Expected unverifiableProcessIdentity error")
        } catch let error as RemoteActionError {
            #expect(error == .unverifiableProcessIdentity)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Parses launched PID, boot ID, kernel ticks, and lstart even with banner noise")
    func parsesLaunchMetadata() {
        let stdout = """
        Welcome to GPU node
        __TENSORBAR_PID__=18422
        __TENSORBAR_BOOT__=a1b2c3d4-e5f6-7890-abcd-ef0123456789
        __TENSORBAR_TICKS__=4512389
        __TENSORBAR_LSTART__=Fri Dec 11 14:40:12 2026
        """
        let parsed = SSHRemoteExecutor.parseLaunchMetadata(from: stdout)
        #expect(parsed?.pid == 18422)
        #expect(parsed?.bootID == "a1b2c3d4-e5f6-7890-abcd-ef0123456789")
        #expect(parsed?.procStartTicks == "4512389")
        #expect(parsed?.startTimeToken == "Fri Dec 11 14:40:12 2026")

        #expect(SSHRemoteExecutor.parseLaunchMetadata(from: "__TENSORBAR_PID__=0") == nil)
        #expect(SSHRemoteExecutor.parseLaunchMetadata(from: "no marker here") == nil)
    }

    @Test("NvidiaSMIParser parses BOOT ID and lstart timestamps alongside commands")
    func parsesBootIDAndLStart() throws {
        let output = """
        0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 90, 20000, 24564, 70, 350.0, 450.0
        \(NvidiaSMIParser.gpusDoneSectionMarker)
        \(NvidiaSMIParser.appsSectionMarker)
        GPU-11111111-2222-3333-4444-555555555550, 5001, python3, 19800
        \(NvidiaSMIParser.appsStatusSectionMarker)
        0
        \(NvidiaSMIParser.usersSectionMarker)
        ME alice
        BOOT boot-uuid-abc
        5001 alice 320 Fri Dec 11 14:40:12 2026 python3 train.py --lr 1e-4
        5002 bob 12 Fri Dec 11 14:45:00 2026 sleep 60
        \(NvidiaSMIParser.usersDoneSectionMarker)
        """

        let snapshot = try NvidiaSMIParser.parseSnapshot(output)
        #expect(snapshot.hostBootID == "boot-uuid-abc")
        #expect(snapshot.liveProcessStartTimes?[5001] == "Fri Dec 11 14:40:12 2026")
        #expect(snapshot.liveProcessStartTimes?[5002] == "Fri Dec 11 14:45:00 2026")
        #expect(snapshot.processes.count == 1)
        #expect(snapshot.processes[0].startTimeToken == "Fri Dec 11 14:40:12 2026")
        #expect(snapshot.processes[0].command == "python3 train.py --lr 1e-4")
        #expect(snapshot.processes[0].isOwnedByLoginUser == true)
    }

    @Test("RemoteJobRecord detects PID reuse, host reboot, and refuses to guess on unverifiable records")
    func jobLivenessDetectsReuseAndReboot() {
        let server = ServerConfig(name: "node1", sshHost: "node1")
        let job = RemoteJobRecord(
            serverID: server.id,
            pid: 5001,
            bootID: "boot-1",
            procStartTicks: "12345",
            startTimeToken: "Fri Dec 11 14:40:12 2026",
            name: "train",
            command: "python train.py",
            logPath: "~/tensorbar-logs/train.log"
        )

        // Exact match -> Running
        let matchingSample = ServerSample(
            gpus: [],
            processes: [],
            livePIDs: [5001],
            hostBootID: "boot-1",
            liveProcessStartTimes: [5001: "Fri Dec 11 14:40:12 2026"],
            latencyMs: 10
        )
        let runningSnapshot = ServerSnapshot(config: server, state: .connected, lastSample: matchingSample)
        #expect(job.isRunning(in: runningSnapshot) == true)

        // Same PID, same boot, DIFFERENT start time (PID reused by another process) -> Exited
        let reusedPIDSample = ServerSample(
            gpus: [],
            processes: [],
            livePIDs: [5001],
            hostBootID: "boot-1",
            liveProcessStartTimes: [5001: "Fri Dec 11 15:01:00 2026"],
            latencyMs: 10
        )
        let reusedSnapshot = ServerSnapshot(config: server, state: .connected, lastSample: reusedPIDSample)
        #expect(job.isRunning(in: reusedSnapshot) == false)

        // Different boot ID (host rebooted) -> Exited even if PID exists
        let rebootedSample = ServerSample(
            gpus: [],
            processes: [],
            livePIDs: [5001],
            hostBootID: "boot-2",
            liveProcessStartTimes: [5001: "Fri Dec 11 14:40:12 2026"],
            latencyMs: 10
        )
        let rebootedSnapshot = ServerSnapshot(config: server, state: .connected, lastSample: rebootedSample)
        #expect(job.isRunning(in: rebootedSnapshot) == false)

        // Legacy job record without saved startTimeToken -> Unknown (nil), never falsely Running
        let legacyJob = RemoteJobRecord(
            serverID: server.id,
            pid: 5001,
            name: "old-job",
            command: "python old.py",
            logPath: "~/tensorbar-logs/old.log"
        )
        #expect(legacyJob.hasVerifiableIdentity == false)
        #expect(legacyJob.isRunning(in: runningSnapshot) == nil)

        // Process matching rejects reused PID and rebooted host
        let sameProcess = GPUProcessInfo(pid: 5001, processName: "python", startTimeToken: "Fri Dec 11 14:40:12 2026")
        let reusedProcess = GPUProcessInfo(pid: 5001, processName: "python", startTimeToken: "Fri Dec 11 15:01:00 2026")
        #expect(job.matches(process: sameProcess, hostBootID: "boot-1") == true)
        #expect(job.matches(process: reusedProcess, hostBootID: "boot-1") == false)
        #expect(job.matches(process: sameProcess, hostBootID: "boot-2") == false)

        // Stale snapshot -> Unknown (nil)
        let staleSnapshot = ServerSnapshot(config: server, state: .error(message: "offline", failedAt: Date()), lastSample: matchingSample)
        #expect(job.isRunning(in: staleSnapshot) == nil)
    }

    @Test("GPUStore recovers a historical job, persists identity, kills with identity, fetches logs, and cleans up on removal")
    @MainActor
    func storeRemoteJobLifecycle() async throws {
        let suiteName = "tensorbar.tests.remotejobs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let collector = StubCollector()
        let executor = StubRemoteExecutor(
            launchResult: RemoteJobLaunchResult(
                pid: 7788,
                logPath: "~/tensorbar-logs/eval.log",
                bootID: "boot-xyz",
                procStartTicks: "654321",
                startTimeToken: "Fri Dec 11 14:40:12 2026"
            ),
            logOutput: "epoch 1 loss=0.42\n"
        )

        let store = GPUStore(
            collector: collector,
            remoteExecutor: executor,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )

        let outcome = try await store.addServer(name: "lab", sshHost: "lab-gpu")
        guard case .added(let server) = outcome else {
            Issue.record("Expected server to be added")
            return
        }

        let pending = RemoteJobRecord(
            serverID: server.id, launchState: .unconfirmed,
            name: "eval-run",
            gpuIdentifiers: ["GPU-0"],
            gpuIndexes: [0],
            workingDirectory: "~/exp",
            setupCommand: "conda activate pt",
            command: "python eval.py",
            logPath: "~/tensorbar-logs/eval.log"
        )
        store.seedDemoJobs([pending])
        let recovered = try await store.reconcileJob(id: pending.id)
        let record = try #require(recovered)
        #expect(record.pid == 7788)
        #expect(record.bootID == "boot-xyz")
        #expect(record.procStartTicks == "654321")
        #expect(record.startTimeToken == "Fri Dec 11 14:40:12 2026")
        #expect(store.jobs(for: server.id).count == 1)

        let matchingProc = GPUProcessInfo(pid: 7788, processName: "python", startTimeToken: "Fri Dec 11 14:40:12 2026")
        let reusedProc = GPUProcessInfo(pid: 7788, processName: "python", startTimeToken: "Fri Dec 11 16:00:00 2026")
        #expect(store.jobRecord(for: server.id, matching: matchingProc, hostBootID: "boot-xyz")?.id == record.id)
        #expect(store.jobRecord(for: server.id, matching: reusedProc, hostBootID: "boot-xyz") == nil)

        let log = try await store.fetchJobLog(path: record.logPath, lines: 80, on: server.id)
        #expect(log == "epoch 1 loss=0.42\n")

        let identity = try #require(record.processIdentity)
        try await store.killProcess(identity: identity, signal: .term, on: server.id)
        let killed = await executor.lastKill()
        #expect(killed?.identity == identity)
        #expect(killed?.signal == .term)

        // Reload from UserDefaults to verify identity persistence
        let reloaded = GPUStore(
            collector: collector,
            remoteExecutor: executor,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        let persisted = reloaded.jobs(for: server.id).first
        #expect(persisted?.pid == 7788)
        #expect(persisted?.launchState == .confirmed)
        #expect(persisted?.bootID == "boot-xyz")
        #expect(persisted?.procStartTicks == "654321")
        #expect(persisted?.startTimeToken == "Fri Dec 11 14:40:12 2026")

        reloaded.removeServer(id: server.id)
        #expect(reloaded.jobs(for: server.id).isEmpty)
    }

    @Test("Load migration re-opens jobs cached as exited without an exit code exactly once")
    @MainActor
    func loadMigrationRechecksStaleJobOutcomes() throws {
        let suiteName = "tensorbar.tests.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let server = ServerConfig(name: "lab", sshHost: "lab-gpu")
        let stale = RemoteJobRecord(
            serverID: server.id,
            pid: 4321,
            processGroupID: 4321,
            launchState: .confirmed,
            bootID: "boot-old",
            procStartTicks: "55555",
            startTimeToken: "Fri Dec 11 14:40:12 2026",
            exitCode: nil,
            groupToken: "token-1",
            groupIsRunning: false,
            finishedAt: nil,
            outcomeChecked: true,
            name: "finished-ok",
            command: "python train.py",
            logPath: "~/trains/ok.log"
        )
        let killed = RemoteJobRecord(
            serverID: server.id,
            pid: 4322,
            processGroupID: 4322,
            launchState: .confirmed,
            bootID: "boot-old",
            exitCode: 137,
            groupToken: "token-2",
            groupIsRunning: false,
            outcomeChecked: true,
            name: "killed",
            command: "python eval.py",
            logPath: "~/trains/killed.log"
        )
        defaults.set(try JSONEncoder().encode([stale, killed]), forKey: "tensorbar.remoteJobs.v1")
        defaults.set(true, forKey: "tensorbar.remoteJobs.exitRecheckMigration.v1")
        defaults.set(true, forKey: "tensorbar.remoteJobs.exitRecheckMigration.v2")

        let store = GPUStore(
            collector: StubCollector(),
            remoteExecutor: StubRemoteExecutor(
                launchResult: RemoteJobLaunchResult(pid: 1, logPath: "/tmp/x.log"),
                logOutput: ""
            ),
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )

        // Records that already carry an exit code keep their verdict untouched.
        let loaded = store.jobs(for: server.id)
        #expect(loaded.first(where: { $0.name == "killed" })?.groupIsRunning == false)
        #expect(loaded.first(where: { $0.name == "killed" })?.exitCode == 137)
        #expect(loaded.first(where: { $0.name == "finished-ok" })?.groupIsRunning == false)

        // Without the one-time flag the stale "gone, no exit code" verdict is cleared
        // so the next refresh re-reads the remote exit record.
        defaults.removeObject(forKey: "tensorbar.remoteJobs.exitRecheckMigration.v2")
        let healedStore = GPUStore(
            collector: StubCollector(),
            remoteExecutor: StubRemoteExecutor(
                launchResult: RemoteJobLaunchResult(pid: 1, logPath: "/tmp/x.log"),
                logOutput: ""
            ),
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        let healed = healedStore.jobs(for: server.id)
        #expect(healed.first(where: { $0.name == "finished-ok" })?.groupIsRunning == nil)
        #expect(healed.first(where: { $0.name == "finished-ok" })?.outcomeChecked == false)
        #expect(defaults.bool(forKey: "tensorbar.remoteJobs.exitRecheckMigration.v2"))
        #expect(healed.first(where: { $0.name == "killed" })?.groupIsRunning == false)
        #expect(healed.first(where: { $0.name == "killed" })?.exitCode == 137)
    }

    @Test("RemoteJobStatus distinguishes Succeeded, Failed, Setup failed, Interrupted, and Unknown")
    func remoteJobStatusMapping() {
        let server = ServerConfig(name: "node1", sshHost: "node1")
        let deadSample = ServerSample(
            gpus: [],
            processes: [],
            livePIDs: [],
            hostBootID: "boot-1",
            liveProcessStartTimes: [:],
            latencyMs: 5
        )
        let snapshot = ServerSnapshot(config: server, state: .connected, lastSample: deadSample)

        let succeeded = RemoteJobRecord(serverID: server.id, pid: 100, launchState: .confirmed, exitCode: 0, outcomeChecked: true, name: "ok", command: "true", logPath: "/tmp/a.log")
        #expect(succeeded.status(in: snapshot) == .succeeded)
        #expect(succeeded.status(in: snapshot).label == "Succeeded")

        let failed = RemoteJobRecord(serverID: server.id, pid: 101, launchState: .confirmed, exitCode: 2, failureStage: "command", outcomeChecked: true, name: "fail", command: "false", logPath: "/tmp/b.log")
        #expect(failed.status(in: snapshot) == .failed(exitCode: 2, stage: "command"))
        #expect(failed.status(in: snapshot).label == "Failed (exit 2)")

        let commandExit143 = RemoteJobRecord(
            serverID: server.id, pid: 105, exitCode: 143, failureStage: "command",
            name: "exit-143", command: "exit 143", logPath: "/tmp/exit-143.log"
        )
        #expect(commandExit143.status(in: snapshot) == .failed(exitCode: 143, stage: "command"))

        let setupFailed = RemoteJobRecord(serverID: server.id, pid: 102, launchState: .confirmed, exitCode: 1, failureStage: "setup", outcomeChecked: true, name: "env", command: "python", logPath: "/tmp/c.log")
        #expect(setupFailed.status(in: snapshot).label == "Setup failed (1)")

        let interrupted = RemoteJobRecord(serverID: server.id, pid: 103, launchState: .confirmed, bootID: "boot-1", startTimeToken: "Fri Dec 11 14:40:12 2026", exitCode: nil, outcomeChecked: true, name: "killed", command: "python", logPath: "/tmp/d.log")
        #expect(interrupted.status(in: snapshot) == .interrupted)

        let uncheckedDead = RemoteJobRecord(serverID: server.id, pid: 104, launchState: .confirmed, bootID: "boot-1", startTimeToken: "Fri Dec 11 14:40:12 2026", exitCode: nil, outcomeChecked: false, name: "unchecked", command: "python", logPath: "/tmp/e.log")
        #expect(uncheckedDead.status(in: snapshot) == .unknown)
    }
}

private func jobTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("tensorbar-job-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func runLocalSh(_ fullCommand: String, home: String, cwd: String? = nil) -> (exitCode: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", fullCommand]
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = home
    process.environment = env
    if let cwd {
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
    }
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    process.standardInput = FileHandle.nullDevice
    try! process.run()
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (
        process.terminationStatus,
        String(decoding: outData, as: UTF8.self),
        String(decoding: errData, as: UTF8.self)
    )
}

private func waitForExitCode(jobID: UUID, home: String) async throws -> SSHRemoteExecutor.ParsedLaunchMetadata {
    for _ in 0..<30 {
        let query = runLocalSh(SSHRemoteExecutor.buildQueryJobCommand(jobID: jobID), home: home)
        if let meta = SSHRemoteExecutor.parseLaunchMetadata(from: query.stdout), meta.exitCode != nil {
            return meta
        }
        try await Task.sleep(for: .milliseconds(100))
    }
    let finalQuery = runLocalSh(SSHRemoteExecutor.buildQueryJobCommand(jobID: jobID), home: home)
    return try #require(SSHRemoteExecutor.parseLaunchMetadata(from: finalQuery.stdout))
}

private struct StubCollector: GPUCollector {
    func collect(from server: ServerConfig) async throws -> ServerSample {
        ServerSample(gpus: [], processes: [], livePIDs: [], latencyMs: 5)
    }
}

private actor StubRemoteExecutor: RemoteCommandExecutor {
    let launchResult: RemoteJobLaunchResult
    let logOutput: String
    private var recordedKill: (identity: RemoteProcessIdentity, signal: RemoteProcessSignal)?

    init(launchResult: RemoteJobLaunchResult, logOutput: String) {
        self.launchResult = launchResult
        self.logOutput = logOutput
    }

    func lastKill() -> (identity: RemoteProcessIdentity, signal: RemoteProcessSignal)? {
        recordedKill
    }

    func queryJobRecord(jobID: UUID, on server: ServerConfig) async throws -> RemoteJobLaunchResult? {
        launchResult
    }

    func killProcess(identity: RemoteProcessIdentity, signal: RemoteProcessSignal, on server: ServerConfig) async throws {
        recordedKill = (identity, signal)
    }

    func fetchLogTail(path: String, lines: Int, on server: ServerConfig) async throws -> String {
        logOutput
    }
}
