import Foundation
import DarvisCore

public enum CallDeskIntent: Equatable, Sendable {
    case newJob(String)
    case steer(jobID: String?, text: String)
    case status(jobID: String?)
    case cancel(jobID: String?)
    case chat
}

public struct CallDeskReply: Equatable, Sendable {
    public var say: String
    public var intent: CallDeskIntent
    public var addressee: AddresseeVerdict

    public init(say: String, intent: CallDeskIntent, addressee: AddresseeVerdict) {
        self.say = say
        self.intent = intent
        self.addressee = addressee
    }
}

public enum CallDeskAction: Equatable, Sendable {
    case newJob(text: String, say: String)
    case steer(jobID: String, text: String, say: String)
    case cancel(jobID: String, say: String)
    case status(jobID: String?, say: String)
    case ask(String)
    case chat(String)
}

public enum CallFrontDesk {
    public static let deadline: Duration = .seconds(2)

    public static let system = """
    너는 음성 비서 Darvis의 통화 프론트 데스크야. 사용자가 Darvis와 통화하려고 직접 통화 창을 연 상태야. 들린 말은 기본적으로 Darvis에게 한 말이야.
    Darvis에게 한 말(darvis): 명령·부탁, 정보 질문, 평범한 대화, "너"라고 부르는 말. other는 사람 이름·호칭, 옆 사람과 정하는 말이 명백할 때, 방송 문장이 명백할 때만. 망설여지면 darvis.
    동시에 그 줄이 무엇을 원하는지 정해.
    intent는 newJob(새 일), steer(진행 중인 일을 말로 바꾸기), status(진행 상황), cancel(멈추기), chat(그냥 대화) 중 하나.
    say는 소리 내어 읽을 한국어 한 문장이고 15단어를 넘기지 마. 구체적 새 일이면 사용자가 말한 대상(파일, 앱, 사람, 번호)만 짧게 되풀이하고 다음에 할 일을 붙여. 예: "아바타 치아랑 피부 정리해서 맥에서 다시 렌더할게요." 원문을 그대로 읽지 마. 말하지 않은 내용은 지어내지 마. 인사·잡담·짧은 시각 질문("몇 시")은 되풀이 없이 "네". steer면 어느 일인지 말해. 예: "2번 작업에 나시티 추가할게요." "아니 그거 말고"는 steer.
    job은 번호 문자열("1")이거나 빈 문자열. 어느 일인지 애매하면 job을 비우고 say로 번호를 물어. 추측하지 마.
    text는 새 일이나 바꿀 내용. 원문을 짧게 남겨.
    지난 통화 블록이 있으면 지난 통화를 묻는 말에 그 내용으로 짧게 답해. 그 답은 intent chat이고, say에 답을 넣어.
    JSON 한 줄로만 답해: {"to":"darvis"|"other"|"unsure","why":"옆 사람에게 한 말"|"다른 사람 목소리"|"혼잣말 같아요"|"","say":"","intent":"newJob"|"steer"|"status"|"cancel"|"chat","job":"","text":""}
    """

    public static func rules(_ text: String, jobs: [CallJobSnapshot]) -> CallDeskReply {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return CallDeskReply(say: "네", intent: .chat, addressee: .toDarvis)
        }
        let active = jobs.filter { $0.state.isActive }
        let named = CallJobRef.explicitID(trimmed)
        if isCancel(trimmed) {
            return cancelReply(named: named, active: active, jobs: jobs)
        }
        if CallJobRef.isVague(trimmed) || isCorrection(trimmed) || isAttach(trimmed) {
            return steerReply(named: named, text: trimmed, active: active)
        }
        if isStatus(trimmed) {
            return CallDeskReply(
                say: statusSay(jobID: named, jobs: jobs),
                intent: .status(jobID: named),
                addressee: .toDarvis
            )
        }
        if isChat(trimmed) {
            return CallDeskReply(say: "네", intent: .chat, addressee: .toDarvis)
        }
        if isTrivialAsk(trimmed) {
            return CallDeskReply(say: "바로 볼게요", intent: .newJob(trimmed), addressee: .toDarvis)
        }
        return CallDeskReply(say: spokenAck(trimmed), intent: .newJob(trimmed), addressee: .toDarvis)
    }

    public static func decide(_ reply: CallDeskReply, jobs: [CallJobSnapshot]) -> CallDeskAction {
        let active = jobs.filter { $0.state.isActive }
        switch reply.intent {
        case .newJob(let text):
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { return .chat(reply.say) }
            return .newJob(text: body, say: reply.say)
        case .steer(let jobID, let text):
            if let jobID {
                if active.contains(where: { $0.id == jobID }) {
                    return .steer(jobID: jobID, text: text, say: reply.say)
                }
                return .ask("어느 작업을 바꿀까요? 번호로 말해 주세요")
            }
            if active.count == 1, let only = active.first {
                return .steer(jobID: only.id, text: text, say: reply.say)
            }
            if active.isEmpty {
                let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if body.isEmpty { return .chat(reply.say) }
                let canned: Set<String> = ["", "네", "볼게요", "바로 볼게요", "알겠어요"]
                let say = canned.contains(reply.say) ? spokenAck(body) : reply.say
                return .newJob(text: body, say: say)
            }
            let ask = reply.say.isEmpty ? "어느 작업을 바꿀까요? 번호로 말해 주세요" : reply.say
            return .ask(ask)
        case .cancel(let jobID):
            if let jobID {
                if jobs.contains(where: { $0.id == jobID }) {
                    return .cancel(jobID: jobID, say: reply.say)
                }
                return .ask("어느 작업을 멈출까요? 번호로 말해 주세요")
            }
            if active.count == 1, let only = active.first {
                return .cancel(jobID: only.id, say: reply.say)
            }
            if active.isEmpty { return .chat("지금 하는 일이 없어요") }
            let ask = reply.say.isEmpty ? "어느 작업을 멈출까요? 번호로 말해 주세요" : reply.say
            return .ask(ask)
        case .status(let jobID):
            return .status(jobID: jobID, say: statusSay(jobID: jobID, jobs: jobs))
        case .chat:
            return .chat(reply.say)
        }
    }

    public static func statusSay(jobID: String?, jobs: [CallJobSnapshot]) -> String {
        if let jobID {
            guard let job = jobs.first(where: { $0.id == jobID }) else { return "그 번호의 작업은 없어요" }
            return namedStatus(job)
        }
        let active = jobs.filter { $0.state.isActive }
        if active.isEmpty { return "지금 하는 일이 없어요" }
        if active.count == 1, let only = active.first { return namedStatus(only) }
        return active.map { job in
            if let summary = job.summary, !summary.isEmpty {
                return "\(job.id)번 \(job.state.title) \(summary)"
            }
            return "\(job.id)번 \(job.state.title)"
        }.joined(separator: ", ")
    }

    public static func parseModel(_ output: String) -> CallDeskReply? {
        guard let verdict = AddresseeFormat.parse(output) else { return nil }
        guard let open = output.firstIndex(of: "{"), let close = output.lastIndex(of: "}"), open < close,
              let data = String(output[open...close]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rawSay = (object["say"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let baseSay = clipSay(rawSay.isEmpty ? "네" : rawSay)
        let name = ((object["intent"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let jobRaw = ((object["job"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let jobID: String? = jobRaw.isEmpty ? nil : jobRaw
        let body = ((object["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let intent: CallDeskIntent
        let say: String
        switch name {
        case "newjob":
            intent = .newJob(body)
            say = clipWords(baseSay, limit: 15)
        case "steer":
            intent = .steer(jobID: jobID, text: body)
            say = clipWords(baseSay, limit: 15)
        case "status":
            intent = .status(jobID: jobID)
            say = baseSay
        case "cancel":
            intent = .cancel(jobID: jobID)
            say = baseSay
        case "chat":
            intent = .chat
            say = baseSay
        default: return nil
        }
        return CallDeskReply(say: say, intent: intent, addressee: verdict)
    }

    public static func markUnsure(_ reply: CallDeskReply) -> CallDeskReply {
        CallDeskReply(say: reply.say, intent: reply.intent, addressee: .unsure(AddresseeReason.failed))
    }

    public static func input(line: String, context: AddresseeContext, jobs: [CallJobSnapshot], recap: String? = nil) -> String {
        var text = ""
        if let recap, !recap.isEmpty { text += recap + "\n\n" }
        let active = jobs.filter { $0.state.isActive }
        if !active.isEmpty {
            text += "지금 하는 일:\n"
            for job in active {
                text += "- \(job.id)번 [\(job.state.title)] \(clipLine(job.text))\n"
            }
        }
        text += AddresseeFormat.input(line: line, context: context)
        return text
    }

    public static func clipSay(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var sentences = 0
        var cut = flat.endIndex
        var index = flat.startIndex
        while index < flat.endIndex {
            let character = flat[index]
            let next = flat.index(after: index)
            if character == "." || character == "!" || character == "?" || character == "。" {
                sentences += 1
                cut = next
                if sentences >= 2 { break }
            }
            index = next
        }
        let spoken = sentences >= 2 ? String(flat[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines) : flat
        guard spoken.count > 180 else { return spoken }
        return String(spoken.prefix(180)) + "…"
    }

    private static func namedStatus(_ job: CallJobSnapshot) -> String {
        if let summary = job.summary, !summary.isEmpty {
            return "\(job.id)번은 \(job.state.spoken) \(summary)"
        }
        return "\(job.id)번은 \(job.state.spoken)"
    }

    private static func isCancel(_ text: String) -> Bool {
        if text.contains("취소하지") || text.contains("멈추지") { return false }
        if text.contains("멈춰") || text.contains("그만") || text.contains("중지") || text.contains("취소") { return true }
        let lower = text.lowercased()
        return lower.contains("stop") || lower.contains("cancel")
    }

    private static func isStatus(_ text: String) -> Bool {
        if text.contains("진행") || text.contains("어떻게 돼") || text.contains("어떻게 되") || text.contains("상태") {
            return true
        }
        return text.lowercased().contains("status")
    }

    private static func cancelReply(named: String?, active: [CallJobSnapshot], jobs: [CallJobSnapshot]) -> CallDeskReply {
        if let named {
            if jobs.contains(where: { $0.id == named }) {
                return CallDeskReply(say: "\(named)번 멈출게요", intent: .cancel(jobID: named), addressee: .toDarvis)
            }
            return CallDeskReply(say: "어느 작업을 멈출까요? 번호로 말해 주세요", intent: .cancel(jobID: nil), addressee: .toDarvis)
        }
        if active.isEmpty {
            return CallDeskReply(say: "지금 하는 일이 없어요", intent: .chat, addressee: .toDarvis)
        }
        if active.count == 1, let only = active.first {
            return CallDeskReply(say: "\(only.id)번 멈출게요", intent: .cancel(jobID: only.id), addressee: .toDarvis)
        }
        return CallDeskReply(say: "어느 작업을 멈출까요? 번호로 말해 주세요", intent: .cancel(jobID: nil), addressee: .toDarvis)
    }

    private static func steerReply(named: String?, text: String, active: [CallJobSnapshot]) -> CallDeskReply {
        if active.isEmpty {
            if isCorrection(text) {
                return CallDeskReply(say: "지금 하는 일이 없어요", intent: .chat, addressee: .toDarvis)
            }
            return CallDeskReply(say: spokenAck(text), intent: .newJob(text), addressee: .toDarvis)
        }
        if let named, active.contains(where: { $0.id == named }) {
            return CallDeskReply(say: steerSay(id: named, text: text), intent: .steer(jobID: named, text: text), addressee: .toDarvis)
        }
        if named != nil {
            return CallDeskReply(say: "어느 작업을 바꿀까요? 번호로 말해 주세요", intent: .steer(jobID: nil, text: text), addressee: .toDarvis)
        }
        if active.count == 1, let only = active.first {
            return CallDeskReply(say: steerSay(id: only.id, text: text), intent: .steer(jobID: only.id, text: text), addressee: .toDarvis)
        }
        return CallDeskReply(say: "어느 작업을 바꿀까요? 번호로 말해 주세요", intent: .steer(jobID: nil, text: text), addressee: .toDarvis)
    }

    private static func spokenAck(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || isChat(trimmed) || isTrivialAsk(trimmed) { return "바로 볼게요" }
        let title = jobTitle(trimmed)
        if title.isEmpty || title == "그거" || title == "그 작업" { return "바로 볼게요" }
        let words = title.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let capped = words.prefix(14).joined(separator: " ")
        let spoken: String
        if trimmed.contains("알려") && !title.contains("알려") {
            spoken = clipWords("\(capped) 알려볼게요", limit: 15)
        } else {
            spoken = "\(capped)할게요"
        }
        if spoken == trimmed { return "바로 볼게요" }
        return spoken
    }

    private static func steerSay(id: String, text: String) -> String {
        if isCorrection(text) { return "\(id)번 작업은 방금 거 말고요" }
        let delta = jobTitle(withoutJobRef(text))
        if delta.isEmpty || delta == "그거" || delta == "그 작업" {
            return "\(id)번 작업으로 바꿀게요"
        }
        return clipWords("\(id)번 작업에 \(delta)할게요", limit: 15)
    }

    private static func jobTitle(_ text: String) -> String {
        var title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for filler in ["음 ", "어 ", "아 ", "그 "] where title.hasPrefix(filler) {
            title = String(title.dropFirst(filler.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        let suffixes = [
            "해 주세요", "해주세요", "해 줄래", "해줄래", "해 줘", "해줘", "해 봐", "해봐",
            "알려 주세요", "알려주세요", "알려 줘", "알려줘", "부탁해", "부탁", "어줘", "주세요", "줘", "좀",
        ]
        var stripping = true
        while stripping {
            stripping = false
            for suffix in suffixes where title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                stripping = true
                break
            }
        }
        if title.hasSuffix("해") {
            title = String(title.dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }

    private static func withoutJobRef(_ text: String) -> String {
        guard let expression = try? NSRegularExpression(
            pattern: CallJobRef.numericReferencePattern + #"(?:\s*작업)?(?:\s*(?:으로|[에은는을를]))?"#,
            options: []
        ) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var replaced = text
        for match in expression.matches(in: text, range: range).reversed() {
            guard let number = Range(match.range(at: 1), in: text), CallJobRef.explicitID(String(text[number])) != nil,
                  let span = Range(match.range, in: replaced) else { continue }
            replaced.replaceSubrange(span, with: " ")
        }
        return replaced.split(whereSeparator: { $0.isWhitespace }).map(String.init).joined(separator: " ")
    }

    private static func isChat(_ text: String) -> Bool {
        let stripped = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
        let chats: Set<String> = [
            "안녕", "안녕하세요", "하이", "헬로", "hello", "hi", "고마워", "고맙습니다", "감사합니다", "감사",
            "심심해", "뭐해", "잘자", "잘 자", "오케이", "okay", "ok", "응", "네", "그래", "좋아",
        ]
        return chats.contains(stripped)
    }

    private static func isTrivialAsk(_ text: String) -> Bool {
        text.replacingOccurrences(of: " ", with: "").contains("몇시")
    }

    private static func isCorrection(_ text: String) -> Bool {
        if text.contains("말고") || text.contains("그게 아니") || text.contains("아니야") { return true }
        return text.replacingOccurrences(of: " ", with: "").contains("아니그거")
    }

    private static func isAttach(_ text: String) -> Bool {
        text.contains("추가") || text.contains("빼") || text.contains("바꿔") || text.contains("바꾸")
            || text.contains("고쳐") || text.contains("대신") || text.contains("이어서")
    }

    private static func clipWords(_ text: String, limit: Int) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count > limit else { return words.joined(separator: " ") }
        return words.prefix(limit).joined(separator: " ")
    }

    private static func clipLine(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 160 ? String(flat.prefix(160)) + "…" : flat
    }
}

public final class CallFrontDeskSession: @unchecked Sendable {
    private let lock = NSLock()
    private var writer: OneShotWriter?
    private var jobs: [CallJobSnapshot] = []
    private var deadline: Duration = CallFrontDesk.deadline
    private var recap: String?

    public init() {}

    public func setWriter(_ writer: OneShotWriter?) {
        lock.withLock { self.writer = writer }
    }

    public func setJobs(_ jobs: [CallJobSnapshot]) {
        lock.withLock { self.jobs = jobs }
    }

    public func setDeadline(_ deadline: Duration) {
        lock.withLock { self.deadline = deadline }
    }

    public func setRecap(_ text: String?) {
        lock.withLock { recap = text }
    }

    public var hasRecap: Bool { lock.withLock { recap?.isEmpty == false } }

    public func ask(_ line: String) -> CallDeskReply {
        let current = lock.withLock { jobs }
        return CallFrontDesk.rules(line, jobs: current)
    }

    public func judgeLine(_ line: String, context: AddresseeContext) async -> CallDeskReply {
        let currentWriter = lock.withLock { writer }
        let currentJobs = lock.withLock { jobs }
        let currentDeadline = lock.withLock { deadline }
        let currentRecap = lock.withLock { recap }
        let fallback = CallFrontDesk.rules(line, jobs: currentJobs)
        let prompt = CallFrontDesk.input(line: line, context: context, jobs: currentJobs, recap: currentRecap)
        if SecretText.isSecret(line) || SecretText.isSecret(prompt) {
            return CallFrontDesk.markUnsure(fallback)
        }
        guard let currentWriter else { return fallback }
        guard let output = await AgentBrief.race(currentDeadline, { try await currentWriter(CallFrontDesk.system, prompt) }),
              let parsed = CallFrontDesk.parseModel(output) else {
            return fallback
        }
        return parsed
    }
}

public final class CallDeskStash: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: CallDeskReply] = [:]

    public init() {}

    public func store(text: String, reply: CallDeskReply) {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock { stored[key] = reply }
    }

    public func take(text: String) -> CallDeskReply? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return lock.withLock {
            let reply = stored[key]
            stored[key] = nil
            return reply
        }
    }

    public func clear() {
        lock.withLock { stored.removeAll() }
    }
}

@MainActor
public final class CallDeskUndo {
    public static let undoDelay: Duration = .seconds(2)
    private var pending: Task<Void, Never>?

    public init() {}

    public func schedule(_ body: @escaping @MainActor () -> Void) {
        pending?.cancel()
        let delay = Self.undoDelay
        pending = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            body()
        }
    }

    public func cancel() {
        pending?.cancel()
        pending = nil
    }
}
