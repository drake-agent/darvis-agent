import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

package struct AgentBriefDisclosure: View {
    let brief: AgentBriefRecord
    let attachments: [PointingAttachment]
    @State private var expanded: Bool
    package init(brief: AgentBriefRecord, attachments: [PointingAttachment], expanded: Bool = false) {
        self.brief = brief; self.attachments = attachments; _expanded = State(initialValue: expanded)
    }

    package var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if !attachments.isEmpty { PointingThumbnails(attachments: attachments, height: 40) }
                Text(verbatim: brief.text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(brief.writer == nil ? "다듬기 실패 · 원래 말 그대로 보냄" : "정리 · \(AnswerSource.title(brief.writer ?? ""))")
                    .font(.caption2).foregroundStyle(.darvisSecondary)
            }
            .darvisPadding(.top, .compact)
        } label: {
            Label("지시서", systemImage: "doc.text").font(.callout)
        }
        .tint(.secondary)
    }
}

private struct DarvisBriefExpandedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var darvisBriefExpanded: Bool {
        get { self[DarvisBriefExpandedKey.self] }
        set { self[DarvisBriefExpandedKey.self] = newValue }
    }
}

struct ApprovalOutcomeLine: View {
    let exchange: CodexApprovalExchange
    static let notSent = "안 보냄"
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let declined = exchange.submission.decision == .decline || exchange.lapsed == true
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            Image(systemName: declined ? "xmark" : "checkmark").font(.caption.weight(.bold))
                .foregroundStyle(declined ? DarvisTheme.error(for: scheme) : DarvisTheme.success(for: scheme))
                .accessibilityHidden(true)
            Text(verbatim: text).font(.caption).foregroundStyle(.darvisSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        var parts = [(exchange.automatic == true ? "자동 · " : "") + exchange.submission.decision.title]
        if exchange.lapsed == true { parts.append(Self.notSent); return parts.joined(separator: " · ") }
        parts.append(exchange.sentAt == nil ? "전달 확인 필요" : "전달됨")
        if exchange.submission.decision == .acceptAlways { parts.append(exchange.note ?? "해제: 설정 › 권한") }
        return parts.joined(separator: " · ")
    }
}

struct SteerBox: View {
    var model: DarvisViewModel
    var task: TaskRecord
    var allowsInteraction: Bool
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    init(model: DarvisViewModel, task: TaskRecord, allowsInteraction: Bool, draft: String = "") {
        self.model = model; self.task = task; self.allowsInteraction = allowsInteraction; _draft = State(initialValue: draft)
    }

    static func takesInput(_ task: TaskRecord, model: DarvisViewModel) -> Bool {
        (task.canSteer && model.supportsSteer) || offersAfter(task, model: model)
    }

    static func offersAfter(_ task: TaskRecord, model: DarvisViewModel) -> Bool {
        task.canSteerAfter && model.supportsSteerAfterDone
    }

    private var canWrite: Bool {
        allowsInteraction && model.steeringTaskID == nil && (try? SteerNote.cleaned(draft)) != nil
    }

    private var canSendNow: Bool { canWrite && task.canSteer && model.supportsSteer }

    private var canSendAfter: Bool {
        canWrite && Self.offersAfter(task, model: model) && task.steerNotes?.contains(where: \.isWaiting) != true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(task.steerNotes ?? []) { note in
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                    Image(systemName: note.afterDone == true ? "clock.arrow.circlepath" : "arrow.turn.down.right")
                        .font(.caption2).foregroundStyle(.darvisSecondary).accessibilityHidden(true)
                    Text(verbatim: "“\(note.text)”").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: state(note)).font(.caption)
                        .foregroundStyle(note.failure != nil ? AnyShapeStyle(DarvisTheme.error(for: scheme)) : AnyShapeStyle(.secondary))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("한마디 \(note.text), \(state(note))")
            }
            if Self.takesInput(task, model: model) {
                TextField("다음 단계에 전할 말", text: $draft)
                    .textFieldStyle(.plain).font(.callout)
                    .focused($focused)
                    .onSubmit { send(afterDone: false) }
                    .disabled(!allowsInteraction)
                    .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                    .frame(minHeight: Self.sendTarget)
                    .darvisFieldSurface()
                HStack(spacing: DarvisSpace.compact.value) {
                    modeButton("지금 끼어들기", primary: true, enabled: canSendNow) { send(afterDone: false) }
                        .accessibilityHint("하던 일에 바로 보냄")
                    if Self.offersAfter(task, model: model) {
                        modeButton("끝나고 하기", primary: false, enabled: canSendAfter) { send(afterDone: true) }
                            .accessibilityHint("완료 뒤 이어서 한 번 보냄")
                    }
                    Spacer(minLength: 0)
                    if model.steeringTaskID == task.id {
                        Text("보내는 중").font(.caption2).foregroundStyle(.darvisSecondary).lineLimit(1)
                    }
                }
            }
        }
    }

    private func modeButton(_ title: LocalizedStringKey, primary: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.callout.weight(primary ? .semibold : .regular))
                .darvisPadding(.horizontal, .regular)
                .frame(minHeight: Self.sendTarget)
                .foregroundStyle(primary ? AnyShapeStyle(DarvisTheme.onAccent(for: scheme)) : AnyShapeStyle(.primary))
                .background(Capsule().fill(primary ? AnyShapeStyle(DarvisTheme.accent(for: scheme)) : AnyShapeStyle(Color.secondary.opacity(0.18))))
                .contentShape(Capsule())
        }
        .buttonStyle(.darvisPress)
        .disabled(!enabled)
    }

    #if os(iOS)
    private static let sendTarget: CGFloat = 44
    #else
    private static let sendTarget: CGFloat = 28
    #endif

    private func state(_ note: SteerNote) -> String {
        if note.failure == SteerNote.unconfirmed { return SteerNote.unconfirmed }
        if note.afterDone == true {
            if let failure = note.failure {
                return [SteerNote.afterDoneDropped, SteerNote.afterDoneRestart].contains(failure) ? failure : "안 보냄 · \(failure)"
            }
            guard let sent = note.sentAt else { return note.deliveryStartedAt == nil ? "끝나고 하기 · 대기" : "끝나고 하기 · 보내는 중" }
            return "끝나고 보냄 · " + sent.formatted(date: .omitted, time: .shortened)
        }
        if let failure = note.failure { return "전하기 실패 · \(failure)" }
        guard let sent = note.sentAt else { return task.status.isTerminal ? SteerNote.unconfirmed : "전하는 중" }
        return "전함 · " + sent.formatted(date: .omitted, time: .shortened)
    }

    private func send(afterDone: Bool) {
        guard afterDone ? canSendAfter : canSendNow else { return }
        let sent = draft
        model.steer(task: task, text: sent, afterDone: afterDone) { accepted in
            if accepted, draft == sent { draft = "" }
        }
    }
}

package struct SteerBoxPreview: View {
    @State private var model = DarvisViewModel()
    @State private var task: TaskRecord?
    package init() {}
    package var body: some View {
        Group { if let task { SteerBox(model: model, task: task, allowsInteraction: true, draft: "잠깐, 캔버스 쪽 파일은 빼고 봐 줘.") } }
            .onAppear {
                model.loadPreview("idle")
                model.supportsSteer = true; model.supportsSteerAfterDone = true
                let now = Date()
                var record = TaskRecord(kind: .codex, title: "리뷰 · PR #212", prompt: "PR 212 리뷰", target: "Codex",
                                        projectPath: "/Projects/Dash", status: .running, threadID: "thread", turnID: "turn")
                record.steerNotes = [
                    SteerNote(id: UUID(), text: "에러 문구는 영어로", createdAt: now, sentAt: now),
                    SteerNote(id: UUID(), text: "끝나면 테스트도 돌려 줘", createdAt: now, afterDone: true)
                ]
                model.tasks = [record]
                task = record
            }
    }
}

private struct DarvisChatWindowKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var darvisChatWindow: Bool {
        get { self[DarvisChatWindowKey.self] }
        set { self[DarvisChatWindowKey.self] = newValue }
    }
}
