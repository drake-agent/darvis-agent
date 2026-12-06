import Foundation

public enum DasksBatchTriageAction: String, CaseIterable, Sendable, Equatable {
    case decide, ask, note

    public var label: String {
        switch self {
        case .decide: "결정"
        case .ask: "질문 응답"
        case .note: "답 메모"
        }
    }
}

public struct DasksBatchTriageItem: Sendable, Equatable {
    public static let maxChoiceBytes = 64
    public static let maxCommentChars = 500
    public static let maxNoteChars = 2_000
    public static let maxNoteBytes = 6_000

    public let card: String
    public let action: DasksBatchTriageAction
    public let choice: String
    public let comment: String

    public init(card: String, action: DasksBatchTriageAction, choice: String, comment: String) throws(DasksBoardError) {
        let cleanCard = card.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DasksRequests.isTaskID(cleanCard) else {
            throw .badText("Dasks 카드 id가 올바르지 않아요: \(cleanCard.prefix(40))")
        }
        let cleanChoice = choice.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !DasksRequests.holdsSecret(cleanChoice), !DasksRequests.holdsSecret(cleanComment) else {
            throw .badText(DasksRequests.secretRefusal)
        }
        guard cleanChoice.rangeOfCharacter(from: .newlines) == nil else {
            throw .badText("\(cleanCard)의 선택지에 줄바꿈을 넣을 수 없어요.")
        }
        switch action {
        case .decide:
            guard let decisionChoice = DasksChoice(rawValue: cleanChoice.lowercased()) else {
                throw .badText("\(cleanCard)의 결정 선택지는 approve, reject, retry 중 하나여야 해요.")
            }
            guard cleanComment.isEmpty || (DasksRequests.commentOK(cleanComment) && cleanComment.rangeOfCharacter(from: .newlines) == nil) else {
                throw .badText("\(cleanCard)의 메모는 한 줄, 500자 이하(< > 제외)로 써 주세요.")
            }
            self.card = cleanCard
            self.action = .decide
            self.choice = decisionChoice.rawValue
            self.comment = cleanComment
        case .ask:
            guard !cleanChoice.isEmpty, cleanChoice.utf8.count <= Self.maxChoiceBytes,
                  DasksRequests.commentOK(cleanChoice) else {
                throw .badText("\(cleanCard)의 질문 선택지가 비었거나 올바르지 않아요.")
            }
            guard cleanComment.isEmpty || (DasksRequests.commentOK(cleanComment) && cleanComment.rangeOfCharacter(from: .newlines) == nil) else {
                throw .badText("\(cleanCard)의 메모는 한 줄, 500자 이하(< > 제외)로 써 주세요.")
            }
            self.card = cleanCard
            self.action = .ask
            self.choice = cleanChoice
            self.comment = cleanComment
        case .note:
            guard cleanChoice.isEmpty else {
                throw .badText("\(cleanCard)의 note 동작은 choice를 비워야 해요.")
            }
            guard !cleanComment.isEmpty else {
                throw .badText("\(cleanCard)에 남길 답이 비어 있어요.")
            }
            let forbidden = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n\t"))
            let nonLFNewlines = CharacterSet.newlines.subtracting(CharacterSet(charactersIn: "\n"))
            guard cleanComment.count <= Self.maxNoteChars, cleanComment.utf8.count <= Self.maxNoteBytes,
                  cleanComment.rangeOfCharacter(from: forbidden) == nil,
                  cleanComment.rangeOfCharacter(from: nonLFNewlines) == nil else {
                throw .badText("\(cleanCard)의 답은 2,000자 이하의 일반 텍스트로 써 주세요.")
            }
            self.card = cleanCard
            self.action = .note
            self.choice = ""
            self.comment = cleanComment
        }
    }
}

public struct DasksBatchTriageDraft: Sendable, Equatable {
    public static let toolName = "dasks_triage_batch"
    public static let maxItems = 10
    public static let maxShownBytes = 4_000

    public let items: [DasksBatchTriageItem]

    public init(items: [DasksBatchTriageItem]) throws(DasksBoardError) {
        guard (1...Self.maxItems).contains(items.count) else {
            throw .badText("한 번에 처리할 Dasks 카드는 1–\(Self.maxItems)건이어야 해요.")
        }
        var seen: Set<String> = []
        for item in items {
            let key = item.card.lowercased()
            guard seen.insert(key).inserted else {
                throw .badText("같은 Dasks 카드가 중복돼 있어요: \(item.card)")
            }
        }
        self.items = items
    }
}

public struct DasksTriageResolvedItem: Sendable, Equatable {
    public let card: String
    public let title: String
    public let kind: DasksTurnKind
    public let action: DasksBatchTriageAction
    public let choiceLabel: String
    public let comment: String?
    public let revision: Int
    public let tap: DasksTap
    public let answerKey: String

    public init(card: String, title: String, kind: DasksTurnKind, action: DasksBatchTriageAction,
                choiceLabel: String, comment: String?, revision: Int, tap: DasksTap, answerKey: String) {
        self.card = card; self.title = title; self.kind = kind; self.action = action
        self.choiceLabel = choiceLabel; self.comment = comment; self.revision = revision
        self.tap = tap; self.answerKey = answerKey
    }
}

public struct DasksTriageBatchResolution: Sendable, Equatable {
    public let items: [DasksTriageResolvedItem]
    public let shown: String

    public init(items: [DasksTriageResolvedItem], shown: String) {
        self.items = items
        self.shown = shown
    }

    public static func resolve(_ draft: DasksBatchTriageDraft, turns: [DasksTurn]) throws(DasksBoardError) -> DasksTriageBatchResolution {
        var resolved: [DasksTriageResolvedItem] = []
        resolved.reserveCapacity(draft.items.count)
        for item in draft.items {
            guard let turn = turns.first(where: { $0.card.id.caseInsensitiveCompare(item.card) == .orderedSame }) else {
                throw .badText("\(item.card) 카드는 지금 내 차례에 없거나 이미 처리됐어요. dasks_turns로 다시 확인해 주세요.")
            }
            let comment: String? = item.comment.isEmpty ? nil : item.comment
            let title = sanitizeOneLine(turn.card.displayTitle, limit: 80)
            if let ask = turn.boardAsk {
                guard item.action == .ask else {
                    throw .badText("\(turn.card.id) 카드는 질문(ask) 카드예요. action을 \"ask\"로 지정하고 선택지(\(ask.request.choices.joined(separator: ", ")))를 골라 주세요.")
                }
                let matched = matchAskChoice(item.choice, allowed: ask.request.choices)
                guard let choiceKey = matched else {
                    throw .badText("\(turn.card.id)의 질문 선택지가 맞지 않아요. 고를 수 있는 값: \(ask.request.choices.joined(separator: ", "))")
                }
                let buttonLabel = ask.buttons.first(where: { $0.key == choiceKey })?.label ?? choiceKey
                let tap = DasksTap.answerAsk(ask.request, choice: choiceKey, comment: comment)
                resolved.append(DasksTriageResolvedItem(
                    card: turn.card.id, title: title, kind: turn.kind, action: .ask,
                    choiceLabel: sanitizeOneLine(buttonLabel, limit: 80), comment: comment,
                    revision: ask.request.revision, tap: tap, answerKey: turn.answerKey
                ))
            } else if let decision = turn.decision {
                guard item.action == .decide else {
                    let allowed = decision.choices.map(\.rawValue).joined(separator: ", ")
                    throw .badText("\(turn.card.id) 카드는 승인·결정 서명이 필요해요. action을 \"decide\"로 지정하고 \(allowed) 중 하나를 골라 주세요.")
                }
                guard let choice = DasksChoice(rawValue: item.choice), decision.choices.contains(choice) else {
                    let allowed = decision.choices.map(\.rawValue).joined(separator: ", ")
                    throw .badText("\(turn.card.id) 카드는 \(item.choice)를 받지 않아요. 고를 수 있는 값: \(allowed)")
                }
                let tap = DasksTap.decide(decision, choice, comment: comment)
                resolved.append(DasksTriageResolvedItem(
                    card: turn.card.id, title: title, kind: turn.kind, action: .decide,
                    choiceLabel: choice.label, comment: comment,
                    revision: decision.revision, tap: tap, answerKey: turn.answerKey
                ))
            } else {
                guard item.action == .note else {
                    throw .badText("\(turn.card.id) 카드는 서명 버튼이 없는 답 메모 카드예요. action을 \"note\"로 쓰고 comment에 답을 넣어 주세요.")
                }
                let tap = DasksTap.answer(card: turn.card.id, version: turn.card.version, text: item.comment)
                resolved.append(DasksTriageResolvedItem(
                    card: turn.card.id, title: title, kind: turn.kind, action: .note,
                    choiceLabel: "답 기록", comment: comment,
                    revision: turn.card.version, tap: tap, answerKey: turn.answerKey
                ))
            }
        }
        let shown = renderShown(resolved)
        guard shown.utf8.count <= DasksBatchTriageDraft.maxShownBytes else {
            throw .badText("한 번에 확인하기에 내용이 너무 길어요. 건수나 메모를 줄여 다시 요청해 주세요.")
        }
        guard !DasksRequests.holdsSecret(shown) else {
            throw .badText(DasksRequests.secretRefusal)
        }
        return DasksTriageBatchResolution(items: resolved, shown: shown)
    }

    private static func matchAskChoice(_ raw: String, allowed: [String]) -> String? {
        if let exact = allowed.first(where: { $0 == raw }) { return exact }
        let ci = allowed.filter { $0.caseInsensitiveCompare(raw) == .orderedSame }
        return ci.count == 1 ? ci[0] : nil
    }

    private static func sanitizeOneLine(_ text: String, limit: Int) -> String {
        let scrubbed = SecretText.scrub(text)
        let compact = scrubbed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let disallowed = CharacterSet.controlCharacters.union(.newlines)
        let filtered = String(compact.unicodeScalars.filter { !disallowed.contains($0) })
        guard filtered.count > limit else { return filtered }
        return String(filtered.prefix(max(1, limit - 1))) + "…"
    }

    private static func renderShown(_ items: [DasksTriageResolvedItem]) -> String {
        let heading = items.count == 1 ? "Dasks 내 차례 처리 (1건)" : "Dasks 내 차례 일괄 처리 (\(items.count)건)"
        let lines = items.enumerated().map { index, item -> String in
            var block = "\(index + 1). [\(item.kind.label)] \(item.card) · \(item.title) → \(item.choiceLabel) (rev \(item.revision))"
            if let comment = item.comment, !comment.isEmpty {
                let tag = item.action == .note ? "답" : "메모"
                let quoted = comment.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .map { "   | \($0)" }
                    .joined(separator: "\n")
                block += "\n   \(tag):\n\(quoted)"
            }
            return block
        }
        return heading + "\n" + lines.joined(separator: "\n")
    }
}

public struct DasksTriageItemOutcome: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case recorded(alreadyRecorded: Bool)
        case failed(reason: String)
    }

    public let card: String
    public let title: String
    public let choiceLabel: String
    public let status: Status

    public init(card: String, title: String, choiceLabel: String, status: Status) {
        self.card = card; self.title = title; self.choiceLabel = choiceLabel; self.status = status
    }

    public var succeeded: Bool {
        if case .recorded = status { return true }
        return false
    }
}

public struct DasksTriageBatchOutcome: Sendable, Equatable {
    public let results: [DasksTriageItemOutcome]
    public let remainingTurns: Int?
    public let cancelled: Bool

    public init(results: [DasksTriageItemOutcome], remainingTurns: Int?, cancelled: Bool = false) {
        self.results = results
        self.remainingTurns = remainingTurns
        self.cancelled = cancelled
    }

    public var succeededCount: Int { results.filter(\.succeeded).count }
    public var failedCount: Int { results.count - succeededCount }

    public var recordedIDs: String {
        results.filter(\.succeeded).map(\.card).joined(separator: ",")
    }

    public var report: String {
        let total = results.count
        let ok = succeededCount
        let fail = failedCount
        let remainingSuffix = remainingTurns.map { " · 남은 내 차례 \($0)건" } ?? ""
        let header: String
        if cancelled {
            header = "Dasks 일괄 처리 중단 (성공 \(ok)건 · 미완료 \(fail)건\(remainingSuffix))"
        } else if fail == 0 {
            header = "Dasks 일괄 처리 완료 (\(ok)/\(total)건\(remainingSuffix))"
        } else if ok > 0 {
            header = "Dasks 일괄 처리 부분 완료 (성공 \(ok)건 · 실패 \(fail)건\(remainingSuffix))"
        } else {
            header = "Dasks 일괄 처리 실패 (0/\(total)건\(remainingSuffix))"
        }
        let rows = results.map { item -> String in
            switch item.status {
            case .recorded(let already):
                let note = already ? "이미 기록돼 있어요" : "기록했어요"
                return "- ✓ \(item.card) · \(item.title) → \(item.choiceLabel) (\(note))"
            case .failed(let reason):
                return "- ✗ \(item.card) · \(item.title) → 실패 (\(reason))"
            }
        }
        return ([header] + rows).joined(separator: "\n")
    }
}

public struct ConversationStateChip: Sendable, Equatable, Identifiable {
    public enum Tone: String, Sendable, Equatable {
        case success, warning, error, neutral
    }

    public let id: UUID
    public let symbol: String
    public let text: String
    public let tone: Tone

    public init(id: UUID, symbol: String, text: String, tone: Tone) {
        self.id = id; self.symbol = symbol; self.text = text; self.tone = tone
    }

    public static let maxChips = 6
    public static let maxLabelChars = 44

    public static let stateTransitionTools: Set<String> = [
        DasksBatchTriageDraft.toolName,
        DasksDraft.toolName,
        DasksSteerDraft.toolName,
        DasksStopDraft.toolName,
        DasksPriorityDraft.toolName,
        DasksHandoffDraft.toolName,
        ConversationToolCatalog.dispatchCoding,
        CodingFollowUpDraft.toolName,
        CodingStopDraft.toolName,
        CodingHandoffDraft.toolName,
        T3CodeDispatchDraft.toolName,
        GrokBotSendDraft.toolName,
        ConversationToolCatalog.compareAgents,
        ConversationToolCatalog.comparePick,
        "remember", "forget",
        "change_setting", "undo_setting",
        "create_routine", "pause_routine", "resume_routine", "delete_routine",
        "create_trigger", "pause_trigger", "resume_trigger", "delete_trigger",
        "create_goal", "update_goal",
        "await_event", "close_wait",
        "create_event"
    ]

    public static func extract(from steps: [ConversationStep]?) -> (chips: [ConversationStateChip], overflow: Int) {
        guard let steps, !steps.isEmpty else { return ([], 0) }
        let matched = steps.compactMap(chip(for:))
        guard matched.count > maxChips else { return (matched, 0) }
        return (Array(matched.prefix(maxChips)), matched.count - maxChips)
    }

    private static func chip(for step: ConversationStep) -> ConversationStateChip? {
        guard step.state != .running, stateTransitionTools.contains(step.tool) else { return nil }
        let rawResult = step.result ?? ""
        let (tone, symbol) = classify(step: step, result: rawResult)
        let label = formatLabel(step: step, tone: tone, result: rawResult)
        return ConversationStateChip(id: step.id, symbol: symbol, text: label, tone: tone)
    }

    private static func classify(step: ConversationStep, result: String) -> (Tone, String) {
        let header = result.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if step.state == .failed {
            if isCancelledHeader(header) { return (.neutral, "minus.circle") }
            return (.error, "xmark.circle.fill")
        }
        if step.tool == DasksBatchTriageDraft.toolName {
            if header.hasPrefix("Dasks 일괄 처리 실패 (0/") { return (.error, "xmark.circle.fill") }
            if header.hasPrefix("Dasks 일괄 처리 부분 완료") || header.hasPrefix("Dasks 일괄 처리 중단") {
                return (.warning, "exclamationmark.triangle.fill")
            }
            if header.hasPrefix("Dasks 일괄 처리 완료") { return (.success, successSymbol(for: step.tool)) }
        }
        if isCancelledHeader(header) { return (.neutral, "minus.circle") }
        return (.success, successSymbol(for: step.tool))
    }

    private static func isCancelledHeader(_ header: String) -> Bool {
        header == "사용자가 거절했어요. 실행하지 않았습니다."
            || header == "확인 시간이 지났어요. 실행하지 않았습니다."
            || header == "멈춰서 실행하지 않았어요."
            || header == "확인하는 사이 설정이 바뀌어 실행하지 않았어요. 다시 요청해 주세요."
            || header.hasPrefix("시작하지 않았어요")
    }

    private static func successSymbol(for tool: String) -> String {
        switch tool {
        case DasksBatchTriageDraft.toolName: return "checkmark.seal.fill"
        case DasksDraft.toolName: return "plus.circle.fill"
        case DasksSteerDraft.toolName, CodingFollowUpDraft.toolName, T3CodeDispatchDraft.toolName, GrokBotSendDraft.toolName:
            return "arrow.right.circle.fill"
        case DasksStopDraft.toolName, CodingStopDraft.toolName, "pause_routine", "pause_trigger":
            return "pause.circle.fill"
        case DasksPriorityDraft.toolName: return "arrow.up.circle.fill"
        case DasksHandoffDraft.toolName, CodingHandoffDraft.toolName: return "arrow.left.arrow.right.circle.fill"
        case ConversationToolCatalog.dispatchCoding, ConversationToolCatalog.compareAgents: return "bolt.circle.fill"
        case "undo_setting": return "arrow.uturn.backward.circle.fill"
        default: return "checkmark.circle.fill"
        }
    }

    private static func formatLabel(step: ConversationStep, tone: Tone, result: String) -> String {
        let base: String
        if step.tool == DasksBatchTriageDraft.toolName, let compact = compactBatchSummary(result) {
            base = compact
        } else {
            let verb = clean(step.verb)
            let target = clean(step.target)
            let suffix: String
            switch tone {
            case .neutral: suffix = "취소됨"
            case .error: suffix = "실패"
            case .warning, .success: suffix = ""
            }
            let parts = [verb, target, suffix].filter { !$0.isEmpty }
            base = parts.joined(separator: " · ")
        }
        return truncate(clean(base), limit: maxLabelChars)
    }

    private static func compactBatchSummary(_ result: String) -> String? {
        let line = result.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard line.hasPrefix("Dasks 일괄 처리") else { return nil }
        return line.replacingOccurrences(of: "Dasks 일괄 처리 ", with: "Dasks 처리 ")
    }

    private static func clean(_ text: String) -> String {
        let cut = SecretText.redact(text)
        let scrubbed = SecretText.scrub(cut.text)
        var line = scrubbed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cut.removed > 0 { line = line.isEmpty ? "(가림)" : line + " (가림)" }
        return line
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(max(1, limit - 1))) + "…"
    }
}
