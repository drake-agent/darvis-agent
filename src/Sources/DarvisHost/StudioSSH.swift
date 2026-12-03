import Foundation
import DarvisCore

public struct SSHRemote: Sendable, Equatable {
    public static let ssh = SSHCommand.path
    public let host: String
    public let controlPath: String

    public init(host: String, controlPath: String) {
        self.host = host; self.controlPath = controlPath
    }

    public static func machine(_ role: MachineRole, _ defaults: UserDefaults = .standard) -> SSHRemote? {
        MachineRegistry.machine(for: role, defaults).map(remote)
    }

    public static func remote(_ machine: Machine) -> SSHRemote {
        let name = String(machine.id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.prefix(40))
        return SSHRemote(host: machine.sshHost, controlPath: controlDirectory.appendingPathComponent(name.isEmpty ? "machine" : name).path)
    }

    public static var controlDirectory: URL { DarvisProfile.supportDirectory.appendingPathComponent("ssh", isDirectory: true) } // pattern-ok:

    public var isUsable: Bool { Self.isSafeWord(host) && !host.hasPrefix("-") }

    public func arguments(line: String) -> [String] {
        SSHCommand.arguments(host: host, remote: [line], connectTimeout: 5, noTTY: true, keepAlive: true, controlPath: controlPath)
    }

    public func remoteLine(script: String, words: [String]) -> String? {
        guard isUsable, !words.isEmpty, words.allSatisfy(Self.isSafeWord),
              RemoteScripts.all.contains(script), !script.contains("'") else { return nil }
        return "/bin/sh -c '\(script)' " + words.map { "'" + $0 + "'" }.joined(separator: " ")
    }

    public func scriptCommand(_ script: String, _ arguments: [String]) -> ChildProcess.Command? {
        guard let line = remoteLine(script: script, words: ["darvis"] + arguments) else { return nil }
        Self.prepareControlDirectory()
        return .init(executable: SSHCommand.executable, arguments: self.arguments(line: line),
                     environment: ProcessInfo.processInfo.environment, input: Data())
    }

    static func prepareControlDirectory() {
        let folder = controlDirectory
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    public static func isSafeWord(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 512 && value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "_./:@%+=,-".unicodeScalars.contains(scalar))
        }
    }

    public static func isConnectionFailure(_ status: Int32, _ output: String) -> Bool {
        status == 255 || status == -1 || ((status == 15 || status == 9) && output.isEmpty)
            || output.contains("ssh: connect to host") || output.contains("Could not resolve hostname")
    }
}

public enum RemoteScripts {
    public static let health = #"PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"; export PATH; echo up; perl -MIO::Socket::UNIX -e "alarm 2; IO::Socket::UNIX->new(Peer => shift) or exit 1" "$HOME/Library/Application Support/Darvis/whisper/whisper.sock" >/dev/null 2>&1 && echo whisper; test "$(curl -s -m 2 -o /dev/null -w %{http_code} http://127.0.0.1:8093/v1/models)" = 200 && echo ds4; command -v "$1" >/dev/null 2>&1 && echo qwen-python; test -d "$HOME/.cache/huggingface/hub/models--mlx-community--Qwen3-TTS-12Hz-1.7B-Base-bf16" && echo qwen-model; command -v codex >/dev/null 2>&1 && echo codex-bin; command -v claude >/dev/null 2>&1 && echo claude-bin; true"#

    public static let all: Set<String> = [health]
}
