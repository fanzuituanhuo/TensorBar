import Darwin
import Foundation

public enum SSHPortResolutionError: Error, Equatable, Sendable {
    /// `ssh -G` did not finish inside the deadline.
    case timedOut
    /// `ssh -G` failed to launch, exited non-zero, or printed no valid port.
    case failed
}

public enum SSHConfigParser {
    /// Parses `~/.ssh/config` content and returns concrete Host aliases (excluding wildcards).
    public static func parseHosts(from content: String) -> [String] {
        var hosts: [String] = []
        var seen = Set<String>()

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            // Strip inline comments
            let withoutComment = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init) ?? line

            let tokens = withoutComment
                .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
                .map(String.init)

            guard tokens.count >= 2, tokens[0].lowercased() == "host" else {
                continue
            }

            for pattern in tokens.dropFirst() {
                if pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!") {
                    continue
                }
                if seen.insert(pattern).inserted {
                    hosts.append(pattern)
                }
            }
        }

        return hosts
    }

    public static func loadLocalSSHHosts(
        configURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
    ) -> [String] {
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return []
        }
        return parseHosts(from: content)
    }

    /// Parses `ssh -G` output and returns the effective `port` value, if valid.
    public static func parseEffectivePort(from sshGOutput: String) -> Int? {
        for rawLine in sshGOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[0].lowercased() == "port" else {
                continue
            }
            if let port = Int(parts[1]), (1...65_535).contains(port) {
                return port
            }
        }
        return nil
    }

    /// Deadline for `ssh -G`. OpenSSH runs `Match exec` rules while expanding
    /// configuration, so even a valid config can block for seconds.
    public static let effectivePortTimeoutSeconds: TimeInterval = 3

    /// Resolves the effective SSH port for `host` via `ssh -G`, honoring OpenSSH
    /// configuration (`~/.ssh/config`, `Include`, `Host`, `Match`).
    ///
    /// `ssh -G` runs off the caller's executor and is killed after `timeout`, so a
    /// slow `Match exec` rule cannot freeze the UI. Cancelling the surrounding
    /// task terminates the process as well.
    public static func resolveEffectivePortAsync(
        for host: String,
        sshExecutablePath: String = "/usr/bin/ssh",
        configURL: URL? = nil,
        timeout: TimeInterval = effectivePortTimeoutSeconds
    ) async throws -> Int {
        try await resolveEffectivePortAsync(
            for: host,
            sshExecutablePath: sshExecutablePath,
            configURL: configURL,
            timeout: timeout,
            readerLease: SSHReaderLease()
        )
    }

    static func resolveEffectivePortAsync(
        for host: String,
        sshExecutablePath: String = "/usr/bin/ssh",
        configURL: URL? = nil,
        timeout: TimeInterval = effectivePortTimeoutSeconds,
        readerLease: SSHReaderLease
    ) async throws -> Int {
        guard case .success(let destination) = SSHDestination.parse(host: host, port: nil) else {
            throw SSHPortResolutionError.failed
        }

        var arguments: [String] = []
        if let configURL {
            arguments.append(contentsOf: ["-F", configURL.path])
        }
        arguments.append(contentsOf: ["-G", "--", SSHDestination.openSSHHost(from: destination.host)])

        let run: SubprocessRunResult
        do {
            run = try await SubprocessRunner.run(
                executablePath: sshExecutablePath,
                arguments: arguments,
                timeout: .seconds(timeout),
                readerLease: readerLease
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SSHPortResolutionError.failed
        }

        if run.timedOut {
            throw SSHPortResolutionError.timedOut
        }
        guard run.output.exitCode == 0,
              let port = parseEffectivePort(from: run.output.stdout)
        else {
            throw SSHPortResolutionError.failed
        }
        return port
    }
}
