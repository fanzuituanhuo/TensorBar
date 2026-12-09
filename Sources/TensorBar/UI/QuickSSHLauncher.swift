import AppKit
import Foundation
import TensorBarCore

enum QuickSSHLauncher {
    static func sshCommand(for server: ServerConfig) -> String? {
        guard case .success(let destination) = SSHDestination.parse(host: server.sshHost, port: server.port) else {
            return nil
        }
        return destination.shellCommand
    }

    static func openTerminalSSH(for server: ServerConfig) {
        guard let cmd = sshCommand(for: server) else { return }
        let escaped = appleScriptString(cmd)
        let script = """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
    }

    static func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func relativeTimeString(from date: Date, now: Date = Date()) -> String {
        let delta = max(0, Int(now.timeIntervalSince(date)))
        if delta < 5 { return "just now" }
        if delta < 60 { return "\(delta)s ago" }
        let minutes = delta / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        return "\(hours)h ago"
    }

    /// AppleScript double-quoted string literal. Shell quoting is applied before this step.
    private static func appleScriptString(_ value: String) -> String {
        var encoded = ""
        for character in value {
            switch character {
            case "\\":
                encoded += "\\\\"
            case "\"":
                encoded += "\\\""
            case "\n":
                encoded += "\\n"
            case "\r":
                encoded += "\\r"
            default:
                encoded.append(character)
            }
        }
        return encoded
    }
}
