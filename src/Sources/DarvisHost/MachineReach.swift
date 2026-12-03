import Foundation
import DarvisCore

public enum MachineReach {
    public enum Result: Equatable, Sendable {
        case ok
        case needsKey
        case unknownHostKey
        case changedHostKey
        case unreachable
        case failed(String)
    }

    public static func classify(status: Int32, output: String) -> Result {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if status == 0 && lines.contains("up") { return .ok }
        let text = output.lowercased()
        if text.contains("remote host identification has changed") { return .changedHostKey }
        if text.contains("host key verification failed") { return .unknownHostKey }
        if text.contains("permission denied") || text.contains("too many authentication failures") { return .needsKey }
        let unreachable = ["could not resolve hostname", "connection refused", "timed out", "no route to host",
                           "network is unreachable", "host is down", "connection closed by", "cancelled"]
        if unreachable.contains(where: text.contains) || lines.isEmpty { return .unreachable }
        return .failed(String((lines.last { !$0.isEmpty } ?? "").prefix(160)))
    }

    public static func check(host: String, ssh: URL = SSHCommand.executable, timeout: TimeInterval = 12) async -> Result {
        guard Machine.isValidHost(host) else { return .failed("ssh 주소 읽기 실패") }
        let command = ChildProcess.Command(executable: ssh,
                                           arguments: SSHCommand.arguments(host: host, remote: ["echo up"], connectTimeout: 5,
                                                                           strictHostKey: true),
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        let (status, output) = await ChildProcess.executeLocal(command, timeout: timeout)
        return classify(status: status, output: String(output.suffix(2_000)))
    }

    public static func hasOwnKey(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        ["id_ed25519.pub", "id_ecdsa.pub", "id_rsa.pub"].contains {
            FileManager.default.fileExists(atPath: home.appendingPathComponent(".ssh/\($0)").path)
        }
    }

    public static func fixCommands(_ result: Result, host: String, hasKey: Bool) -> [String] {
        switch result {
        case .needsKey: return (hasKey ? [] : ["ssh-keygen -t ed25519"]) + ["ssh-copy-id \(host)"]
        case .unknownHostKey: return ["ssh \(host)"]
        case .ok, .changedHostKey, .unreachable, .failed: return []
        }
    }
}
