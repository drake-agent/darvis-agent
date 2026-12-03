import Foundation

public enum ShellCommand {
    public static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func unwrapped(_ command: String) -> String {
        for shell in ["/bin/zsh", "/bin/bash", "/bin/sh", "zsh", "bash", "sh"] {
            for flag in ["-lc", "-c"] {
                let head = "\(shell) \(flag) "
                guard command.hasPrefix(head) else { continue }
                let body = command.dropFirst(head.count)
                for quote: Character in ["'", "\""] where body.count >= 2 && body.first == quote && body.last == quote {
                    let inner = body.dropFirst().dropLast()
                    if !inner.contains(quote) { return String(inner).trimmingCharacters(in: .whitespaces) }
                }
            }
        }
        return command
    }
}
