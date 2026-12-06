import SwiftUI
import AppKit
import Observation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor @Observable final class GoalCenter {
    static let shared = GoalCenter()
    var heartbeat: GoalHeartbeat? {
        didSet {
            if let oldValue {
                Task { await oldValue.setOnChange(nil) }
            }
            if let heartbeat {
                Task { [weak self] in
                    await heartbeat.setOnChange {
                        Task { @MainActor in self?.refresh() }
                    }
                }
            }
            refresh()
        }
    }
    var waitingGoals: [Goal] = []
    var focusedGoalID: UUID?

    func refresh() {
        guard let heartbeat else { waitingGoals = []; return }
        Task { @MainActor [weak self] in
            let snapshot = await heartbeat.snapshot()
            self?.waitingGoals = snapshot.goals.filter { $0.status.isOpen && $0.waitingOnAlex }
        }
    }
}

struct GoalSettingsView: View {
    let heartbeat: GoalHeartbeat?
    var live = true
    @State private var snapshot: GoalSnapshot?
    @State private var message: String?
    @State private var removing: Goal?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let heartbeat {
            content(heartbeat)
                .task {
                    snapshot = await heartbeat.snapshot()
                    while live && !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        snapshot = await heartbeat.snapshot()
                    }
                }
        }
    }

    @ViewBuilder private func content(_ heartbeat: GoalHeartbeat) -> some View {
        Section {
            if let warning = Self.healthLine(snapshot?.health) {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Toggle("목표 매시간 챙기기", isOn: Binding(get: { snapshot?.heartbeatOn ?? true }, set: { on in
                act(heartbeat) { try await heartbeat.setHeartbeat(on) }
            }))
            if let snapshot, snapshot.goals.isEmpty {
                Text("목표 없음 · 대화로 만들기").foregroundStyle(.darvisSecondary)
            }
            ForEach(Self.ordered(snapshot?.goals ?? [], focusedID: GoalCenter.shared.focusedGoalID)) { goal in
                row(goal, heartbeat: heartbeat, focused: GoalCenter.shared.focusedGoalID == goal.id)
            }
            if let message { Text(message).font(.callout).foregroundStyle(.red) }
        } header: {
            Text(SettingsRowTitle.goals)
        }
        .onDisappear {
            if live { GoalCenter.shared.focusedGoalID = nil }
        }
        .confirmationDialog("이 목표를 지울까요?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { goal in
            Button("지우기", role: .destructive) { act(heartbeat) { try await heartbeat.remove(goal.id) } }
            Button("취소", role: .cancel) {}
        } message: { goal in
            Text(verbatim: goal.title)
        }
    }

    private func row(_ goal: Goal, heartbeat: GoalHeartbeat, focused: Bool = false) -> some View {
        let running = snapshot?.running == goal.id
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: goal.title).fontWeight(.medium)
                Spacer()
                Text(verbatim: Self.statusLine(goal, running: running)).font(.caption)
                    .foregroundStyle(Self.tone(goal, scheme: colorScheme))
            }
            if !goal.nextStep.isEmpty {
                Text(verbatim: "다음: " + goal.nextStep).font(.caption).foregroundStyle(.darvisSecondary)
            }
            if let beat = goal.lastBeat {
                Text(verbatim: "마지막 확인: " + RoutineSettingsView.time(beat.at) + " · " + beat.line)
                    .font(.caption).foregroundStyle(.darvisSecondary)
                    .lineLimit(2).truncationMode(.tail)
                    .help(beat.line)
            }
            HStack(spacing: DarvisSpace.compact.value) {
                if goal.status.isOpen {
                    if goal.status == .paused || goal.waitingOnAlex {
                        Button("다시") { act(heartbeat) { _ = try await heartbeat.resume(goal.id) } }
                    }
                    if goal.status == .active {
                        Button("멈춤") { act(heartbeat) { _ = try await heartbeat.pause(goal.id) } }
                    }
                    Button("그만") { act(heartbeat) { _ = try await heartbeat.abandon(goal.id) } }
                } else {
                    Button("지우기", role: .destructive) { removing = goal }
                }
            }
            .controlSize(.small)
        }
        .darvisPadding(.vertical, focused ? .compact : .hairline)
        .darvisPadding(.horizontal, focused ? .compact : .hairline)
        .background(
            RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                .fill(focused ? DarvisTheme.attention(for: colorScheme).opacity(DarvisOpacity.wash.value) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                .strokeBorder(focused ? DarvisTheme.attention(for: colorScheme).opacity(DarvisOpacity.disabled.value) : .clear, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }

    private func act(_ heartbeat: GoalHeartbeat, _ work: @escaping @Sendable () async throws -> Void) {
        Task {
            do { try await work(); message = nil } catch { message = error.localizedDescription }
            snapshot = await heartbeat.snapshot()
        }
    }

    static func ordered(_ goals: [Goal], focusedID: UUID? = nil) -> [Goal] {
        goals.sorted { left, right in
            if let focusedID, (left.id == focusedID) != (right.id == focusedID) {
                return left.id == focusedID
            }
            return left.status.isOpen != right.status.isOpen ? left.status.isOpen : left.createdAt > right.createdAt
        }
    }

    static func statusLine(_ goal: Goal, running: Bool) -> String {
        if running { return "확인하는 중" }
        if goal.waitingOnAlex && goal.status == .active { return GoalHeartbeat.waitingLine }
        return goal.status.title
    }

    static func tone(_ goal: Goal, scheme: ColorScheme) -> Color {
        if goal.waitingOnAlex && goal.status == .active { return DarvisTheme.attention(for: scheme) }
        switch goal.status {
        case .active: return .secondary
        case .paused: return DarvisTheme.attention(for: scheme)
        case .completed: return DarvisTheme.success(for: scheme)
        case .abandoned: return .secondary
        }
    }

    static func healthLine(_ health: RoutineStoreHealth?) -> String? {
        switch health {
        case .blocked?: GoalStoreError.blocked.errorDescription
        case .damaged?: GoalStoreError.damaged.errorDescription
        case .ok?, nil: nil
        }
    }
}

enum GoalSettingsFixture {
    static func heartbeat(directory: URL, now: Date = Date()) async throws -> GoalHeartbeat {
        let store = GoalStore(directory: directory)
        let hour: TimeInterval = 3_600
        let goals = [
            Goal(title: "darvis#42 CI 초록", doneWhen: "darvis#42의 CI가 모두 통과", context: "\"오늘 안에\"", state: "CI 실행 중", // copy:fixture
                 nextStep: "CI 끝나면 결과 확인", lastBeat: Goal.Beat(at: now.addingTimeInterval(-600), line: RoutineQuiet.noUpdateDetail), // copy:fixture
                 createdAt: now.addingTimeInterval(-2 * hour)),
            Goal(title: "배포 노트 올리기", doneWhen: "배포 노트가 올라감", waitingOnAlex: true, nextStep: "올려도 될지 허용 필요", // copy:fixture
                 lastBeat: Goal.Beat(at: now.addingTimeInterval(-hour), line: GoalHeartbeat.waitingLine), createdAt: now.addingTimeInterval(-5 * hour)),
            Goal(title: "출장 숙소 정하기", doneWhen: "숙소 예약 확인", status: .paused, createdAt: now.addingTimeInterval(-24 * hour)), // copy:fixture
            Goal(title: "Everest 카드 끝내기", doneWhen: "카드가 done", status: .completed, // copy:fixture
                 lastBeat: Goal.Beat(at: now.addingTimeInterval(-3 * hour), line: "카드 done 확인 · 완료"), createdAt: now.addingTimeInterval(-48 * hour)) // copy:fixture
        ]
        try await store.apply { $0 = GoalState(goals: goals) }
        return GoalHeartbeat(store: store, run: { _, _ in RoutineRunResult(outcome: .ok, text: "") }, deliver: { _, _ in })
    }
}

@MainActor func renderGoals(to url: URL) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-goals-render-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let heartbeat = try await GoalSettingsFixture.heartbeat(directory: directory.appendingPathComponent("goals", isDirectory: true))
    let scheduler = try await RoutineSettingsFixture.scheduler(directory: directory.appendingPathComponent("routines", isDirectory: true))
    try await renderGoalsPage(heartbeat: heartbeat, scheduler: scheduler, to: url)
    let snapshot = await heartbeat.snapshot()
    print("DARVIS_GOALS_RENDER_OK: \(url.path) goals=\(snapshot.goals.count) waiting=\(snapshot.goals.filter(\.waitingOnAlex).count)")
}

@MainActor func renderGoalsPage(heartbeat: GoalHeartbeat, scheduler: RoutineScheduler?, to url: URL) async throws {
    let view = VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
        Text("루틴").font(.title2.weight(.semibold)).darvisPadding(.horizontal, .loose).darvisPadding(.top, .roomy)
        Form {
            GoalSettingsView(heartbeat: heartbeat, live: false)
            if let scheduler { RoutineSettingsView(scheduler: scheduler, live: false) }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try await agentSnapshot(AnyView(view), size: CGSize(width: 560, height: 900), to: url)
}
