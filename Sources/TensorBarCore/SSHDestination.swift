import Foundation

public enum SSHDestinationError: Error, Equatable, Sendable {
    case emptyHost
    case invalidHost
    case invalidPort
}

/// An SSH destination that is safe to save and to pass to `ssh`.
public struct SSHDestination: Sendable, Equatable {
    /// Polling identity. Hostname is compared case-insensitively while username keeps its case; port is the effective SSH port.
    public struct Endpoint: Hashable, Sendable {
        public let host: String
        public let port: Int
    }

    public let host: String
    public let port: Int?

    private init(host: String, port: Int?) {
        self.host = host
        self.port = port
    }

    public func endpoint(defaultPort: Int = 22) -> Endpoint {
        Endpoint(host: Self.canonicalHost(host), port: port ?? defaultPort)
    }

    public var endpoint: Endpoint {
        endpoint(defaultPort: 22)
    }

    public static func parse(host: String, port: Int?) -> Result<SSHDestination, SSHDestinationError> {
        if let port, !(1...65_535).contains(port) {
            return .failure(.invalidPort)
        }

        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.isEmpty {
            return .failure(.emptyHost)
        }
        guard isValidHost(trimmedHost) else {
            return .failure(.invalidHost)
        }
        return .success(SSHDestination(host: trimmedHost, port: port))
    }

    /// Parses a settings port field. Empty text means the default SSH port.
    public static func parsePortText(_ text: String) -> Result<Int?, SSHDestinationError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .success(nil)
        }
        guard trimmed.count <= 5 else {
            return .failure(.invalidPort)
        }

        var value = 0
        for scalar in trimmed.unicodeScalars {
            guard (48...57).contains(scalar.value) else {
                return .failure(.invalidPort)
            }
            value = value * 10 + Int(scalar.value - 48)
            if value > 65_535 {
                return .failure(.invalidPort)
            }
        }
        guard (1...65_535).contains(value) else {
            return .failure(.invalidPort)
        }
        return .success(value)
    }

    /// `ssh` argv for this destination. `--` ends options so the host cannot be parsed as a flag.
    public var optionTerminatedArguments: [String] {
        var arguments: [String] = []
        if let port {
            arguments.append(contentsOf: ["-p", String(port)])
        }
        arguments.append("--")
        arguments.append(Self.openSSHHost(from: host))
        return arguments
    }

    /// Shell command in which the destination is a single POSIX word.
    public var shellCommand: String {
        var words = ["ssh"]
        if let port {
            words.append(contentsOf: ["-p", String(port)])
        }
        words.append("--")
        words.append(Self.posixSingleQuoted(Self.openSSHHost(from: host)))
        return words.joined(separator: " ")
    }

    /// Hostname portion is lowercased so `Lab-01` and `lab-01` are one target. A `user@` prefix is preserved as typed.
    static func canonicalHost(_ host: String) -> String {
        let userPrefix: Substring
        let destination: Substring
        if let at = host.firstIndex(of: "@") {
            userPrefix = host[...at]
            destination = host[host.index(after: at)...]
        } else {
            userPrefix = ""
            destination = Substring(host)
        }
        return String(userPrefix) + destination.lowercased()
    }

    /// OpenSSH keeps brackets in the hostname it resolves, so drop the pair around an IPv6 literal.
    static func openSSHHost(from host: String) -> String {
        let userPrefix: Substring
        let address: Substring
        if let at = host.firstIndex(of: "@") {
            userPrefix = host[...at]
            address = host[host.index(after: at)...]
        } else {
            userPrefix = ""
            address = Substring(host)
        }
        guard address.count >= 4, address.first == "[", address.last == "]", address.contains(":") else {
            return host
        }
        return String(userPrefix) + address.dropFirst().dropLast()
    }

    /// Encodes `value` as one shell argument, including quotes, spaces, and metacharacters.
    static func posixSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard host.count <= 318, host.unicodeScalars.allSatisfy(\.isASCII) else {
            return false
        }

        let user: Substring
        let destination: Substring
        if let at = host.firstIndex(of: "@") {
            user = host[..<at]
            let remainder = host[host.index(after: at)...]
            guard !remainder.contains("@"), isValidUser(user) else {
                return false
            }
            destination = remainder
        } else {
            destination = Substring(host)
        }

        if destination.hasPrefix("[") {
            return isValidBracketedIPv6(destination)
        }
        return isValidHostname(destination)
    }

    private static func isValidUser(_ user: Substring) -> Bool {
        guard (1...64).contains(user.count), let first = user.first, isLabelEdge(first) else {
            return false
        }
        return user.allSatisfy { isLabelEdge($0) || $0 == "." || $0 == "-" || $0 == "+" }
    }

    private static func isValidHostname(_ host: Substring) -> Bool {
        guard (1...253).contains(host.count), let first = host.first, let last = host.last else {
            return false
        }
        guard isLabelEdge(first), isLabelEdge(last) else {
            return false
        }

        var previousWasDot = false
        var previousWasHyphen = false
        for character in host {
            if character == "." {
                if previousWasDot || previousWasHyphen { return false }
                previousWasDot = true
                previousWasHyphen = false
                continue
            }
            if character == "-" {
                if previousWasDot { return false }
                previousWasDot = false
                previousWasHyphen = true
                continue
            }
            previousWasDot = false
            previousWasHyphen = false
            guard isLabelEdge(character) else {
                return false
            }
        }
        return true
    }

    private static func isValidBracketedIPv6(_ value: Substring) -> Bool {
        guard value.count >= 4, value.first == "[", value.last == "]" else {
            return false
        }
        let inner = value.dropFirst().dropLast()
        guard (2...64).contains(inner.count), inner.contains(":") else {
            return false
        }

        let parts = inner.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else {
            return false
        }
        let address = parts[0]
        guard !address.isEmpty, address.allSatisfy({ isHexDigit($0) || $0 == ":" || $0 == "." }) else {
            return false
        }
        guard parts.count == 2 else {
            return true
        }

        let zone = parts[1]
        guard (1...32).contains(zone.count), let zoneStart = zone.first, isLabelEdge(zoneStart) else {
            return false
        }
        return zone.allSatisfy { isLabelEdge($0) || $0 == "." || $0 == "-" }
    }

    private static func isLabelEdge(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        let value = scalar.value
        return (65...90).contains(value) || (97...122).contains(value) || (48...57).contains(value) || value == 95
    }

    private static func isHexDigit(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        let value = scalar.value
        return (48...57).contains(value) || (65...70).contains(value) || (97...102).contains(value)
    }
}
