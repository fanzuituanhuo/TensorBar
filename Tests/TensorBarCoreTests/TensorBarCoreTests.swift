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

    @Test("Handles N/A fields and SSH banner noise")
    func handlesNotAvailableAndBannerNoise() throws {
        let sample = """
        Welcome to Lab Ubuntu 22.04 LTS
        Last login: Thu Dec 10 05:00:00 2026
        0, NVIDIA A100-SXM4-80GB, 5, 1024, 81920, [N/A], [Not Supported], [N/A]
        """

        let gpus = try NvidiaSMIParser.parse(sample)
        #expect(gpus.count == 1)
        #expect(gpus[0].shortName == "A100-SXM4-80GB")
        #expect(gpus[0].temperatureC == nil)
        #expect(gpus[0].powerDrawW == nil)
        #expect(gpus[0].powerLimitW == nil)
        #expect(gpus[0].isAvailable == true)
    }

    @Test("Keeps devices with N/A core metrics as unknown instead of dropping them")
    func keepsDevicesWithMissingCoreMetrics() throws {
        let sample = """
        0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA A100-SXM4-80GB, [N/A], 1024, 81920, 40, 80.0, 300.0
        1, GPU-11111111-2222-3333-4444-555555555551, NVIDIA A100-SXM4-80GB, 2, 100, 81920, 35, 20.0, 300.0
        2, GPU-11111111-2222-3333-4444-555555555552, NVIDIA A100-SXM4-80GB, 40, [N/A], [N/A], 55, [N/A], 300.0
        """

        let gpus = try NvidiaSMIParser.parse(sample)
        #expect(gpus.count == 3)

        // Device identity is preserved even without a utilization reading.
        #expect(gpus[0].uuid == "GPU-11111111-2222-3333-4444-555555555550")
        #expect(gpus[0].utilizationPercent == nil)
        #expect(gpus[0].availability == .unknown)
        #expect(gpus[0].isAvailable == false)
        #expect(gpus[0].cudaVisibleDevicesCommand == "CUDA_VISIBLE_DEVICES=GPU-11111111-2222-3333-4444-555555555550")

        #expect(gpus[1].availability == .available)

        // Missing VRAM readings also classify as unknown.
        #expect(gpus[2].utilizationPercent == 40)
        #expect(gpus[2].memoryUsedMiB == nil)
        #expect(gpus[2].memoryTotalMiB == nil)
        #expect(gpus[2].memoryRatio == nil)
        #expect(gpus[2].availability == .unknown)

        // The whole batch still succeeds: all three cards count toward the total,
        // while only the verifiably idle card counts as free.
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
        #expect(OverviewSummary.availabilitySubtitle(freeCount: 0, totalCount: 2, unknownCount: 1) == "1 unknown")
        #expect(OverviewSummary.serverCaption(freeCount: 0, totalCount: 2, unknownCount: 1) == "· 0/2 available · 1 unknown")
        #expect(OverviewSummary.memorySubtitle(totalGiB: 80, hasGPUs: true, isComplete: false) == "of 80 GB total · incomplete")
    }

    @Test("Overview calls a fully known busy fleet busy, and a complete memory total complete")
    func completeFleetCopy() {
        #expect(OverviewSummary.availabilitySubtitle(freeCount: 0, totalCount: 2, unknownCount: 0) == "All devices busy")
        #expect(OverviewSummary.availabilitySubtitle(freeCount: 1, totalCount: 3, unknownCount: 2) == "Ready for training · 2 unknown")
        #expect(OverviewSummary.memorySubtitle(totalGiB: 160, hasGPUs: true, isComplete: true) == "of 160 GB total · complete")
        #expect(OverviewSummary.memorySubtitle(totalGiB: 0, hasGPUs: false, isComplete: false) == "No live readings")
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

    @Test("GPU rows stay parseable when process and user sections never arrive")
    func parsesGPUTelemetryWithoutSupplementalSections() throws {
        let sample = """
        0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00
        """
        let snapshot = try NvidiaSMIParser.parseSnapshot(sample)
        #expect(snapshot.gpus.count == 1)
        #expect(snapshot.processes.isEmpty)
        // A missing process section must not read as "no processes running".
        #expect(snapshot.processQueryStatus == .unavailable)
    }

    @Test("An empty process list is only trusted when the query reported success")
    func distinguishesFailedQueryFromEmptyResult() throws {
        let gpuLine = "0, GPU-11111111-2222-3333-4444-555555555550, NVIDIA GeForce RTX 4090, 0, 20, 24564, 33, 19.42, 450.00"

        let succeeded = """
        \(gpuLine)
        ---TENSORBAR_APPS---
        ---TENSORBAR_APPS_STATUS---
        0
        ---TENSORBAR_USERS---
        """
        let succeededSnapshot = try NvidiaSMIParser.parseSnapshot(succeeded)
        #expect(succeededSnapshot.processes.isEmpty)
        #expect(succeededSnapshot.processQueryStatus == .available)

        let failed = """
        \(gpuLine)
        ---TENSORBAR_APPS---
        ---TENSORBAR_APPS_STATUS---
        1
        ---TENSORBAR_USERS---
        """
        let failedSnapshot = try NvidiaSMIParser.parseSnapshot(failed)
        #expect(failedSnapshot.processes.isEmpty)
        #expect(failedSnapshot.processQueryStatus == .unavailable)
    }

    @Test("Places GPU telemetry before a bounded process and user lookup")
    func supplementalQueriesHaveTheirOwnDeadline() {
        let command = NvidiaSMIParser.queryCommand
        let gpuRange = command.range(of: NvidiaSMIParser.gpuQueryCommand)
        let doneRange = command.range(of: NvidiaSMIParser.gpusDoneSectionMarker)
        let timeoutToken = "timeout \(NvidiaSMIParser.supplementalQueryTimeoutSeconds)"
        let timeoutRange = command.range(of: timeoutToken)
        let appsRange = command.range(of: NvidiaSMIParser.computeAppsQueryCommand)

        #expect(gpuRange != nil)
        #expect(doneRange != nil)
        #expect(timeoutRange != nil)
        #expect(appsRange != nil)
        guard let gpuRange, let doneRange, let timeoutRange, let appsRange else { return }

        #expect(gpuRange.lowerBound < doneRange.lowerBound)
        #expect(doneRange.lowerBound < timeoutRange.lowerBound)
        #expect(timeoutRange.lowerBound < appsRange.lowerBound)
        #expect(command.contains("sleep \(NvidiaSMIParser.supplementalQueryTimeoutSeconds)"))
    }

    @Test("Reports the compute-apps exit status instead of swallowing it")
    func reportsProcessQueryExitStatus() {
        let command = NvidiaSMIParser.queryCommand
        #expect(command.contains(NvidiaSMIParser.appsStatusSectionMarker))
        #expect(command.contains("|| _tb_apps_rc=$?"))
        #expect(!command.contains("\(NvidiaSMIParser.computeAppsQueryCommand) 2>/dev/null || true"))
    }

    @Test("Runs queryCommand cleanly under both sh and tcsh login shells")
    func queryCommandWorksUnderShAndTcsh() throws {
        let command = NvidiaSMIParser.queryCommand
        #expect(command.hasPrefix("/bin/sh -c '"))
        #expect(!command.contains("\n"))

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
            echo "GPU-11111111-2222-3333-4444-555555555550, 28491, /usr/bin/python3, 15974"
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
        let stubTimeout = """
        #!/bin/sh
        shift
        exec "$@"
        """

        for (name, content) in [("nvidia-smi", stubNvidiaSMI), ("ps", stubPS), ("timeout", stubTimeout)] {
            let url = binDir.appendingPathComponent(name)
            try content.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let shells = ["/bin/sh", "/bin/tcsh"].filter { FileManager.default.isExecutableFile(atPath: $0) }
        #expect(shells.contains("/bin/sh"))

        for shell in shells {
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

            let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stdout = String(decoding: stdoutData, as: UTF8.self)
            let stderr = String(decoding: stderrData, as: UTF8.self)

            #expect(proc.terminationStatus == 0, "shell \(shell) failed with stderr: \(stderr)")
            let snapshot = try NvidiaSMIParser.parseSnapshot(stdout)
            #expect(snapshot.gpus.count == 1)
            #expect(snapshot.processQueryStatus == .available)
            #expect(snapshot.processes.count == 1)
            #expect(snapshot.processes[0].gpuIndex == 0)
            #expect(snapshot.processes[0].pid == 28491)
            #expect(snapshot.processes[0].username == "alice")
            #expect(snapshot.processes[0].shortProcessName == "python3")
            #expect(snapshot.processes[0].usedMemoryMiB == 15974)
        }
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
    @Test("Places -- immediately before the host")
    func separatesOptionsFromHost() throws {
        let collector = SSHGPUCollector(connectTimeoutSeconds: 5)
        let args = try collector.sshArguments(for: ServerConfig(name: "lab", sshHost: "nct4090", port: 2222))
        let separator = args.firstIndex(of: "--")
        #expect(separator != nil)
        guard let separator else { return }
        #expect(args[args.index(after: separator)] == "nct4090")
        #expect(args[args.index(before: separator)] == "2222")
        #expect(args.last == NvidiaSMIParser.queryCommand)
        #expect(args.firstIndex(of: "-o")! < separator)
        #expect(!args[..<separator].contains("nct4090"))
    }

    @Test("Passes a bracketed IPv6 literal without its brackets")
    func stripsIPv6BracketsBeforeHost() throws {
        let collector = SSHGPUCollector()
        let args = try collector.sshArguments(for: ServerConfig(name: "lab", sshHost: "alice@[2001:db8::1]", port: 22))
        let separator = try #require(args.firstIndex(of: "--"))
        #expect(args[args.index(after: separator)] == "alice@2001:db8::1")
        #expect(!args.contains("alice@[2001:db8::1]"))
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
        // A shell script starts instantly; a Python interpreter can take longer
        // than the 1s deadline under parallel test load, emptying stdout.
        let script = """
        #!/bin/sh
        printf '%s\\n%s\\n' '\(line)' '\(NvidiaSMIParser.gpusDoneSectionMarker)'
        sleep 30
        """
        let executable = try makeExecutableScript(script)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let collector = SSHGPUCollector(
            sshExecutablePath: executable.path,
            connectTimeoutSeconds: 1,
            commandTimeoutSeconds: 2
        )
        let readers = SSHReaderLease()

        let started = ContinuousClock.now
        let result = try await collector.collect(
            from: ServerConfig(name: "lab", sshHost: "nct4090"),
            readerLease: readers
        )
        let elapsed = started.duration(to: ContinuousClock.now)

        #expect(result.gpus.count == 1)
        #expect(result.gpus[0].uuid == "GPU-11111111-2222-3333-4444-555555555550")
        #expect(result.processes.isEmpty)
        // The supplemental section never finished, so the empty list is unknown.
        #expect(result.processQueryStatus == .unavailable)
        #expect(elapsed < .seconds(5))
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

        store.setTheme(.dark)
        #expect(store.theme == .dark)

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
}

@Suite("Demo mode")
struct DemoModeTests {
    @Test("Builds isolated demo store with servers, processes, and chart history")
    @MainActor
    func buildsDemoStore() async {
        let store = GPUStore.makeDemo()
        #expect(store.showWelcomeOnLaunch == false)
        #expect(store.servers.count == 2)
        await store.refreshAll()
        #expect(store.totalGPUCount == 12)
        #expect(store.freeGPUCount == 5)
        let firstServer = store.snapshots[0]
        #expect(firstServer.processes.count == 6)
        #expect(!store.history(for: firstServer.id, gpuID: firstServer.gpus[0].historyKey, range: .oneHour).isEmpty)
    }
}
