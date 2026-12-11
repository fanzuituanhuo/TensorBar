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

    @Test("Builds idempotent /bin/sh nohup launch command keyed by jobID with atomic metadata publication")
    func buildsNohupLaunchCommand() {
        let jobID = UUID()
        let request = RemoteJobRequest(
            jobID: jobID,
            name: "qwen-sft",
            gpuIdentifiers: ["GPU-aaa", "GPU-bbb"],
            gpuIndexes: [0, 2],
            workingDirectory: "~/projects/llm",
            setupCommand: "source ~/miniconda3/etc/profile.d/conda.sh && conda activate pt",
            command: "python train.py --lr 1e-4",
            logPath: "~/tensorbar-logs/qwen.log"
        )

        let cmd = SSHRemoteExecutor.buildLaunchCommand(request: request, logPath: "~/tensorbar-logs/qwen.log")
        #expect(cmd.hasPrefix("/bin/sh -c '"))
        #expect(cmd.contains(jobID.uuidString.lowercased()))
        #expect(cmd.contains("$HOME/.tensorbar/jobs"))
        #expect(cmd.contains("[ -f \"$META_FILE\" ] && _tb_reply"))
        #expect(cmd.contains("ln \"$_tb_candidate\" \"$META_FILE\""))
        #expect(cmd.contains("CUDA_VISIBLE_DEVICES="))
        #expect(cmd.contains("GPU-aaa,GPU-bbb"))
        #expect(cmd.contains("nohup"))
        #expect(cmd.contains("</dev/null >&3 2>&1 3>&- &"))
        #expect(cmd.contains(SSHRemoteExecutor.pidMarker))
        #expect(cmd.contains(SSHRemoteExecutor.bootMarker))
        #expect(cmd.contains(SSHRemoteExecutor.ticksMarker))
        #expect(cmd.contains(SSHRemoteExecutor.lstartMarker))
        #expect(cmd.contains(SSHRemoteExecutor.logMarker))
        #expect(cmd.contains("/proc/sys/kernel/random/boot_id"))
        #expect(cmd.contains("mkdir -p --"))

        let query = SSHRemoteExecutor.buildQueryJobCommand(jobID: jobID)
        #expect(query.hasPrefix("/bin/sh -c '"))
        #expect(query.contains(jobID.uuidString.lowercased()))
        #expect(query.contains(SSHRemoteExecutor.jobNotFoundMarker))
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

    @Test("GPUStore launches, persists identity, kills with identity, fetches logs, and cleans up on removal")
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

        let record = try await store.launchNohupJob(
            RemoteJobRequest(
                name: "eval-run",
                gpuIdentifiers: ["GPU-0"],
                gpuIndexes: [0],
                workingDirectory: "~/exp",
                setupCommand: "conda activate pt",
                command: "python eval.py",
                logPath: "~/tensorbar-logs/eval.log"
            ),
            on: server.id
        )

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

    @Test("Persists pending job before SSH and reuses same jobID on retry and reconnect reconciliation")
    @MainActor
    func idempotentLaunchRetryAndReconciliation() async throws {
        let suiteName = "tensorbar.tests.idempotent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let collector = StubCollector()
        let executor = FlakyRemoteExecutor()
        await executor.setFailNextLaunch(true)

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

        let jobID = UUID()
        let request = RemoteJobRequest(
            jobID: jobID,
            name: "sft-run",
            gpuIdentifiers: ["GPU-0"],
            gpuIndexes: [0],
            command: "python train.py"
        )

        // 1. First launch drops SSH after remote started -> local record is saved as .unconfirmed
        do {
            _ = try await store.launchNohupJob(request, on: server.id)
            Issue.record("Expected timeout error")
        } catch let error as RemoteActionError {
            #expect(error == .timedOut(seconds: 15))
        }

        #expect(store.jobs(for: server.id).count == 1)
        let unconfirmed = try #require(store.jobs(for: server.id).first)
        #expect(unconfirmed.id == jobID)
        #expect(unconfirmed.launchState == .unconfirmed)
        #expect(unconfirmed.pid == nil)
        #expect(!unconfirmed.logPath.isEmpty)

        // 2. Retrying reuses the exact same jobID & logPath and updates the same record in-place
        await executor.setFailNextLaunch(false)
        let confirmed = try await store.retryLaunchJob(id: jobID)
        #expect(store.jobs(for: server.id).count == 1)
        #expect(confirmed.id == jobID)
        #expect(confirmed.launchState == .confirmed)
        #expect(confirmed.pid == 9101)
        #expect(confirmed.logPath == unconfirmed.logPath)

        let launchIDs = await executor.launchedJobIDs()
        #expect(launchIDs == [jobID, jobID])

        // 3. Reconciling an unconfirmed job via queryJobRecord recovers PID without launching again
        let secondJobID = UUID()
        await executor.setFailNextLaunch(true)
        await executor.seedRemoteMeta(
            jobID: secondJobID,
            result: RemoteJobLaunchResult(
                pid: 9202,
                logPath: "~/tensorbar-logs/second.log",
                bootID: "boot-r1",
                procStartTicks: "22222",
                startTimeToken: "Fri Dec 11 14:55:00 2026"
            )
        )
        _ = try? await store.launchNohupJob(
            RemoteJobRequest(jobID: secondJobID, name: "second", command: "python eval.py"),
            on: server.id
        )
        #expect(store.jobs(for: server.id).first(where: { $0.id == secondJobID })?.launchState == .unconfirmed)

        let reconciled = try await store.reconcileUnconfirmedJob(id: secondJobID)
        #expect(reconciled?.launchState == .confirmed)
        #expect(reconciled?.pid == 9202)
        #expect(reconciled?.bootID == "boot-r1")

        // A definite error on retry removes the timed-out request and allows a corrected submission.
        let invalidDirectory = RemoteJobRequest(workingDirectory: "~/missing", command: "python train.py")
        _ = try? await store.launchNohupJob(invalidDirectory, on: server.id)
        #expect(store.jobs(for: server.id).first(where: { $0.id == invalidDirectory.jobID })?.launchState == .unconfirmed)
        await executor.setNextError(.workingDirectoryUnavailable(path: "~/missing"))
        do {
            _ = try await store.retryLaunchJob(id: invalidDirectory.jobID)
            Issue.record("Expected workingDirectoryUnavailable error")
        } catch let error as RemoteActionError {
            #expect(error == .workingDirectoryUnavailable(path: "~/missing"))
            #expect(error.isDefinitePreLaunchFailure)
        }
        #expect(!store.jobs(for: server.id).contains(where: { $0.id == invalidDirectory.jobID }))
        await executor.setFailNextLaunch(false)
        let corrected = try await store.launchNohupJob(
            RemoteJobRequest(workingDirectory: "~/existing", command: invalidDirectory.command),
            on: server.id
        )
        #expect(corrected.launchState == .confirmed)
        #expect(corrected.workingDirectory == "~/existing")
    }

    @Test("Retry after a lost SSH launcher runs only the job with the published record")
    func retriesAfterLaunchShellHangsUp() async throws {
        let root = try jobTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID()
        let meta = "$HOME/.tensorbar/jobs/\(id.uuidString.lowercased()).meta"
        let request = RemoteJobRequest(
            jobID: id,
            command: "test -f \"\(meta)\" && printf 'ran\\n' >> \"$HOME/runs\"",
            logPath: "~/train.log"
        )
        let launch = SSHRemoteExecutor.buildLaunchCommand(request: request, logPath: request.logPath)

        // Pause the first detached wrapper at publication and interrupt only the SSH shell.
        let shim = root.appendingPathComponent("ln")
        try """
            #!/bin/sh
            printf '%s\\n' "$PPID" > "$HOME/first-wrapper"
            kill -HUP "$(cat "$HOME/launcher")" || exit 1
            i=0
            while [ ! -f "$HOME/release-wrapper" ] && [ "$i" -lt 5 ]; do
                sleep 1
                i=$((i + 1))
            done
            exec /bin/ln "$@"
            """.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        let prelude = """
            trap 'exit 99' HUP
            printf '%s\\n' "$$" > "$HOME/launcher"
            PATH="$HOME:$PATH"
            export PATH
            """
        let quotedPrelude = SSHDestination.posixSingleQuoted(prelude + "\n").dropFirst().dropLast()
        // Give the detached wrapper time to reach the signal injection under concurrent test load.
        let interrupted = launch
            .replacingOccurrences(of: "JOB_DIR=", with: quotedPrelude + "JOB_DIR=")
            .replacingOccurrences(of: "-lt 5", with: "-lt 20")
        let first = runLocalSh(interrupted, home: root.path)
        #expect(first.exitCode == 99, Comment(rawValue: first.stderr))
        #expect(SSHRemoteExecutor.parseLaunchMetadata(from: first.stdout) == nil)

        let retry = runLocalSh(launch, home: root.path)
        let confirmed = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: retry.stdout))
        let finished = try await waitForExitCode(jobID: id, home: root.path)
        #expect(finished.pid == confirmed.pid)
        #expect(finished.exitCode == 0)
        let firstPID = try #require(pid_t(String(contentsOf: root.appendingPathComponent("first-wrapper"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        try Data().write(to: root.appendingPathComponent("release-wrapper"))
        for _ in 0..<30 where kill(firstPID, 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(kill(firstPID, 0) != 0)
        #expect(try String(contentsOf: root.appendingPathComponent("runs"), encoding: .utf8) == "ran\n")
    }

    @Test("Training waits for successful metadata publication and exec exit code is recorded")
    func persistsBeforeExecTraining() async throws {
        let root = try jobTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let request = RemoteJobRequest(
            setupCommand: "export TRAIN_MESSAGE=from-setup",
            command: """
                printf 'ran\\n' >> "$HOME/runs"
                exec /bin/sh -c 'printf "%s\\n" "$TRAIN_MESSAGE"; exit 23'
                """,
            logPath: "~/train.log"
        )
        let launch = SSHRemoteExecutor.buildLaunchCommand(request: request, logPath: request.logPath)
        let shim = root.appendingPathComponent("ln")
        try "#!/bin/sh\nexit 1\n".write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        let failed = runLocalSh("PATH=\"$HOME:$PATH\"; export PATH; " + launch, home: root.path)
        #expect(failed.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("runs").path))
        let missing = runLocalSh(SSHRemoteExecutor.buildQueryJobCommand(jobID: request.jobID), home: root.path)
        #expect(missing.stdout.contains(SSHRemoteExecutor.jobNotFoundMarker))

        #expect(runLocalSh(launch, home: root.path).exitCode == 0)
        let finished = try await waitForExitCode(jobID: request.jobID, home: root.path)
        #expect(finished.exitCode == 23)
        #expect(finished.failureStage == "command")
        #expect(try String(contentsOf: root.appendingPathComponent("runs"), encoding: .utf8) == "ran\n")
        let log = try String(contentsOf: root.appendingPathComponent("train.log"), encoding: .utf8)
        #expect(log.contains("from-setup"))
    }

    @Test("Real shell e2e: relative log resolves to absolute path, exit code distinguishes success/failure, setup failure skips command, bad log fails synchronously, and PGID kill terminates children")
    func realShellEndToEndBehaviors() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tensorbar-e2e-\(UUID().uuidString)", isDirectory: true)
        let expDir = tempRoot.appendingPathComponent("exp", isDirectory: true)
        try FileManager.default.createDirectory(at: expDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let canonicalExp = runLocalSh("cd -- \(SSHDestination.posixSingleQuoted(expDir.path)) && pwd -P", home: tempRoot.path)
            .stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Relative log path inside ~/exp resolves to absolute path and records exitCode=0 (Succeeded)
        let okJobID = UUID()
        let okReq = RemoteJobRequest(
            jobID: okJobID,
            name: "ok",
            workingDirectory: "~/exp",
            command: "echo hello-from-exp",
            logPath: "train.log"
        )
        let okLaunch = runLocalSh(SSHRemoteExecutor.buildLaunchCommand(request: okReq, logPath: "train.log"), home: tempRoot.path)
        #expect(okLaunch.exitCode == 0)
        let okMeta = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: okLaunch.stdout))
        #expect(okMeta.logPath == "\(canonicalExp)/train.log")

        // Wait briefly for .exit file to appear and verify via buildQueryJobCommand
        let okQueried = try await waitForExitCode(jobID: okJobID, home: tempRoot.path)
        #expect(okQueried.exitCode == 0)
        #expect(okQueried.logPath == "\(canonicalExp)/train.log")

        // Tail from a completely different working directory (/) using the returned absolute logPath
        let tailRun = runLocalSh(SSHRemoteExecutor.buildLogTailCommand(path: okQueried.logPath!, lines: 20), home: tempRoot.path, cwd: "/")
        #expect(tailRun.exitCode == 0)
        #expect(tailRun.stdout.contains("hello-from-exp"))

        // 2. Failing setup command skips training command and records stage=setup
        let setupFailID = UUID()
        let forbiddenMarker = "\(canonicalExp)/must-not-exist"
        let setupFailReq = RemoteJobRequest(
            jobID: setupFailID,
            name: "bad-env",
            workingDirectory: "~/exp",
            setupCommand: "false",
            command: "touch \(SSHDestination.posixSingleQuoted(forbiddenMarker))",
            logPath: "setup-fail.log"
        )
        let setupLaunch = runLocalSh(SSHRemoteExecutor.buildLaunchCommand(request: setupFailReq, logPath: "setup-fail.log"), home: tempRoot.path)
        #expect(setupLaunch.exitCode == 0)
        let setupQueried = try await waitForExitCode(jobID: setupFailID, home: tempRoot.path)
        #expect(setupQueried.exitCode == 1)
        #expect(setupQueried.failureStage == "setup")
        #expect(FileManager.default.fileExists(atPath: forbiddenMarker) == false)
        let setupLog = try String(contentsOfFile: "\(canonicalExp)/setup-fail.log", encoding: .utf8)
        #expect(setupLog.contains("Environment setup failed"))

        // 3. Log path pointing to a directory fails synchronously with exit 69 and never runs command
        let dirLogID = UUID()
        let dirMarker = "\(canonicalExp)/dir-log-ran"
        let dirLogReq = RemoteJobRequest(
            jobID: dirLogID,
            name: "dir-log",
            workingDirectory: "~/exp",
            command: "touch \(SSHDestination.posixSingleQuoted(dirMarker))",
            logPath: "~/exp"
        )
        let dirLaunch = runLocalSh(SSHRemoteExecutor.buildLaunchCommand(request: dirLogReq, logPath: "~/exp"), home: tempRoot.path)
        #expect(dirLaunch.exitCode == SSHRemoteExecutor.logOpenFailedExitCode)
        #expect(dirLaunch.stderr.contains(SSHRemoteExecutor.logOpenFailedMarker))
        #expect(FileManager.default.fileExists(atPath: dirMarker) == false)
        let dirQuery = runLocalSh(SSHRemoteExecutor.buildQueryJobCommand(jobID: dirLogID), home: tempRoot.path)
        #expect(dirQuery.stdout.contains(SSHRemoteExecutor.jobNotFoundMarker))

        // 4. Isolated process group kill terminates BOTH wrapper shell AND child subprocesses
        let pgJobID = UUID()
        let childPIDFile = "\(canonicalExp)/child.pid"
        let pgReq = RemoteJobRequest(
            jobID: pgJobID,
            name: "pg-test",
            workingDirectory: "~/exp",
            command: "sleep 30 & echo $! > \(SSHDestination.posixSingleQuoted(childPIDFile)); wait",
            logPath: "pg.log"
        )
        let pgLaunch = runLocalSh(SSHRemoteExecutor.buildLaunchCommand(request: pgReq, logPath: "pg.log"), home: tempRoot.path)
        #expect(pgLaunch.exitCode == 0)
        let pgMeta = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: pgLaunch.stdout))

        // Wait up to 2s for child.pid to be written
        var childPID: Int?
        for _ in 0..<20 {
            if let text = try? String(contentsOfFile: childPIDFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), parsed > 0 {
                childPID = parsed
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let verifiedChildPID = try #require(childPID)
        #expect(kill(pid_t(verifiedChildPID), 0) == 0)
        // Verify the wrapper and its child share an isolated process group with PGID == wrapper PID
        #expect(getpgid(pid_t(pgMeta.pid)) == pid_t(pgMeta.pid))
        #expect(getpgid(pid_t(verifiedChildPID)) == pid_t(pgMeta.pid))

        // When `/bin/ps` is available (normal host / Linux), exercise the full `buildKillCommand` script;
        // inside macOS Seatbelt sandboxes `/bin/ps` (setuid) is blocked, so fall back to signaling `-pgid` directly.
        let psAvailable = runLocalSh("ps -p $$ >/dev/null 2>&1", home: tempRoot.path).exitCode == 0
        if psAvailable {
            #expect(pgMeta.processGroupID == pgMeta.pid)
            let identity = RemoteProcessIdentity(
                pid: pgMeta.pid,
                processGroupID: pgMeta.processGroupID,
                bootID: pgMeta.bootID,
                procStartTicks: pgMeta.procStartTicks,
                startTimeToken: pgMeta.startTimeToken,
                groupToken: pgMeta.groupToken
            )
            let killRun = runLocalSh(SSHRemoteExecutor.buildKillCommand(identity: identity, signal: .term), home: tempRoot.path)
            #expect(killRun.exitCode == 0)
        } else {
            #expect(kill(-pid_t(pgMeta.pid), SIGTERM) == 0)
        }

        // Both wrapper and child process must terminate
        var childExited = false
        for _ in 0..<20 {
            if kill(pid_t(verifiedChildPID), 0) != 0 {
                childExited = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(childExited == true)

        let stopped = try await waitForExitCode(jobID: pgJobID, home: tempRoot.path)
        #expect(stopped.exitCode == 143)
        #expect(stopped.failureStage == "signal")
    }

    @Test("Verified worker remains stoppable after TERM removes the group leader")
    func forceKillsResidualWorker() async throws {
        let root = try jobTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        guard runLocalSh("ps -eo pid=,pgid=,stat= >/dev/null 2>&1", home: root.path).exitCode == 0 else {
            // macOS Seatbelt can block /bin/ps. Run the suite outside it to exercise the real group.
            return
        }

        let request = RemoteJobRequest(
            command: """
                /bin/sh -c 'trap "" TERM; printf "%s\\n" "$$" > "$HOME/worker"; exec sleep 30' &
                wait
                """,
            logPath: "~/worker.log"
        )
        let launch = runLocalSh(SSHRemoteExecutor.buildLaunchCommand(request: request, logPath: request.logPath), home: root.path)
        let meta = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: launch.stdout))
        let pgid = try #require(meta.processGroupID)
        let token = try #require(meta.groupToken)
        defer { _ = kill(-pid_t(pgid), SIGKILL) }
        let workerFile = root.appendingPathComponent("worker")
        for _ in 0..<20 where !FileManager.default.fileExists(atPath: workerFile.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let worker = try #require(pid_t(String(contentsOf: workerFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(getpgid(worker) == pgid)

        let identity = RemoteProcessIdentity(
            pid: meta.pid, processGroupID: pgid, bootID: meta.bootID,
            procStartTicks: meta.procStartTicks, startTimeToken: meta.startTimeToken, groupToken: token
        )
        #expect(runLocalSh(SSHRemoteExecutor.buildKillCommand(identity: identity, signal: .term), home: root.path).exitCode == 0)
        for _ in 0..<30 where kill(pid_t(meta.pid), 0) == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(kill(pid_t(meta.pid), 0) != 0)
        #expect(kill(worker, 0) == 0)

        // Use the actual process group and signals, with Linux /proc records supplied for the worker on macOS.
        let proc = root.appendingPathComponent("proc")
        let workerProc = proc.appendingPathComponent(String(worker))
        try FileManager.default.createDirectory(at: workerProc, withIntermediateDirectories: true)
        try Data("TENSORBAR_JOB_TOKEN=\(token)\0".utf8).write(to: workerProc.appendingPathComponent("environ"))
        try "\(worker) (sleep) S 1 \(pgid) \(pgid)\n".write(
            to: workerProc.appendingPathComponent("stat"), atomically: true, encoding: .utf8
        )
        func withProcFixture(_ command: String) -> String {
            command.replacingOccurrences(of: "/proc/$_tb_member", with: "\(proc.path)/$_tb_member")
        }

        let queried = runLocalSh(withProcFixture(SSHRemoteExecutor.buildQueryJobCommand(jobID: request.jobID)), home: root.path)
        let live = try #require(SSHRemoteExecutor.parseLaunchMetadata(from: queried.stdout))
        #expect(live.groupIsRunning == true)
        #expect(live.exitCode == 143)
        #expect(live.failureStage == "signal")
        let server = ServerConfig(name: "local", sshHost: "local")
        let snapshot = ServerSnapshot(config: server, state: .connected, lastSample: ServerSample(
            gpus: [], processes: [], livePIDs: [Int(worker)], latencyMs: 1
        ))
        var job = RemoteJobRecord(
            serverID: server.id, pid: meta.pid, processGroupID: pgid,
            exitCode: live.exitCode, failureStage: live.failureStage,
            groupToken: token, groupIsRunning: live.groupIsRunning, outcomeChecked: true,
            name: "worker", command: "sleep", logPath: "~/worker.log"
        )
        #expect(job.status(in: snapshot) == .running)
        #expect(job.hasVerifiableIdentity)

        let wrongIdentity = RemoteProcessIdentity(pid: meta.pid, processGroupID: pgid, groupToken: "different")
        let refused = runLocalSh(withProcFixture(SSHRemoteExecutor.buildKillCommand(identity: wrongIdentity, signal: .kill)), home: root.path)
        #expect(refused.exitCode == SSHRemoteExecutor.identityMismatchExitCode)
        #expect(kill(worker, 0) == 0)

        let killed = runLocalSh(withProcFixture(SSHRemoteExecutor.buildKillCommand(identity: identity, signal: .kill)), home: root.path)
        #expect(killed.exitCode == 0)
        for _ in 0..<30 where kill(worker, 0) == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(kill(worker, 0) != 0)
        let ended = runLocalSh(withProcFixture(SSHRemoteExecutor.buildQueryJobCommand(jobID: request.jobID)), home: root.path)
        job.groupIsRunning = SSHRemoteExecutor.parseLaunchMetadata(from: ended.stdout)?.groupIsRunning
        #expect(job.groupIsRunning == false)
        #expect(job.status(in: snapshot) == .interrupted)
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

    func launchNohupJob(_ request: RemoteJobRequest, on server: ServerConfig) async throws -> RemoteJobLaunchResult {
        launchResult
    }

    func queryJobRecord(jobID: UUID, on server: ServerConfig) async throws -> RemoteJobLaunchResult? {
        nil
    }

    func killProcess(identity: RemoteProcessIdentity, signal: RemoteProcessSignal, on server: ServerConfig) async throws {
        recordedKill = (identity, signal)
    }

    func fetchLogTail(path: String, lines: Int, on server: ServerConfig) async throws -> String {
        logOutput
    }
}

private actor FlakyRemoteExecutor: RemoteCommandExecutor {
    private var failNextLaunch = false
    private var nextError: RemoteActionError?
    private var seenJobIDs: [UUID] = []
    private var remoteMeta: [UUID: RemoteJobLaunchResult] = [:]

    func setFailNextLaunch(_ value: Bool) {
        failNextLaunch = value
    }

    func setNextError(_ error: RemoteActionError?) {
        nextError = error
    }

    func seedRemoteMeta(jobID: UUID, result: RemoteJobLaunchResult) {
        remoteMeta[jobID] = result
    }

    func launchedJobIDs() -> [UUID] {
        seenJobIDs
    }

    func launchNohupJob(_ request: RemoteJobRequest, on server: ServerConfig) async throws -> RemoteJobLaunchResult {
        seenJobIDs.append(request.jobID)
        if let err = nextError {
            nextError = nil
            throw err
        }
        if failNextLaunch {
            throw RemoteActionError.timedOut(seconds: 15)
        }
        if let existing = remoteMeta[request.jobID] {
            return existing
        }
        let created = RemoteJobLaunchResult(
            pid: 9101,
            logPath: request.logPath,
            bootID: "boot-r1",
            procStartTicks: "11111",
            startTimeToken: "Fri Dec 11 14:50:00 2026"
        )
        remoteMeta[request.jobID] = created
        return created
    }

    func queryJobRecord(jobID: UUID, on server: ServerConfig) async throws -> RemoteJobLaunchResult? {
        remoteMeta[jobID]
    }

    func killProcess(identity: RemoteProcessIdentity, signal: RemoteProcessSignal, on server: ServerConfig) async throws {}

    func fetchLogTail(path: String, lines: Int, on server: ServerConfig) async throws -> String {
        ""
    }
}
