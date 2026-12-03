import Foundation
import Observation

public enum PlateOfferKind: String, Sendable, Codable {
    case redCI, waitingCards
}

public struct PlateOfferStart: Equatable, Sendable {
    public let repo: String
    public let number: Int
    public let check: String
    public let projectPath: String
    public let request: TaskRequest
}

public enum PlateOfferAction: Equatable, Sendable {
    case investigate(PlateOfferStart)
    case openWaitingList
    case needsAlex
}

public struct PlateOffer: Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: PlateOfferKind
    public let tag: String
    public let question: String
    public let reason: String
    public let action: PlateOfferAction
    public var needsAlex: Bool { action == .needsAlex }

    public init(id: String, kind: PlateOfferKind, tag: String, question: String, reason: String, action: PlateOfferAction) {
        self.id = id; self.kind = kind; self.tag = tag; self.question = question; self.reason = reason; self.action = action
    }
}

public struct PlateOfferSignals: Sendable {
    public var records: [AgentPRReturnRecord]
    public var waitingCount: Int
    public var workMode: Bool
    public var estate: Bool
    public var projects: [String: String]
    public var tasks: [TaskRecord]?

    public init(records: [AgentPRReturnRecord], waitingCount: Int, workMode: Bool, estate: Bool, projects: [String: String],
                tasks: [TaskRecord]? = nil) {
        self.records = records; self.waitingCount = waitingCount; self.workMode = workMode; self.estate = estate; self.projects = projects
        self.tasks = tasks
    }
}

public enum PlateOfferRule {
    public static let dailyLimit = 3
    public static let laterRest: TimeInterval = 4 * 60 * 60
    public static let neverRest: TimeInterval = 7 * 24 * 60 * 60
    public static let startedRest: TimeInterval = laterRest
    public static let keep: TimeInterval = 8 * 24 * 60 * 60
    public static let freshness: TimeInterval = 24 * 60 * 60
    public static let quietStart = 23, quietEnd = 8
    public static let waitingID = "waiting-cards"
    public static let maxCheckName = 48

    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        return calendar
    }

    public static func isQuiet(_ now: Date, calendar: Calendar = calendar) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour >= quietStart || hour < quietEnd
    }

    public static func offers(_ signals: PlateOfferSignals, now: Date) -> [PlateOffer] {
        guard signals.workMode, signals.estate else { return [] }
        var seen = handled(signals)
        var red: [(date: Date, offer: PlateOffer)] = []
        for record in signals.records.sorted(by: { $0.createdAt > $1.createdAt }) {
            let age = now.timeIntervalSince(record.createdAt)
            guard age < freshness else { continue }
            for case .checkFailed(let name, _, _, _) in record.events {
                let id = "ci|\(record.repo)|\(record.number)|\(name)"
                guard seen.insert(id).inserted else { continue }
                red.append((record.createdAt, redCI(id: id, repo: record.repo, number: record.number, check: name, projects: signals.projects)))
            }
        }
        var offers = red.map(\.offer)
        if signals.waitingCount > 0 { offers.append(waiting(signals.waitingCount)) }
        return offers
    }

    static func handled(_ signals: PlateOfferSignals) -> Set<String> {
        guard let tasks = signals.tasks else { return [] }
        let latest = TaskPRFollow.latestByWorker(in: tasks)
        var ids: Set<String> = []
        for record in signals.records where record.state.isOpen || record.state == .sent {
            guard let task = latest[record.agentPane], !task.status.isTerminal else { continue }
            for case .checkFailed(let name, _, _, _) in record.events { ids.insert("ci|\(record.repo)|\(record.number)|\(name)") }
        }
        return ids
    }

    static func redCI(id: String, repo: String, number: Int, check: String, projects: [String: String]) -> PlateOffer {
        let shownRepo = AgentPRReturn.safeName(repo)
        let shownCheck = check.isEmpty ? "이름 없는 검사" : AgentPRReturn.safeName(check)
        var action = PlateOfferAction.needsAlex
        if let prompt = prompt(repo: repo, number: number, check: check), let path = projects[repo.lowercased()] {
            var request = TaskRequest(kind: .codex, prompt: prompt, target: CodingAgent.codex.title, projectPath: path)
            request.codexPrompt = CodexPromptDraft(original: prompt, text: prompt)
            request.agentMode = AgentMode.plan.rawValue
            action = .investigate(PlateOfferStart(repo: repo, number: number, check: check, projectPath: path, request: request))
        }
        return PlateOffer(id: id, kind: .redCI, tag: "CI 빨강",
                          question: "\(shownRepo) PR #\(number)의 \(shownCheck) 실패 원인을 제가 확인할까요?",
                          reason: "읽기만 하는 원인 찾기 · 파일은 그대로", action: action)
    }

    static func waiting(_ count: Int) -> PlateOffer {
        PlateOffer(id: waitingID, kind: .waitingCards, tag: "답 기다림",
                   question: "답을 기다리는 카드 \(count)개를 한 번에 확인할까요?",
                   reason: "내 차례 목록만 열기 · 답은 직접", action: .openWaitingList)
    }

    public static func prompt(repo: String, number: Int, check: String) -> String? {
        guard plainRepo(repo), number > 0, plainCheckName(check) else { return nil }
        return """
        GitHub 저장소 \(repo)의 PR #\(number)에서 CI 검사 "\(check)"가 실패했어요. 왜 실패했는지 찾아 주세요.
        이 폴더의 코드를 읽고, 필요하면 `gh pr checks \(number) --repo \(repo)`와 실패한 실행의 로그(`gh run view <id> --repo \(repo) --log-failed`)를 읽어 보세요.
        원인과, 고칠 방법을 번호 붙인 계획으로 알려 주세요. 파일을 바꾸거나 커밋·푸시·코멘트하지 말고 읽기만 하세요.
        """ // copy:prompt
    }

    public static func plainCheckName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= maxCheckName else { return false }
        let allowed = Set("._()/:+- ")
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || allowed.contains($0)) }) else { return false }
        let words = name.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count <= 3, words.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") }) else { return false }
        return true
    }

    public static func plainRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 100 && !part.hasPrefix("-") && !part.hasPrefix(".")
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    public static func projects(origins: [String: String?]) -> [String: String] {
        var byRepo: [String: [String]] = [:]
        for (path, repo) in origins { if let repo, plainRepo(repo) { byRepo[repo.lowercased(), default: []].append(path) } }
        return byRepo.compactMapValues { $0.count == 1 ? $0[0] : nil }
    }
}

public final class PlateOfferBook {
    public static let defaultsKey = "darvis.plateOffers.answers"

    struct Entry: Codable, Equatable {
        var shown: [Date] = []
        var later: Date?
        var never: Date?
        var started: Date?
        var isEmpty: Bool { shown.isEmpty && later == nil && never == nil && started == nil }
    }

    private let defaults: UserDefaults
    private let calendar: Calendar
    private var entries: [String: Entry]

    public init(defaults: UserDefaults = .standard, calendar: Calendar = PlateOfferRule.calendar) {
        self.defaults = defaults
        self.calendar = calendar
        self.entries = Self.read(defaults) ?? [:]
    }

    private static func read(_ defaults: UserDefaults) -> [String: Entry]? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode([String: Entry].self, from: data)
    }

    public static func storedIDs(_ defaults: UserDefaults) -> [String] { (read(defaults) ?? [:]).keys.sorted() }

    public func available(_ offers: [PlateOffer], now: Date) -> [PlateOffer] {
        guard !PlateOfferRule.isQuiet(now, calendar: calendar) else { return [] }
        let today = Set(entries.filter { $0.value.shown.contains { calendar.isDate($0, inSameDayAs: now) } }.keys)
        var room = max(0, PlateOfferRule.dailyLimit - today.count)
        return offers.filter { offer in
            guard !resting(offer.id, now: now) else { return false }
            if today.contains(offer.id) { return true }
            guard room > 0 else { return false }
            room -= 1
            return true
        }
    }

    public func resting(_ id: String, now: Date) -> Bool {
        guard let entry = entries[id] else { return false }
        if let date = entry.never, now < date.addingTimeInterval(PlateOfferRule.neverRest) { return true }
        if let date = entry.later, now < date.addingTimeInterval(PlateOfferRule.laterRest) { return true }
        if let date = entry.started, now < date.addingTimeInterval(PlateOfferRule.startedRest) { return true }
        return false
    }

    public func hasStarted(_ id: String) -> Bool { entries[id]?.started != nil }

    public func recordShown(_ id: String, now: Date) {
        if entries[id]?.shown.contains(where: { calendar.isDate($0, inSameDayAs: now) }) != true {
            entries[id, default: Entry()].shown.append(now)
        }
        save(now: now)
    }

    public func later(_ id: String, now: Date) { entries[id, default: Entry()].later = now; save(now: now) }
    public func never(_ id: String, now: Date) { entries[id, default: Entry()].never = now; save(now: now) }
    public func started(_ id: String, now: Date) { entries[id, default: Entry()].started = now; save(now: now) }

    private func save(now: Date) {
        let cutoff = now.addingTimeInterval(-PlateOfferRule.keep)
        func kept(_ date: Date?) -> Date? { date.flatMap { $0 >= cutoff ? $0 : nil } }
        entries = entries.compactMapValues { entry in
            let next = Entry(shown: entry.shown.filter { $0 >= cutoff }, later: kept(entry.later), never: kept(entry.never), started: kept(entry.started))
            return next.isEmpty ? nil : next
        }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

public enum PlateOfferTaken: Equatable, Sendable { case nothing, openedList, started, refused }

@MainActor @Observable
public final class PlateOfferDesk {
    public static let shared = PlateOfferDesk()
    public static let approvalNote = "여기서는 시작 못 함 · 직접 시작 필요"

    public private(set) var current: PlateOffer?
    public private(set) var error: String?
    public private(set) var starting = false
    public var alreadyStarted: Bool { current.map { book.hasStarted($0.id) } ?? false }

    @ObservationIgnored public var start: @MainActor (PlateOfferStart) async throws -> Void = { _ in
        throw DarvisError.unsupported("시작 연결 없음")
    }
    @ObservationIgnored public var open: @MainActor () -> Void = {}
    @ObservationIgnored private let book: PlateOfferBook
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var offers: [PlateOffer] = []

    public init(book: PlateOfferBook = PlateOfferBook(), now: @escaping () -> Date = Date.init) {
        self.book = book; self.now = now
    }

    public func update(_ signals: PlateOfferSignals) {
        offers = PlateOfferRule.offers(signals, now: now())
        refresh()
    }

    public func refresh() {
        let next = book.available(offers, now: now()).first
        if next?.id != current?.id { error = nil }
        current = next
    }

    public func shown() {
        guard let current else { return }
        book.recordShown(current.id, now: now())
    }

    @discardableResult
    public func take(_ id: String? = nil) async -> PlateOfferTaken {
        guard let offer = current, !starting, id == nil || id == offer.id else { return .nothing }
        switch offer.action {
        case .needsAlex:
            return .nothing
        case .openWaitingList:
            open()
            book.later(offer.id, now: now())
            refresh()
            return .openedList
        case .investigate(let planned):
            guard !book.hasStarted(offer.id), planned.request.kind == .codex, AgentMode.stored(planned.request.agentMode) == .plan else {
                return .nothing
            }
            starting = true
            error = nil
            defer { starting = false }
            do {
                try await start(planned)
                book.started(offer.id, now: now())
                refresh()
                return .started
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return .refused
            }
        }
    }

    public func takeFromHome(_ id: String, showWindow: @MainActor () -> Void) async {
        if await take(id) == .openedList { showWindow() }
    }

    public func later(_ id: String? = nil) {
        guard let current, !starting, id == nil || id == current.id else { return }
        book.later(current.id, now: now())
        refresh()
    }

    public func never(_ id: String? = nil) {
        guard let current, !starting, id == nil || id == current.id else { return }
        book.never(current.id, now: now())
        refresh()
    }
}
