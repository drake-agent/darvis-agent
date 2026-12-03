import Foundation
import Darwin
import DarvisCore

public struct AgentHookInstaller: Sendable {
    public static let marker = "darvis-agent-hook"
    public static let claudeEvents = ["UserPromptSubmit", "PostToolUse", "Notification", "PermissionRequest",
                                      "Stop", "StopFailure", "SubagentStop", "SessionEnd"]
    static let toolEvents: Set<String> = ["PostToolUse", "PermissionRequest"]

    public let claudeSettings: URL
    public let codexConfig: URL
    public let backups: URL
    public let hookPath: String
    public var beforeReplace: (@Sendable (URL) -> Void)?
    public var afterDisplacedRead: (@Sendable (URL) -> Void)?

    public init(claudeSettings: URL, codexConfig: URL, backups: URL, hookPath: String) {
        self.claudeSettings = claudeSettings; self.codexConfig = codexConfig; self.backups = backups; self.hookPath = hookPath
    }

    public static func live(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            support: URL = DarvisProfile.supportDirectory,
                            hookPath: String = Bundle.main.executableURL?.deletingLastPathComponent()
                                .appendingPathComponent(marker).path ?? "") -> AgentHookInstaller {
        let claude = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".claude", isDirectory: true)
        let codex = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        return AgentHookInstaller(claudeSettings: claude.appendingPathComponent("settings.json"),
                                  codexConfig: codex.appendingPathComponent("config.toml"),
                                  backups: support.appendingPathComponent("agent-inbox/backups", isDirectory: true),
                                  hookPath: hookPath)
    }

    public struct Status: Equatable, Sendable {
        public var claude: Bool
        public var codex: Bool
        public init(claude: Bool, codex: Bool) { self.claude = claude; self.codex = codex }
        public subscript(agent: Agent) -> Bool { agent == .claude ? claude : codex }
    }

    public enum Agent: CaseIterable, Sendable {
        case claude, codex
        public var name: String { self == .claude ? "Claude Code" : "Codex" }
    }

    public struct Fingerprint: Equatable, Sendable {
        public var exists: Bool
        public var size: Int64
        public var seconds: Int
        public var nanoseconds: Int
        public var inode: UInt64
    }

    public func file(_ agent: Agent) -> URL { agent == .claude ? claudeSettings : codexConfig }

    public func folderExists(_ agent: Agent) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: file(agent).deletingLastPathComponent().path, isDirectory: &isFolder)
            && isFolder.boolValue
    }

    public func fingerprint(_ agent: Agent) -> Fingerprint {
        var info = stat()
        guard stat(file(agent).path, &info) == 0 else { return Fingerprint(exists: false, size: 0, seconds: 0, nanoseconds: 0, inode: 0) }
        return Fingerprint(exists: true, size: Int64(info.st_size), seconds: info.st_mtimespec.tv_sec,
                           nanoseconds: info.st_mtimespec.tv_nsec, inode: UInt64(info.st_ino))
    }

    public func status() -> Status {
        let claude = (try? read(claudeSettings)).flatMap { $0 }.map { Self.claudeHasHook($0) } ?? false
        let codex = (try? read(codexConfig)).flatMap { $0 }.map { Self.codexHasHook(String(decoding: $0, as: UTF8.self)) } ?? false
        return Status(claude: claude, codex: codex)
    }

    public func install() throws {
        guard hookPath.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: hookPath) else {
            throw DarvisError.unsupported("연결 프로그램 없음 · Darvis 다시 설치")
        }
        try install(.claude)
        try install(.codex)
    }

    public func install(_ agent: Agent) throws {
        guard hookPath.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: hookPath) else {
            throw DarvisError.unsupported("연결 프로그램 없음 · Darvis 다시 설치")
        }
        switch agent {
        case .claude:
            try change(claudeSettings, create: true) { try Self.claudeSettings(installing: hookPath, into: $0) }
        case .codex:
            try change(codexConfig, create: folderExists(.codex)) {
                Data(try Self.codexConfig(installing: hookPath, into: String(decoding: $0 ?? Data(), as: UTF8.self)).utf8)
            }
        }
    }

    public func uninstall() throws {
        try change(claudeSettings, create: false) { try Self.claudeSettings(installing: nil, into: $0) }
        try change(codexConfig, create: false) {
            Data(try Self.codexConfig(installing: nil, into: String(decoding: $0 ?? Data(), as: UTF8.self)).utf8)
        }
    }

    private func read(_ url: URL) throws -> Data? {
        let target = url.resolvingSymlinksInPath()
        let data: Data
        do {
            data = try Data(contentsOf: target)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        guard data.count <= 4_000_000 else { throw DarvisError.unsupported("설정 파일 너무 큼") }
        return data
    }

    private func change(_ url: URL, create: Bool, _ edit: (Data?) throws -> Data) throws {
        var written: Set<String> = []
        for _ in 0..<3 {
            let target = url.resolvingSymlinksInPath()
            try keepLeftovers(beside: target, from: url, written: &written)
            let old = try read(target)
            guard old != nil || create else { return }
            let new = try edit(old)
            guard new != old else { return }
            var mode: mode_t = 0o644
            var info = stat()
            if stat(target.path, &info) == 0 { mode = info.st_mode & 0o777 }
            let copy = try old.map { try backup($0, name: url.lastPathComponent, from: url, written: &written) }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temporary = try AgentInboxFiles.writeTemporary(new, beside: target, mode: mode)
            let same: Bool
            do { same = try read(target) == old && url.resolvingSymlinksInPath() == target } catch { same = false }
            guard same else { unlink(temporary.path); continue }
            beforeReplace?(target)
            switch try AgentInboxFiles.swap(temporary, into: target) {
            case .created:
                return
            case .collided:
                unlink(temporary.path)
            case .swapped:
                let displaced = try Data(contentsOf: temporary)
                afterDisplacedRead?(target)
                if displaced == old {
                    try keep(temporary, name: url.lastPathComponent, from: url, replacing: copy, written: &written)
                    return
                }
                try backup(displaced, name: url.lastPathComponent, from: url, written: &written)
                try putBack(temporary, at: target, name: url.lastPathComponent, from: url, written: &written)
            }
        }
        throw DarvisError.unsupported("설정 파일이 계속 바뀜 · 잠시 뒤 다시")
    }

    private func keepLeftovers(beside target: URL, from url: URL, written: inout Set<String>) throws {
        let folder = target.deletingLastPathComponent()
        let prefix = ".\(target.lastPathComponent).tmp-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.count == prefix.count + 8 {
            let found = folder.appendingPathComponent(name)
            let claimed = folder.appendingPathComponent(prefix + UUID().uuidString.prefix(8))
            guard renamex_np(found.path, claimed.path, UInt32(RENAME_EXCL)) == 0 else { continue }
            var info = stat()
            guard lstat(claimed.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            try keep(claimed, name: url.lastPathComponent, from: url, written: &written)
        }
    }

    private func putBack(_ holding: URL, at target: URL, name: String, from url: URL, written: inout Set<String>) throws {
        switch try AgentInboxFiles.swap(holding, into: target) {
        case .swapped, .collided:
            try keep(holding, name: name, from: url, written: &written)
        case .created:
            return
        }
    }

    @discardableResult
    private func backup(_ data: Data, name: String, from url: URL, written: inout Set<String>) throws -> URL {
        let file = try backupFile(name: name, from: url)
        try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
        written.insert(file.lastPathComponent)
        prune(name: name, from: url, written: written)
        return file
    }

    private func keep(_ file: URL, name: String, from url: URL, replacing copy: URL? = nil, written: inout Set<String>) throws {
        let destination = try backupFile(name: name, from: url)
        if renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            written.insert(destination.lastPathComponent)
        } else {
            guard errno == EXDEV else { throw DarvisError.transport("설정 파일 바꾸기 실패") }
            let folder = file.deletingLastPathComponent()
            let parked = folder.appendingPathComponent("\(Self.parkedPrefix(name))\(Self.stamp())-\(UUID().uuidString.prefix(4))")
            guard renamex_np(file.path, parked.path, UInt32(RENAME_EXCL)) == 0 else {
                throw DarvisError.transport("설정 파일 바꾸기 실패")
            }
            written.insert(parked.lastPathComponent)
            try ProtectedFile.replace(destination, with: try Data(contentsOf: parked), protectionClass: ProtectedFile.untilFirstUnlock)
            written.insert(destination.lastPathComponent)
            prune(prefix: Self.parkedPrefix(name), in: folder, written: written)
        }
        if let copy, copy != destination {
            unlink(copy.path)
            written.remove(copy.lastPathComponent)
        }
        prune(name: name, from: url, written: written)
    }

    static func parkedPrefix(_ name: String) -> String { ".\(name).darvis-kept-" }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private func backupFile(name: String, from url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return backups.appendingPathComponent("\(backupPrefix(name: name, from: url))\(Self.stamp())-\(UUID().uuidString.prefix(4)).bak")
    }

    private func backupPrefix(name: String, from url: URL) -> String {
        "\(url.deletingLastPathComponent().lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: ".")))-\(name)-"
    }

    private func prune(name: String, from url: URL, written: Set<String>) {
        prune(prefix: backupPrefix(name: name, from: url), in: backups, written: written)
    }

    private func prune(prefix: String, in folder: URL, written: Set<String>) {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for old in all.filter({ $0.lastPathComponent.hasPrefix(prefix) }).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).dropFirst(20)
            where !written.contains(old.lastPathComponent) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    public static func claudeCommand(_ hookPath: String) -> String {
        "\(ShellCommand.quoted(hookPath)) --agent claude 2>/dev/null || true"
    }

    static func isOurs(_ hook: Any) -> Bool {
        guard let hook = hook as? [String: Any], let command = hook["command"] as? String else { return false }
        let tail = " --agent claude 2>/dev/null || true"
        guard command.hasSuffix(tail) else { return false }
        let quoted = String(command.dropLast(tail.count))
        guard quoted.count >= 2, quoted.hasPrefix("'"), quoted.hasSuffix("'") else { return false }
        let path = String(quoted.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
        return path.hasPrefix("/") && path.hasSuffix("/" + marker) && ShellCommand.quoted(path) == quoted
    }

    static func claudeHasHook(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return false }
        return claudeEvents.allSatisfy { event in
            (hooks[event] as? [Any])?.contains { (($0 as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) ?? false } ?? false
        }
    }

    public static func claudeSettings(installing hookPath: String?, into data: Data?) throws -> Data {
        var root: [String: Any] = [:]
        if let data, !data.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DarvisError.unsupported("Claude Code 설정 읽기 실패 · settings.json 확인")
            }
            root = parsed
        }
        var hooks: [String: Any] = [:]
        if let existing = root["hooks"] {
            guard let existing = existing as? [String: Any] else { throw DarvisError.unsupported("Claude Code 설정 읽기 실패 · settings.json 확인") }
            hooks = existing
        }
        let hadHooksKey = root["hooks"] != nil
        var removedAny = false
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            var changed = false
            let kept: [Any] = groups.compactMap { group in
                guard var group = group as? [String: Any], let inner = group["hooks"] as? [Any], inner.contains(where: isOurs) else { return group }
                changed = true
                let rest = inner.filter { !isOurs($0) }
                if rest.isEmpty { return nil }
                group["hooks"] = rest
                return group
            }
            guard changed else { continue }
            removedAny = true
            if kept.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = kept }
        }
        if hookPath == nil, !removedAny { return data ?? Data() }
        if let hookPath {
            let command = claudeCommand(hookPath)
            for event in claudeEvents {
                var groups = hooks[event] as? [Any] ?? []
                var group: [String: Any] = ["hooks": [["type": "command", "command": command,
                                                              "timeout": event == "PermissionRequest" ? AgentInbox.askHookTimeout : 5]]]
                if toolEvents.contains(event) { group["matcher"] = "" }
                groups.append(group)
                hooks[event] = groups
            }
        }
        if hooks.isEmpty && hookPath == nil {
            if hadHooksKey && (root["hooks"] as? [String: Any])?.isEmpty == false { root.removeValue(forKey: "hooks") }
        } else {
            root["hooks"] = hooks
        }
        var output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        output.append(0x0a)
        return output
    }

    public static func codexHasHook(_ text: String) -> Bool {
        guard let found = (try? notifyLine(text)) ?? nil else { return false }
        return found.values.first?.hasSuffix("/" + marker) == true
    }

    struct NotifyLine {
        var index: Int
        var values: [String]
    }

    static func notifyLine(_ text: String) throws -> NotifyLine? {
        let unreadable = DarvisError.unsupported("Codex notify 읽기 실패 · config.toml 확인")
        let lines = text.components(separatedBy: "\n")
        var found: NotifyLine?
        var keyLines = 0
        var inTable = false
        let outside = TOMLStrings.startsOutsideStrings(lines)
        for (index, line) in lines.enumerated() {
            guard outside[index] else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { inTable = true; continue }
            guard let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            guard key.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) == "notify" else { continue }
            keyLines += 1
            guard !inTable, key == "notify",
                  let values = TOMLStrings.array(String(trimmed[trimmed.index(after: equals)...])) else { throw unreadable }
            found = NotifyLine(index: index, values: values)
        }
        guard keyLines == (found == nil ? 0 : 1) else { throw unreadable }
        return found
    }

    public static func codexConfig(installing hookPath: String?, into text: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        guard let found = try notifyLine(text) else {
            guard let hookPath else { return text }
            let line = "notify = " + TOMLStrings.format([hookPath, "--agent", "codex"])
            if text.isEmpty { return line + "\n" }
            lines.insert(line, at: 0)
            return lines.joined(separator: "\n")
        }
        let isOurs = found.values.first?.hasSuffix("/" + marker) == true
        var original: [String]?
        if isOurs {
            if let then = found.values.firstIndex(of: "--then"), then + 1 < found.values.count {
                original = Array(found.values[(then + 1)...])
            }
        } else {
            guard hookPath != nil else { return text }
            original = found.values
        }
        if let hookPath {
            var values = [hookPath, "--agent", "codex"]
            if let original { values += ["--then"] + original }
            lines[found.index] = "notify = " + TOMLStrings.format(values)
        } else if let original {
            lines[found.index] = "notify = " + TOMLStrings.format(original)
        } else {
            lines.remove(at: found.index)
        }
        return lines.joined(separator: "\n")
    }
}

enum TOMLStrings {
    static func startsOutsideStrings(_ lines: [String]) -> [Bool] {
        enum Mode { case outside, basicMulti, literalMulti }
        var mode = Mode.outside
        var result: [Bool] = []
        for line in lines {
            result.append(mode == .outside)
            let chars = Array(line)
            var index = 0
            func at(_ offset: Int, _ text: String) -> Bool {
                let wanted = Array(text)
                guard index + offset + wanted.count <= chars.count else { return false }
                return Array(chars[(index + offset)..<(index + offset + wanted.count)]) == wanted
            }
            lineLoop: while index < chars.count {
                switch mode {
                case .basicMulti:
                    if chars[index] == "\\" { index += 2; continue }
                    if at(0, "\"\"\"") {
                        index += 3
                        while index < chars.count, chars[index] == "\"" { index += 1 }
                        mode = .outside
                        continue
                    }
                    index += 1
                case .literalMulti:
                    if at(0, "'''") {
                        index += 3
                        while index < chars.count, chars[index] == "'" { index += 1 }
                        mode = .outside
                        continue
                    }
                    index += 1
                case .outside:
                    let char = chars[index]
                    if char == "#" { break lineLoop }
                    if at(0, "\"\"\"") { mode = .basicMulti; index += 3; continue }
                    if at(0, "'''") { mode = .literalMulti; index += 3; continue }
                    if char == "\"" || char == "'" {
                        index += 1
                        while index < chars.count, chars[index] != char {
                            if char == "\"", chars[index] == "\\" { index += 1 }
                            index += 1
                        }
                        index += 1
                        continue
                    }
                    index += 1
                }
            }
        }
        return result
    }

    static func array(_ text: String) -> [String]? {
        var scalars = Array(text.unicodeScalars)[...]
        func skipSpace() { while let first = scalars.first, first == " " || first == "\t" { scalars.removeFirst() } }
        skipSpace()
        guard scalars.popFirst() == "[" else { return nil }
        var values: [String] = []
        while true {
            skipSpace()
            guard let first = scalars.first else { return nil }
            if first == "]" { scalars.removeFirst(); break }
            if first == "\"" || first == "'" {
                scalars.removeFirst()
                var value = String.UnicodeScalarView()
                var closed = false
                while let next = scalars.popFirst() {
                    if next == first { closed = true; break }
                    if first == "\"" && next == "\\" {
                        guard let escaped = scalars.popFirst() else { return nil }
                        switch escaped {
                        case "\"": value.append("\"")
                        case "\\": value.append("\\")
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        case "r": value.append("\r")
                        case "u", "U":
                            let count = escaped == "u" ? 4 : 8
                            guard scalars.count >= count, let code = UInt32(String(String.UnicodeScalarView(scalars.prefix(count))), radix: 16),
                                  let scalar = Unicode.Scalar(code) else { return nil }
                            scalars.removeFirst(count)
                            value.append(scalar)
                        default: return nil
                        }
                    } else {
                        value.append(next)
                    }
                }
                guard closed else { return nil }
                values.append(String(value))
                skipSpace()
                if scalars.first == "," { scalars.removeFirst() } else if scalars.first != "]" { return nil }
            } else {
                return nil
            }
        }
        skipSpace()
        guard scalars.isEmpty || scalars.first == "#" else { return nil }
        return values
    }

    static func format(_ values: [String]) -> String {
        "[" + values.map { value in
            var out = "\""
            for scalar in value.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\t": out += "\\t"
                case "\r": out += "\\r"
                default:
                    if scalar.value < 0x20 || scalar.value == 0x7f { out += String(format: "\\u%04X", scalar.value) } else { out.unicodeScalars.append(scalar) }
                }
            }
            return out + "\""
        }.joined(separator: ", ") + "]"
    }
}
