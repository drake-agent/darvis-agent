import Foundation
import DarvisCore

package enum BubbleBar {
    package static let storageKey = "darvis.notch.bubbleBar"
    package static let setting = Setting(storageKey, default: true)
    package static var enabled: Bool { setting.value() }
    package static let autoPeekKey = "darvis.notch.autoPeek"
    package static let autoPeekSetting = Setting(autoPeekKey, default: true)
    package static var autoPeekEnabled: Bool { autoPeekSetting.value() }
    package static let autoPeekTimeout: Duration = .seconds(5)
    package static let idleTimeout: Duration = .seconds(8)
    package static let leaveTimeout: Duration = .seconds(2)
    package static let doneDuration: Duration = .seconds(1)
    package static let commandLimit = 60
    package static let titleLimit = 24
    package static let typingIdleTimeout: Duration = .seconds(30)
    package static let replyQuestionLimit = 120
    package static let replyChipLimit = 3
    package static let replyChipLabelLimit = 12
    package static let replyChipsTotalLimit = 30
    package static let replySentText = "✓ 보냄"

    package enum ReplyMode: Equatable, Sendable {
        case chips([String])
        case field
    }

    package enum Content: Equatable, Sendable {
        case approve(command: String, approvalID: UUID, digest: String?)
        case open(title: String)
        case running
        case reply(question: String, mode: ReplyMode, inputID: UUID, questionID: String)
        case agentAsk(ask: AgentInbox.Ask)
    }

    package enum Phase: Hashable, Sendable {
        case asking
        case done(String)
        case stopping
    }

    package struct Bar: Equatable, Sendable {
        package let taskID: UUID
        package let kind: TaskKind
        package var content: Content
        package var phase: Phase = .asking
        package init(taskID: UUID, kind: TaskKind, content: Content, phase: Phase = .asking) {
            self.taskID = taskID; self.kind = kind; self.content = content; self.phase = phase
        }
        package var glyph: String {
            if case .agentAsk(let ask) = content {
                return ask.agent == .claude ? "C" : "X"
            }
            return kind.isCodingAgent ? kind.agentGlyph : "D"
        }
        package var primaryTitle: String? {
            guard phase == .asking else { return nil }
            switch content {
            case .approve, .agentAsk: return "허용"
            case .open, .running: return "열기"
            case .reply: return nil
            }
        }
    }

    package static func bar(for ask: AgentInbox.Ask, now: Date = Date()) -> Bar? {
        guard ask.expiresAt > now, !ask.isQuestion, !AgentAskRow.needsFullView(ask) else { return nil }
        let label = ask.isDecision ? (ask.title ?? ask.tool) : (ask.detail.isEmpty ? ask.tool : ask.detail)
        guard !label.isEmpty, label.count <= commandLimit else { return nil }
        return Bar(taskID: UUID(), kind: ask.agent == .claude ? .claude : .codex, content: .agentAsk(ask: ask))
    }

    package static func bar(for task: TaskRecord, side: Int) -> Bar? {
        if side > 0 {
            guard task.kind.isCodingAgent, [.queued, .running].contains(task.status) else { return nil }
            return Bar(taskID: task.id, kind: task.kind, content: .running)
        }
        switch task.status {
        case .awaitingApproval:
            if let approval = task.pendingApproval, isSafe(approval, project: task.projectPath), let command = approval.command {
                return Bar(taskID: task.id, kind: task.kind, content: .approve(command: display(command), approvalID: approval.id,
                                                                                 digest: approval.proposalDigest))
            }
            return Bar(taskID: task.id, kind: task.kind, content: .open(title: shortTitle(task.title)))
        case .awaitingInput:
            return Bar(taskID: task.id, kind: task.kind, content: reply(for: task) ?? .open(title: shortTitle(task.title)))
        default:
            return nil
        }
    }

    package static func stillHolds(_ bar: Bar, task: TaskRecord?, asks: [AgentInbox.Ask] = []) -> Bool {
        if case .done = bar.phase { return true }
        if case .agentAsk(let ask) = bar.content {
            return asks.contains { $0.id == ask.id && $0.digest == ask.digest }
        }
        guard let task else { return false }
        switch bar.phase {
        case .done: return true
        case .stopping: return [.queued, .running, .cancelling].contains(task.status)
        case .asking: break
        }
        switch bar.content {
        case .approve(_, let approvalID, let digest):
            return task.status == .awaitingApproval && task.pendingApproval?.id == approvalID && task.pendingApproval?.proposalDigest == digest
        case .open: return task.status == .awaitingApproval || task.status == .awaitingInput
        case .running: return [.queued, .running].contains(task.status)
        case .reply(_, _, let inputID, _): return task.status == .awaitingInput && task.pendingInput?.id == inputID
        case .agentAsk: return false
        }
    }

    package static func watchKey(for task: TaskRecord?, stopping: Bool) -> String {
        guard let task else { return "gone" }
        return "\(task.status.rawValue)|\(task.pendingApproval?.id.uuidString ?? "")|\(task.pendingApproval?.proposalDigest ?? "")|\(task.pendingInput?.id.uuidString ?? "")|\(stopping)"
    }

    package static func synced(_ bar: Bar, task: TaskRecord?, asks: [AgentInbox.Ask] = [], stopping: Bool) -> Bar? {
        if bar.phase == .stopping, let task, [.queued, .running].contains(task.status), !stopping {
            var next = bar
            next.phase = .asking
            return stillHolds(next, task: task, asks: asks) ? next : nil
        }
        return stillHolds(bar, task: task, asks: asks) ? bar : nil
    }

    package static func replyStillPending(_ content: Content, task: TaskRecord) -> Bool {
        guard case .reply(_, _, let inputID, let questionID) = content, task.status == .awaitingInput,
              let input = task.pendingInput, input.id == inputID else { return false }
        return input.questions.contains { $0.id == questionID }
    }

    package struct ReturnHold: Sendable, Equatable {
        package enum Event: Sendable { case returnDown, returnUp, otherKeyDown, otherKeyUp }
        package enum Action: Sendable, Equatable {
            case pass
            case swallow
            case swallowAndHandBack
        }
        package private(set) var holding = false
        package init() {}
        package mutating func begin() { holding = true }
        package mutating func end() { holding = false }
        package mutating func feed(_ event: Event) -> Action {
            guard holding else { return .pass }
            switch event {
            case .returnDown, .otherKeyDown: return .swallow
            case .returnUp: holding = false; return .swallowAndHandBack
            case .otherKeyUp: return .pass
            }
        }
    }

    package static func reply(for task: TaskRecord, now: Date = Date()) -> Content? {
        guard task.status == .awaitingInput, let input = task.pendingInput, input.expiresAt > now,
              input.questions.count == 1, let question = input.questions.first else { return nil }
        let text = question.question.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text.count <= replyQuestionLimit else { return nil }
        let mode: ReplyMode
        if question.options.isEmpty {
            guard question.allowsFreeText else { return nil }
            mode = .field
        } else {
            let labels = question.options.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard labels.count <= replyChipLimit, labels.allSatisfy({ !$0.isEmpty && $0.count <= replyChipLabelLimit }),
                  labels.reduce(0, { $0 + $1.count }) <= replyChipsTotalLimit else { return nil }
            mode = .chips(labels)
        }
        return .reply(question: text, mode: mode, inputID: input.id, questionID: question.id)
    }

    package static func replyAnswers(_ content: Content, typed: String) -> [String: String]? {
        guard case .reply(_, _, _, let questionID) = content else { return nil }
        let answer = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, answer.utf8.count <= 8000 else { return nil }
        return [questionID: answer]
    }

    package static func text(_ bar: Bar) -> String {
        switch bar.phase {
        case .done(let text): return text
        case .stopping: return AgentStop.stoppingText
        case .asking: break
        }
        switch bar.content {
        case .approve(let command, _, _): return "\(command) 실행할까요?"
        case .open(let title): return "\(title) · 내용 확인 필요"
        case .running: return ""
        case .reply(let question, _, _, _): return question
        case .agentAsk(let ask):
            if let title = ask.title, !title.isEmpty { return title }
            let detail = ask.detail.isEmpty ? ask.tool : ask.detail
            return "\(detail) 실행할까요?"
        }
    }

    package static func display(_ command: String) -> String {
        ShellCommand.unwrapped(command.trimmingCharacters(in: .whitespacesAndNewlines))
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    package static func shortTitle(_ title: String) -> String { ShortTitle.text(title, limit: titleLimit) }

    private static let wordCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./:@+,=-".unicodeScalars)
    package static let codeRunningPrograms: Set<String> = ["git", "swift", "npm", "pnpm", "yarn", "pytest"]
    private static let fileReaders: Set<String> = ["cat", "head", "tail", "wc"]

    package static func isSafe(_ approval: CodexApprovalRequest, project: String?) -> Bool {
        guard approval.kind == .command, let raw = approval.command else { return false }
        guard raw.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else { return false }
        let command = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !command.isEmpty, command.count <= commandLimit else { return false }
        guard ShellCommand.unwrapped(command) == command else { return false }
        let words = command.split(separator: " ").map(String.init)
        guard let first = words.first, !first.contains("="), !first.contains("/"),
              words.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(wordCharacters.contains) }) else { return false }
        guard let project, project.hasPrefix("/"), let cwd = approval.cwd, cwd.hasPrefix("/") else { return false }
        let root = resolved(project)
        let base = resolved(cwd)
        guard inside(base, root) else { return false }
        guard let paths = pathArguments(words) else { return false }
        let mustBeFiles = fileReaders.contains(first)
        return paths.allSatisfy { isProjectPath($0, base: base, root: root, regularFile: mustBeFiles) }
    }

    static func pathArguments(_ words: [String]) -> [String]? {
        let args = Array(words.dropFirst())
        func isCount(_ word: String, _ prefix: String) -> Bool {
            word.count > prefix.count && word.hasPrefix(prefix) && word.dropFirst(prefix.count).allSatisfy { ("0"..."9").contains($0) }
        }
        func optionsThenPaths(_ args: ArraySlice<String>, allowed: Set<String>, counts: Bool = false, interleaved: Bool = false) -> [String]? {
            var paths: [String] = []
            for word in args {
                if word.hasPrefix("-") {
                    guard allowed.contains(word) || (counts && isCount(word, "-n")) else { return nil }
                    if !interleaved && !paths.isEmpty { return nil }
                } else {
                    paths.append(word)
                }
            }
            return paths
        }
        let program = words[0]
        if ["git", "swift", "npm", "pnpm", "yarn", "pytest"].contains(program), !codeRunningPrograms.contains(program) { return nil }
        switch program {
        case "git":
            guard let sub = args.first, ["status", "diff", "log", "show"].contains(sub) else { return nil }
            if sub != "status", !(args.contains("--no-ext-diff") && args.contains("--no-textconv")) { return nil }
            return optionsThenPaths(args.dropFirst(), allowed: ["--stat", "--oneline", "--short", "-s", "--name-only", "--no-ext-diff", "--no-textconv"],
                                    counts: true, interleaved: true)
        case "swift":
            guard let sub = args.first, ["build", "test"].contains(sub) else { return nil }
            var rest = args.dropFirst()[...]
            while let word = rest.first {
                rest = rest.dropFirst()
                switch word {
                case "-c":
                    guard let value = rest.first, ["debug", "release"].contains(value) else { return nil }
                    rest = rest.dropFirst()
                case "--filter":
                    guard let value = rest.first, !value.isEmpty,
                          value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") }) else { return nil }
                    rest = rest.dropFirst()
                default: return nil
                }
            }
            return []
        case "npm":
            return args == ["test"] || args == ["run", "test"] || args == ["run", "lint"] ? [] : nil
        case "pnpm", "yarn":
            return args == ["test"] ? [] : nil
        case "pwd":
            return args.isEmpty ? [] : nil
        case "ls":
            return optionsThenPaths(args[...], allowed: ["-l", "-a", "-la", "-al"])
        case "cat", "head", "tail", "wc":
            guard let paths = optionsThenPaths(args[...], allowed: ["-l"], counts: true), (1...3).contains(paths.count) else { return nil }
            return paths
        case "pytest":
            return optionsThenPaths(args[...], allowed: ["-q"], interleaved: true)
        default:
            return nil
        }
    }

    private static func isProjectPath(_ word: String, base: String, root: String, regularFile: Bool) -> Bool {
        guard !word.hasPrefix("/"), !word.hasPrefix("~"), !word.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            return false
        }
        let target = resolved(URL(fileURLWithPath: word, relativeTo: URL(fileURLWithPath: base, isDirectory: true)).absoluteURL.standardizedFileURL.path)
        guard inside(target, root) else { return false }
        guard regularFile else { return true }
        guard let type = (try? FileManager.default.attributesOfItem(atPath: target))?[.type] as? FileAttributeType else { return false }
        return type == .typeRegular
    }

    static func resolved(_ path: String) -> String {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            rest.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        var real = url.path
        if let pointer = realpath(url.path, nil) { real = String(cString: pointer); free(pointer) }
        return rest.reduce(real) { ($0 as NSString).appendingPathComponent($1) }
    }

    private static func inside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }
}
