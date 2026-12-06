import Foundation
import DarvisCore

public struct ApprovalRule: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let kind: CodexApprovalKind
    public let command: String?
    public let cwd: String?
    public let project: String?
    public let createdAt: Date
    public var matchPrefix: Bool?
    public var includeSubfolders: Bool?

    public init(id: UUID, kind: CodexApprovalKind, command: String?, cwd: String?, project: String?, createdAt: Date,
                matchPrefix: Bool? = nil, includeSubfolders: Bool? = nil) {
        self.id = id; self.kind = kind; self.command = command; self.cwd = cwd; self.project = project
        self.createdAt = createdAt; self.matchPrefix = matchPrefix; self.includeSubfolders = includeSubfolders
    }
}

public actor ApprovalRules {
    private let file: URL
    private var rules: [ApprovalRule]
    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent("approval-rules.json")
        if FileManager.default.fileExists(atPath: file.path) {
            rules = try JSONDecoder().decode([ApprovalRule].self, from: Data(contentsOf: file))
        } else { rules = [] }
        guard rules.count <= Self.limit else { throw DarvisError.invalidRequest }
        Self.moveToUntilFirstUnlock(file)
    }
    public func all() -> [ApprovalRule] { rules }
    public func matches(_ request: CodexApprovalRequest, project: String) -> Bool {
        rules.contains { Self.rule($0, matches: request, project: project) }
    }

    public static func rule(_ rule: ApprovalRule, matches request: CodexApprovalRequest, project: String) -> Bool {
        guard rule.kind == request.kind else { return false }
        if rule.kind == .fileChange { return rule.project == resolved(project) && request.standingCoversFileChange }
        guard rule.kind == .command, let ruleCommand = rule.command, let command = request.command,
              let ruleFolder = rule.cwd, let cwd = request.cwd else { return false }
        let folderMatches = rule.includeSubfolders == true
            ? resolved(cwd) == ruleFolder || resolved(cwd).hasPrefix(ruleFolder.hasSuffix("/") ? ruleFolder : ruleFolder + "/")
            : cwd == ruleFolder
        guard folderMatches else { return false }
        guard rule.matchPrefix == true else { return command == ruleCommand }
        return commandStarts(command, with: ruleCommand)
    }

    static func commandStarts(_ command: String, with prefix: String) -> Bool {
        guard !command.contains(where: { $0.unicodeScalars.count > 1 && $0.unicodeScalars.contains(where: \.isASCII) }) else { return false }
        let trimmed = ShellCommand.unwrapped(command.trimmingCharacters(in: .whitespaces))
        guard trimmed == prefix || trimmed.hasPrefix(prefix + " ") else { return false }
        let rest = trimmed.dropFirst(prefix.count)
        guard !rest.contains(where: { ";&|`$<>\n\r(){}\\'\"*?[]".contains($0) }) else { return false }
        let isGit = programName(prefix.split(separator: " ").first ?? "") == "git"
        guard !rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains(where: { refusedArgument($0, git: isGit) }) else { return false }
        return !refusedProgram(trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })[...])
    }

    private static func programName(_ token: Substring) -> String { (token.split(separator: "/").last ?? token).lowercased() }

    private static func refusedProgram(_ words: ArraySlice<Substring>) -> Bool {
        guard let first = words.first else { return false }
        let arguments = words.dropFirst()
        switch programName(first) {
        case "git": return refusedGit(arguments)
        case "bash", "sh", "zsh": return arguments.contains(where: runsString)
        case "env": return arguments.contains(where: runsString) || refusedEnv(arguments)
        default: return false
        }
    }

    private static func runsString(_ token: Substring) -> Bool {
        token.hasPrefix("-") && !token.hasPrefix("--") && token.contains("c")
    }

    private static func refusedGit(_ arguments: ArraySlice<Substring>) -> Bool {
        var mayBeValue = false
        for token in arguments {
            if token == "config" { return true }
            if token.hasPrefix("-") { mayBeValue = !token.contains("="); continue }
            guard mayBeValue else { return false }
            mayBeValue = false
        }
        return false
    }

    private static func refusedEnvAssignment(_ token: Substring) -> Bool {
        guard let eq = token.firstIndex(of: "=") else { return false }
        let key = token[..<eq].uppercased()
        return key.hasPrefix("GIT_") || key.hasPrefix("DYLD_") || key.hasPrefix("LD_")
            || ["BASH_ENV", "ENV", "ZDOTDIR", "IFS", "PATH"].contains(key)
    }

    private static func refusedEnv(_ arguments: ArraySlice<Substring>) -> Bool {
        var rest = arguments
        while let token = rest.first {
            if token == "-u" { rest = rest.dropFirst(2); continue }
            if ["-i", "-", "-0", "-v", "--"].contains(token) { rest = rest.dropFirst(); continue }
            if !token.hasPrefix("-") && token.contains("=") {
                if refusedEnvAssignment(token) { return true }
                rest = rest.dropFirst(); continue
            }
            if token.hasPrefix("-") { return true }
            switch programName(token) {
            case "env": return true
            case "git": return refusedGit(rest.dropFirst()) || rest.dropFirst().contains { $0 == "-c" || $0.hasPrefix("-c") }
            default: return refusedProgram(rest)
            }
        }
        return false
    }

    private static let writingOptions = ["output", "exec", "upload-pack", "receive-pack", "config", "git-dir", "work-tree",
                                         "open-files-in-pager", "ext-diff", "compress-program",
                                         "textconv", "filters"]
    private static let singleDashActions = ["exec", "delete", "fprint", "fls"]

    private static func refusedArgument(_ token: Substring, git: Bool) -> Bool {
        if token.hasPrefix("/") || token.hasPrefix("~") || token.hasPrefix(":/") || token.hasPrefix("=") || token == ".."
            || token.contains("../") || token.hasSuffix("/..") || token.contains("=/") || token.contains("=~") { return true }
        if token.hasPrefix("--") {
            let name = token.dropFirst(2).prefix { $0 != "=" }
            return !name.isEmpty && writingOptions.contains { name.hasPrefix($0) || $0.hasPrefix(name) }
        }
        if token.hasPrefix("-"), token.count >= 2 {
            let name = token.dropFirst()
            if name.contains(where: { "oO/~".contains($0) }) || name.hasSuffix("..")
                || singleDashActions.contains(where: { name.hasPrefix($0) }) { return true }
        }
        return git && (token == "-c" || token.hasPrefix("-c"))
    }

    public func add(_ request: CodexApprovalRequest, project: String) throws {
        guard [.command, .fileChange].contains(request.kind) else { throw DarvisError.invalidRequest }
        try insert(Self.rule(for: request, project: project))
    }

    public static let limit = 200
    public static let fullRefusal = ApprovalDecide.rulesFullRefusal
    public static let unsavedAfterAllow = "허용은 보냈지만 항상 허용 규칙을 저장하지 못했어요. 다음에도 물어볼게요."

    public func admits(_ request: CodexApprovalRequest, project: String) -> Bool {
        guard [.command, .fileChange].contains(request.kind) else { return false }
        return Self.admits(Self.rule(for: request, project: project), into: rules)
    }

    static func admits(_ rule: ApprovalRule, into rules: [ApprovalRule]) -> Bool {
        rules.contains(where: { same($0, rule) }) || rules.count < limit
    }

    private static func same(_ a: ApprovalRule, _ b: ApprovalRule) -> Bool {
        a.kind == b.kind && a.command == b.command && a.cwd == b.cwd && a.project == b.project
            && (a.matchPrefix ?? false) == (b.matchPrefix ?? false)
    }

    private static func rule(for request: CodexApprovalRequest, project: String) -> ApprovalRule {
        ApprovalRule(id: UUID(), kind: request.kind,
                     command: request.kind == .command ? request.command : nil,
                     cwd: request.kind == .command ? request.cwd : nil,
                     project: request.kind == .fileChange ? resolved(project) : nil,
                     createdAt: Date())
    }

    public func addManual(kind: CodexApprovalKind, command: String?, folder: URL) throws {
        var isDirectory: ObjCBool = false
        let path = Self.resolved(folder.path)
        guard path.hasPrefix("/"), path != "/", path != Self.resolved(NSHomeDirectory()),
              FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DarvisError.unsupported("프로젝트 폴더 필요 · 홈 폴더·디스크 전체 제외")
        }
        switch kind {
        case .command:
            let text = (command ?? "").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.count <= 200, !text.contains(where: { ";&|`$<>\n\r(){}\\".contains($0) }) else {
                throw DarvisError.unsupported("한 줄 명령 필요 · ; & | $ 같은 연결 기호 제외")
            }
            try insert(ApprovalRule(id: UUID(), kind: .command, command: text, cwd: path, project: nil, createdAt: Date(),
                                    matchPrefix: true, includeSubfolders: true))
        case .fileChange:
            try insert(ApprovalRule(id: UUID(), kind: .fileChange, command: nil, cwd: nil, project: path, createdAt: Date()))
        default: throw DarvisError.invalidRequest
        }
    }

    private func insert(_ rule: ApprovalRule) throws {
        guard !rules.contains(where: { Self.same($0, rule) }) else { return }
        guard Self.admits(rule, into: rules) else { throw DarvisError.unsupported("자동 허용 규칙 최대 200개") }
        try persist(rules + [rule]); rules.append(rule)
    }
    public func remove(_ id: UUID) throws {
        let next = rules.filter { $0.id != id }
        try persist(next); rules = next
    }
    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
    private func persist(_ value: [ApprovalRule]) throws {
        let data = try JSONEncoder().encode(value)
        do { try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock) }
        catch { throw DarvisError.transport("자동 허용 규칙 저장 실패") }
    }
    private static func moveToUntilFirstUnlock(_ file: URL) {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        let current = fcntl(descriptor, F_GETPROTECTIONCLASS)
        guard current > 0, current != ProtectedFile.untilFirstUnlock else { return }
        _ = fcntl(descriptor, F_SETPROTECTIONCLASS, ProtectedFile.untilFirstUnlock)
    }
}
