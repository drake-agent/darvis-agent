import Foundation
import DarvisCore

public final class IrreversibleGate: @unchecked Sendable {
    public enum Outcome: String, Sendable {
        case allowed, declined, expired, stopped
        case noConfirmer = "no-confirmer"
        case retryRefused = "retry-refused"
    }
    public enum Answer: String, Sendable { case card, voice, none }
    public enum Prepared: Sendable {
        case ask(CodexApprovalRequest)
        case refuse(ConversationConfirmation)
    }

    public static let fileName = "irreversible-decisions.jsonl"
    public static let cannotUndo = "되돌릴 수 없어요"
    static let quoteLimit = 120

    public let logURL: URL
    private let lock = NSLock()
    private var refused: [String: ConversationConfirmation] = [:]

    public init(directory: URL) { logURL = directory.appendingPathComponent(Self.fileName) }

    private static let activeLock = NSLock()
    nonisolated(unsafe) private static weak var current: IrreversibleGate?
    public static var active: IrreversibleGate? {
        get { activeLock.withLock { current } }
        set { activeLock.withLock { current = newValue } }
    }

    private static let saidLock = NSLock()
    nonisolated(unsafe) private static var said: [UUID: (line: String, id: String)] = [:]
    nonisolated(unsafe) private static var lateSinks: [UUID: @Sendable (String) -> Void] = [:]

    static func noteSaid(_ approval: UUID, line: String, id: String) {
        let lateSink: (@Sendable (String) -> Void)? = saidLock.withLock {
            if let sink = lateSinks.removeValue(forKey: approval) { return sink }
            if said.count >= 64 { said.removeAll() }
            said[approval] = (line, id)
            return nil
        }
        lateSink?(line)
    }

    static func drainOrAttachLateSink(approvals: [UUID], sink: @escaping @Sendable (String) -> Void) -> [String] {
        guard !approvals.isEmpty else { return [] }
        return saidLock.withLock {
            var immediate: [String] = []
            for id in approvals {
                if let entry = said.removeValue(forKey: id) {
                    lateSinks.removeValue(forKey: id)
                    immediate.append(entry.line)
                } else {
                    if lateSinks.count >= 64 { lateSinks.removeAll() }
                    lateSinks[id] = sink
                }
            }
            return immediate
        }
    }

    static func answer(_ text: String, adding approvals: [UUID]) -> String {
        answerWithLines(text, adding: approvals).text
    }

    static func answerWithLines(_ text: String, adding approvals: [UUID]) -> (text: String, lines: [String]) {
        let entries = saidLock.withLock {
            approvals.compactMap { id -> (line: String, id: String)? in
                lateSinks.removeValue(forKey: id)
                return said.removeValue(forKey: id)
            }
        }
        let allLines = entries.map(\.line)
        let missing = entries.filter { !text.contains($0.id) }.map(\.line)
        guard !missing.isEmpty else { return (text, allLines) }
        let combined = (missing + [text.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }).joined(separator: "\n")
        return (combined, allLines)
    }

    public func newMessage() { lock.withLock { refused.removeAll() } }

    public func prepare(_ approval: CodexApprovalRequest, quote: String?) -> Prepared {
        if let previous = lock.withLock({ refused[Self.key(approval)] }) { return .refuse(previous) }
        var card = approval
        card.standing = nil
        let words = quote.map(Self.quote).flatMap { $0.isEmpty ? nil : $0 }
        card.reason = Self.cannotUndo + (words.map { " · 요청: \u{201C}\($0)\u{201D}" } ?? "")
        return .ask(card)
    }

    public func finish(_ card: CodexApprovalRequest, conversation: UUID?, outcome: Outcome, answer: Answer) {
        if outcome == .declined || outcome == .stopped {
            lock.withLock { refused[Self.key(card)] = outcome == .declined ? .declined : .stopped }
        }
        record(card, conversation: conversation, outcome: outcome, answer: answer)
    }

    public func record(_ card: CodexApprovalRequest, conversation: UUID?, outcome: Outcome, answer: Answer) {
        let line: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: Date()), "conversation": conversation?.uuidString ?? NSNull(),
            "tool": card.irreversible ?? "", "action": Self.action(card), "outcome": outcome.rawValue, "answer": answer.rawValue
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        lock.withLock {
            let path = logURL.path
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            _ = fchmod(descriptor, 0o600)
            _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        }
    }

    static func action(_ card: CodexApprovalRequest) -> String {
        var text = card.command ?? ""
        if card.irreversible == "textedit_write", let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        return SecretText.scrub(text) + (card.cwd.map { " · " + $0 } ?? "")
    }

    static func quote(_ words: String) -> String {
        let flat = String(String.UnicodeScalarView(words.unicodeScalars.filter {
            !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) && ![0x061C, 0x200E, 0x200F].contains($0.value)
        }.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
        let one = flat.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let scrubbed = SecretText.scrub(one)
        return scrubbed.count > quoteLimit ? String(scrubbed.prefix(quoteLimit)) + "…" : scrubbed
    }

    static func key(_ card: CodexApprovalRequest) -> String {
        let text = [card.irreversible ?? "", card.command ?? "", card.cwd ?? ""].joined(separator: "\u{1F}")
        return Data(text.utf8).sha256Hex
    }
}

extension ConversationTools {
    public static let stopped = "멈춰서 실행하지 않았어요." // copy:prompt

    public static let changedMeanwhile = "확인하는 사이 설정이 바뀌어 실행하지 않았어요. 다시 요청해 주세요." // copy:prompt

    public static func ran(_ text: String) -> Bool { ![declined, expired, stopped, changedMeanwhile].contains(text) && !text.hasPrefix(notStarted) }

    static func irreversibleTool(_ call: ConversationToolCall) -> String? {
        switch call {
        case .forget: ConversationToolCatalog.irreversibleMark("forget")
        case .write: ConversationToolCatalog.irreversibleMark("textedit_write")
        case .settings(.change): ConversationToolCatalog.irreversibleMark("change_setting")
        case .settings(.undo): ConversationToolCatalog.irreversibleMark("undo_setting")
        case .livePage(.reopen(_, let replace)): ConversationToolCatalog.irreversibleMark("live_page", gated: replace)
        case .instantRun(.finish(_, let action)): ConversationToolCatalog.irreversibleMark("instant_run_finish", gated: action.isGated)
        case .routine(.delete): ConversationToolCatalog.irreversibleMark("delete_routine")
        case .trigger(.delete): ConversationToolCatalog.irreversibleMark("delete_trigger")
        case .dasksCreate: ConversationToolCatalog.irreversibleMark(DasksDraft.toolName)
        case .dasksSteer: ConversationToolCatalog.irreversibleMark(DasksSteerDraft.toolName)
        case .dasksStop: ConversationToolCatalog.irreversibleMark(DasksStopDraft.toolName)
        case .dasksReprioritize: ConversationToolCatalog.irreversibleMark(DasksPriorityDraft.toolName)
        case .dasksHandoff: ConversationToolCatalog.irreversibleMark(DasksHandoffDraft.toolName)
        case .dasksTriageBatch: ConversationToolCatalog.irreversibleMark(DasksBatchTriageDraft.toolName)
        case .dispatchCoding: ConversationToolCatalog.irreversibleMark(ConversationToolCatalog.dispatchCoding)
        case .codingFollowUp: ConversationToolCatalog.irreversibleMark(CodingFollowUpDraft.toolName)
        case .codingStop: ConversationToolCatalog.irreversibleMark(CodingStopDraft.toolName)
        case .codingHandoff: ConversationToolCatalog.irreversibleMark(CodingHandoffDraft.toolName)
        case .t3Dispatch: ConversationToolCatalog.irreversibleMark(T3CodeDispatchDraft.toolName)
        case .grokBotSend: ConversationToolCatalog.irreversibleMark(GrokBotSendDraft.toolName)
        case .compareAgents: ConversationToolCatalog.irreversibleMark(ConversationToolCatalog.compareAgents)
        case .comparePick: ConversationToolCatalog.irreversibleMark(ConversationToolCatalog.comparePick)
        default: nil
        }
    }

    static func noConfirmer(_ approval: CodexApprovalRequest?) {
        guard let approval, approval.irreversible != nil else { return }
        IrreversibleGate.active?.record(approval, conversation: nil, outcome: .noConfirmer, answer: .none)
    }
}
