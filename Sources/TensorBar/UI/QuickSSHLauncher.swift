import AppKit
import Foundation
import TensorBarCore

enum QuickSSHLauncher {
    static func sshCommand(for server: ServerConfig) -> String {
        if let port = server.port, port > 0 {
            return "ssh -p \(port) \(server.sshHost)"
        }
        return "ssh \(server.sshHost)"
    }

    static func openTerminalSSH(for server: ServerConfig) {
        let cmd = sshCommand(for: server)
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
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
}
