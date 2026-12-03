import Foundation
import DarvisCore

enum ClaudePermission {
    static let toolList = ["Read", "Glob", "Grep", "Edit", "Write", "Bash", "TodoWrite"]
    static let tools = Set(toolList)
    static let readTools: Set<String> = ["Read", "Glob", "Grep"]
    static let readOnlyToolList = ["Read", "Glob", "Grep", "TodoWrite"]
    static let conversationToolList = ["WebSearch", "WebFetch"]

    static func launchTools(conversationOnly: Bool, readOnly: Bool) -> [String] {
        conversationOnly ? conversationToolList : readOnly ? readOnlyToolList : toolList
    }

    static func approval(tool: String, input: [String: Any], project: URL) throws -> CodexApprovalRequest? {
        guard tools.contains(tool) else { throw DarvisError.invalidRequest }
        if tool == "TodoWrite" { return nil }
        if tool == "Bash" {
            guard let command = input["command"] as? String,
                  input["run_in_background"] as? Bool != true else { throw DarvisError.invalidRequest }
            let request = CodexApprovalRequest(kind: .command, command: command, cwd: project.path,
                reason: "Claude Code의 명령 실행 요청입니다. 셸 명령은 선택한 폴더 밖의 파일이나 네트워크에도 영향을 줄 수 있어요.")
            try request.validate()
            return request
        }
        if tool == "Glob" || tool == "Grep" { try checkSearchInput(tool: tool, input: input) }
        let name = (input["file_path"] as? String) ?? (input["path"] as? String) ?? "."
        if name.hasPrefix("~") { throw DarvisError.invalidRequest }
        let path = URL(fileURLWithPath: name.hasPrefix("/") ? name : project.path + "/" + name)
        let resolved = URL(fileURLWithPath: try CodexApprovalParser.containedPath(name, project: project, allowRoot: readTools.contains(tool)))
        guard !ProtectedPaths.contains(path.path, resolved.path) else { throw DarvisError.invalidRequest }
        if tool == "Glob" { try checkReach(root: resolved, project: project, readsContents: false, filters: nil) }
        if tool == "Grep" {
            try checkReach(root: resolved, project: project, readsContents: true,
                           filters: (input["glob"] as? String).map { try globAlternatives($0) })
        }
        if readTools.contains(tool) { return nil }
        guard let file = input["file_path"] as? String, !file.isEmpty else { throw DarvisError.invalidRequest }
        let diff: String
        if tool == "Write", let content = input["content"] as? String {
            diff = "파일 전체를 다음 내용으로 저장:\n" + content
        } else if tool == "Edit", let old = input["old_string"] as? String, let new = input["new_string"] as? String {
            diff = "\(input["replace_all"] as? Bool == true ? "모든 일치 항목" : "한 항목") 교체\n이전:\n\(old)\n이후:\n\(new)"
        } else { throw DarvisError.invalidRequest }
        let request = CodexApprovalRequest(kind: .fileChange, reason: "Claude Code가 요청한 파일 변경입니다.",
            files: [.init(path: path.path, operation: FileManager.default.fileExists(atPath: path.path) ? "update" : "add", diff: diff)])
        try request.validate()
        return request
    }

    static let globKeys: Set<String> = ["pattern", "path"]
    static let grepKeys: Set<String> = ["pattern", "path", "glob", "type", "output_mode", "-i", "-n", "-A", "-B", "-C",
                                        "context", "head_limit", "offset", "multiline"]
    static let searchWalkLimit = 100_000
    private static let commonEnvNames = [".env.local", ".env.development", ".env.production", ".env.test", ".env.example",
                                         ".env.dev", ".env.prod", ".env.staging"]

    private static func checkSearchInput(tool: String, input: [String: Any]) throws {
        guard Set(input.keys).isSubset(of: tool == "Glob" ? globKeys : grepKeys) else { throw DarvisError.invalidRequest }
        for (key, value) in input {
            switch key {
            case "pattern", "path", "glob", "type", "output_mode":
                guard let text = value as? String, !text.isEmpty, !(value is NSNumber) else { throw DarvisError.invalidRequest }
            case "-i", "-n", "multiline":
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw DarvisError.invalidRequest }
            default:
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      Double(number.int64Value) == number.doubleValue else { throw DarvisError.invalidRequest }
            }
        }
        guard input["pattern"] is String else { throw DarvisError.invalidRequest }
        if tool == "Glob", let pattern = input["pattern"] as? String { _ = try globAlternatives(pattern) }
    }

    static func globAlternatives(_ glob: String) throws -> [String] {
        guard glob.utf8.count <= 4096,
              !glob.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              !glob.contains(where: { "\\()|!".contains($0) }) else { throw DarvisError.invalidRequest }
        var alternatives: [String] = []
        var current = [""]
        var group: [String]? = nil
        for character in glob {
            switch character {
            case "{":
                guard group == nil else { throw DarvisError.invalidRequest }
                group = [""]
            case "}":
                guard let options = group else { throw DarvisError.invalidRequest }
                current = current.flatMap { head in options.map { head + $0 } }
                group = nil
            case "," where group != nil:
                group?.append("")
            case ",":
                alternatives += current
                current = [""]
            default:
                if group != nil { group![group!.count - 1].append(character) }
                else { current = current.map { $0 + String(character) } }
            }
            guard current.count <= 256 else { throw DarvisError.invalidRequest }
        }
        guard group == nil else { throw DarvisError.invalidRequest }
        alternatives += current
        for pattern in alternatives {
            guard !pattern.isEmpty, !pattern.hasPrefix("/"), !pattern.hasPrefix("~") else { throw DarvisError.invalidRequest }
            for component in pattern.split(separator: "/", omittingEmptySubsequences: true).map({ String($0).lowercased() }) {
                guard component != "..", !nameMayBeProtected(component) else { throw DarvisError.invalidRequest }
            }
        }
        return alternatives
    }

    private static func nameMayBeProtected(_ component: String) -> Bool {
        if component.allSatisfy({ $0 == "*" }) { return false }
        let wildcard = component.contains { "*?[".contains($0) }
        if !wildcard { return ProtectedPaths.contains(component) }
        if component.hasPrefix(".") || component.hasPrefix("[") { return true }
        guard let tokens = globTokens(component) else { return true }
        let names = ProtectedPaths.folders.union(ProtectedPaths.files).union(commonEnvNames)
        if names.contains(where: { globStates(tokens, after: $0).contains(tokens.count) }) { return true }
        let stars = tokens.prefix(while: { $0 == .star }).count
        let rest = Array(tokens.dropFirst(stars))
        let family = Array(".env.")
        return (0...(stars == 0 ? 0 : 3)).contains { covered in !globStates(rest, after: String(family[covered...])).isEmpty }
    }

    private enum GlobToken: Equatable { case star, any, char(Character), set(Set<Character>) }

    private static func globTokens(_ component: String) -> [GlobToken]? {
        var tokens: [GlobToken] = []
        var rest = Substring(component)
        while let character = rest.popFirst() {
            switch character {
            case "*": tokens.append(.star)
            case "?": tokens.append(.any)
            case "[":
                guard let close = rest.firstIndex(of: "]") else { return nil }
                let members = rest[..<close]
                guard !members.isEmpty, !members.contains(where: { "-^![:\\".contains($0) }) else { return nil }
                tokens.append(.set(Set(members)))
                rest = rest[rest.index(after: close)...]
            default: tokens.append(.char(character))
            }
        }
        return tokens
    }

    private static func globStates(_ tokens: [GlobToken], after text: String) -> Set<Int> {
        func closure(_ states: Set<Int>) -> Set<Int> {
            var result = states
            for state in states {
                var position = state
                while position < tokens.count, tokens[position] == .star, result.insert(position + 1).inserted { position += 1 }
            }
            return result
        }
        var states = closure([0])
        for character in text {
            var next: Set<Int> = []
            for state in states where state < tokens.count {
                switch tokens[state] {
                case .star: next.insert(state)
                case .any: next.insert(state + 1)
                case .char(let literal): if literal == character { next.insert(state + 1) }
                case .set(let members): if members.contains(character) { next.insert(state + 1) }
                }
            }
            states = closure(next)
            if states.isEmpty { break }
        }
        return states
    }

    private static func checkReach(root: URL, project: URL, readsContents: Bool, filters: [String]?) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder) else { throw DarvisError.invalidRequest }
        guard isFolder.boolValue else { return }
        let projectRoot = try CodexApprovalParser.containedPath(".", project: project, allowRoot: true)
        var failed = false
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                                                         options: [], errorHandler: { _, _ in failed = true; return false }) else {
            throw DarvisError.invalidRequest
        }
        var count = 0
        for case let entry as URL in walk {
            count += 1
            guard count <= searchWalkLimit, !failed else { throw DarvisError.invalidRequest }
            let values = try entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard entry.path.hasPrefix(root.path + "/") else { throw DarvisError.invalidRequest }
            let below = String(entry.path.dropFirst(root.path.count))
            if values.isSymbolicLink == true {
                let target = try CodexApprovalParser.containedPath(entry.path, project: project, allowRoot: false)
                var targetFolder: ObjCBool = false
                guard !ProtectedPaths.contains([below, target], below: [projectRoot]),
                      FileManager.default.fileExists(atPath: target, isDirectory: &targetFolder),
                      !readsContents || !targetFolder.boolValue else {
                    throw DarvisError.invalidRequest
                }
                continue
            }
            guard readsContents, ProtectedPaths.contains(below) else { continue }
            guard let filters else { throw DarvisError.invalidRequest }
            if values.isDirectory == true { continue }
            if filters.contains(where: { globMayMatch($0, path: entry.path) }) { throw DarvisError.invalidRequest }
        }
        guard !failed else { throw DarvisError.invalidRequest }
    }

    private static func globMayMatch(_ glob: String, path: String) -> Bool {
        let pattern = glob.replacingOccurrences(of: "**/", with: "*")
        let name = (path as NSString).lastPathComponent
        return fnmatch(pattern, name, FNM_CASEFOLD) == 0 || fnmatch("*" + pattern, path, FNM_CASEFOLD) == 0
            || fnmatch("*/" + pattern, path, FNM_CASEFOLD) == 0
    }
}
