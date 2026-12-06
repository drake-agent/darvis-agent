import Foundation
import SwiftUI
import DarvisCore

public struct PhoneMemoCard: Equatable, Sendable {
    public let memoID: UUID
    public let title: String
    public let length: String
    public var firstLine: String?
    public var todos: [String]

    public static func make(_ summary: ThoughtSummary, record: ThoughtRecord?, calendar: Calendar = .autoupdatingCurrent) -> PhoneMemoCard {
        let title = summary.title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        var card = PhoneMemoCard(memoID: summary.id, title: title ?? startTime(summary.startedAt, calendar: calendar),
                                 length: ThoughtRecord.clock(summary.duration), firstLine: nil, todos: [])
        if let record { card.fill(record) }
        return card
    }

    mutating func fill(_ record: ThoughtRecord) {
        firstLine = Self.firstLine(record.organized?.echo) ?? Self.firstLine(record.transcript)
        todos = (record.organized?.nextActions ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public var todoLine: String? { todos.isEmpty ? nil : "할 일 \(todos.count)개 뽑음" }

    static func firstLine(_ text: String?) -> String? {
        text?.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    private static let startTimeLock = NSLock()
    nonisolated(unsafe) private static let startTimeFormatter: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateFormat = "M월 d일 a h:mm"
        return format
    }()

    static func startTime(_ date: Date, calendar: Calendar) -> String {
        startTimeLock.withLock {
            if startTimeFormatter.timeZone != calendar.timeZone { startTimeFormatter.timeZone = calendar.timeZone }
            return startTimeFormatter.string(from: date)
        }
    }
}

public struct PhoneScheduleCard: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let time: String
        public let title: String
        public let hint: String?
        public let isCurrent: Bool
    }

    public let header: String
    public let rows: [Row]
    public let more: Int

    public static let maxRows = 3
    public static let emptyLine = "오늘 일정 없음"

    public var moreLine: String? { more > 0 ? "외 \(more)개" : nil }

    public static func asksToday(_ text: String) -> Bool { text.contains("오늘") && text.contains("일정") }

    private static let formatterLock = NSLock()
    nonisolated(unsafe) private static let rowTimeFormatter: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm"
        return format
    }()
    nonisolated(unsafe) private static let headerFormatter: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateFormat = "M월 d일 EEEE"
        return format
    }()

    public static func make(_ events: TodayEvents?, now: Date, calendar: Calendar) -> PhoneScheduleCard? {
        guard let events, events.available else { return nil }
        let shown = Array(events.events.prefix(maxRows))
        let current = shown.firstIndex { !$0.allDay && $0.end > now }
        let rows: [Row] = formatterLock.withLock {
            if rowTimeFormatter.timeZone != calendar.timeZone { rowTimeFormatter.timeZone = calendar.timeZone }
            return shown.enumerated().map { index, event in
                let hint = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
                return Row(time: event.allDay ? "종일" : rowTimeFormatter.string(from: event.start), title: event.title,
                           hint: hint?.isEmpty == false ? hint : nil, isCurrent: index == current)
            }
        }
        return PhoneScheduleCard(header: header(now, calendar: calendar), rows: rows, more: max(0, events.events.count - shown.count))
    }

    static func header(_ now: Date, calendar: Calendar) -> String {
        formatterLock.withLock {
            if headerFormatter.calendar != calendar { headerFormatter.calendar = calendar }
            if headerFormatter.timeZone != calendar.timeZone { headerFormatter.timeZone = calendar.timeZone }
            return headerFormatter.string(from: now)
        }
    }
}

public struct PhoneChatCard: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case memo(PhoneMemoCard), schedule(PhoneScheduleCard) }
    public let id: UUID
    public let date: Date
    public var kind: Kind
}

public struct PhoneMemoChecks {
    public static let key = "darvis.phoneChat.memoChecks" // copy:prompt
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> [UUID: Set<String>] {
        guard let stored = defaults.dictionary(forKey: Self.key) as? [String: [String]] else { return [:] }
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, items in UUID(uuidString: key).map { ($0, Set(items)) } })
    }

    public func save(_ checks: [UUID: Set<String>]) {
        let stored = Dictionary(uniqueKeysWithValues: checks.filter { !$0.value.isEmpty }.map { ($0.key.uuidString, $0.value.sorted()) })
        defaults.set(stored, forKey: Self.key)
    }
}

@MainActor @Observable
public final class PhoneChatCards {
    public private(set) var cards: [PhoneChatCard] = []
    public private(set) var checked: [UUID: Set<String>]
    @ObservationIgnored private let store: PhoneMemoChecks
    @ObservationIgnored public var calendar: Calendar
    @ObservationIgnored private var waiting: Set<UUID> = []
    @ObservationIgnored private var fetching: Set<UUID> = []

    public init(store: PhoneMemoChecks = PhoneMemoChecks(), calendar: Calendar = .autoupdatingCurrent) {
        self.store = store
        self.calendar = calendar
        checked = store.load()
    }

    @discardableResult
    public func addMemo(_ summary: ThoughtSummary, at date: Date = Date()) -> Bool {
        guard !cards.contains(where: { if case .memo(let memo) = $0.kind { memo.memoID == summary.id } else { false } }) else { return false }
        cards.append(PhoneChatCard(id: UUID(), date: date, kind: .memo(.make(summary, record: nil, calendar: calendar))))
        waiting.insert(summary.id)
        return true
    }

    public func fill(memo id: UUID, record: ThoughtRecord) {
        guard let index = cards.firstIndex(where: { if case .memo(let memo) = $0.kind { memo.memoID == id } else { false } }),
              case .memo(var memo) = cards[index].kind else { return }
        waiting.remove(id)
        memo.fill(record)
        cards[index].kind = .memo(memo)
    }

    @discardableResult
    public func addSchedule(_ events: TodayEvents?, now: Date, at date: Date) -> Bool {
        guard let card = PhoneScheduleCard.make(events, now: now, calendar: calendar) else { return false }
        cards.append(PhoneChatCard(id: UUID(), date: date, kind: .schedule(card)))
        return true
    }

    public func answer(_ text: String, sentAt: Date, read: @MainActor (Date, Date) async -> TodayEvents?,
                       stillCurrent: @MainActor () -> Bool = { true }) async {
        guard PhoneScheduleCard.asksToday(text) else { return }
        let range = PhoneToday.todayRange(sentAt, calendar: calendar)
        let events = await read(range.from, range.to)
        guard stillCurrent() else { return }
        addSchedule(events, now: sentAt, at: sentAt)
    }

    public func listed(_ list: [ThoughtSummary], fresh: [ThoughtSummary],
                       record: @escaping @MainActor (ThoughtSummary) async -> ThoughtRecord?) {
        for summary in fresh { addMemo(summary) }
        guard list.contains(where: { waiting.contains($0.id) }) else { return }
        Task { await fetchWaiting(list, record: record) }
    }

    public func fetchWaiting(_ list: [ThoughtSummary], record: @MainActor (ThoughtSummary) async -> ThoughtRecord?) async {
        for summary in list where waiting.contains(summary.id) && !fetching.contains(summary.id) {
            fetching.insert(summary.id)
            let copy = await record(summary)
            fetching.remove(summary.id)
            if let copy { fill(memo: summary.id, record: copy) }
        }
    }

    public func isChecked(memo: UUID, item: String) -> Bool { checked[memo]?.contains(item) == true }

    public func toggle(memo: UUID, item: String) {
        var items = checked[memo] ?? []
        if items.contains(item) { items.remove(item) } else { items.insert(item) }
        checked[memo] = items
        store.save(checked)
    }

    public func loadPreview(now: Date = Date()) {
        let start = calendar.startOfDay(for: now)
        func at(_ hour: Int, _ minute: Int = 0) -> Date { start.addingTimeInterval(TimeInterval(hour * 3_600 + minute * 60)) }
        let id = UUID(uuidString: "6F1C2B7E-3D4A-4E59-9A0B-1C2D3E4F5A6B")!
        let summary = ThoughtSummary(id: id, title: "주간 계획 생각", startedAt: now.addingTimeInterval(-900), duration: 154, // copy:fixture
                                     status: .done, playable: true, hash: "preview")
        var record = ThoughtRecord(id: id, startedAt: summary.startedAt)
        record.organized = ThoughtOrganized(echo: "이번 주는 iPhone 대화 카드부터 끝내고 싶다는 이야기", // copy:fixture
                                            nextActions: ["메모 카드 시안 고르기", "금요일 전에 TestFlight 올리기"]) // copy:fixture
        let events = TodayEvents(events: [
            TodayEvent(title: "가족 여행", start: start, end: start.addingTimeInterval(86_400), allDay: true), // copy:fixture
            TodayEvent(title: "팀 스탠드업", start: at(9, 30), end: at(10), allDay: false, location: "회의실 3"), // copy:fixture
            TodayEvent(title: "치과 예약", start: at(18, 30), end: at(19, 30), allDay: false, location: "강남역 2번 출구") // copy:fixture
        ], available: true)
        cards = []
        addMemo(summary, at: now.addingTimeInterval(-2))
        fill(memo: id, record: record)
        addSchedule(events, now: at(9), at: now.addingTimeInterval(-1))
        checked[id] = ["메모 카드 시안 고르기"] // copy:fixture
    }
}

struct PhoneMemoCardView: View {
    let card: PhoneMemoCard
    let cards: PhoneChatCards
    let onOpen: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Circle().fill(DarvisTheme.error(for: scheme)).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
                        Text(verbatim: card.title).font(.callout.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: card.length).font(.caption.monospacedDigit()).foregroundStyle(.darvisSecondary)
                    }
                    PhoneMemoWave(seed: card.memoID)
                        .frame(height: DarvisSpace.loose.value)
                        .foregroundStyle(.darvisSecondary)
                        .accessibilityHidden(true)
                    if let line = card.firstLine {
                        Text(verbatim: line).font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.darvisPress)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("생각 녹음 \(card.title), \(card.length)")
            .accessibilityHint("생각 녹음에서 열기")
            if let todoLine = card.todoLine {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: todoLine).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                    ForEach(Array(card.todos.enumerated()), id: \.offset) { _, item in
                        let done = cards.isChecked(memo: card.memoID, item: item)
                        Button { cards.toggle(memo: card.memoID, item: item) } label: {
                            HStack(spacing: DarvisSpace.compact.value) {
                                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(done ? DarvisTheme.accent(for: scheme) : Color.secondary)
                                Text(verbatim: item).font(.callout).strikethrough(done)
                                    .foregroundStyle(done ? AnyShapeStyle(.darvisSecondary) : AnyShapeStyle(.primary))
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: DarvisTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.darvisPress)
                        .accessibilityAddTraits(done ? .isSelected : [])
                        .accessibilityHint(done ? "체크 풀기" : "체크하기")
                    }
                }
            }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(DarvisTheme.fieldEdge))
        .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous))
        .onTapGesture(perform: onOpen)
    }
}

struct PhoneMemoWave: View {
    let seed: UUID
    static let bars = 32

    static func levels(_ seed: UUID) -> [Double] {
        var state = withUnsafeBytes(of: seed.uuid) { raw in raw.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 } }
        return (0..<bars).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return 0.2 + 0.8 * Double(state >> 40) / Double(1 << 24)
        }
    }

    var body: some View {
        Canvas { context, size in
            let levels = Self.levels(seed)
            let step = size.width / CGFloat(levels.count)
            let width = max(1, step * 0.5)
            for (index, level) in levels.enumerated() {
                let height = max(width, size.height * level)
                let rect = CGRect(x: CGFloat(index) * step + (step - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .foreground)
            }
        }
    }
}

struct PhoneScheduleCardView: View {
    let card: PhoneScheduleCard
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(verbatim: card.header).font(.callout.weight(.semibold))
            if card.rows.isEmpty {
                Text(PhoneScheduleCard.emptyLine).font(.callout).foregroundStyle(.darvisSecondary)
            }
            ForEach(Array(card.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                    Text(verbatim: row.time).font(.callout.monospacedDigit()).foregroundStyle(.darvisSecondary)
                        .frame(minWidth: DarvisSpace.section.value + DarvisSpace.loose.value, alignment: .leading)
                    RoundedRectangle(cornerRadius: DarvisRadius.chip.value / 2, style: .continuous)
                        .fill(row.isCurrent ? DarvisTheme.accent(for: scheme) : DarvisTheme.fieldEdge)
                        .frame(width: DarvisSpace.tight.value)
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text(verbatim: row.title).font(.callout).lineLimit(1)
                        if let hint = row.hint {
                            Text(verbatim: hint).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            if let more = card.moreLine {
                Text(verbatim: more).font(.caption).foregroundStyle(.darvisSecondary)
            }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(DarvisTheme.fieldEdge))
    }
}

struct PhoneChatCardView: View {
    let card: PhoneChatCard
    let cards: PhoneChatCards
    let onOpenMemo: (UUID) -> Void

    var body: some View {
        switch card.kind {
        case .memo(let memo): PhoneMemoCardView(card: memo, cards: cards, onOpen: { onOpenMemo(memo.memoID) })
        case .schedule(let schedule): PhoneScheduleCardView(card: schedule)
        }
    }
}
