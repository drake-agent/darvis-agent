import Foundation

public enum AnswerReaction: String, CaseIterable, Sendable, Identifiable {
    case thumbsUp = "👍", heart = "❤️", laugh = "😂", eyes = "👀"
    public var id: String { rawValue }
    public var spokenName: String {
        switch self {
        case .thumbsUp: "좋아요"
        case .heart: "하트"
        case .laugh: "웃음"
        case .eyes: "봤음"
        }
    }
}

public enum AnswerOfferKind: String, CaseIterable, Sendable {
    case summarize, explain, find, check, draft

    public var goText: String {
        let verb = switch self {
        case .summarize: "요약해"
        case .explain: "설명해"
        case .find: "찾아"
        case .check: "확인해"
        case .draft: "초안을 써"
        }
        return "👍 \(verb) 주세요. 답으로 글만 쓰고, 다른 것은 하나도 바꾸지 말아 주세요." // copy:prompt
    }

    public var sentLine: String {
        switch self {
        case .summarize: "👍 요약해 달라고 보냄"
        case .explain: "👍 설명해 달라고 보냄"
        case .find: "👍 찾아 달라고 보냄"
        case .check: "👍 확인해 달라고 보냄"
        case .draft: "👍 초안 써 달라고 보냄"
        }
    }
}

public struct AnswerComposerState: Sendable, Equatable {
    public var draft: String
    public var attachmentCount: Int
    public var isBusy: Bool
    public var sheetOpen: Bool
    public var canSend: Bool
    public var followUpUnavailableReason: String?

    public init(draft: String, attachmentCount: Int, isBusy: Bool, sheetOpen: Bool, canSend: Bool, followUpUnavailableReason: String?) {
        self.draft = draft; self.attachmentCount = attachmentCount; self.isBusy = isBusy
        self.sheetOpen = sheetOpen; self.canSend = canSend; self.followUpUnavailableReason = followUpUnavailableReason
    }
}

public enum AnswerGoRefusal: String, Sendable, Equatable {
    case missingTask, notConversation, notFinished, notNewest, tooOld, waitingCard, brokenConversation, irreversibleWord,
         unclearOffer, composerInUse, cannotFollowUp, alreadyTried
}

public enum AnswerGoDecision: Sendable, Equatable {
    case go(AnswerOfferKind)
    case refuse(AnswerGoRefusal)
}

public enum AnswerGoRule {
    public static let maxAge: TimeInterval = 30 * 60
    public static let maxTurns = 64
    public static let maxObjectLength = 40

    public static func decide(taskID: UUID, tasks: [TaskRecord], now: Date, composer: AnswerComposerState) -> AnswerGoDecision {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return .refuse(.missingTask) }
        guard task.kind == .conversation else { return .refuse(.notConversation) }
        guard task.status == .completed else { return .refuse(.notFinished) }
        guard !tasks.contains(where: { $0.id != task.id && $0.createdAt >= task.createdAt }) else { return .refuse(.notNewest) }
        let age = now.timeIntervalSince(task.updatedAt)
        guard age <= maxAge, age >= -60 else { return .refuse(.tooOld) }
        guard task.pendingApproval == nil, task.pendingInput == nil else { return .refuse(.waitingCard) }
        guard let turns = conversation(endingAt: task, in: tasks) else { return .refuse(.brokenConversation) }
        guard !turns.contains(where: { turn in texts(of: turn).contains { irreversibleWord(in: $0) != nil } }) else {
            return .refuse(.irreversibleWord)
        }
        guard let kind = offer(in: answerText(task)) else { return .refuse(.unclearOffer) }
        guard composer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, composer.draft.isEmpty,
              composer.attachmentCount == 0, !composer.isBusy, !composer.sheetOpen else { return .refuse(.composerInUse) }
        guard composer.canSend, composer.followUpUnavailableReason == nil else { return .refuse(.cannotFollowUp) }
        return .go(kind)
    }

    static func conversation(endingAt task: TaskRecord, in tasks: [TaskRecord]) -> [TaskRecord]? {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var turns = [task], seen: Set<UUID> = [task.id], current = task
        while let parent = current.parentTaskID {
            guard !seen.contains(parent), let next = byID[parent], turns.count < maxTurns else { return nil }
            seen.insert(parent); turns.append(next); current = next
        }
        return turns
    }

    private static func texts(of task: TaskRecord) -> [String] {
        [task.prompt, task.result ?? ""] + task.messages.map(\.text)
    }

    static func answerText(_ task: TaskRecord) -> String {
        if let result = task.result, !result.isEmpty { return result }
        return task.messages.last(where: { $0.role == .assistant })?.text ?? ""
    }

    private static let koreanIrreversible = [
        "보내", "보낼", "보냅", "보낸", "전송", "제출", "게시", "결제", "구매", "구입", "삭제", "지우", "지워", "지운", "지울", "없애",
        "제거", "옮기", "옮겨", "옮길", "이동", "배포", "실행", "이체", "송금", "입금", "출금", "공유", "업로드", "올려", "올리",
        "취소", "머지", "병합", "푸시", "설치", "초기화", "포맷", "덮어"]
    private static let englishIrreversible = [
        "send", "sent", "pay", "paid", "delete", "merge", "move", "push", "deploy", "run", "ran", "transfer", "share", "upload",
        "cancel", "remove", "erase", "wipe", "buy", "purchase", "submit", "post", "publish", "install", "execute", "exec",
        "rm", "sudo", "drop", "reset", "overwrite", "wire", "withdraw", "refund", "order", "approve"]

    public static func irreversibleWord(in text: String) -> String? {
        let flat = String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
            .filter { $0.properties.generalCategory != .format }))
        if let word = SpokenApprovalGate.classifyingWord(in: flat) { return word }
        if let word = koreanIrreversible.first(where: { flat.contains($0) }) { return word }
        let words = flat.split { !($0.isLetter || $0.isNumber) }
        for word in words {
            if let hit = englishIrreversible.first(where: { word.hasPrefix($0) }) { return hit }
        }
        return nil
    }

    private static let koreanEndings: [(AnswerOfferKind, [String])] = [
        (.summarize, ["요약해 드릴까요", "요약해드릴까요", "요약할까요", "요약해 볼까요", "요약해볼까요"]),
        (.explain, ["설명해 드릴까요", "설명해드릴까요", "설명할까요"]),
        (.find, ["찾아 드릴까요", "찾아드릴까요", "찾아 볼까요", "찾아볼까요", "찾을까요"]),
        (.check, ["확인해 드릴까요", "확인해드릴까요", "확인할까요", "확인해 볼까요", "확인해볼까요"]),
        (.draft, ["초안을 써 드릴까요", "초안을 써드릴까요", "초안을 작성해 드릴까요", "초안을 작성해드릴까요", "초안을 작성할까요"])]
    private static let englishLeads = ["shall i ", "should i ", "do you want me to ", "would you like me to ", "want me to "]
    private static let englishVerbs: [(AnswerOfferKind, [String])] = [
        (.summarize, ["summarize", "summarise"]), (.explain, ["explain"]), (.find, ["find"]), (.check, ["check"]), (.draft, ["draft"])]

    public static func offer(in answer: String) -> AnswerOfferKind? {
        let lines = answer.precomposedStringWithCompatibilityMapping.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let asking = lines.filter { $0.contains("?") }
        guard asking.count == 1, let line = lines.last, line == asking[0], line.hasSuffix("?"),
              line.filter({ $0 == "?" }).count == 1 else { return nil }
        let body = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
        if let (kind, object) = koreanOffer(body) ?? englishOffer(body), isPlainObject(object) { return kind }
        return nil
    }

    private static func koreanOffer(_ body: String) -> (AnswerOfferKind, String)? {
        for (kind, endings) in koreanEndings {
            for ending in endings where body.hasSuffix(" " + ending) {
                var head = String(body.dropLast(ending.count + 1))
                if kind == .draft { return (kind, head) }
                guard let last = head.last, last == "을" || last == "를" else { return nil }
                head.removeLast()
                return (kind, head)
            }
        }
        return nil
    }

    private static func englishOffer(_ body: String) -> (AnswerOfferKind, String)? {
        let lowered = body.lowercased()
        guard let lead = englishLeads.first(where: { lowered.hasPrefix($0) }) else { return nil }
        let rest = String(body.dropFirst(lead.count))
        for (kind, verbs) in englishVerbs {
            for verb in verbs where rest.lowercased().hasPrefix(verb + " ") {
                return (kind, String(rest.dropFirst(verb.count + 1)))
            }
        }
        return nil
    }

    private static let referringWords: Set<String> = [
        "그", "이", "저", "다", "위", "앞", "해당", "it", "its", "that", "this", "these", "those", "them", "they", "everything",
        "all", "rest", "above", "same", "previous", "earlier", "again", "other", "others", "whole", "both", "whatever", "here",
        "there", "said", "latter", "former", "one", "ones", "stuff", "things"]
    private static let referringStarts = [
        "그거", "그것", "그걸", "이거", "이것", "이걸", "저거", "저것", "저걸", "이대로", "그대로", "그렇게", "이렇게", "저렇게",
        "전부", "모두", "나머지", "아까", "방금", "위의", "앞의", "앞서", "해당", "거기", "여기", "그런", "이런", "저런", "다른"]
    private static let joiningWords: Set<String> = [
        "및", "그리고", "또는", "혹은", "다음", "뒤", "후", "and", "then", "or", "plus", "also", "after", "before", "but", "nor",
        "while", "afterwards"]
    private static let koreanVerbEndings = [
        "하고", "해서", "하며", "하면", "하는", "하기", "하여", "하자", "한다", "했던", "했고", "했다", "된", "되는", "되어", "됐던",
        "던", "줘", "주고", "라고", "다고", "면서", "어서", "아서", "니다", "세요", "해요", "어요", "아요", "을", "를"]
    private static let koreanVerbWords: Set<String> = ["해", "할", "한", "하다"]
    private static let englishOtherVerbs: Set<String> = [
        "make", "create", "write", "open", "close", "fix", "add", "edit", "save", "do", "go", "use", "start", "stop", "build",
        "sign", "accept", "reject", "rename", "archive", "replace", "restart", "convert", "translate", "paste", "fetch",
        "summarize", "summarise", "explain", "find", "check", "draft", "compare", "forward", "is", "are", "was", "were", "be",
        "been", "get", "got", "put", "take", "give", "let"]
    private static let articles: Set<String> = ["the", "a", "an", "my", "your", "our"]

    static func isPlainObject(_ raw: String) -> Bool {
        let object = raw.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces)
        guard !object.isEmpty, object.count <= maxObjectLength else { return false }
        let allowed = object.unicodeScalars.allSatisfy { scalar in
            (0xAC00...0xD7A3).contains(scalar.value) || (scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(Character(scalar))))
                || scalar == " " || scalar == "·"
        }
        guard allowed else { return false }
        let tokens = object.split(whereSeparator: { $0 == " " || $0 == "·" }).map { String($0).lowercased() }
        guard tokens.contains(where: { !articles.contains($0) }) else { return false }
        for token in tokens {
            if referringWords.contains(token) || joiningWords.contains(token) || koreanVerbWords.contains(token)
                || englishOtherVerbs.contains(token) { return false }
            if referringStarts.contains(where: { token.hasPrefix($0) }) { return false }
            if token.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) }),
               koreanVerbEndings.contains(where: { token.hasSuffix($0) }) || token.contains("그리고") || token.contains("하고") {
                return false
            }
        }
        return true
    }
}
