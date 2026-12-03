import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor final class TriggerCenter {
    static let shared = TriggerCenter()
    var triggers: EventTriggers?
    var watcher: TriggerWatcher?
}

struct TriggerSettingsView: View {
    let triggers: EventTriggers?
    var live = true
    @Environment(\.colorScheme) private var colorScheme
    static let rules = ["새 파일 · 일정 시작 · 검사 실패 · 카드 상태 → 루틴 1번",
                        "같은 일 1번 · Darvis 변경 건너뜀 · 시간당 6번 · 하루 24번"].joined(separator: "\n")
    @State private var snapshot: TriggerSnapshot?
    @State private var message: String?
    @State private var deleting: MacTrigger?

    var body: some View {
        if let triggers {
            content(triggers)
                .task {
                    snapshot = await triggers.snapshot()
                    while live && !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        snapshot = await triggers.snapshot()
                    }
                }
        } else {
            Section {
                Text("이 Darvis에선 트리거 꺼짐").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func content(_ triggers: EventTriggers) -> some View {
        Section {
            if let snapshot, snapshot.triggers.isEmpty {
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text("트리거 없음 · 대화로 만들기")
                    Text("예: Downloads/inbox에 파일 생기면 정리 루틴").font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            ForEach(snapshot?.triggers ?? []) { trigger in row(trigger, triggers: triggers) }
            if let message { Text(message).font(.callout).foregroundStyle(.red) }
        } header: {
            Text(SettingsRowTitle.triggerList)
                .help(Self.rules)
        }
        Section {
            let recent = (snapshot?.log ?? []).suffix(20).reversed()
            if recent.isEmpty { Text("기록 없음").foregroundStyle(.secondary) }
            ForEach(Array(recent)) { entry in logRow(entry) }
        } header: {
            Text(SettingsRowTitle.triggerLog)
        }
        .confirmationDialog("이 트리거를 지울까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { trigger in
            Button("지우기", role: .destructive) { act(triggers) { try await triggers.delete(trigger.id) } }
            Button("취소", role: .cancel) {}
        } message: { trigger in
            Text(verbatim: trigger.summary())
        }
    }

    private func row(_ trigger: MacTrigger, triggers: EventTriggers) -> some View {
        let waiting = snapshot?.waiting[trigger.id] ?? 0
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: trigger.source.icon).foregroundStyle(.secondary).frame(width: 18)
                Text(verbatim: trigger.summary()).fontWeight(.medium)
                Spacer()
                if trigger.ended { Text("끝남").font(.caption).foregroundStyle(.secondary) }
                else if trigger.paused { Text("일시정지").font(.caption).foregroundStyle(DarvisTheme.attention(for: colorScheme)) }
            }
            Text(verbatim: Self.lastLine(trigger, waiting: waiting)).font(.caption)
                .foregroundStyle(trigger.lastResult == .refused || trigger.lastResult == .failed || trigger.lastResult == .missed ? .red : .secondary)
            if let status = snapshot?.status[trigger.id] {
                Label(status, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: DarvisSpace.compact.value) {
                if trigger.paused {
                    Button("재개") { act(triggers) { _ = try await triggers.resume(trigger.id) } }.disabled(trigger.ended)
                } else {
                    Button("일시정지") { act(triggers) { _ = try await triggers.pause(trigger.id) } }.disabled(trigger.ended)
                }
                Button("삭제", role: .destructive) { deleting = trigger }
            }
            .controlSize(.small)
        }
        .darvisPadding(.vertical, .hairline)
        .accessibilityElement(children: .contain)
    }

    private func logRow(_ entry: MacTriggerLogEntry) -> some View {
        let problem = ["refused", "run_failed", "missed", "rate_limited", "daily_cap", "backoff", "auto_paused", "inbox_full"].contains(entry.code)
        return VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
            HStack {
                Text(verbatim: entry.trigger)
                Spacer()
                Text(verbatim: Self.codeTitle(entry.code)).foregroundStyle(problem ? .red : .secondary)
            }
            Text(verbatim: RoutineSettingsView.time(entry.time) + (entry.detail.isEmpty ? "" : " · " + entry.detail))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func act(_ triggers: EventTriggers, _ work: @escaping @Sendable () async throws -> Void) {
        Task {
            do { try await work(); message = nil } catch { message = error.localizedDescription }
            snapshot = await triggers.snapshot()
        }
    }

    static func lastLine(_ trigger: MacTrigger, waiting: Int) -> String {
        var parts = ["마지막 실행: " + (trigger.lastFired.map(RoutineSettingsView.time) ?? "없음")]
        if let result = trigger.lastResult { parts.append("마지막 결과: " + result.title) }
        if waiting > 0 { parts.append("대기 \(waiting)건") }
        return parts.joined(separator: " · ")
    }

    static func codeTitle(_ code: String) -> String {
        switch code {
        case "accepted", "coalesced": "받음"
        case "run": "실행"
        case "run_ok": "완료"
        case "run_failed": "실패"
        case "duplicate": "중복"
        case "self_event": "자기 변경"
        case "paused": "일시정지"
        case "refused": "거절"
        case "ended": "끝남"
        case "missed": "놓침"
        case "rate_limited", "daily_cap", "backoff", "inbox_full": "한도"
        case "auto_paused": "자동 멈춤"
        default: code
        }
    }
}

enum TriggerSettingsFixture {
    static func triggers(directory: URL, now: Date = Date()) async throws -> EventTriggers {
        let store = RoutineStore(directory: directory)
        let scheduler = RoutineScheduler(store: store, run: { _, _ in RoutineRunResult(outcome: .ok, text: "") }, deliver: { _, _ in })
        let home = NSHomeDirectory()
        let routine = try await scheduler.create(title: "정리 루틴", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "새 파일을 정리해요"), delivery: .notch) // copy:fixture
        let review = try await scheduler.create(title: "PR 확인", schedule: .daily(hour: 18, minute: 0), action: .ask(prompt: "PR을 확인해 줘"), delivery: .notch)
        let folder = MacTrigger(source: .folder(path: home + "/Downloads/inbox", glob: "*.pdf"), routineID: routine.id, routineTitle: routine.title,
                                createdAt: now.addingTimeInterval(-86_400), lastFired: now.addingTimeInterval(-1_800), lastResult: .run)
        let calendar = MacTrigger(source: .calendar(id: "fixture", name: "업무", starts: true, changes: false), routineID: review.id,
                                  routineTitle: review.title, paused: true, createdAt: now.addingTimeInterval(-86_400), lastResult: .paused)
        let ci = MacTrigger(source: .ci(repo: "example-org/darvis", number: 166), routineID: review.id, routineTitle: review.title,
                            createdAt: now.addingTimeInterval(-7_200), lastFired: now.addingTimeInterval(-3_600), lastResult: .duplicate)
        let card = MacTrigger(source: .card(match: "darvis.", status: "review"), routineID: review.id, routineTitle: review.title,
                              createdAt: now.addingTimeInterval(-7_200))
        let routines = [routine, review]
        try await scheduler.applyTriggers { state, _ in
            for trigger in [folder, calendar, ci, card] { state = MacTriggers.add(trigger, to: state) }
            state = MacTriggers.pause(calendar.id, state: state, now: now)
            let lines: [(MacTrigger, TimeInterval, String, String)] = [
                (ci, 3_630, "accepted", "mac (FAILURE)"), (ci, 3_600, "run", "PR 확인 실행 · 이벤트 1개"),
                (ci, 3_400, "run_ok", "CI 실패 원인 정리"),
                (folder, 1_830, "accepted", "~/Downloads/inbox/견적서.pdf"), (folder, 1_800, "run", "정리 루틴 실행 · 이벤트 1개"),
                (folder, 1_790, "run_ok", "새 파일을 정리해요"), (folder, 1_780, "self_event", "~/Downloads/inbox/견적서-정리됨.pdf"), // copy:fixture
                (ci, 600, "duplicate", "mac (FAILURE)"), (calendar, 300, "paused", "트리거 일시정지 · 실행 안 함")]
            for (trigger, ago, code, detail) in lines {
                state.log.append(MacTriggerLogEntry(time: now.addingTimeInterval(-ago), triggerID: trigger.id, trigger: trigger.name, code: code, detail: detail))
            }
            let event = MacTriggerEvent(triggerID: card.id, key: "card|darvis.t-x|review|u1", kind: .card(status: "review"),
                                        text: "darvis.t-x — API key 교체 password=hunter2")
            state = MacTriggers.offer(event, state: state, routines: routines, now: now.addingTimeInterval(-120), isSensitive: SecretText.Strict.trips).1
        }
        let sources = TriggerSources(folder: { _ in [] }, entry: { _ in nil }, calendarAccess: { false }, calendars: { [] },
                                     calendarEvents: { _, _, _ in [] }, darvisSavedEvent: { _ in false },
                                     readPR: { _, _ in .failed }, readBoard: { nil })
        return EventTriggers(scheduler: scheduler, sources: sources)
    }
}

@MainActor func renderTriggers(to url: URL, triggers: EventTriggers? = nil, title: String = "트리거") async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-triggers-render-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine: EventTriggers
    if let triggers { engine = triggers } else { engine = try await TriggerSettingsFixture.triggers(directory: directory) }
    let view = VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
        Text(verbatim: title).font(.title2.weight(.semibold)).darvisPadding(.horizontal, .loose).darvisPadding(.top, .roomy)
        Form { TriggerSettingsView(triggers: engine, live: false) }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try await agentSnapshot(AnyView(view), size: CGSize(width: 620, height: 900), to: url)
    let snapshot = await engine.snapshot()
    print("DARVIS_TRIGGERS_RENDER_OK: \(url.path) triggers=\(snapshot.triggers.count) paused=\(snapshot.triggers.filter(\.paused).count) "
          + "refused=\(snapshot.log.filter { $0.code == "refused" }.count) log=\(snapshot.log.count)")
}
