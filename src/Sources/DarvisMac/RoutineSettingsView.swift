import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor final class RoutineCenter {
    static let shared = RoutineCenter()
    var scheduler: RoutineScheduler?
    var openTask: ((UUID) -> Void)?
}

struct RoutineSettingsView: View {
    let scheduler: RoutineScheduler?
    var live = true
    var expandHistory = false
    @State private var openHistory: Set<UUID> = []
    @State private var snapshot: RoutineSnapshot?
    @State private var message: String?
    @State private var deleting: Routine?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let scheduler {
            content(scheduler)
                .task {
                    snapshot = await scheduler.snapshot()
                    while live && !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        snapshot = await scheduler.snapshot()
                    }
                }
        } else {
            Section {
                Text("이 Darvis는 루틴 미지원").foregroundStyle(.darvisSecondary)
            }
        }
    }

    @ViewBuilder private func content(_ scheduler: RoutineScheduler) -> some View {
        Section {
            if let warning = snapshot?.health.message {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            if let snapshot, snapshot.routines.isEmpty {
                Text("루틴 없음 · 대화로 만들기")
                    .foregroundStyle(.darvisSecondary)
            }
            ForEach(snapshot?.routines ?? []) { routine in
                row(routine, scheduler: scheduler)
            }
            if let message { Text(message).font(.callout).foregroundStyle(.red) }
        } header: {
            Text(SettingsRowTitle.routineList)
        }
        .confirmationDialog("이 루틴을 지울까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { routine in
            Button("지우기", role: .destructive) { act(scheduler) { try await scheduler.delete(routine.id) } }
            Button("취소", role: .cancel) {}
        } message: { routine in
            Text(verbatim: routine.summary)
        }
    }

    private func row(_ routine: Routine, scheduler: RoutineScheduler) -> some View {
        let running = snapshot?.inFlight.contains(routine.id) == true
        let last = Self.history(snapshot?.runs ?? [], routineID: routine.id).first
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: routine.summary).fontWeight(.medium)
                Spacer()
                if routine.paused { Text("일시정지").font(.caption).foregroundStyle(DarvisTheme.attention(for: colorScheme)) }
            }
            if let label = PlaybookCatalog.label(routine.playbook) {
                Text(verbatim: label + Self.settingsLine(routine.playbook)).font(.caption).foregroundStyle(.darvisSecondary)
            }
            if !routine.paused || running {
                Text(verbatim: Self.nextLine(routine, running: running)).font(.caption).foregroundStyle(.darvisSecondary)
            }
            if let last, !(expandHistory || openHistory.contains(routine.id)) {
                Text(verbatim: "마지막 실행: " + Self.runState(last, running: running) + " · " + Self.time(last.startedAt))
                    .font(.caption).foregroundStyle(last.outcome.isProblem && !running ? .red : .secondary)
            }
            if let note = routine.note { Text(verbatim: note).font(.caption).foregroundStyle(DarvisTheme.attention(for: colorScheme)) }
            Picker("늦은 실행 허용", selection: Binding(get: { Self.graceChoice(routine.graceMinutes) }, set: { minutes in
                act(scheduler) { _ = try await scheduler.setGrace(routine.id, minutes: minutes == Routine.defaultGraceMinutes ? nil : minutes) }
            })) {
                ForEach(Self.graceChoices, id: \.minutes) { choice in Text(verbatim: choice.title).tag(choice.minutes) }
            }
            .font(.caption)
            .controlSize(.small)
            history(routine, running: running)
            HStack(spacing: DarvisSpace.compact.value) {
                if routine.paused {
                    Button("재개") { act(scheduler) { _ = try await scheduler.resume(routine.id) } }
                } else {
                    Button("일시정지") { act(scheduler) { _ = try await scheduler.pause(routine.id) } }
                }
                Button("테스트") { act(scheduler) { try await scheduler.test(routine.id) } }
                    .disabled(running || routine.paused)
                Button("삭제", role: .destructive) { deleting = routine }
            }
            .controlSize(.small)
        }
        .darvisPadding(.vertical, .hairline)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func history(_ routine: Routine, running: Bool) -> some View {
        let runs = Self.history(snapshot?.runs ?? [], routineID: routine.id)
        DisclosureGroup(isExpanded: Binding(get: { expandHistory || openHistory.contains(routine.id) }, set: { open in
            if open { openHistory.insert(routine.id) } else { openHistory.remove(routine.id) }
        })) {
            if runs.isEmpty { Text("실행 기록 없음").font(.caption).foregroundStyle(.darvisSecondary) }
            ForEach(runs) { run in historyRow(run, running: running && run.endedAt == nil) }
        } label: {
            Text(verbatim: "실행 기록 \(runs.count)").font(.caption)
        }
    }

    private func historyRow(_ run: RoutineRun, running: Bool) -> some View {
        let state = Self.runState(run, running: running)
        let line = HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            Text(verbatim: state)
                .font(.caption.weight(.medium))
                .foregroundStyle(Self.tone(run, running: running, scheme: colorScheme))
            Text(verbatim: Self.time(run.scheduledFor) + (run.test ? " · 테스트" : ""))
                .font(.caption).foregroundStyle(.darvisSecondary).monospacedDigit()
            Text(verbatim: running || run.endedAt == nil ? "" : run.detail)
                .font(.caption).foregroundStyle(.darvisSecondary)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if run.taskID != nil { Image(systemName: "arrow.up.forward.square").font(.caption).foregroundStyle(.darvisSecondary) }
        }
        .contentShape(Rectangle())
        .help(run.detail)
        return Group {
            if let taskID = run.taskID {
                Button { RoutineCenter.shared.openTask?(taskID) } label: { line }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state + " · " + Self.time(run.scheduledFor))
                    .accessibilityHint("작업 열기")
            } else {
                line.accessibilityElement(children: .combine)
            }
        }
    }

    static let historyLimit = 10

    static func history(_ runs: [RoutineRun], routineID: UUID) -> [RoutineRun] {
        RoutineRun.history(runs, routineID: routineID, limit: historyLimit)
    }

    static func tone(_ run: RoutineRun, running: Bool, scheme: ColorScheme) -> Color {
        if running { return run.outcome == .waiting ? DarvisTheme.attention(for: scheme) : .secondary }
        switch run.outcome {
        case .ok: return DarvisTheme.success(for: scheme)
        case .needsYou, .skippedLimit, .skippedOverlap, .waiting: return DarvisTheme.attention(for: scheme)
        case .failed, .missed, .skippedLogin: return DarvisTheme.error(for: scheme)
        case .cancelled: return .secondary
        }
    }

    struct GraceChoice { let minutes: Int; let title: String }
    static let graceChoices = [GraceChoice(minutes: 30, title: "30분"), GraceChoice(minutes: 120, title: "2시간"),
                               GraceChoice(minutes: Routine.defaultGraceMinutes, title: "12시간(기본)"), GraceChoice(minutes: 1_440, title: "하루")]

    static func graceChoice(_ minutes: Int?) -> Int {
        let value = minutes ?? Routine.defaultGraceMinutes
        return graceChoices.min { abs($0.minutes - value) < abs($1.minutes - value) }?.minutes ?? Routine.defaultGraceMinutes
    }

    private func act(_ scheduler: RoutineScheduler, _ work: @escaping @Sendable () async throws -> Void) {
        Task {
            do { try await work(); message = nil } catch { message = error.localizedDescription }
            snapshot = await scheduler.snapshot()
        }
    }

    static func runState(_ run: RoutineRun, running: Bool) -> String {
        if running { return run.outcome == .waiting ? RoutineOutcome.waiting.title : "실행 중" }
        return run.missedCount > 1 ? "\(run.outcome.title) \(run.missedCount)번" : run.outcome.title
    }

    static func settingsLine(_ reference: PlaybookReference?) -> String {
        guard let settings = reference?.settings, !settings.isEmpty else { return "" }
        return " · 설정: " + settings
    }

    static func nextLine(_ routine: Routine, running: Bool) -> String {
        if running { return "지금 실행 중" }
        if routine.paused { return "멈춤" }
        guard let next = routine.nextFire else { return "끝났어요(한 번짜리)" }
        return "다음 실행: " + time(next)
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일 HH:mm"
        return formatter.string(from: date)
    }
}

enum RoutineSettingsFixture {
    static func scheduler(directory: URL, now: Date = Date()) async throws -> RoutineScheduler {
        let store = RoutineStore(directory: directory)
        var daily = Routine(title: "Darvis 셀프테스트 돌리고 알려 줘", schedule: .daily(hour: 9, minute: 0),  // copy:fixture
                            action: .agent(prompt: "Darvis 셀프테스트를 돌리고 결과를 알려 줘", projectPath: directory.path),
                            createdAt: now.addingTimeInterval(-3 * 86_400))
        daily.nextFire = daily.next(after: now, in: .current)
        var hourly = Routine(title: "PR 확인", schedule: .every(minutes: 60), action: .ask(prompt: "열린 PR의 CI 상태를 알려 줘"),
                             delivery: .callWindow, paused: true, createdAt: now.addingTimeInterval(-2 * 86_400))
        hourly.nextFire = hourly.next(after: now, in: .current)
        var brief = Routine(title: "아침 브리핑", schedule: .weekly(weekdays: [2, 3, 4, 5, 6], hour: 8, minute: 30),
                            action: .ask(prompt: "아침 브리핑"), createdAt: now.addingTimeInterval(-86_400),
                            playbook: PlaybookReference(id: "morning-brief", settings: "format: 짧게 다섯 줄")) // copy:fixture
        brief.nextFire = brief.next(after: now, in: .current)
        let state = RoutineState(routines: [daily, hourly, brief], runs: [
            RoutineRun(routineID: daily.id, routineTitle: daily.title, scheduledFor: now.addingTimeInterval(-86_400), startedAt: now.addingTimeInterval(-86_400),
                       endedAt: now.addingTimeInterval(-86_000), outcome: .ok, detail: "셀프테스트 214개 통과"),
            RoutineRun(routineID: daily.id, routineTitle: daily.title, scheduledFor: now.addingTimeInterval(-2 * 86_400), startedAt: now.addingTimeInterval(-2 * 86_400),
                       endedAt: now.addingTimeInterval(-2 * 86_400), outcome: .skippedLimit, detail: "루틴 건너뜀(한도): Codex 주간 96% · 3시간 뒤 리셋"),
            RoutineRun(routineID: daily.id, routineTitle: daily.title, scheduledFor: now.addingTimeInterval(-3 * 86_400 + 600), startedAt: now.addingTimeInterval(-3 * 86_400 + 600),
                       endedAt: now.addingTimeInterval(-3 * 86_400 + 600), outcome: .skippedLogin, detail: "루틴 건너뜀(로그인 필요): Codex not logged in"),
            RoutineRun(routineID: daily.id, routineTitle: daily.title, scheduledFor: now.addingTimeInterval(-600), startedAt: now.addingTimeInterval(-600),
                       outcome: .waiting, taskID: UUID(), detail: RoutineRun.unfinishedDetail),
            RoutineRun(routineID: hourly.id, routineTitle: hourly.title, scheduledFor: now.addingTimeInterval(-30_000), startedAt: now.addingTimeInterval(-7_200),
                       endedAt: now.addingTimeInterval(-7_200), outcome: .missed, detail: "놓친 루틴: PR 확인 (6번)", missedCount: 6),
            RoutineRun(routineID: hourly.id, routineTitle: hourly.title, scheduledFor: now.addingTimeInterval(-3_600), startedAt: now.addingTimeInterval(-3_600),
                       endedAt: now.addingTimeInterval(-3_500), outcome: .failed, detail: "루틴 실패: PR 확인 · gh 로그인 필요"),
        ])
        let fixed = state
        try await store.apply { $0 = fixed }
        return RoutineScheduler(store: store, run: { _, _ in RoutineRunResult(outcome: .ok, text: "") }, deliver: { _, _ in })
    }
}

@MainActor func renderRoutines(to url: URL) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-routines-render-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let scheduler = try await RoutineSettingsFixture.scheduler(directory: directory)
    try await renderRoutinePage(scheduler, to: url)
    let snapshot = await scheduler.snapshot()
    print("DARVIS_ROUTINES_RENDER_OK: \(url.path) routines=\(snapshot.routines.count) paused=\(snapshot.routines.filter(\.paused).count) runs=\(snapshot.runs.count)")
}

@MainActor func renderRoutinePage(_ scheduler: RoutineScheduler, to url: URL) async throws {
    let view = VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
        Text("루틴").font(.title2.weight(.semibold)).darvisPadding(.horizontal, .loose).darvisPadding(.top, .roomy)
        Form { RoutineSettingsView(scheduler: scheduler, live: false, expandHistory: true) }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try await agentSnapshot(AnyView(view), size: CGSize(width: 560, height: 900), to: url)
}

final class LateRoutineHost: @unchecked Sendable {
    private let lock = NSLock()
    private weak var client: HostClient?
    private let store: TaskStore
    init(store: TaskStore) { self.store = store }
    func bind(_ client: HostClient) { lock.withLock { self.client = client } }
    private var bound: HostClient? { lock.withLock { client } }

    var host: RoutineHost {
        let store = self.store
        return RoutineHost(submit: { [self] request, standing in
            guard let client = bound else { throw DarvisError.unsupported("Darvis 준비 중 · 루틴 실행 실패") }
            return try await RoutineHost.live(client: client, store: store).submit(request, standing)
        }, cancel: { [self] id in
            guard let client = bound else { return }
            await RoutineHost.live(client: client, store: store).cancel(id)
        }, record: { id in await store.get(id) },
           changes: { [self] in bound?.changes() ?? AsyncStream { $0.finish() } },
           allowedProjects: { [self] in await bound?.allowedProjectPaths() ?? [] })
    }
}

@MainActor final class RoutineTicker {
    static let shared = RoutineTicker()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start(_ scheduler: RoutineScheduler, goals: GoalHeartbeat? = nil, then: (@MainActor () -> Void)? = nil) {
        guard timer == nil else { return }
        Task { await scheduler.launch(); await then?(); await goals?.launch(); await goals?.tick() }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in Task { await scheduler.tick(); await goals?.tick() } }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { await scheduler.wake(); await goals?.tick() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
            NSTimeZone.resetSystemTimeZone()
            Task { await scheduler.timeZoneChanged() }
        })
    }
}
