import Foundation

public enum ToolActivity {
    public static func chip(forTool name: String) -> String? {
        let tool = name.hasPrefix("mcp__darvis__") ? String(name.dropFirst("mcp__darvis__".count)) : name
        if let spec = ConversationToolCatalog.spec(named: tool) { return spec.chip }
        return webTools.contains(tool) ? ConversationToolCatalog.searching : nil
    }

    static let webTools: Set<String> = ["WebSearch", "WebFetch", "webSearch", "web_search"]

    public static let directAnswer = "바로 답하는 중"

    public static func agentChip(_ kind: TaskKind) -> String { "\(kind.agentTitle) \(StatusWord.working)" }

    public static func line(tool: String, input: [String: Any]) -> String {
        let detail: String
        if let path = (input["file_path"] as? String) ?? (input["path"] as? String) ?? (input["notebook_path"] as? String) {
            detail = URL(fileURLWithPath: path).lastPathComponent
        } else {
            detail = (input["command"] as? String).map(SecretText.scrubCommand) ?? (input["pattern"] as? String) ?? (input["query"] as? String)
                ?? (input["url"] as? String) ?? (input["description"] as? String) ?? ""
        }
        let flat = detail.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return flat.isEmpty ? tool : "\(tool) · \(String(flat.prefix(60)))"
    }
}

public struct AgentStep: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case read, search, edit, write, run, web, other }
    public var id: UUID
    public var kind: Kind
    public var tool: String
    public var detail: String
    public var added: Int?
    public var removed: Int?
    public var startedAt: Date
    public var callID: String?
    public enum State: String, Codable, Sendable { case running, done, failed }
    public var state: State?
    public init(id: UUID = UUID(), kind: Kind, tool: String, detail: String, added: Int? = nil, removed: Int? = nil, startedAt: Date = Date(),
                callID: String? = nil, state: State? = nil) {
        self.id = id; self.kind = kind; self.tool = tool; self.detail = detail
        self.added = added; self.removed = removed; self.startedAt = startedAt
        self.callID = callID; self.state = state
    }
}

public struct AgentStepSummary: Codable, Sendable, Equatable {
    public var count: Int
    public var added: Int
    public var removed: Int
    public var finishedAt: Date?
    public init(count: Int = 0, added: Int = 0, removed: Int = 0, finishedAt: Date? = nil) {
        self.count = count; self.added = added; self.removed = removed; self.finishedAt = finishedAt
    }
}

extension ToolActivity {
    public static func step(tool: String, input: [String: Any], at date: Date = Date()) -> AgentStep {
        func file(_ key: String = "file_path") -> String {
            let path = (input[key] as? String) ?? (input["path"] as? String) ?? (input["notebook_path"] as? String) ?? ""
            return path.isEmpty ? "" : URL(fileURLWithPath: path).lastPathComponent
        }
        func text(_ keys: String...) -> String { keys.lazy.compactMap { input[$0] as? String }.first.map(flat) ?? "" }
        switch tool {
        case "Read", "NotebookRead":
            return AgentStep(kind: .read, tool: tool, detail: file(), startedAt: date)
        case "Grep", "Glob", "LS":
            return AgentStep(kind: .search, tool: tool, detail: text("pattern", "path"), startedAt: date)
        case "Edit":
            let counts = lineChange(old: input["old_string"] as? String ?? "", new: input["new_string"] as? String ?? "")
            return AgentStep(kind: .edit, tool: tool, detail: file(), added: counts.added, removed: counts.removed, startedAt: date)
        case "MultiEdit":
            var added = 0, removed = 0
            for edit in input["edits"] as? [[String: Any]] ?? [] {
                let counts = lineChange(old: edit["old_string"] as? String ?? "", new: edit["new_string"] as? String ?? "")
                added += counts.added; removed += counts.removed
            }
            return AgentStep(kind: .edit, tool: tool, detail: file(), added: added, removed: removed, startedAt: date)
        case "NotebookEdit":
            let counts = lineChange(old: "", new: input["new_source"] as? String ?? "")
            return AgentStep(kind: .edit, tool: tool, detail: file("notebook_path"), added: counts.added, removed: 0, startedAt: date)
        case "Write":
            return AgentStep(kind: .write, tool: tool, detail: file(), added: lines(input["content"] as? String ?? ""), removed: 0, startedAt: date)
        case "Bash", "BashOutput":
            let command = (input["command"] as? String).map { flat(SecretText.scrubCommand($0)) }
            return AgentStep(kind: .run, tool: tool, detail: command ?? text("description"), startedAt: date)
        case "WebSearch", "WebFetch":
            return AgentStep(kind: .web, tool: tool, detail: text("query", "url"), startedAt: date)
        default:
            let line = line(tool: tool, input: input)
            return AgentStep(kind: .other, tool: tool, detail: line == tool ? "" : String(line.dropFirst(tool.count + 3)), startedAt: date)
        }
    }

    public static func step(codexItem item: [String: Any], at date: Date = Date()) -> AgentStep? {
        guard var step = codexStep(item, at: date) else { return nil }
        step.callID = item["id"] as? String
        step.state = .running
        return step
    }

    public static func codexItemFailed(_ item: [String: Any]) -> Bool {
        if let status = item["status"] as? String, ["failed", "declined"].contains(status) { return true }
        if let code = item["exitCode"] as? Int, code != 0 { return true }
        return false
    }

    private static func codexStep(_ item: [String: Any], at date: Date) -> AgentStep? {
        switch item["type"] as? String {
        case "commandExecution":
            let raw = (item["command"] as? String) ?? (item["command"] as? [String])?.joined(separator: " ") ?? ""
            return AgentStep(kind: .run, tool: "command", detail: flat(SecretText.scrubCommand(raw)), startedAt: date)
        case "fileChange":
            let changes = item["changes"] as? [[String: Any]] ?? []
            var added = 0, removed = 0
            for change in changes {
                let counts = diffCounts(change["diff"] as? String ?? "", operation: (change["kind"] as? [String: Any])?["type"] as? String)
                added += counts.added; removed += counts.removed
            }
            let names = changes.compactMap { ($0["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }
            let detail = names.count > 1 ? "\(names[0]) 외 \(names.count - 1)개" : (names.first ?? "")
            let creates = !changes.isEmpty && changes.allSatisfy { ($0["kind"] as? [String: Any])?["type"] as? String == "add" }
            return AgentStep(kind: creates ? .write : .edit, tool: "fileChange", detail: detail, added: added, removed: removed, startedAt: date)
        case "webSearch":
            return AgentStep(kind: .web, tool: "webSearch", detail: flat(item["query"] as? String ?? ""), startedAt: date)
        case "mcpToolCall":
            return AgentStep(kind: .other, tool: "mcp", detail: flat(item["tool"] as? String ?? item["name"] as? String ?? ""), startedAt: date)
        default: return nil
        }
    }

    public static func lines(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var parts = text.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        return parts.count
    }

    public static func lineChange(old: String, new: String) -> (added: Int, removed: Int) {
        func split(_ text: String) -> [Substring] {
            guard !text.isEmpty else { return [] }
            var parts = text.split(separator: "\n", omittingEmptySubsequences: false)
            if parts.last == "" { parts.removeLast() }
            return parts
        }
        let a = split(old), b = split(new)
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let oldMiddle = a[head..<(a.count - tail)], newMiddle = b[head..<(b.count - tail)]
        guard oldMiddle.count * newMiddle.count <= 4_000_000 else { return (newMiddle.count, oldMiddle.count) }
        let difference = Array(newMiddle).difference(from: Array(oldMiddle))
        return (difference.insertions.count, difference.removals.count)
    }

    public static func diffCounts(_ diff: String, operation: String? = nil) -> (added: Int, removed: Int) {
        if operation == "add" { return (lines(diff), 0) }
        if operation == "delete" { return (0, lines(diff)) }
        var added = 0, removed = 0
        var oldLeft = 0, newLeft = 0
        for row in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if oldLeft > 0 || newLeft > 0 {
                if row.hasPrefix("+") { added += 1; newLeft -= 1 }
                else if row.hasPrefix("-") { removed += 1; oldLeft -= 1 }
                else if row.hasPrefix("\\") { continue }
                else { oldLeft -= 1; newLeft -= 1 }
                oldLeft = max(0, oldLeft); newLeft = max(0, newLeft)
            } else if row.hasPrefix("@@"), let range = hunkLengths(row) {
                (oldLeft, newLeft) = range
            }
        }
        return (added, removed)
    }

    private static func hunkLengths(_ header: Substring) -> (Int, Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func length(_ part: Substring) -> Int? {
            let numbers = part.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            return numbers.count > 1 ? Int(numbers[1]) : (Int(numbers[0]) != nil ? 1 : nil)
        }
        guard let old = length(parts[1]), let new = length(parts[2]) else { return nil }
        return (old, new)
    }

    private static func flat(_ text: String) -> String {
        String(text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).prefix(120))
    }
}
