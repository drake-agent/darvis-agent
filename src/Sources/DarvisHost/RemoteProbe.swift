import Foundation
import DarvisCore

public enum RemoteProbe {
    public static func check(ssh: URL = SSHCommand.executable,
                             timeout: TimeInterval = 10,
                             host: String = MachineRegistry.host(for: .localModel)) async -> (reachable: Bool, whisper: Bool, ds4: Bool) {
        guard Machine.isValidHost(host) else { return (false, false, false) }
        let script = #"echo up; test -S "$HOME/Library/Application Support/Darvis/whisper/whisper.sock" && echo whisper; "#
            + #"curl -s -m 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:8093/v1/models | grep -q 200 && echo ds4; true"#
        let (status, output) = await run(ssh,
                                         SSHCommand.arguments(host: host, remote: [script], connectTimeout: 4, strictHostKey: true),
                                         timeout: timeout)
        let lines = Set(output.split(separator: "\n").map(String.init))
        return (status == 0 && lines.contains("up"), lines.contains("whisper"), lines.contains("ds4"))
    }

    private static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) async -> (Int32, String) {
        let command = ChildProcess.Command(executable: AgentExecutables.direct(executable), arguments: arguments,
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        let (status, output) = await ChildProcess.executeLocal(command, timeout: timeout)
        return (status, String(decoding: Data(output.utf8.prefix(400)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
