#if os(macOS)
import Foundation

public enum SSHCommand {
    public static let path = "/usr/bin/ssh"
    public static var executable: URL { URL(fileURLWithPath: path) }

    public static func arguments(host: String, remote: [String], connectTimeout: Int,
                                 noTTY: Bool = false, keepAlive: Bool = false, strictHostKey: Bool = false,
                                 controlPath: String? = nil,
                                 reverseForwards: [(remotePort: UInt16, localPort: UInt16)] = []) -> [String] {
        let shared = controlPath.map { ["-o", "ControlMaster=auto", "-o", "ControlPersist=120", "-S", $0, "-o", "LogLevel=ERROR", "--"] }
        let forwards: [String] = reverseForwards.isEmpty ? [] :
            ["-o", "ExitOnForwardFailure=no"] + reverseForwards.flatMap { ["-R", "127.0.0.1:\($0.remotePort):127.0.0.1:\($0.localPort)"] }
        return (noTTY ? ["-T"] : []) + (shared == nil ? [] : ["-x", "-a"]) + ChildProcess.sshOptions(connectTimeout: connectTimeout)
            + (keepAlive ? ["-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"] : [])
            + (strictHostKey ? ["-o", "StrictHostKeyChecking=yes"] : [])
            + forwards
            + (shared ?? []) + [host] + remote
    }

    public static func command(host: String, remote: [String], connectTimeout: Int, strictHostKey: Bool = false,
                               environment: [String: String], input: Data) -> ChildProcess.Command {
        ChildProcess.Command(executable: executable,
                             arguments: arguments(host: host, remote: remote, connectTimeout: connectTimeout, strictHostKey: strictHostKey),
                             environment: environment, input: input)
    }
}
#endif
