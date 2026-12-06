import Foundation
import SwiftUI
import DarvisCore

@MainActor @Observable
public final class PhoneTodayModel {
    public static let dismissedDayKey = "darvis.phoneToday.dismissedDay" // copy:prompt
    public private(set) var events: TodayEvents?
    public var now: Date
    public private(set) var dismissedDay: String?
    @ObservationIgnored private var fetchedFor: (computer: UUID?, day: String)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public var calendar: Calendar
    @ObservationIgnored private var preview: (turns: [PhoneToday.Turn], tasks: [TaskRecord])?

    public init(defaults: UserDefaults = .standard, calendar: Calendar = .autoupdatingCurrent, now: Date = Date()) {
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        self.dismissedDay = defaults.string(forKey: Self.dismissedDayKey)
    }

    public func card(turns: [DasksTurn], tasks: [TaskRecord]) -> PhoneToday? {
        PhoneToday.card(now: now, calendar: calendar,
                        turns: preview?.turns ?? turns.map { PhoneToday.Turn(id: $0.id, title: $0.card.displayTitle) },
                        events: events, tasks: preview?.tasks ?? tasks, dismissedDay: dismissedDay)
    }

    public func dismiss() {
        let day = PhoneToday.dayKey(now, calendar: calendar)
        dismissedDay = day
        defaults.set(day, forKey: Self.dismissedDayKey)
    }

    public func dropEvents() {
        events = nil
        fetchedFor = nil
    }

    public func needsEvents(for computer: UUID?, again: Bool = false) -> Bool {
        guard PhoneToday.isMorning(now, calendar: calendar), dismissedDay != PhoneToday.dayKey(now, calendar: calendar) else { return false }
        guard !again, let fetchedFor else { return true }
        return fetchedFor.computer != computer || fetchedFor.day != PhoneToday.dayKey(now, calendar: calendar)
    }

    public func fetchEvents(model: DarvisViewModel, computer: UUID?, stillCurrent: @MainActor () -> Bool) async {
        let day = PhoneToday.dayKey(now, calendar: calendar)
        let range = PhoneToday.todayRange(now, calendar: calendar)
        fetchedFor = (computer, day)
        let read = await model.pairedTodayEvents(from: range.from, to: range.to)
        guard stillCurrent(), fetchedFor?.computer == computer, fetchedFor?.day == day else { return }
        events = read?.available == true ? read : nil
    }

    public func loadPreview() {
        let start = calendar.startOfDay(for: Date())
        func at(_ hour: Int, _ minute: Int = 0) -> Date { start.addingTimeInterval(TimeInterval(hour * 3_600 + minute * 60)) }
        now = at(7)
        events = TodayEvents(events: [
            TodayEvent(title: "가족 여행", start: start, end: start.addingTimeInterval(86_400), allDay: true), // copy:fixture
            TodayEvent(title: "팀 스탠드업", start: at(9, 30), end: at(10), allDay: false), // copy:fixture
            TodayEvent(title: "치과 예약", start: at(18, 30), end: at(19, 30), allDay: false) // copy:fixture
        ], available: true)
        let done = (0..<3).map { index in
            TaskRecord(kind: .codex, title: "밤 작업 \(index + 1)", prompt: "p", target: "Codex", status: .completed, // copy:fixture
                       updatedAt: at(0).addingTimeInterval(-1_800 + Double(index) * 3_600))
        }
        preview = ([PhoneToday.Turn(id: "darvis.t-sample-a", title: "iPhone 오늘 카드 모양 고르기"), // copy:fixture
                    PhoneToday.Turn(id: "darvis.t-sample-b", title: "노치 답 카드 확인")], done) // copy:fixture
        dismissedDay = nil
    }
}

extension DarvisViewModel {
    public func pairedTodayEvents(from: Date, to: Date) async -> TodayEvents? {
        guard let remoteClient else { return nil }
        return try? await remoteClient.todayEvents(from: from, to: to)
    }
}

public struct PhoneTodayCard: View {
    let today: PhoneToday
    let now: Date
    let calendar: Calendar
    let onTurn: () -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(today: PhoneToday, now: Date, calendar: Calendar = .autoupdatingCurrent, onTurn: @escaping () -> Void,
                onClose: @escaping () -> Void) {
        self.today = today; self.now = now; self.calendar = calendar; self.onTurn = onTurn; self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                Text(verbatim: today.greeting)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.callout.weight(.semibold)).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                }
                .buttonStyle(.darvisPress)
                .foregroundStyle(.darvisSecondary)
                .padding(.top, -DarvisSpace.regular.value)
                .padding(.trailing, -DarvisSpace.regular.value)
                .accessibilityLabel("닫기")
                .accessibilityHint("오늘은 다시 안 보임")
            }
            if !today.turns.isEmpty {
                section("내 차례 \(today.turnCount)") {
                    ForEach(today.turns) { turn in
                        Button(action: onTurn) {
                            HStack(spacing: DarvisSpace.compact.value) {
                                Text(verbatim: turn.title).font(.callout).lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                            }
                            .frame(minHeight: DarvisTarget.minimum)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.darvisPress)
                        .accessibilityHint("Dasks에서 정할 것 열기")
                    }
                }
            }
            if !today.events.isEmpty {
                section("오늘 일정") {
                    ForEach(Array(today.events.enumerated()), id: \.offset) { _, event in
                        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.regular.value) {
                            Text(verbatim: time(event)).font(.callout.monospacedDigit()).foregroundStyle(.darvisSecondary)
                                .frame(minWidth: DarvisSpace.page.value + DarvisSpace.compact.value, alignment: .leading)
                            Text(verbatim: event.title).font(.callout).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if today.overnight > 0 {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DarvisTheme.success(for: scheme))
                    Text("밤사이 완료 \(today.overnight)").font(.callout.weight(.medium))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(DarvisTheme.fieldEdge))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
            content()
        }
    }

    private static let timeLock = NSLock()
    nonisolated(unsafe) private static let timeFormatter: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm"
        return format
    }()

    private func time(_ event: TodayEvent) -> String {
        if event.allDay { return "종일" }
        let target = event.start < calendar.startOfDay(for: now) ? event.end : event.start
        let formatted = Self.timeLock.withLock {
            if Self.timeFormatter.timeZone != calendar.timeZone { Self.timeFormatter.timeZone = calendar.timeZone }
            return Self.timeFormatter.string(from: target)
        }
        return event.start < calendar.startOfDay(for: now) ? "~" + formatted : formatted
    }
}
