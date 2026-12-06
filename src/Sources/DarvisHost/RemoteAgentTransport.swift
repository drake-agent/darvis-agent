import Foundation
import DarvisCore

public enum RemoteAgentTransport {
    public struct Launch: Sendable {
        public let executable: URL
        public let arguments: [String]
        public let environment: [String: String]
    }

    public static let remoteScriptPath = #""$HOME/Library/Application Support/Darvis/darvis-remote-exec.py""#

    public static func controlPath(for host: String) -> String {
        SSHRemote.prepareControlDirectory()
        let safe = String(host.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.prefix(32))
        return SSHRemote.controlDirectory.appendingPathComponent("agent-\(safe.isEmpty ? "remote" : safe)").path
    }

    public static func launch(target: RemoteAgentConfig.Target,
                              mode: String,
                              arguments: [String],
                              cwd: String? = nil,
                              reverseForwards: [(remotePort: UInt16, localPort: UInt16)] = [],
                              env: [String: String] = [:]) -> Launch? {
        var spec: [String: Any] = [
            "kind": target.kind.rawValue,
            "mode": mode,
            "args": arguments
        ]
        if let cwd, !cwd.isEmpty { spec["cwd"] = cwd }
        if let root = target.workspaceRoot, !root.isEmpty { spec["workspaceRoot"] = root }
        if let exec = target.remoteExecutable, !exec.isEmpty { spec["executable"] = exec }
        if !env.isEmpty { spec["env"] = env }
        guard let json = try? JSONSerialization.data(withJSONObject: spec, options: [.sortedKeys]) else { return nil }
        let encoded = json.base64EncodedString()
        let remoteLine = "/usr/bin/python3 \(remoteScriptPath) run \(encoded)"
        let control: String? = reverseForwards.isEmpty ? controlPath(for: target.host) : nil
        let sshArgs = SSHCommand.arguments(
            host: target.host,
            remote: [remoteLine],
            connectTimeout: 5,
            noTTY: true,
            keepAlive: true,
            strictHostKey: true,
            controlPath: control,
            reverseForwards: reverseForwards
        )
        return Launch(
            executable: SSHCommand.executable,
            arguments: sshArgs,
            environment: ProcessInfo.processInfo.environment
        )
    }

    public static func stageData(_ data: Data, ext: String = "png", host: String, timeout: TimeInterval = 15) async -> String? {
        guard !data.isEmpty, data.count <= 24 * 1_024 * 1_024, Machine.isValidHost(host) else { return nil }
        let safeExt = String(ext.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.prefix(8))
        let remoteLine = "/usr/bin/python3 \(remoteScriptPath) stage \(safeExt.isEmpty ? "png" : safeExt)"
        let args = SSHCommand.arguments(
            host: host,
            remote: [remoteLine],
            connectTimeout: 5,
            noTTY: true,
            keepAlive: true,
            strictHostKey: true,
            controlPath: controlPath(for: host)
        )
        let command = ChildProcess.Command(
            executable: SSHCommand.executable,
            arguments: args,
            environment: ProcessInfo.processInfo.environment,
            input: data
        )
        let (status, output) = await ChildProcess.executeLocal(command, timeout: timeout)
        guard status == 0 else { return nil }
        let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? path : nil
    }

    public static func stageFiles(_ localPaths: [String], host: String) async -> [String: String] {
        guard !localPaths.isEmpty else { return [:] }
        return await withTaskGroup(of: (String, String)?.self) { group in
            for local in Set(localPaths) {
                group.addTask {
                    let url = URL(fileURLWithPath: local)
                    guard let data = try? Data(contentsOf: url) else { return nil }
                    let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
                    guard let remote = await stageData(data, ext: ext, host: host) else { return nil }
                    return (local, remote)
                }
            }
            var mapped: [String: String] = [:]
            for await pair in group {
                if let pair { mapped[pair.0] = pair.1 }
            }
            return mapped
        }
    }

    public static func resolvedImagePaths(_ localPaths: [String], target: RemoteAgentConfig.Target?) async -> [String] {
        guard let target, !localPaths.isEmpty else { return localPaths }
        let staged = await stageFiles(localPaths, host: target.host)
        return localPaths.map { staged[$0] ?? $0 }
    }

    public static func resolveCwd(_ localPath: String, target: RemoteAgentConfig.Target, timeout: TimeInterval = 5) async -> String {
        guard Machine.isValidHost(target.host) else { return "/tmp" }
        let quotedPath = ShellCommand.quoted(localPath)
        let extra = target.workspaceRoot.map { " " + ShellCommand.quoted($0) } ?? ""
        let remoteLine = "/usr/bin/python3 \(remoteScriptPath) resolve-cwd \(quotedPath)\(extra)"
        let args = SSHCommand.arguments(
            host: target.host,
            remote: [remoteLine],
            connectTimeout: 5,
            noTTY: true,
            keepAlive: true,
            strictHostKey: true,
            controlPath: controlPath(for: target.host)
        )
        let command = ChildProcess.Command(
            executable: SSHCommand.executable,
            arguments: args,
            environment: ProcessInfo.processInfo.environment,
            input: Data()
        )
        let (status, output) = await ChildProcess.executeLocal(command, timeout: timeout)
        let resolved = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return (status == 0 && resolved.hasPrefix("/")) ? resolved : "/tmp"
    }
}
