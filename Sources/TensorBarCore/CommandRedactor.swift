import Foundation

/// Masks secret-looking values in remote command lines before they are stored or shown.
enum CommandRedactor {
    static let maxLength = 1024
    private static let sensitiveWords = [
        "token", "password", "passwd", "secret", "apikey", "api-key", "api_key",
        "credential", "auth", "private-key", "private_key", "access-key", "access_key"
    ]

    static func redact(_ command: String) -> String {
        let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
        var out: [String] = []
        var maskNext = false
        for token in tokens {
            if maskNext {
                maskNext = false
                out.append("***")
                continue
            }
            if let eq = token.firstIndex(of: "=") {
                let key = String(token[..<eq])
                out.append(isSensitive(key) ? "\(key)=***" : token)
            } else if token.hasPrefix("-"), isSensitive(token) {
                maskNext = true
                out.append(token)
            } else {
                out.append(token)
            }
        }
        let joined = out.joined(separator: " ")
        return joined.count > maxLength ? String(joined.prefix(maxLength)) + "…" : joined
    }

    private static func isSensitive(_ key: String) -> Bool {
        let lower = key.lowercased()
        return sensitiveWords.contains { lower.contains($0) }
    }
}
