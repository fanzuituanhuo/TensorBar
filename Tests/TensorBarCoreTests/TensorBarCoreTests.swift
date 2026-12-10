import Foundation
import Testing
@testable import TensorBarCore

@Suite("NvidiaSMIParser & GPUInfo")
struct NvidiaSMIParserTests {
    @Test("Parses 8x RTX 4090 CSV output with UUIDs and classifies availability")
    func parsesMultiGPUOutput() throws {
        let sample = """
        0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 18, 24564, 33, 19.42, 450.00
        1, GPU-11111111-2222-3333-4444-555555555551, NVIDIA GeForce RTX 4090, 98, 22410, 24564, 72, 412.50, 450.00
        2, GPU-11111111-2222-3333-4444-555555555552, NVIDIA GeForce RTX 4090, 25, 4200, 24564, 48, 95.10, 450.00
        3, GPU-11111111-2222-3333-4444-555555555553, NVIDIA GeForce RTX 4090, 2, 512, 24564, 35, 22.00, 450.00
        """

        let gpus = try NvidiaSMIParser.parse(sample)
        #expect(gpus.count == 4)

        #expect(gpus[0].index == 0)
        #expect(gpus[0].uuid == "GPU-11111111-2222-3333-4444-555555555550")
        #expect(gpus[0].cudaVisibleDevicesCommand == "CUDA_VISIBLE_DEVICES=GPU-11111111-2222-3333-4444-555555555550")
        #expect(gpus[0].shortName == "RTX 4090")
        #expect(gpus[0].availability == .available)
        #expect(gpus[0].isAvailable == true)
        #expect(gpus[0].temperatureC == 33)
        #expect(gpus[0].powerDrawW == 19.42)

        #expect(gpus[1].availability == .busy)
        #expect(gpus[1].isAvailable == false)

        #expect(gpus[2].availability == .light)
        #expect(gpus[2].isAvailable == false)

        #expect(gpus[3].availability == .available)
        #expect(gpus[3].isAvailable == true)
        #expect(gpus[3].uuid == "GPU-11111111-2222-3333-4444-555555555553")
    }

    @Test("Handles SSH banner noise, N/A optional fields, and missing core metrics")
    func parsesBannerNoiseAndMissingMetrics() throws {
        let sample = """
        Welcome to Lab Ubuntu 22.04 LTS
        Last login: Thu Dec 10 05:00:00 2026
        0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA A100-SXM4-80GB, [N/A], 1024, 81920, [N/A], [Not Supported], [N/A]
        1, GPU-11111111-2222-3333-4444-555555555551, NVIDIA A100-SXM4-80GB, 2, 100, 81920, [N/A], [Not Supported], [N/A]
        2, GPU-11111111-2222-3333-4444-555555555552, NVIDIA A100-SXM4-80GB, 40, [N/A], [N/A], 55, [N/A], 300.0
        """

        let gpus = try NvidiaSMIParser.parse(sample)
        #expect(gpus.count == 3)

        // Optional N/A fields do not block availability; missing core metrics classify as unknown.
        #expect(gpus[0].availability == .unknown)
        #expect(gpus[0].isAvailable == false)
        #expect(gpus[0].temperatureC == nil)
        #expect(gpus[0].powerDrawW == nil)
        #expect(gpus[0].powerLimitW == nil)

        #expect(gpus[1].availability == .available)
        #expect(gpus[1].temperatureC == nil)

        #expect(gpus[2].memoryUsedMiB == nil)
        #expect(gpus[2].memoryTotalMiB == nil)
        #expect(gpus[2].memoryRatio == nil)
        #expect(gpus[2].availability == .unknown)

        let snapshot = ServerSnapshot(
            config: ServerConfig(name: "lab", sshHost: "lab"),
            state: .connected,
            lastSample: ServerSample(gpus: gpus, updatedAt: Date(), latencyMs: 12)
        )
        #expect(snapshot.totalCount == 3)
        #expect(snapshot.freeCount == 1)
        #expect(snapshot.unknownGPUCount == 2)
        #expect(snapshot.isMemorySummaryComplete == false)
        #expect(snapshot.cudaVisibleDevicesCommand == "CUDA_VISIBLE_DEVICES=GPU-11111111-2222-3333-4444-555555555551")
    }

    @Test("Does not treat missing used VRAM as a free card")
    func missingUsedMemoryIsNotFreeCapacity() {
        let gpus = [
            GPUInfo(index: 0, uuid: "GPU-unknown", name: "A100", utilizationPercent: 0, memoryUsedMiB: nil, memoryTotalMiB: 81920),
            GPUInfo(index: 1, uuid: "GPU-busy", name: "A100", utilizationPercent: 90, memoryUsedMiB: 80000, memoryTotalMiB: 81920)
        ]
        let snapshot = ServerSnapshot(
            config: ServerConfig(name: "lab", sshHost: "lab"),
            state: .connected,
            lastSample: ServerSample(gpus: gpus, updatedAt: Date(), latencyMs: 8)
        )

        #expect(snapshot.freeCount == 0)
        #expect(snapshot.unknownGPUCount == 1)
        #expect(snapshot.totalCount == 2)
        #expect(snapshot.isMemorySummaryComplete == false)
        #expect(snapshot.measuredMemoryTotalGiB == 80)
        #expect(snapshot.measuredMemoryFreeGiB == 1920.0 / 1024.0)
    }

    @Test("Throws on empty or unparseable output")
    func throwsOnInvalidOutput() {
        #expect(throws: NvidiaSMIParserError.emptyOutput) {
            _ = try NvidiaSMIParser.parse("   \n  ")
        }
        #expect(throws: NvidiaSMIParserError.noValidGPULines) {
            _ = try NvidiaSMIParser.parse("NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver.")
        }
    }

    @Test("Parses compute processes and resolves GPU index and username from delimited output")
    func parsesComputeProcessesAndUsers() throws {
        let sample = """
        0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 100, 16076, 24564, 67, 359.0, 450.0
        7, GPU-11111111-2222-3333-4444-555555555557, NVIDIA GeForce RTX 4090, 90, 9236, 24564, 70, 403.0, 450.0
        ---TENSORBAR_APPS---
        GPU-11111111-2222-3333-4444-555555555557, 33521, /opt/conda/bin/python, 9114
        GPU-11111111-2222-3333-4444-555555555550, 28491, /usr/bin/python3, 15974
        GPU-11111111-2222-3333-4444-555555555550, 29000, /usr/bin/python, [N/A]
        ---TENSORBAR_APPS_STATUS---
        0
        ---TENSORBAR_USERS---
        28491 user01
        33521 user05
        """

        let snapshot = try NvidiaSMIParser.parseSnapshot(sample)
        #expect(snapshot.gpus.count == 2)
        #expect(snapshot.processes.count == 3)
        #expect(snapshot.processQueryStatus == .available)

        // Sorted by GPU index ascending, then VRAM descending
        #expect(snapshot.processes[0].gpuIndex == 0)
        #expect(snapshot.processes[0].pid == 28491)
        #expect(snapshot.processes[0].username == "user01")
        #expect(snapshot.processes[0].shortProcessName == "python3")
        #expect(snapshot.processes[0].usedMemoryMiB == 15974)

        // Missing user and N/A VRAM are preserved as nil without dropping the row
        #expect(snapshot.processes[1].gpuIndex == 0)
        #expect(snapshot.processes[1].pid == 29000)
        #expect(snapshot.processes[1].username == nil)
        #expect(snapshot.processes[1].usedMemoryMiB == nil)

        #expect(snapshot.processes[2].gpuIndex == 7)
        #expect(snapshot.processes[2].pid == 33521)
        #expect(snapshot.processes[2].username == "user05")
        #expect(snapshot.processes[2].shortProcessName == "python")
        #expect(snapshot.processes[2].usedMemoryMiB == 9114)
    }

    @Test(
        "Process query status reflects supplemental output",
        arguments: [
            ("", GPUProcessQueryStatus.unavailable),
            ("\n---TENSORBAR_APPS---\n---TENSORBAR_APPS_STATUS---\n0\n---TENSORBAR_USERS---\n", GPUProcessQueryStatus.available),
            ("\n---TENSORBAR_APPS---\n---TENSORBAR_APPS_STATUS---\n1\n---TENSORBAR_USERS---\n", GPUProcessQueryStatus.unavailable)
        ]
    )
    func processQueryStatusFromSupplementalOutput(suffix: String, expectedStatus: GPUProcessQueryStatus) throws {
        let gpuLine = "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00"
        let snapshot = try NvidiaSMIParser.parseSnapshot(gpuLine + suffix)
        #expect(snapshot.gpus.count == 1)
        #expect(snapshot.processes.isEmpty)
        #expect(snapshot.processQueryStatus == expectedStatus)
    }

    @Test("Runs queryCommand under sh/tcsh and preserves GPUs on process-query failure or hang")
    func queryCommandWorksUnderShAndTcsh() throws {
        let command = NvidiaSMIParser.queryCommand

        func runQuery(shell: String, appsBehavior: String, timeoutSeconds: Int? = nil) throws -> (Int32, String, String) {
            let binDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("tensorbar-shell-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: binDir) }

            let stubNvidiaSMI = """
            #!/bin/sh
            case "$*" in
              *--query-gpu=*)
                echo "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 95, 16000, 24564, 68, 350.0, 450.0"
                ;;
              *--query-compute-apps=*)
                \(appsBehavior)
                ;;
              *)
                exit 1
                ;;
            esac
            """
            let stubPS = """
            #!/bin/sh
            echo "28491 alice"
            """
            let stubTimeout: String
            if let limit = timeoutSeconds {
                stubTimeout = """
                #!/bin/sh
                set -m
                shift
                "$@" & _pid=$!
                (sleep \(limit); kill -9 -$_pid 2>/dev/null) & _w=$!
                wait $_pid 2>/dev/null
                rc=$?
                kill $_w 2>/dev/null
                wait $_w 2>/dev/null
                exit $rc
                """
            } else {
                stubTimeout = """
                #!/bin/sh
                shift
                exec "$@"
                """
            }

            for (name, content) in [("nvidia-smi", stubNvidiaSMI), ("ps", stubPS), ("timeout", stubTimeout)] {
                let url = binDir.appendingPathComponent(name)
                try content.write(to: url, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: shell)
            proc.arguments = ["-c", command]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "\(binDir.path):/usr/bin:/bin"
            proc.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe
            try proc.run()
            proc.waitUntilExit()

            let stdout = String(decoding: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let stderr = String(decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return (proc.terminationStatus, stdout, stderr)
        }

        let shells = ["/bin/sh", "/bin/tcsh"].filter { FileManager.default.isExecutableFile(atPath: $0) }
        #expect(shells.contains("/bin/sh"))

        for shell in shells {
            let (status, stdout, stderr) = try runQuery(
                shell: shell,
                appsBehavior: #"echo "GPU-11111111-2222-3333-4444-555555555550, 28491, /usr/bin/python3, 15974""#
            )
            #expect(status == 0, "shell \(shell) failed with stderr: \(stderr)")
            let snapshot = try NvidiaSMIParser.parseSnapshot(stdout)
            #expect(snapshot.gpus.count == 1)
            #expect(snapshot.processQueryStatus == .available)
            #expect(snapshot.processes.count == 1)
            #expect(snapshot.processes[0].gpuIndex == 0)
            #expect(snapshot.processes[0].pid == 28491)
            #expect(snapshot.processes[0].username == "alice")
            #expect(snapshot.processes[0].usedMemoryMiB == 15974)
            #expect(snapshot.livePIDs == [28491])
        }

        // Failing compute-apps query still returns GPUs and marks process status unavailable.
        let (failStatus, failOut, _) = try runQuery(shell: "/bin/sh", appsBehavior: "exit 1")
        #expect(failStatus == 0)
        let failedSnapshot = try NvidiaSMIParser.parseSnapshot(failOut)
        #expect(failedSnapshot.gpus.count == 1)
        #expect(failedSnapshot.processQueryStatus == .unavailable)

        // Hanging compute-apps query is bounded and still preserves GPU telemetry.
        let start = ContinuousClock.now
        let (hangStatus, hangOut, _) = try runQuery(shell: "/bin/sh", appsBehavior: "sleep 10", timeoutSeconds: 1)
        let elapsed = start.duration(to: ContinuousClock.now)
        #expect(hangStatus == 0)
        #expect(elapsed < .seconds(5))
        let hungSnapshot = try NvidiaSMIParser.parseSnapshot(hangOut)
        #expect(hungSnapshot.gpus.count == 1)
        #expect(hungSnapshot.processQueryStatus == .unavailable)
    }
}

@Suite("SSHConfigParser")
struct SSHConfigParserTests {
    @Test("Extracts concrete hosts and ignores wildcards and comments")
    func parsesSSHConfigHosts() {
        let config = """
        # Lab servers
        Host nct4090
            HostName 10.10.1.5
            User alice

        Host lab-a100 lab-h100 # inline comment
            HostName 10.10.1.6

        Host *.internal !bastion *
            ServerAliveInterval 60

        Host=nct4090
            Port 2222
        """

        let hosts = SSHConfigParser.parseHosts(from: config)
        #expect(hosts == ["nct4090", "lab-a100", "lab-h100"])
    }

    @Test("Bounds ssh -G so a slow config cannot block the caller")
    func boundsEffectivePortResolution() async throws {
        // Mirrors a `Match exec` rule that sleeps before ssh -G can print anything.
        let script = """
        #!/bin/sh
        sleep 2
        echo "port 2222"
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let started = ContinuousClock.now
        do {
            let port = try await SSHConfigParser.resolveEffectivePortAsync(
                for: "custom-gpu",
                sshExecutablePath: executable.path,
                timeout: 0.25
            )
            Issue.record("expected a timeout, got port \(port)")
        } catch SSHPortResolutionError.timedOut {
            // Expected: the probe gives up instead of waiting for ssh to exit.
        }
        #expect(started.duration(to: ContinuousClock.now) < .seconds(2))
    }

    @Test("Closes probe pipe descriptors on timeout even when a grandchild keeps stdout open")
    func closesProbeDescriptorsOnTimeoutWithGrandchild() async throws {
        // Child exits immediately while a background grandchild inherits the pipe write ends.
        let script = """
        #!/bin/sh
        sleep 3 &
        exit 0
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        // Warm up once so any one-time Foundation/GCD descriptors are already open.
        let warmupLease = SSHReaderLease()
        do {
            _ = try await SSHConfigParser.resolveEffectivePortAsync(
                for: "custom-gpu",
                sshExecutablePath: executable.path,
                timeout: 0.15,
                readerLease: warmupLease
            )
            Issue.record("expected warmup probe to time out")
        } catch SSHPortResolutionError.timedOut {
        }
        #expect(await readersBecameIdle(warmupLease))

        let baselineFDs = try countOpenFileDescriptors()

        for _ in 0..<5 {
            let lease = SSHReaderLease()
            do {
                let port = try await SSHConfigParser.resolveEffectivePortAsync(
                    for: "custom-gpu",
                    sshExecutablePath: executable.path,
                    timeout: 0.15,
                    readerLease: lease
                )
                Issue.record("expected timeout, got port \(port)")
            } catch SSHPortResolutionError.timedOut {
            }
            #expect(await readersBecameIdle(lease))
        }

        // Check immediately while the grandchildren are still sleeping.
        let afterFDs = try countOpenFileDescriptors()
        #expect(afterFDs - baselineFDs < 5, "Open FDs grew from \(baselineFDs) to \(afterFDs)")
    }
}

@Suite("SSH destination")
struct SSHDestinationTests {
    @Test("Accepts hostnames, user@host, and bracketed IPv6")
    func acceptsSafeDestinations() {
        let hosts = [
            "nct4090",
            "lab-a100",
            "lab_h100",
            "gpu.example.com",
            "10.10.1.5",
            "alice@nct4090",
            "alice@10.10.1.5",
            "[::1]",
            "alice@[2001:db8::1]",
            "alice@[fe80::1%en0]"
        ]
        for host in hosts {
            guard case .success(let destination) = SSHDestination.parse(host: " \(host) ", port: nil) else {
                Issue.record("expected \(host) to be valid")
                continue
            }
            #expect(destination.host == host)
            #expect(destination.port == nil)
        }

        guard case .success(let withPort) = SSHDestination.parse(host: "nct4090", port: 2222) else {
            Issue.record("expected port 2222 to be valid")
            return
        }
        #expect(withPort.port == 2222)
        #expect(SSHDestination.parsePortText("022") == .success(22))
        #expect(SSHDestination.parsePortText("") == .success(nil))

        guard case .success(let plain) = SSHDestination.parse(host: "Lab-01", port: nil),
              case .success(let explicitPort) = SSHDestination.parse(host: "lab-01", port: 22),
              case .success(let otherPort) = SSHDestination.parse(host: "lab-01", port: 2222),
              case .success(let user) = SSHDestination.parse(host: "Alice@Lab-01", port: nil),
              case .success(let sameUser) = SSHDestination.parse(host: "Alice@lab-01", port: 22) else {
            Issue.record("expected normalized destinations to parse")
            return
        }
        #expect(plain.endpoint == explicitPort.endpoint)
        #expect(plain.endpoint != otherPort.endpoint)
        #expect(plain.endpoint != user.endpoint)
        #expect(user.endpoint == sameUser.endpoint)
    }

    @Test("Rejects shell metacharacters and out-of-range ports")
    func rejectsUnsafeDestinations() {
        let hosts = [
            "",
            "   ",
            "host; id",
            "host && id",
            "host | id",
            "$(whoami)",
            "`whoami`",
            "host\nid",
            "-oProxyCommand=calc",
            "alice@-evil",
            "alice@",
            "@nct4090",
            "alice@@nct4090",
            "host name",
            "host'name",
            "host\"name",
            "host\\name",
            "host>out",
            "nct4090:22",
            "[::1",
            "::1"
        ]
        for host in hosts {
            guard case .failure(let error) = SSHDestination.parse(host: host, port: nil) else {
                Issue.record("expected \(host) to be rejected")
                continue
            }
            #expect(error == .emptyHost || error == .invalidHost)
        }

        #expect(SSHDestination.parse(host: "nct4090", port: 0) == .failure(.invalidPort))
        #expect(SSHDestination.parse(host: "nct4090", port: -1) == .failure(.invalidPort))
        #expect(SSHDestination.parse(host: "nct4090", port: 65_536) == .failure(.invalidPort))
        #expect(SSHDestination.parsePortText("22;id") == .failure(.invalidPort))
        #expect(SSHDestination.parsePortText("0") == .failure(.invalidPort))
    }

    @Test("Quotes the destination as one shell word and ends options with --")
    func encodesShellArgumentBoundary() throws {
        guard case .success(let destination) = SSHDestination.parse(host: "alice@nct4090", port: 2222) else {
            Issue.record("expected a valid destination")
            return
        }

        #expect(destination.shellCommand == "ssh -p 2222 -- 'alice@nct4090'")
        #expect(try shellWords(destination.shellCommand) == ["ssh", "-p", "2222", "--", "alice@nct4090"])

        let payload = "a'; echo injected; '\nb"
        #expect(try shellWords(SSHDestination.posixSingleQuoted(payload)) == [payload])
    }

    @Test("Strips IPv6 brackets only from the OpenSSH target")
    func stripsIPv6BracketsForOpenSSH() throws {
        guard case .success(let literal) = SSHDestination.parse(host: "[2001:db8::1]", port: nil),
              case .success(let scoped) = SSHDestination.parse(host: "alice@[fe80::1%en0]", port: 2222) else {
            Issue.record("expected bracketed IPv6 destinations to be saved")
            return
        }

        #expect(literal.host == "[2001:db8::1]")
        #expect(literal.optionTerminatedArguments == ["--", "2001:db8::1"])
        #expect(literal.shellCommand == "ssh -- '2001:db8::1'")
        #expect(try shellWords(literal.shellCommand) == ["ssh", "--", "2001:db8::1"])

        #expect(scoped.host == "alice@[fe80::1%en0]")
        #expect(scoped.optionTerminatedArguments == ["-p", "2222", "--", "alice@fe80::1%en0"])
        #expect(try shellWords(scoped.shellCommand) == ["ssh", "-p", "2222", "--", "alice@fe80::1%en0"])
    }
}

@Suite("SSH collector arguments")
struct SSHCollectorArgumentTests {
    @Test("Passes --, port, and unbracketed IPv6 host to the ssh executable")
    func executesSSHWithExpectedArgv() async throws {
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("tensorbar-argv-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: logURL) }

        let fakeSSH = try makeExecutableScript("""
        #!/bin/sh
        printf '%s\\n' "$@" > "\(logURL.path)"
        echo "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 20.0, 450.0"
        echo "---TENSORBAR_GPUS_DONE---"
        """)
        defer { try? FileManager.default.removeItem(at: fakeSSH) }

        let collector = SSHGPUCollector(sshExecutablePath: fakeSSH.path, connectTimeoutSeconds: 5, commandTimeoutSeconds: 5)

        _ = try await collector.collect(from: ServerConfig(name: "lab", sshHost: "nct4090", port: 2222))
        let hostArgs = try String(contentsOf: logURL, encoding: .utf8).components(separatedBy: .newlines).filter { !$0.isEmpty }
        let sep1 = try #require(hostArgs.firstIndex(of: "--"))
        #expect(hostArgs[hostArgs.index(before: sep1)] == "2222")
        #expect(hostArgs[hostArgs.index(after: sep1)] == "nct4090")
        #expect(!hostArgs[..<sep1].contains("nct4090"))
        #expect(hostArgs.last == NvidiaSMIParser.queryCommand)

        _ = try await collector.collect(from: ServerConfig(name: "lab", sshHost: "alice@[2001:db8::1]", port: 22))
        let ipv6Args = try String(contentsOf: logURL, encoding: .utf8).components(separatedBy: .newlines).filter { !$0.isEmpty }
        let sep2 = try #require(ipv6Args.firstIndex(of: "--"))
        #expect(ipv6Args[ipv6Args.index(after: sep2)] == "alice@2001:db8::1")
        #expect(!ipv6Args.contains("alice@[2001:db8::1]"))
    }

    @Test("Refuses to build argv for an unsafe host or port")
    func refusesUnsafeTarget() {
        let collector = SSHGPUCollector()
        expectCollectorError(.invalidHost) {
            _ = try collector.sshArguments(for: ServerConfig(name: "bad", sshHost: "nct4090; id"))
        }
        expectCollectorError(.invalidPort) {
            _ = try collector.sshArguments(for: ServerConfig(name: "bad", sshHost: "nct4090", port: 0))
        }
    }
}

@Suite("SSH collector output")
struct SSHCollectorOutputTests {
    @Test("Keeps only the leading bytes of a captured stream")
    func limitsCapturedBytes() {
        var buffer = Data()
        CollectedOutputBuffer.append(Data("hello".utf8), to: &buffer, maxBytes: 8)
        CollectedOutputBuffer.append(Data(" world!!".utf8), to: &buffer, maxBytes: 8)
        CollectedOutputBuffer.append(Data("more".utf8), to: &buffer, maxBytes: 8)
        #expect(buffer.count == 8)
        #expect(String(decoding: buffer, as: UTF8.self) == "hello wo")
    }

    @Test("Drains stdout and stderr while the child is still writing")
    func drainsPipesBeforeExit() async throws {
        let line = "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00"
        let script = """
        #!/bin/sh
        printf '%s\\n' '\(line)'
        # Each write is larger than a pipe buffer. Both streams run together, so a reader
        # that waits for exit deadlocks before wait returns.
        head -c 2097152 /dev/zero | tr '\\0' 'x' &
        head -c 2097152 /dev/zero | tr '\\0' 'y' >&2 &
        wait
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let collector = SSHGPUCollector(
            sshExecutablePath: executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 5
        )
        let result = try await collector.collect(from: ServerConfig(name: "lab", sshHost: "nct4090"))
        #expect(result.gpus.count == 1)
        #expect(result.gpus[0].uuid == "GPU-11111111-2222-3333-4444-555555555550")
    }

    @Test("Times out when a grandchild keeps the pipes open after the child exits")
    func timesOutWhenGrandchildHoldsPipes() async throws {
        let holder = try makeGrandchildPipeHolder()
        defer {
            holder.killGrandchild()
            try? FileManager.default.removeItem(at: holder.directory)
        }

        let collector = SSHGPUCollector(
            sshExecutablePath: holder.executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 1
        )
        let readers = SSHReaderLease()

        let started = ContinuousClock.now
        do {
            _ = try await collector.collect(from: ServerConfig(name: "lab", sshHost: "nct4090"), readerLease: readers)
            Issue.record("expected the collection to time out")
        } catch let error as SSHCollectorError {
            guard case .timedOut(let seconds) = error else {
                Issue.record("expected timeout, got \(error)")
                return
            }
            #expect(seconds == 1)
        }

        let elapsed = started.duration(to: ContinuousClock.now)
        #expect(elapsed < .seconds(5))
        // The grandchild is still alive and still holds both pipes. Readers must exit anyway.
        #expect(await readersBecameIdle(readers))
        #expect(readers.isIdle)
    }

    @Test("Cancellation stops pipe readers without waiting for EOF")
    func cancellationStopsPipeReaders() async throws {
        let holder = try makeGrandchildPipeHolder()
        defer {
            holder.killGrandchild()
            try? FileManager.default.removeItem(at: holder.directory)
        }

        let collector = SSHGPUCollector(
            sshExecutablePath: holder.executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 30
        )
        let readers = SSHReaderLease()
        let server = ServerConfig(name: "lab", sshHost: "nct4090")

        let task = Task {
            try await collector.collect(from: server, readerLease: readers)
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("expected cancellation")
        } catch is CancellationError {
        } catch {
            Issue.record("expected cancellation, got \(error)")
        }

        #expect(await readersBecameIdle(readers))
        #expect(readers.isIdle)
    }

    @Test("Cancellation before startup never launches the process")
    func cancellationBeforeStartupDoesNotLaunch() async throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("tensorbar-spawned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }

        let script = """
        #!/bin/sh
        /usr/bin/touch '\(marker.path)'
        exit 0
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let collector = SSHGPUCollector(
            sshExecutablePath: executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 5
        )
        let readers = SSHReaderLease()
        let server = ServerConfig(name: "lab", sshHost: "nct4090")

        let task = Task {
            // Park until cancelled so collect starts with the task already cancelled,
            // covering both pre-registration and pre-launch cancellation.
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await collector.collect(from: server, readerLease: readers)
        }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("expected cancellation")
        } catch is CancellationError {
        } catch {
            Issue.record("expected cancellation, got \(error)")
        }

        // Give a wrongly launched child time to create its marker.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(await readersBecameIdle(readers))
        #expect(readers.isIdle)
    }

    @Test("Keeps GPU telemetry when the process query hangs past the overall deadline")
    func salvageGPUTelemetryWhenSupplementalQueryHangs() async throws {
        let line = "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00"
        let readyFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("tensorbar-salvage-ready-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: readyFile) }

        let script = """
        #!/bin/sh
        printf '%s\\n%s\\n' '\(line)' '\(NvidiaSMIParser.gpusDoneSectionMarker)'
        : > '\(readyFile.path)'
        sleep 30
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let collector = SSHGPUCollector(
            sshExecutablePath: executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 4
        )
        let readers = SSHReaderLease()

        let started = ContinuousClock.now
        let result = try await collector.collect(
            from: ServerConfig(name: "lab", sshHost: "nct4090"),
            readerLease: readers
        )
        let elapsed = started.duration(to: ContinuousClock.now)

        #expect(FileManager.default.fileExists(atPath: readyFile.path))
        #expect(result.gpus.count == 1)
        #expect(result.gpus[0].uuid == "GPU-11111111-2222-3333-4444-555555555550")
        #expect(result.processes.isEmpty)
        // The supplemental section never finished, so the empty list is unknown.
        #expect(result.processQueryStatus == .unavailable)
        #expect(elapsed < .seconds(8))
        #expect(await readersBecameIdle(readers))
        #expect(readers.isIdle)
    }

    @Test("Fails with timedOut if the GPU query itself hangs before printing the completion marker")
    func timesOutWhenGPUQueryHangsBeforeCompletionMarker() async throws {
        let line = "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00"
        let script = """
        #!/bin/sh
        echo '\(line)'
        sleep 30
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let collector = SSHGPUCollector(
            sshExecutablePath: executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 1
        )
        let readers = SSHReaderLease()

        var caughtTimeout = false
        do {
            _ = try await collector.collect(
                from: ServerConfig(name: "lab", sshHost: "nct4090"),
                readerLease: readers
            )
        } catch SSHCollectorError.timedOut(let seconds) {
            caughtTimeout = (seconds == 1)
        }

        #expect(caughtTimeout)
        #expect(await readersBecameIdle(readers))
        #expect(readers.isIdle)
    }

    @Test("Does not leak pipe file descriptors across repeated collections")
    func doesNotLeakFileDescriptorsAcrossRepeatedCollections() async throws {
        let line = "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00"
        let script = """
        #!/bin/sh
        printf '%s\\n%s\\n%s\\n%s\\n0\\n%s\\n' \
          '\(line)' \
          '\(NvidiaSMIParser.gpusDoneSectionMarker)' \
          '\(NvidiaSMIParser.appsSectionMarker)' \
          '\(NvidiaSMIParser.appsStatusSectionMarker)' \
          '\(NvidiaSMIParser.usersSectionMarker)'
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let collector = SSHGPUCollector(
            sshExecutablePath: executable.path,
            connectTimeoutSeconds: 2,
            commandTimeoutSeconds: 5
        )
        let server = ServerConfig(name: "lab", sshHost: "nct4090")

        // Warm up once so any one-time Foundation/GCD descriptors are already open.
        let warmupReaders = SSHReaderLease()
        _ = try await collector.collect(from: server, readerLease: warmupReaders)
        #expect(await readersBecameIdle(warmupReaders))

        let baselineFDs = try countOpenFileDescriptors()

        for _ in 0..<40 {
            let readers = SSHReaderLease()
            let result = try await collector.collect(from: server, readerLease: readers)
            #expect(result.gpus.count == 1)
            #expect(await readersBecameIdle(readers))
        }

        let afterFDs = try countOpenFileDescriptors()
        // A 2-FD-per-run leak would grow by +80; allow small ambient variance from parallel tests.
        #expect(afterFDs - baselineFDs < 10, "Open FDs grew from \(baselineFDs) to \(afterFDs)")
    }
}

private func countOpenFileDescriptors() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
}

private struct GrandchildPipeHolder {
    let executable: URL
    let directory: URL
    let pidURL: URL

    func killGrandchild() {
        guard let text = try? String(contentsOf: pidURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return }
        kill(pid, SIGKILL)
    }
}

private func makeGrandchildPipeHolder() throws -> GrandchildPipeHolder {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("tensorbar-ssh-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let pidURL = directory.appendingPathComponent("grandchild.pid")
    let script = """
    #!/bin/sh
    # Inherit stdout and stderr, then outlive this shell so both pipes stay open.
    sleep 30 &
    echo $! > '\(pidURL.path)'
    exit 0
    """
    let executable = directory.appendingPathComponent("fake-ssh")
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    return GrandchildPipeHolder(executable: executable, directory: directory, pidURL: pidURL)
}

private func readersBecameIdle(_ readers: SSHReaderLease) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !readers.isIdle && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    return readers.isIdle
}

private func makeExecutableScript(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("tensorbar-ssh-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("fake-ssh")
    try source.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private enum ShellWordError: Error {
    case failed(Int32)
}

private func shellWords(_ command: String) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "set -- \(command); for arg in \"$@\"; do printf '%s\\0' \"$arg\"; done"]
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw ShellWordError.failed(process.terminationStatus)
    }
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    var words = String(decoding: data, as: UTF8.self)
        .split(separator: "\0", omittingEmptySubsequences: false)
        .map(String.init)
    if words.last?.isEmpty == true {
        words.removeLast()
    }
    return words
}

private func expectCollectorError(_ expected: SSHCollectorError, _ body: () throws -> Void) {
    do {
        try body()
        Issue.record("expected \(expected)")
    } catch let error as SSHCollectorError {
        switch (expected, error) {
        case (.invalidHost, .invalidHost), (.invalidPort, .invalidPort):
            break
        default:
            Issue.record("expected \(expected), got \(error)")
        }
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

private struct MockCollector: GPUCollector {
    let handler: @Sendable (ServerConfig) async throws -> GPUCollectionResult

    func collect(from server: ServerConfig) async throws -> GPUCollectionResult {
        try await handler(server)
    }
}

private enum MockError: Error, LocalizedError {
    case unreachable
    var errorDescription: String? { "连接超时" }
}

@Suite("GPUStore")
@MainActor
struct GPUStoreTests {
    @Test("Refreshes servers, computes free count, and preserves stale GPUs on error")
    func refreshAndStaleFallback() async throws {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let shouldFail = LockedFlag(false)
        let collector = MockCollector { _ in
            if shouldFail.get() {
                throw MockError.unreachable
            }
            return GPUCollectionResult(
                gpus: [
                    GPUInfo(index: 0, uuid: "GPU-aaaa-0000", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 0, memoryUsedMiB: 20, memoryTotalMiB: 24564),
                    GPUInfo(index: 1, uuid: "GPU-bbbb-1111", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 95, memoryUsedMiB: 20000, memoryTotalMiB: 24564),
                    GPUInfo(index: 2, uuid: "GPU-cccc-2222", name: "NVIDIA GeForce RTX 4090", utilizationPercent: 3, memoryUsedMiB: 400, memoryTotalMiB: 24564)
                ],
                latencyMs: 820
            )
        }

        let freshStore = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { ["nct4090"] }
        )

        // Discovered SSH hosts stay in availableSSHHosts without auto-adding any specific host.
        #expect(freshStore.availableSSHHosts == ["nct4090"])
        #expect(freshStore.servers.isEmpty)

        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")

        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        #expect(store.servers.count == 1)
        #expect(store.servers[0].sshHost == "lab")

        await store.refreshAll()

        #expect(store.totalGPUCount == 3)
        #expect(store.freeGPUCount == 2)
        #expect(store.menuBarText == "2/3 GPU")
        #expect(store.snapshots[0].cudaVisibleDevicesCommand == "CUDA_VISIBLE_DEVICES=GPU-aaaa-0000,GPU-cccc-2222")

        let history = store.history(
            for: store.servers[0].id,
            gpuID: store.snapshots[0].gpus[1].historyKey,
            range: .fiveMinutes
        )
        #expect(history.count == 1)
        #expect(history[0].utilizationPercent == 95)

        let firstSyncTime = store.snapshots[0].lastUpdated
        #expect(firstSyncTime != nil)

        // Simulate transient SSH error:
        // - Historical GPUs & last successful timestamp are retained for reference
        // - Host is marked stale/unknown and excluded from free counts, menu bar text, and copy commands
        shouldFail.set(true)
        await store.refreshAll()

        #expect(store.hasAnyError == true)
        #expect(store.snapshots[0].isStale == true)
        #expect(store.snapshots[0].state.errorMessage == "连接超时")
        #expect(store.snapshots[0].lastUpdated == firstSyncTime)
        #expect(store.snapshots[0].gpus.count == 3)
        #expect(store.snapshots[0].availableGPUs.isEmpty)
        #expect(store.snapshots[0].freeCount == 0)
        #expect(store.snapshots[0].totalCount == 0)
        #expect(store.snapshots[0].cudaVisibleDevicesCommand == nil)
        #expect(store.freeGPUCount == 0)
        #expect(store.totalGPUCount == 0)
        #expect(store.menuBarText == "--")
    }

    @Test("VRAM summary is incomplete when an enabled host is offline")
    func memorySummaryIncompleteWhenAnyEnabledHostOffline() async throws {
        let suiteName = "tensorbar.tests.coverage.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed both hosts up front instead of using addServer, whose fire-and-forget
        // refresh tasks would race the assertions below.
        let configs = [
            ServerConfig(name: "online-host", sshHost: "online-host"),
            ServerConfig(name: "offline-host", sshHost: "offline-host")
        ]
        defaults.set(try JSONEncoder().encode(configs), forKey: "tensorbar.servers.v1")

        let collector = MockCollector { server in
            if server.sshHost == "offline-host" {
                throw MockError.unreachable
            }
            return GPUCollectionResult(
                gpus: [
                    GPUInfo(index: 0, uuid: "GPU-online", name: "A100", utilizationPercent: 10, memoryUsedMiB: 1024, memoryTotalMiB: 81920)
                ],
                latencyMs: 40
            )
        }

        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        #expect(store.servers.count == 2)

        await store.refreshAll()

        let online = store.snapshots.first { $0.config.sshHost == "online-host" }
        let offline = store.snapshots.first { $0.config.sshHost == "offline-host" }

        // The online host alone has full readings…
        #expect(online?.isMemorySummaryComplete == true)
        // …but the fleet total must not claim to be complete while a peer is offline.
        #expect(offline?.state.errorMessage != nil)
        #expect(store.enabledSnapshots.count == 2)
        #expect(store.isMemorySummaryComplete == false)
        #expect(store.measuredTotalMemoryGiB == 80)
        #expect(OverviewSummary.memorySubtitle(
            totalGiB: store.measuredTotalMemoryGiB,
            hasGPUs: store.totalGPUCount > 0,
            isComplete: store.isMemorySummaryComplete
        ) == "of 80 GB total · incomplete")
    }

    @Test("Keys history by GPU UUID so a reordered index never mixes two cards")
    func historyFollowsUUIDAcrossIndexChanges() async throws {
        let suiteName = "tensorbar.tests.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let callCounter = LockedCounter()
        let collector = MockCollector { _ in
            if callCounter.next() == 1 {
                return GPUCollectionResult(
                    gpus: [
                        GPUInfo(index: 0, uuid: "GPU-alpha", name: "A100", utilizationPercent: 90, memoryUsedMiB: 70000, memoryTotalMiB: 81920),
                        GPUInfo(index: 1, uuid: "GPU-beta", name: "A100", utilizationPercent: 10, memoryUsedMiB: 1000, memoryTotalMiB: 81920)
                    ],
                    latencyMs: 50
                )
            }
            // Driver restart reorders the same two physical cards.
            return GPUCollectionResult(
                gpus: [
                    GPUInfo(index: 0, uuid: "GPU-beta", name: "A100", utilizationPercent: 20, memoryUsedMiB: 2000, memoryTotalMiB: 81920),
                    GPUInfo(index: 1, uuid: "GPU-alpha", name: "A100", utilizationPercent: 80, memoryUsedMiB: 60000, memoryTotalMiB: 81920)
                ],
                latencyMs: 50
            )
        }

        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")

        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        let serverID = config.id

        await store.refresh(serverID: serverID)
        await store.refresh(serverID: serverID)

        let alpha = store.history(for: serverID, gpuID: "GPU-alpha", range: .fiveMinutes)
        #expect(alpha.map(\.utilizationPercent) == [90, 80])

        let beta = store.history(for: serverID, gpuID: "GPU-beta", range: .fiveMinutes)
        #expect(beta.map(\.utilizationPercent) == [10, 20])

        // Index is still reported for display, independent of the history key.
        #expect(store.snapshots[0].gpus.map(\.index) == [0, 1])
        #expect(store.snapshots[0].gpus.map(\.historyKey) == ["GPU-beta", "GPU-alpha"])

        // The caller-supplied "now" bounds the window on both ends, matching the
        // chart's fixed x-axis domain.
        let asOf = Date()
        #expect(store.history(for: serverID, gpuID: "GPU-alpha", range: .fiveMinutes, now: asOf).count == 2)
        #expect(store.history(
            for: serverID,
            gpuID: "GPU-alpha",
            range: .fiveMinutes,
            now: asOf.addingTimeInterval(-10 * 60)
        ).isEmpty)
    }

    @Test("Drops older overlapping refresh result even if it finishes after a newer request")
    func dropsOlderOverlappingRefreshResult() async throws {
        let suiteName = "tensorbar.tests.overlap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let callCounter = LockedCounter()
        let releaseFirstRequest = AsyncGate()

        let collector = MockCollector { _ in
            let call = callCounter.next()
            if call == 1 {
                // Simulate a slow older request that ignores cancellation and resolves late
                await releaseFirstRequest.wait()
                return GPUCollectionResult(
                    gpus: [
                        GPUInfo(index: 0, uuid: "GPU-old", name: "RTX 4090", utilizationPercent: 99, memoryUsedMiB: 24000, memoryTotalMiB: 24564)
                    ],
                    latencyMs: 3000
                )
            } else {
                // Newer fast request resolves immediately
                return GPUCollectionResult(
                    gpus: [
                        GPUInfo(index: 0, uuid: "GPU-new", name: "RTX 4090", utilizationPercent: 0, memoryUsedMiB: 100, memoryTotalMiB: 24564)
                    ],
                    latencyMs: 120
                )
            }
        }

        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")

        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        let serverID = config.id

        let slowTask = Task { await store.refreshAll() }
        // Yield so call 1 enters the collector
        try? await Task.sleep(for: .milliseconds(30))

        // Newer targeted refresh finishes first
        await store.refresh(serverID: serverID)
        #expect(store.snapshots[0].gpus.first?.uuid == "GPU-new")
        #expect(store.snapshots[0].gpus.first?.utilizationPercent == 0)

        // Now release the older slow request and let it complete
        await releaseFirstRequest.open()
        await slowTask.value

        // Newer state must NOT be overwritten by the older request
        #expect(store.snapshots[0].gpus.first?.uuid == "GPU-new")
        #expect(store.snapshots[0].gpus.first?.utilizationPercent == 0)
        #expect(store.freeGPUCount == 1)
    }

    @Test("Publishes fast server immediately without waiting for slow server in refreshAll")
    func publishesFastServerImmediately() async throws {
        let suiteName = "tensorbar.tests.immediate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let releaseSlowServer = AsyncGate()
        let fastDone = AsyncGate()

        let collector = MockCollector { server in
            if server.sshHost == "slow-host" {
                await releaseSlowServer.wait()
                return GPUCollectionResult(
                    gpus: [
                        GPUInfo(index: 0, uuid: "GPU-slow", name: "A100", utilizationPercent: 50, memoryUsedMiB: 40000, memoryTotalMiB: 81920)
                    ],
                    latencyMs: 2000
                )
            } else {
                let result = GPUCollectionResult(
                    gpus: [
                        GPUInfo(index: 0, uuid: "GPU-fast", name: "RTX 4090", utilizationPercent: 1, memoryUsedMiB: 100, memoryTotalMiB: 24564)
                    ],
                    latencyMs: 80
                )
                await fastDone.open()
                return result
            }
        }

        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        try await store.addServer(name: "fast-host", sshHost: "fast-host")
        try await store.addServer(name: "slow-host", sshHost: "slow-host")

        let batchTask = Task { await store.refreshAll() }
        await fastDone.wait()
        // Allow MainActor to process fast-host result while slow-host is still blocked
        try? await Task.sleep(for: .milliseconds(30))

        let fastSnapshot = store.snapshots.first { $0.config.sshHost == "fast-host" }
        let slowSnapshot = store.snapshots.first { $0.config.sshHost == "slow-host" }

        #expect(fastSnapshot?.state.isConnected == true)
        #expect(fastSnapshot?.freeCount == 1)
        #expect(slowSnapshot?.state.isLoading == true)

        await releaseSlowServer.open()
        await batchTask.value

        let slowAfter = store.snapshots.first { $0.config.sshHost == "slow-host" }
        #expect(slowAfter?.state.isConnected == true)
    }

    @Test("Does not save a host or port that cannot be executed safely")
    func rejectsUnsafeServerOnSave() async throws {
        let suiteName = "tensorbar.tests.destination.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let collector = MockCollector { _ in
            GPUCollectionResult(gpus: [], latencyMs: 1)
        }
        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )

        #expect(try await store.addServer(name: "bad", sshHost: "nct4090; id") == .invalid)
        #expect(try await store.addServer(name: "bad", sshHost: "ok-host", port: 70_000) == .invalid)
        #expect(store.servers.isEmpty)

        #expect(try await store.addServer(name: " ", sshHost: " lab-01 ", port: 22).isAdded)
        #expect(store.servers.count == 1)
        #expect(store.servers[0].name == "lab-01")
        #expect(store.servers[0].sshHost == "lab-01")
        #expect(store.servers[0].port == 22)
        await store.refreshAll()
    }

    @Test("Does not save a second server for the same normalized SSH target and port")
    func rejectsDuplicateSSHTarget() async throws {
        let suiteName = "tensorbar.tests.duplicate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let collector = MockCollector { _ in
            GPUCollectionResult(
                gpus: [
                    GPUInfo(
                        index: 0,
                        uuid: "GPU-aaaa-0000",
                        name: "NVIDIA GeForce RTX 4090",
                        utilizationPercent: 0,
                        memoryUsedMiB: 20,
                        memoryTotalMiB: 24564
                    )
                ],
                latencyMs: 1
            )
        }
        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )

        #expect(try await store.addServer(name: "First", sshHost: "Lab-01").isAdded)
        #expect(try await store.addServer(name: "Second", sshHost: "lab-01", port: 22) == .duplicate)
        #expect(try await store.addServer(name: "Third", sshHost: " lab-01 ") == .duplicate)
        #expect(try await store.addServer(name: "Custom port", sshHost: "lab-01", port: 2222).isAdded)
        #expect(try await store.addServer(name: "Other user", sshHost: "Alice@lab-01").isAdded)
        #expect(try await store.addServer(name: "Same user", sshHost: "Alice@LAB-01", port: 22) == .duplicate)
        #expect(store.servers.map(\.name) == ["First", "Custom port", "Other user"])
        #expect(store.snapshots.count == 3)
    }

    @Test("Deduplicates omitted port against OpenSSH effective port for custom-port alias")
    func deduplicatesUsingOpenSSHEffectivePort() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tensorbar-ssh-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config")
        let configText = """
        Host custom-gpu
            HostName 10.0.0.5
            Port 10708
        """
        try configText.write(to: configURL, atomically: true, encoding: .utf8)

        #expect(try await SSHConfigParser.resolveEffectivePortAsync(
            for: "custom-gpu",
            configURL: configURL
        ) == 10708)
        #expect(try await SSHConfigParser.resolveEffectivePortAsync(
            for: "unlisted-host",
            configURL: configURL
        ) == 22)

        let collector = MockCollector { _ in
            GPUCollectionResult(gpus: [], latencyMs: 1)
        }

        // Case 1: Add alias with omitted port first -> explicit 10708 is duplicate, explicit 22 is distinct.
        let suiteA = "tensorbar.tests.effectiveport.a.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        defer { defaultsA.removePersistentDomain(forName: suiteA) }

        let storeA = GPUStore(
            collector: collector,
            userDefaults: defaultsA,
            sshHostsProvider: { ["custom-gpu"] },
            sshPortResolver: { try await SSHConfigParser.resolveEffectivePortAsync(for: $0, configURL: configURL) }
        )

        #expect(try await storeA.addServer(name: "Alias", sshHost: "custom-gpu").isAdded)
        #expect(try await storeA.addServer(name: "Explicit 10708", sshHost: "custom-gpu", port: 10708) == .duplicate)
        #expect(try await storeA.addServer(name: "Explicit 22", sshHost: "custom-gpu", port: 22).isAdded)
        #expect(try await storeA.addServer(name: "Explicit 22 dup", sshHost: "custom-gpu", port: 22) == .duplicate)
        #expect(storeA.servers.map(\.name) == ["Alias", "Explicit 22"])

        // Case 2: Add explicit 10708 first -> omitted port is recognized as duplicate; explicit 22 is allowed.
        let suiteB = "tensorbar.tests.effectiveport.b.\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        defer { defaultsB.removePersistentDomain(forName: suiteB) }

        let storeB = GPUStore(
            collector: collector,
            userDefaults: defaultsB,
            sshHostsProvider: { ["custom-gpu"] },
            sshPortResolver: { try await SSHConfigParser.resolveEffectivePortAsync(for: $0, configURL: configURL) }
        )

        #expect(try await storeB.addServer(name: "Explicit 10708", sshHost: "custom-gpu", port: 10708).isAdded)
        #expect(try await storeB.addServer(name: "Alias", sshHost: "custom-gpu") == .duplicate)
        #expect(try await storeB.addServer(name: "Explicit 22", sshHost: "custom-gpu", port: 22).isAdded)
        #expect(storeB.servers.map(\.name) == ["Explicit 10708", "Explicit 22"])
        #expect(storeA.snapshots.count == 2)
        #expect(storeB.snapshots.count == 2)
    }

    @Test("Keeps an unavailable process query distinct from an empty process list")
    func surfacesUnavailableProcessQuery() async throws {
        let suiteName = "tensorbar.tests.processstatus.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")

        let collector = MockCollector { _ in
            GPUCollectionResult(
                gpus: [
                    GPUInfo(index: 0, uuid: "GPU-aaaa-0000", name: "A100", utilizationPercent: 0, memoryUsedMiB: 20, memoryTotalMiB: 81920)
                ],
                processes: [],
                processQueryStatus: .unavailable,
                latencyMs: 30
            )
        }
        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )

        await store.refreshAll()

        #expect(store.snapshots.count == 1)
        #expect(store.snapshots[0].processes.isEmpty)
        #expect(store.snapshots[0].processQueryStatus == .unavailable)
    }

    @Test("Leaves the add form retryable when ssh -G cannot resolve the port")
    func reportsUnresolvedPort() async throws {
        let suiteName = "tensorbar.tests.unresolved.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = GPUStore(
            collector: MockCollector { _ in GPUCollectionResult(gpus: [], latencyMs: 1) },
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in throw SSHPortResolutionError.timedOut }
        )

        #expect(try await store.addServer(name: "lab", sshHost: "lab") == .unresolvedPort)
        #expect(store.servers.isEmpty)
    }

    @Test("Cancelling the add task stops resolving and saves nothing")
    func cancelsPendingAdd() async throws {
        let suiteName = "tensorbar.tests.canceladd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = GPUStore(
            collector: MockCollector { _ in GPUCollectionResult(gpus: [], latencyMs: 1) },
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in
                try await Task.sleep(for: .seconds(30))
                return 22
            }
        )

        let task = Task { try await store.addServer(name: "lab", sshHost: "lab") }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("expected cancellation")
        } catch is CancellationError {
        }
        #expect(store.servers.isEmpty)
    }

    @Test("Concurrent adds for the same target save only one server")
    func concurrentAddsDeduplicateToSingleServer() async throws {
        let suiteName = "tensorbar.tests.concurrentadd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let enteredFirst = AsyncGate()
        let enteredSecond = AsyncGate()
        let release = AsyncGate()
        let callCounter = LockedCounter()

        let store = GPUStore(
            collector: MockCollector { _ in GPUCollectionResult(gpus: [], latencyMs: 1) },
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in
                let call = callCounter.next()
                if call == 1 {
                    await enteredFirst.open()
                } else if call == 2 {
                    await enteredSecond.open()
                }
                await release.wait()
                return 10708
            }
        )

        let firstTask = Task { try await store.addServer(name: "First", sshHost: "custom-gpu") }
        let secondTask = Task { try await store.addServer(name: "Second", sshHost: "CUSTOM-GPU") }

        await enteredFirst.wait()
        await enteredSecond.wait()
        await release.open()

        let firstOutcome = try await firstTask.value
        let secondOutcome = try await secondTask.value
        let outcomes = [firstOutcome, secondOutcome]

        #expect(outcomes.filter(\.isAdded).count == 1)
        #expect(outcomes.filter { $0 == .duplicate }.count == 1)
        #expect(store.servers.count == 1)
    }

    @Test("Cancelling right as port resolution returns still saves nothing")
    func cancelsAddEvenWhenResolverIgnoresCancellationAndSucceeds() async throws {
        let suiteName = "tensorbar.tests.cancelrace.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let enteredResolver = AsyncGate()
        let releaseResolver = AsyncGate()

        let store = GPUStore(
            collector: MockCollector { _ in GPUCollectionResult(gpus: [], latencyMs: 1) },
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in
                await enteredResolver.open()
                // Intentionally ignore Task cancellation and return a valid port.
                await releaseResolver.wait()
                return 10708
            }
        )

        let task = Task { try await store.addServer(name: "lab", sshHost: "lab") }
        await enteredResolver.wait()
        task.cancel()
        await releaseResolver.open()

        do {
            let outcome = try await task.value
            Issue.record("expected CancellationError, got \(outcome)")
        } catch is CancellationError {
        }
        #expect(store.servers.isEmpty)
    }

    @Test("Persists welcome screen on launch preference")
    func welcomeOnLaunchPreference() {
        let suiteName = "tensorbar.tests.welcome.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = GPUStore(
            collector: MockCollector { _ in GPUCollectionResult(gpus: [], latencyMs: 10) },
            userDefaults: defaults,
            sshHostsProvider: { [] }
        )
        #expect(store.showWelcomeOnLaunch == true)

        store.setShowWelcomeOnLaunch(false)
        #expect(store.showWelcomeOnLaunch == false)

        let reloaded = GPUStore(
            collector: MockCollector { _ in GPUCollectionResult(gpus: [], latencyMs: 10) },
            userDefaults: defaults,
            sshHostsProvider: { [] }
        )
        #expect(reloaded.showWelcomeOnLaunch == false)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool) { self.value = initial }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

@Suite("Process details")
struct ProcessDetailsTests {
    private static let gpus = """
    0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 100, 16076, 24564, 67, 359.0, 450.0
    ---TENSORBAR_GPUS_DONE---
    """

    @Test("Parses elapsed time, command, and login-user ownership")
    func parsesPSDetails() throws {
        let sample = Self.gpus + """

        ---TENSORBAR_APPS---
        GPU-11111111-2222-3333-4444-555555555550, 100, /usr/bin/python, 8000
        GPU-11111111-2222-3333-4444-555555555550, 200, /usr/bin/python, 4000
        GPU-11111111-2222-3333-4444-555555555550, 300, /usr/bin/python, 2000
        ---TENSORBAR_APPS_STATUS---
        0
        ---TENSORBAR_USERS---
        ME alice
        100 alice                              9240 python train.py --token abc123 --lr 0.1
        200 bob                                  60 python evaluate.py API_KEY=zzz
        """
        let snapshot = try NvidiaSMIParser.parseSnapshot(sample)
        let byPID = Dictionary(uniqueKeysWithValues: snapshot.processes.map { ($0.pid, $0) })
        #expect(byPID[100]?.elapsedSeconds == 9240)
        #expect(byPID[100]?.elapsedLabel == "2h 34m")
        #expect(byPID[100]?.command == "python train.py --token *** --lr 0.1")
        #expect(byPID[100]?.displayName == "train.py")
        #expect(byPID[100]?.isOwnedByLoginUser == true)
        #expect(byPID[200]?.isOwnedByLoginUser == false)
        #expect(byPID[200]?.command == "python evaluate.py API_KEY=***")
        // Not visible to ps: ownership is unknown, not "not mine".
        #expect(byPID[300]?.isOwnedByLoginUser == nil)
        #expect(byPID[300]?.command == nil)
    }

    @Test("Falls back to pid/user-only ps output")
    func legacyPS() throws {
        let sample = Self.gpus + """

        ---TENSORBAR_APPS---
        GPU-11111111-2222-3333-4444-555555555550, 100, /usr/bin/python, 8000
        ---TENSORBAR_APPS_STATUS---
        0
        ---TENSORBAR_USERS---
        100 alice
        """
        let process = try #require(try NvidiaSMIParser.parseSnapshot(sample).processes.first)
        #expect(process.username == "alice")
        #expect(process.elapsedSeconds == nil)
        #expect(process.command == nil)
        #expect(process.isOwnedByLoginUser == nil)
        #expect(process.displayName == "python")
    }

    @Test("Only exposes livePIDs when ps finished and emitted its completion marker")
    func livePIDsRequiresCompletionMarker() throws {
        let base = Self.gpus + """

        ---TENSORBAR_APPS---
        ---TENSORBAR_APPS_STATUS---
        0
        ---TENSORBAR_USERS---
        ME alice
        100 alice
        """
        let truncated = try NvidiaSMIParser.parseSnapshot(base)
        #expect(truncated.livePIDs == nil)

        let complete = try NvidiaSMIParser.parseSnapshot(base + "\n---TENSORBAR_USERS_DONE---\n")
        #expect(complete.livePIDs == [100])
    }
}

@Suite("Demo mode")
struct DemoModeTests {
    @Test("Builds isolated demo store that refreshes offline with GPUs, processes, and history")
    @MainActor
    func buildsDemoStore() async {
        let store = GPUStore.makeDemo()
        #expect(store.showWelcomeOnLaunch == false)
        #expect(!store.servers.isEmpty)
        await store.refreshAll()
        #expect(store.totalGPUCount > 0)
        #expect(store.hasAnyConnectedServer)
        let firstServer = store.snapshots[0]
        #expect(!firstServer.gpus.isEmpty)
        #expect(!firstServer.processes.isEmpty)
        #expect(!store.history(for: firstServer.id, gpuID: firstServer.gpus[0].historyKey, range: .oneHour).isEmpty)
    }
}

@Suite("GPU Watch")
struct GPUWatchTests {
    private let server = UUID()

    private func sample(
        util: Int, usedMiB: Int,
        processes: [GPUProcessInfo] = [],
        status: GPUProcessQueryStatus = .available,
        livePIDs: Set<Int>? = nil
    ) -> ServerSample {
        ServerSample(
            gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: util, memoryUsedMiB: usedMiB, memoryTotalMiB: 24576)],
            processes: processes,
            processQueryStatus: status,
            livePIDs: livePIDs,
            updatedAt: Date(),
            latencyMs: 10
        )
    }

    private func mine(_ pid: Int, elapsed: Int = 600) -> GPUProcessInfo {
        GPUProcessInfo(pid: pid, gpuUUID: "GPU-W0", gpuIndex: 0, username: "me",
                       processName: "python", usedMemoryMiB: 1000,
                       elapsedSeconds: elapsed, command: "python train.py", isOwnedByLoginUser: true)
    }

    private func run(_ engine: inout GPUWatchEngine, _ s: ServerSample, _ settings: GPUWatchSettings, serverID: UUID? = nil) -> [GPUWatchEvent] {
        engine.evaluate(serverID: serverID ?? server, serverName: "lab", sample: s, settings: settings)
    }

    private func watching(_ rules: GPUWatchRule...) -> GPUWatchSettings {
        GPUWatchSettings(isEnabled: true, rules: rules)
    }

    @Test("Idle fires once after busy -> idle held for N samples, ignoring startup idle and one-sample dips")
    func idleEdge() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .gpuIdle, confirmSamples: 2))
        // Already idle at launch: silent.
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
        // Busy -> one-sample dip -> busy: does not fire.
        #expect(run(&engine, sample(util: 90, usedMiB: 20000), settings).isEmpty)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
        #expect(run(&engine, sample(util: 90, usedMiB: 20000), settings).isEmpty)
        // Busy -> two consecutive idle samples: fires once, no repeat.
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
        let fired = run(&engine, sample(util: 0, usedMiB: 10), settings)
        #expect(fired.map(\.kind) == [.gpuIdle])
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
    }

    @Test("My process exit fires after confirmation; others' processes and missing data do not")
    func processExit() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 2))
        let other = GPUProcessInfo(pid: 9, gpuUUID: "GPU-W0", gpuIndex: 0, username: "bob",
                                   processName: "python", isOwnedByLoginUser: false)
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [mine(100), other]), settings)

        // Listing failed: absence proves nothing.
        #expect(run(&engine, sample(util: 90, usedMiB: 1000, status: .unavailable), settings).isEmpty)
        #expect(run(&engine, sample(util: 90, usedMiB: 1000, status: .unavailable), settings).isEmpty)

        // Gone for one sample: not yet. Gone for two: fires.
        #expect(run(&engine, sample(util: 0, usedMiB: 10, processes: [other]), settings).isEmpty)
        let events = run(&engine, sample(util: 0, usedMiB: 10, processes: [other]), settings)
        #expect(events.count == 1)
        #expect(events.first?.kind == .processExit)
        #expect(events.first?.body.contains("PID 100") == true)
        #expect(events.first?.pid == 100)
        #expect(events.first?.gpuIndexes == [0])
        // The other user's process leaving never notifies.
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
    }

    @Test("Reused PID with a smaller elapsed time counts as the old process exiting")
    func pidReuse() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 2))
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [mine(100, elapsed: 5000)]), settings)
        let events = run(&engine, sample(util: 90, usedMiB: 1000, processes: [mine(100, elapsed: 30)]), settings)
        #expect(events.map(\.kind) == [.processExit])
    }

    @Test("Disabled settings are silent and clear the baseline")
    func disabled() {
        var engine = GPUWatchEngine()
        var settings = watching(GPUWatchRule(kind: .gpuIdle, confirmSamples: 1))
        _ = run(&engine, sample(util: 90, usedMiB: 20000), settings)
        settings.isEnabled = false
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
        settings.isEnabled = true
        // Baseline was cleared, so an already-idle GPU does not fire on re-enable.
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).isEmpty)
    }

    @Test("Version 1 global switches migrate into equivalent rules")
    func legacyMigration() throws {
        let json = #"{"isEnabled":true,"notifyGPUIdle":false,"notifyVRAMFree":true,"vramFreeThresholdGiB":60,"notifyMyProcessExit":true,"confirmSamples":99}"#
        let decoded = try JSONDecoder().decode(GPUWatchSettings.self, from: Data(json.utf8))
        #expect(decoded.isEnabled)
        #expect(decoded.rules.map(\.kind) == [.gpuIdle, .vramFree, .processExit])
        #expect(decoded.rules.map(\.isEnabled) == [false, true, true])
        #expect(decoded.rules[1].vramFreeThresholdGiB == 60)
        #expect(decoded.rules.allSatisfy { $0.confirmSamples == 5 })
        #expect(!decoded.quietHours.isEnabled)

        // Re-encoding writes the new shape, which decodes back unchanged.
        let roundTrip = try JSONDecoder().decode(GPUWatchSettings.self, from: JSONEncoder().encode(decoded))
        #expect(roundTrip == decoded)
    }

    @Test("A rule scoped to one host ignores other hosts")
    func hostScope() {
        var engine = GPUWatchEngine()
        let other = UUID()
        let settings = watching(GPUWatchRule(kind: .gpuIdle, serverID: server, confirmSamples: 1))
        _ = run(&engine, sample(util: 90, usedMiB: 20000), settings, serverID: other)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings, serverID: other).isEmpty)
        _ = run(&engine, sample(util: 90, usedMiB: 20000), settings)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), settings).map(\.kind) == [.gpuIdle])
    }

    @Test("VRAM rule checks threshold and only reports scoped GPUs")
    func gpuScope() {
        func twoGPUs(usedMiB: Int) -> ServerSample {
            ServerSample(
                gpus: [
                    GPUInfo(index: 0, uuid: "G0", name: "A100", utilizationPercent: 50, memoryUsedMiB: usedMiB, memoryTotalMiB: 81920),
                    GPUInfo(index: 1, uuid: "G1", name: "A100", utilizationPercent: 50, memoryUsedMiB: usedMiB, memoryTotalMiB: 81920)
                ],
                processes: [], processQueryStatus: .available, updatedAt: Date(), latencyMs: 1
            )
        }
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .vramFree, gpuIndexes: [1], vramFreeThresholdGiB: 60, confirmSamples: 1))
        // ~11.6 GB free (below 60 GB threshold) -> armed, silent.
        #expect(run(&engine, twoGPUs(usedMiB: 70000), settings).isEmpty)
        // ~50.7 GB free (still below 60 GB threshold) -> silent.
        #expect(run(&engine, twoGPUs(usedMiB: 30000), settings).isEmpty)
        // ~70.2 GB free (above 60 GB threshold) -> fires only for scoped GPU 1.
        let events = run(&engine, twoGPUs(usedMiB: 10000), settings)
        #expect(events.count == 1)
        #expect(events.first?.kind == .vramFree)
        #expect(events.first?.gpuIndexes == [1])
    }

    @Test("Process exit rules can filter by command keyword")
    func commandKeyword() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, commandKeyword: "TRAIN_LLM", confirmSamples: 1))
        let llm = GPUProcessInfo(pid: 1, gpuUUID: "GPU-W0", gpuIndex: 0, username: "me", processName: "python",
                                 elapsedSeconds: 100, command: "deepspeed train_llm.py --zero 2", isOwnedByLoginUser: true)
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [llm, mine(2)]), settings)
        let events = run(&engine, sample(util: 0, usedMiB: 10), settings)
        #expect(events.map(\.pid) == [1])
    }

    @Test("Editing a rule re-baselines it")
    func editRebaselines() {
        var engine = GPUWatchEngine()
        var rule = GPUWatchRule(kind: .gpuIdle, confirmSamples: 1)
        _ = run(&engine, sample(util: 90, usedMiB: 20000), watching(rule))
        rule.confirmSamples = 2
        // The edited rule never saw the GPU busy, so idle is the starting state.
        #expect(run(&engine, sample(util: 0, usedMiB: 10), watching(rule)).isEmpty)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), watching(rule)).isEmpty)
    }

    @Test("Each rule fires independently")
    func multipleRules() {
        var engine = GPUWatchEngine()
        let settings = watching(
            GPUWatchRule(kind: .gpuIdle, confirmSamples: 1),
            GPUWatchRule(isEnabled: false, kind: .gpuIdle, confirmSamples: 1),
            GPUWatchRule(kind: .vramFree, vramFreeThresholdGiB: 20, confirmSamples: 1)
        )
        _ = run(&engine, sample(util: 90, usedMiB: 20000), settings)
        let events = run(&engine, sample(util: 0, usedMiB: 10), settings)
        #expect(events.map(\.kind) == [.gpuIdle, .vramFree])
    }

    @Test("Quiet hours handle same-day and overnight windows")
    func quietHours() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: minute))!
        }
        let night = GPUWatchQuietHours(isEnabled: true, startMinute: 22 * 60, endMinute: 7 * 60)
        #expect(night.contains(at(23), calendar: calendar))
        #expect(night.contains(at(3), calendar: calendar))
        #expect(!night.contains(at(7), calendar: calendar))
        #expect(!night.contains(at(12), calendar: calendar))

        let morning = GPUWatchQuietHours(isEnabled: true, startMinute: 0, endMinute: 8 * 60)
        #expect(morning.contains(at(0), calendar: calendar))
        #expect(morning.contains(at(7, 59), calendar: calendar))
        #expect(!morning.contains(at(8), calendar: calendar))

        #expect(!GPUWatchQuietHours(isEnabled: false).contains(at(3), calendar: calendar))
        #expect(!GPUWatchQuietHours(isEnabled: true, startMinute: 60, endMinute: 60).contains(at(1), calendar: calendar))
    }

    @Test("Notification target round-trips through userInfo")
    func targetUserInfo() {
        let target = GPUWatchTarget(serverID: server, gpuIndexes: [2, 3])
        let info = target.userInfo.reduce(into: [AnyHashable: Any]()) { $0[$1.key] = $1.value }
        #expect(GPUWatchTarget(userInfo: info) == target)
        #expect(GPUWatchTarget(userInfo: [:]) == nil)
    }

    @Test("GPU index lists collapse consecutive runs")
    func indexFormatting() {
        #expect(GPUWatchRule.formatIndexes([3, 0, 1, 2, 6]) == "0–3, 6")
        #expect(GPUWatchRule.formatIndexes([0, 1]) == "0, 1")
        #expect(GPUWatchRule.formatIndexes([]) == "")
    }

    @Test("Distinguishes releasing GPU from actually exiting via livePIDs")
    func releasedGPUvsExited() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 1))
        let p1 = mine(100)
        let p2 = mine(101)
        _ = run(&engine, ServerSample(
            gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: 90, memoryUsedMiB: 1000, memoryTotalMiB: 24576)],
            processes: [p1, p2],
            processQueryStatus: .available,
            livePIDs: [100, 101, 999],
            updatedAt: Date(),
            latencyMs: 10
        ), settings)

        // PID 100 is still alive in ps (only released GPU); PID 101 is gone from ps (truly exited).
        let events = run(&engine, ServerSample(
            gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: 0, memoryUsedMiB: 10, memoryTotalMiB: 24576)],
            processes: [],
            processQueryStatus: .available,
            livePIDs: [100, 999],
            updatedAt: Date(),
            latencyMs: 10
        ), settings)

        let byPID = Dictionary(uniqueKeysWithValues: events.compactMap { e in e.pid.map { ($0, e) } })
        #expect(byPID[100]?.title == "Your process train.py released GPU")
        #expect(byPID[101]?.title == "Your process train.py exited")
    }

    @Test("A sample where the PID is still alive in ps does not count toward exit confirmation")
    func aliveSampleDoesNotCountTowardExitConfirmation() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 2))

        func makeSample(processes: [GPUProcessInfo], livePIDs: Set<Int>?) -> ServerSample {
            ServerSample(
                gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: 0, memoryUsedMiB: 10, memoryTotalMiB: 24576)],
                processes: processes,
                processQueryStatus: .available,
                livePIDs: livePIDs,
                updatedAt: Date(),
                latencyMs: 10
            )
        }

        // Track PID 100 on GPU.
        _ = run(&engine, makeSample(processes: [mine(100)], livePIDs: [100, 999]), settings)
        // Two samples off GPU while still alive in ps -> reports released GPU, stays tracked.
        #expect(run(&engine, makeSample(processes: [], livePIDs: [100, 999]), settings).isEmpty)
        let released = run(&engine, makeSample(processes: [], livePIDs: [100, 999]), settings)
        #expect(released.map(\.title) == ["Your process train.py released GPU"])

        // Another alive sample, then first sample absent from ps: must NOT fire exited yet.
        #expect(run(&engine, makeSample(processes: [], livePIDs: [100, 999]), settings).isEmpty)
        #expect(run(&engine, makeSample(processes: [], livePIDs: [999]), settings).isEmpty)
        // Second consecutive complete ps sample missing PID 100 -> fires exited.
        let exited = run(&engine, makeSample(processes: [], livePIDs: [999]), settings)
        #expect(exited.map(\.title) == ["Your process train.py exited"])
    }

    @Test("A process that releases the GPU is still reported when it later exits")
    func releasedThenExits() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 2))
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [mine(100)], livePIDs: [100, 999]), settings)

        // Still alive in `ps` but no longer on the GPU: report the release once, keep tracking.
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [100, 999]), settings).isEmpty)
        let released = run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [100, 999]), settings)
        #expect(released.map(\.title) == ["Your process train.py released GPU"])
        // Still alive on later refreshes: no duplicate release alert.
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [100, 999]), settings).isEmpty)
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [100, 999]), settings).isEmpty)

        // Now gone from `ps` too: the real exit is reported, once.
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [999]), settings).isEmpty)
        let exited = run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [999]), settings)
        #expect(exited.map(\.title) == ["Your process train.py exited"])
        #expect(exited.first?.pid == 100)
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [999]), settings).isEmpty)
    }

    @Test("A released process that returns to the GPU can report a fresh release later")
    func reacquiredGPUAfterRelease() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 1))
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [mine(100)], livePIDs: [100]), settings)
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [100]), settings).map(\.title)
            == ["Your process train.py released GPU"])

        // Back on the GPU: not a PID reuse, and the release alert can fire again later.
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [mine(100)], livePIDs: [100]), settings)
        #expect(run(&engine, sample(util: 0, usedMiB: 10, livePIDs: [100]), settings).map(\.title)
            == ["Your process train.py released GPU"])
    }

    @Test("PID reused by another user notifies old job exit and never tracks the new owner")
    func pidReusedByOtherUser() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 1))
        let myJob = GPUProcessInfo(
            pid: 100, gpuUUID: "GPU-W0", gpuIndex: 0, username: "me",
            processName: "python", usedMemoryMiB: 1000,
            elapsedSeconds: nil, command: "python my-job.py", isOwnedByLoginUser: true
        )
        let otherJob = GPUProcessInfo(
            pid: 100, gpuUUID: "GPU-W0", gpuIndex: 0, username: "bob",
            processName: "python", usedMemoryMiB: 1000,
            elapsedSeconds: nil, command: "python other-job.py", isOwnedByLoginUser: false
        )
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [myJob]), settings)

        // Same PID now belongs to bob: must report my-job exited and NOT track other-job.
        let reused = run(&engine, sample(util: 90, usedMiB: 1000, processes: [otherJob]), settings)
        #expect(reused.count == 1)
        #expect(reused.first?.title == "Your process my-job.py exited")

        // When bob's process later leaves, no alert should fire.
        #expect(run(&engine, sample(util: 0, usedMiB: 10, processes: []), settings).isEmpty)
    }

    @Test("Temporarily unknown owner for the same GPU PID keeps tracking without false exit")
    func unknownOwnerKeepsTracking() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 1))
        let myJob = mine(100, elapsed: 600)
        let unknownOwnerSamePID = GPUProcessInfo(
            pid: 100, gpuUUID: "GPU-W0", gpuIndex: 0, username: nil,
            processName: "python", usedMemoryMiB: 1000,
            elapsedSeconds: nil, command: nil, isOwnedByLoginUser: nil
        )

        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [myJob]), settings)
        // Owner missing for one tick (e.g. ps failed): must NOT report exit.
        #expect(run(&engine, sample(util: 90, usedMiB: 1000, processes: [unknownOwnerSamePID]), settings).isEmpty)

        // When the PID actually leaves on a later tick, the preserved tracked entry still fires.
        let events = run(&engine, ServerSample(
            gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: 0, memoryUsedMiB: 10, memoryTotalMiB: 24576)],
            processes: [],
            processQueryStatus: .available,
            livePIDs: [999],
            updatedAt: Date(),
            latencyMs: 10
        ), settings)
        #expect(events.map(\.pid) == [100])
        #expect(events.first?.title == "Your process train.py exited")
    }

    @Test("PID reused by the same user fires old exit and tracks the new process")
    func pidReusedBySameUser() {
        var engine = GPUWatchEngine()
        let settings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 1))
        let oldJob = GPUProcessInfo(
            pid: 100, gpuUUID: "GPU-W0", gpuIndex: 0, username: "me",
            processName: "python", usedMemoryMiB: 1000,
            elapsedSeconds: 5000, command: "python first.py", isOwnedByLoginUser: true
        )
        let newJob = GPUProcessInfo(
            pid: 100, gpuUUID: "GPU-W0", gpuIndex: 0, username: "me",
            processName: "python", usedMemoryMiB: 1000,
            elapsedSeconds: 10, command: "python second.py", isOwnedByLoginUser: true
        )
        _ = run(&engine, sample(util: 90, usedMiB: 1000, processes: [oldJob]), settings)
        let firstExit = run(&engine, sample(util: 90, usedMiB: 1000, processes: [newJob]), settings)
        #expect(firstExit.map(\.title) == ["Your process first.py exited"])

        let secondExit = run(&engine, ServerSample(
            gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: 0, memoryUsedMiB: 10, memoryTotalMiB: 24576)],
            processes: [],
            processQueryStatus: .available,
            livePIDs: [999],
            updatedAt: Date(),
            latencyMs: 10
        ), settings)
        #expect(secondExit.map(\.title) == ["Your process second.py exited"])
    }

    @Test("Unknown telemetry and unavailable process queries reset consecutive confirmation but keep baseline")
    func unknownBreaksConfirmation() {
        var engine = GPUWatchEngine()
        let idleSettings = watching(GPUWatchRule(kind: .gpuIdle, confirmSamples: 2))
        let unknownGPU = ServerSample(
            gpus: [GPUInfo(index: 0, uuid: "GPU-W0", name: "RTX", utilizationPercent: nil, memoryUsedMiB: nil, memoryTotalMiB: 24576)],
            processes: [],
            processQueryStatus: .available,
            updatedAt: Date(),
            latencyMs: 10
        )

        // busy -> idle (1) -> unknown (resets streak, keeps armed) -> idle (1, silent) -> idle (2, fires)
        _ = run(&engine, sample(util: 90, usedMiB: 20000), idleSettings)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), idleSettings).isEmpty)
        #expect(run(&engine, unknownGPU, idleSettings).isEmpty)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), idleSettings).isEmpty)
        #expect(run(&engine, sample(util: 0, usedMiB: 10), idleSettings).map(\.kind) == [.gpuIdle])

        // Process exit: seen -> absent (1) -> unavailable (resets misses, keeps tracked) -> absent (1, silent) -> absent (2, fires)
        var procEngine = GPUWatchEngine()
        let procSettings = watching(GPUWatchRule(kind: .processExit, confirmSamples: 2))
        _ = run(&procEngine, sample(util: 90, usedMiB: 1000, processes: [mine(100)]), procSettings)
        #expect(run(&procEngine, sample(util: 0, usedMiB: 10, processes: []), procSettings).isEmpty)
        #expect(run(&procEngine, sample(util: 0, usedMiB: 10, processes: [], status: .unavailable), procSettings).isEmpty)
        #expect(run(&procEngine, sample(util: 0, usedMiB: 10, processes: []), procSettings).isEmpty)
        #expect(run(&procEngine, sample(util: 0, usedMiB: 10, processes: []), procSettings).map(\.kind) == [.processExit])
    }
}

@Suite("GPU Watch store integration")
@MainActor
struct GPUWatchStoreTests {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _busy = true
        var busy: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _busy }
            set { lock.lock(); _busy = newValue; lock.unlock() }
        }
    }

    private func makeStore(defaults: UserDefaults, state: Box, now: Date) throws -> GPUStore {
        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")
        let collector = MockCollector { _ in
            let busy = state.busy
            return GPUCollectionResult(
                gpus: [GPUInfo(index: 0, uuid: "G0", name: "RTX", utilizationPercent: busy ? 90 : 0,
                               memoryUsedMiB: busy ? 20000 : 10, memoryTotalMiB: 24576)],
                processQueryStatus: .available,
                latencyMs: 1
            )
        }
        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 },
            clock: { now }
        )
        store.setWatchSettings(GPUWatchSettings(isEnabled: true, rules: [GPUWatchRule(kind: .gpuIdle, confirmSamples: 1)]))
        return store
    }

    @Test("Alerts are recorded, persisted, and delivered")
    func recordsAndDelivers() async throws {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = Box()
        let store = try makeStore(defaults: defaults, state: state, now: Date())
        var delivered: [GPUWatchRecord] = []
        store.onWatchAlerts = { delivered += $0 }

        await store.refreshAll()
        state.busy = false
        await store.refreshAll()

        #expect(delivered.count == 1)
        #expect(store.watchHistory.count == 1)
        #expect(store.watchHistory.first?.wasSilenced == false)
        #expect(store.watchHistory.first?.target == GPUWatchTarget(serverID: store.servers[0].id, gpuIndexes: [0]))
        #expect(store.unreadWatchCount == 1)
        store.markWatchHistorySeen()
        #expect(store.unreadWatchCount == 0)

        let reloaded = GPUStore(collector: MockCollector { _ in throw MockError.unreachable },
                                userDefaults: defaults, sshHostsProvider: { [] })
        #expect(reloaded.watchHistory.map(\.id) == store.watchHistory.map(\.id))
        store.clearWatchHistory()
        #expect(store.watchHistory.isEmpty)
    }

    @Test("Quiet hours record alerts without delivering banners")
    func quietHoursSilence() async throws {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = Box()
        let now = Calendar.current.date(bySettingHour: 3, minute: 0, second: 0, of: Date())!
        let store = try makeStore(defaults: defaults, state: state, now: now)
        var settings = store.watchSettings
        settings.quietHours = GPUWatchQuietHours(isEnabled: true, startMinute: 0, endMinute: 8 * 60)
        store.setWatchSettings(settings)
        var delivered: [GPUWatchRecord] = []
        store.onWatchAlerts = { delivered += $0 }

        await store.refreshAll()
        state.busy = false
        await store.refreshAll()

        #expect(delivered.isEmpty)
        #expect(store.watchHistory.count == 1)
        #expect(store.watchHistory.first?.wasSilenced == true)
    }

    @Test("SSH collection failure resets consecutive confirmation while keeping armed baseline")
    func sshFailureBreaksConfirmation() async throws {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let busyFlag = LockedFlag(true)
        let failFlag = LockedFlag(false)
        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")

        let collector = MockCollector { _ in
            if failFlag.get() { throw MockError.unreachable }
            let busy = busyFlag.get()
            return GPUCollectionResult(
                gpus: [GPUInfo(index: 0, uuid: "G0", name: "RTX", utilizationPercent: busy ? 90 : 0,
                               memoryUsedMiB: busy ? 20000 : 10, memoryTotalMiB: 24576)],
                processQueryStatus: .available,
                latencyMs: 1
            )
        }
        let store = GPUStore(
            collector: collector,
            userDefaults: defaults,
            sshHostsProvider: { [] },
            sshPortResolver: { _ in 22 }
        )
        store.setWatchSettings(GPUWatchSettings(isEnabled: true, rules: [GPUWatchRule(kind: .gpuIdle, confirmSamples: 2)]))

        // busy (armed) -> idle (streak 1) -> SSH failure (streak reset, armed kept)
        await store.refreshAll()
        busyFlag.set(false)
        await store.refreshAll()
        #expect(store.watchHistory.isEmpty)

        failFlag.set(true)
        await store.refreshAll()
        #expect(store.watchHistory.isEmpty)

        // First idle after failure must NOT fire; second consecutive idle fires.
        failFlag.set(false)
        await store.refreshAll()
        #expect(store.watchHistory.isEmpty)

        await store.refreshAll()
        #expect(store.watchHistory.count == 1)
        #expect(store.watchHistory.first?.kind == .gpuIdle)
    }

    @Test("Removing a host drops rules scoped to it")
    func removeHostDropsRules() async throws {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = try makeStore(defaults: defaults, state: Box(), now: Date())
        let id = store.servers[0].id
        store.addWatchRule(GPUWatchRule(kind: .vramFree, serverID: id))
        #expect(store.watchSettings.rules.count == 2)
        store.removeServer(id: id)
        #expect(store.watchSettings.rules.count == 1)
        #expect(store.watchSettings.rules[0].serverID == nil)
    }

    @Test("Host average history merges GPUs sampled together")
    func hostAverage() async throws {
        let suiteName = "tensorbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let config = ServerConfig(name: "lab", sshHost: "lab")
        defaults.set(try JSONEncoder().encode([config]), forKey: "tensorbar.servers.v1")
        let store = GPUStore(
            collector: MockCollector { _ in
                GPUCollectionResult(
                    gpus: [
                        GPUInfo(index: 0, uuid: "G0", name: "RTX", utilizationPercent: 100, memoryUsedMiB: 10, memoryTotalMiB: 100),
                        GPUInfo(index: 1, uuid: "G1", name: "RTX", utilizationPercent: 50, memoryUsedMiB: 10, memoryTotalMiB: 100)
                    ],
                    latencyMs: 1
                )
            },
            userDefaults: defaults,
            sshHostsProvider: { [] }
        )
        await store.refreshAll()
        let average = store.hostAverageHistory(for: config.id, range: .fiveMinutes)
        #expect(average.map(\.utilizationPercent) == [75])
    }
}

@Suite("GPU grid layout")
struct GPUGridLayoutTests {
    @Test(
        "Picks balanced rows on wide windows and falls back cleanly when narrow",
        arguments: [
            (8, 1300.0, 4),  // fits 5, but 4 + 4 beats 5 + 3
            (6, 1300.0, 3),
            (4, 1300.0, 4),
            (10, 1300.0, 5),
            (8, 720.0, 3),
            (4, 720.0, 2),
            (8, 200.0, 1)
        ]
    )
    func columnCount(items: Int, width: Double, expected: Int) {
        let actual = GPUGridLayout.columnCount(itemCount: items, availableWidth: width, minItemWidth: 225, spacing: 12)
        #expect(actual == expected)
    }
}
