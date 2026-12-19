import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor @Observable
final class MeetingHUDController {
    static let shared = MeetingHUDController()

    struct PendingApproval: Identifiable, Equatable {
        let id: UUID
        let command: String
        let target: String
        let reason: String
    }

    private(set) var isVisible = false
    var isCollapsed = false {
        didSet { resizePanel(animated: true) }
    }
    var commandDraft = ""
    private(set) var pendingApproval: PendingApproval?

    @ObservationIgnored private var window: MeetingHUDPanel?
    @ObservationIgnored private var approvalContinuation: CheckedContinuation<ConversationConfirmation, Never>?
    @ObservationIgnored private var approvalTimeoutTask: Task<Void, Never>?

    private static let expandedSize = NSSize(width: 356, height: 468) // design-ok:
    private static let collapsedSize = NSSize(width: 236, height: 48) // design-ok:
    private static let edgeInset: CGFloat = 18 // design-ok:

    func show(on screen: NSScreen? = nil) {
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let panel = window ?? makeWindow()
        panel.sharingType = NotchPanelController.hidesFromCapture ? .none : .readOnly
        if !isVisible, let visible = targetScreen?.visibleFrame {
            let size = isCollapsed ? Self.collapsedSize : Self.expandedSize
            let origin = NSPoint(
                x: visible.maxX - size.width - Self.edgeInset,
                y: visible.maxY - size.height - Self.edgeInset
            )
            panel.setFrame(NSRect(origin: origin, size: size), display: false)
        }
        isVisible = true
        panel.orderFrontRegardless()
    }

    func hide() {
        resolveApproval(.stopped)
        isVisible = false
        commandDraft = ""
        window?.orderOut(nil)
    }

    func applyCaptureVisibility() {
        window?.sharingType = NotchPanelController.hidesFromCapture ? .none : .readOnly
    }

    func requestApproval(_ request: CodexApprovalRequest) async -> ConversationConfirmation {
        if approvalContinuation != nil {
            resolveApproval(.declined)
        }
        if !isVisible { show() }
        if isCollapsed { isCollapsed = false }
        let entry = PendingApproval(
            id: request.id,
            command: request.command ?? "화면 동작 확인",
            target: request.cwd ?? "",
            reason: request.reason ?? ""
        )
        pendingApproval = entry
        return await withCheckedContinuation { continuation in
            approvalContinuation = continuation
            approvalTimeoutTask?.cancel()
            approvalTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, self?.pendingApproval?.id == entry.id else { return }
                self?.resolveApproval(.expired)
            }
        }
    }

    func resolveApproval(_ decision: ConversationConfirmation) {
        approvalTimeoutTask?.cancel()
        approvalTimeoutTask = nil
        pendingApproval = nil
        let continuation = approvalContinuation
        approvalContinuation = nil
        continuation?.resume(returning: decision)
    }

    func submitCommand() {
        let text = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        commandDraft = ""
        ThoughtCenter.shared.submitMeetingCommand(text)
    }

    private func resizePanel(animated: Bool) {
        guard let panel = window, isVisible else { return }
        let targetSize = isCollapsed ? Self.collapsedSize : Self.expandedSize
        let current = panel.frame
        let nextOrigin = NSPoint(
            x: current.maxX - targetSize.width,
            y: current.maxY - targetSize.height
        )
        var next = NSRect(origin: nextOrigin, size: targetSize)
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            next.origin.x = max(visible.minX + Self.edgeInset, min(next.origin.x, visible.maxX - targetSize.width - Self.edgeInset))
            next.origin.y = max(visible.minY + Self.edgeInset, min(next.origin.y, visible.maxY - targetSize.height - Self.edgeInset))
        }
        panel.setFrame(next, display: true, animate: animated)
    }

    private func makeWindow() -> MeetingHUDPanel {
        let panel = MeetingHUDPanel(
            contentRect: NSRect(origin: .zero, size: Self.expandedSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Darvis 회의 어시스턴트"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = NotchPanelController.hidesFromCapture ? .none : .readOnly
        let host = NSHostingView(rootView: MeetingHUDView(controller: self, center: ThoughtCenter.shared))
        host.sizingOptions = []
        panel.contentView = host
        window = panel
        return panel
    }
}

private final class MeetingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private enum HUDInk {
    static let primary = CallPalette.star
    static let secondary = CallPalette.silver
    static let tertiary = CallPalette.dim
    static let surface = DarvisTheme.notchCanvas
    static let card = DarvisTheme.notchSurface
    static let chip = CallPalette.graphite
    static let edge = CallPalette.line
    static let accent = DarvisTheme.accent(for: .dark)
    static let red = DarvisTheme.error(for: .dark)
    static let warning = DarvisTheme.attention(for: .dark)
}

private struct MeetingHUDView: View {
    @Bindable var controller: MeetingHUDController
    @Bindable var center: ThoughtCenter
    @State private var transcriptExpanded = false

    var body: some View {
        Group {
            if controller.isCollapsed {
                collapsedPill
            } else {
                expandedHUD
            }
        }
        .foregroundStyle(HUDInk.primary)
        .environment(\.colorScheme, .dark)
    }

    private var collapsedPill: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle().fill(HUDInk.red).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
            if let started = center.recordingStartedAt {
                TimelineView(.periodic(from: started, by: 1)) { ctx in
                    Text(verbatim: "회의 " + ThoughtRecord.clock(ctx.date.timeIntervalSince(started)))
                        .font(.callout.weight(.semibold)).monospacedDigit()
                }
            } else {
                Text("회의 어시스턴트").font(.callout.weight(.semibold))
            }
            if center.liveCopilot.runningCount > 0 {
                ProgressView().controlSize(.mini)
            }
            Spacer(minLength: DarvisSpace.tight.value)
            Button {
                controller.isCollapsed = false
            } label: {
                Text("펼치기")
                    .font(.caption.weight(.semibold))
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(HUDInk.chip))
            }
            .buttonStyle(.plain)
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(HUDInk.surface))
        .overlay(Capsule().strokeBorder(HUDInk.edge))
    }

    private var expandedHUD: some View {
        let copilot = center.liveCopilot
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Circle().fill(HUDInk.red).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
                if let started = center.recordingStartedAt {
                    TimelineView(.periodic(from: started, by: 1)) { ctx in
                        Text(verbatim: "회의 " + ThoughtRecord.clock(ctx.date.timeIntervalSince(started)))
                            .font(.callout.weight(.semibold)).monospacedDigit()
                    }
                } else {
                    Text("회의 어시스턴트").font(.callout.weight(.semibold))
                }
                Text("무음")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(HUDInk.secondary)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .hairline)
                    .background(Capsule().fill(HUDInk.chip))
                if copilot.runningCount > 0 {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: DarvisSpace.tight.value)
                Button {
                    center.stop()
                } label: {
                    Text("종료")
                        .font(.caption.weight(.semibold))
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(HUDInk.primary))
                        .foregroundStyle(HUDInk.surface)
                }
                .buttonStyle(.plain)
                Button {
                    controller.isCollapsed = true
                } label: {
                    Image(systemName: "minus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HUDInk.secondary)
                        .darvisPadding(.horizontal, .tight)
                        .darvisPadding(.vertical, .tight)
                }
                .buttonStyle(.plain)
                .help("접기")
                .accessibilityLabel("접기")
            }

            if let approval = controller.pendingApproval {
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    Label("화면 동작 확인", systemImage: "exclamationmark.shield.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HUDInk.warning)
                    Text(verbatim: approval.command)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(HUDInk.primary)
                        .lineLimit(2)
                    HStack(spacing: DarvisSpace.compact.value) {
                        Button {
                            controller.resolveApproval(.accepted)
                        } label: {
                            Text("허용")
                                .font(.caption.weight(.semibold))
                                .darvisPadding(.horizontal, .regular)
                                .darvisPadding(.vertical, .tight)
                                .background(Capsule().fill(HUDInk.primary))
                                .foregroundStyle(HUDInk.surface)
                        }
                        .buttonStyle(.plain)
                        Button {
                            controller.resolveApproval(.declined)
                        } label: {
                            Text("거절")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(HUDInk.secondary)
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.vertical, .tight)
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                }
                .darvisPadding(.compact)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(HUDInk.card))
                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(HUDInk.warning))
            }

            if let step = copilot.activeStep, !step.isEmpty {
                HStack(spacing: DarvisSpace.compact.value) {
                    ProgressView().controlSize(.mini)
                    Text(verbatim: step)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HUDInk.primary)
                        .lineLimit(1)
                    Spacer(minLength: DarvisSpace.tight.value)
                    Button {
                        center.stopMeetingScreenWork()
                    } label: {
                        Text("멈춤")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(HUDInk.red)
                            .darvisPadding(.horizontal, .compact)
                            .darvisPadding(.vertical, .hairline)
                            .background(Capsule().fill(HUDInk.surface))
                    }
                    .buttonStyle(.plain)
                }
                .darvisPadding(.horizontal, .regular)
                .darvisPadding(.vertical, .compact)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(HUDInk.chip))
            } else if let confirm = copilot.instantConfirmation, !confirm.isEmpty {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(HUDInk.accent)
                    Text(verbatim: confirm)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(HUDInk.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .darvisPadding(.horizontal, .regular)
                .darvisPadding(.vertical, .compact)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(HUDInk.chip))
            }

            HStack(spacing: DarvisSpace.compact.value) {
                TextField("조용히 시키기 (예: PR 열어놔, 화면 확인)", text: $controller.commandDraft)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .onSubmit { controller.submitCommand() }
                Button {
                    controller.submitCommand()
                } label: {
                    Text("실행")
                        .font(.caption.weight(.semibold))
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(controller.commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? HUDInk.chip : HUDInk.primary))
                        .foregroundStyle(controller.commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? HUDInk.tertiary : HUDInk.surface)
                }
                .buttonStyle(.plain)
                .disabled(controller.commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .darvisPadding(.horizontal, .regular)
            .darvisPadding(.vertical, .compact)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(HUDInk.card))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(HUDInk.edge))

            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    if copilot.visibleCards.isEmpty {
                        Text("열어놔 · 확인해놔 · 카드 만들어놔 · 화면에서 바로 실행")
                            .font(.caption)
                            .foregroundStyle(HUDInk.tertiary)
                            .darvisPadding(.vertical, .compact)
                    } else {
                        ForEach(copilot.visibleCards) { card in
                            hudCard(card)
                        }
                    }

                    if !copilot.transcript.isEmpty {
                        DisclosureGroup(isExpanded: $transcriptExpanded) {
                            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                                ForEach(copilot.transcript.suffix(6)) { line in
                                    HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                                        Text(verbatim: line.speaker.label)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(line.speaker == .me ? HUDInk.accent : HUDInk.tertiary)
                                        Text(verbatim: line.text)
                                            .font(.caption)
                                            .foregroundStyle(HUDInk.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .darvisPadding(.top, .tight)
                        } label: {
                            Text("실시간 대화 (\(copilot.transcript.count))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(HUDInk.secondary)
                        }
                        .tint(HUDInk.secondary)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).fill(HUDInk.surface))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).strokeBorder(HUDInk.edge))
    }

    private func hudCard(_ card: MeetingActionCard) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Label(card.kind.label, systemImage: card.kind.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(card.kind == .screenAction || card.kind == .draft ? HUDInk.accent : HUDInk.secondary)
                if let target = card.draftTarget {
                    Text(verbatim: target.label)
                        .font(.caption)
                        .foregroundStyle(HUDInk.tertiary)
                }
                Spacer(minLength: 0)
                if card.state == .running {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(verbatim: card.state.label)
                        .font(.caption)
                        .foregroundStyle(card.state == .failed ? HUDInk.warning : HUDInk.tertiary)
                }
            }

            Text(verbatim: card.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(HUDInk.primary)

            if let live = card.liveStep, card.state == .running {
                Text(verbatim: live)
                    .font(.caption)
                    .foregroundStyle(HUDInk.accent)
                    .lineLimit(1)
            } else if !card.body.isEmpty {
                Text(verbatim: card.body)
                    .font(.caption)
                    .foregroundStyle(HUDInk.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: DarvisSpace.compact.value) {
                if card.canApprove {
                    Button {
                        center.approveCopilotDraft(card, recordID: center.recordingID)
                    } label: {
                        Text("승인")
                            .font(.caption.weight(.semibold))
                            .darvisPadding(.horizontal, .regular)
                            .darvisPadding(.vertical, .tight)
                            .background(Capsule().fill(HUDInk.primary))
                            .foregroundStyle(HUDInk.surface)
                    }
                    .buttonStyle(.plain)
                }
                if !card.body.isEmpty || !(card.draftPayload ?? "").isEmpty {
                    Button("복사") { center.copyCopilotCard(card) }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(HUDInk.secondary)
                }
                Spacer(minLength: 0)
                Button("닫기") { center.dismissCopilotCard(card.id, recordID: center.recordingID) }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(HUDInk.tertiary)
            }
        }
        .darvisPadding(.compact)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(HUDInk.card))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(HUDInk.edge))
    }
}
