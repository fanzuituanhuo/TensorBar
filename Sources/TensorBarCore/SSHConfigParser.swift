import Foundation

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
}
