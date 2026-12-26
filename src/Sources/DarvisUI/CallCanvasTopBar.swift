#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

package struct CallCanvasTopBarState: Equatable, Sendable {
    package struct Item: Equatable, Sendable {
        package let id: UUID
        package let createdAt: Date
        package let status: TaskStatus
        package let coding: Bool
    }

    package let items: [Item]

    package init(items: [Item]) { self.items = items }

    package static func make(in tasks: [TaskRecord], since: Date, skipping: Set<UUID> = []) -> CallCanvasTopBarState {
        let turns = CallCanvasCard.cards(in: tasks, since: since, skipping: skipping).filter { !$0.status.isTerminal }
            .map { Item(id: $0.task ?? $0.id, createdAt: $0.at, status: $0.status, coding: false) }
        let jobs = CallCanvasCard.codingJobs(in: tasks, since: since).filter { !$0.status.isTerminal }
            .map { Item(id: $0.id, createdAt: $0.createdAt, status: $0.status, coding: true) }
        var seen = Set<UUID>()
        return CallCanvasTopBarState(items: (turns + jobs).filter { seen.insert($0.id).inserted })
    }

    package var isWorking: Bool { !items.isEmpty }
    package var canStop: Bool { isWorking }
    package var workers: Int { items.filter(\.coding).count }
    package var approvals: Int { items.filter { $0.status == .awaitingApproval }.count }
    package var stateWord: String { isWorking ? StatusWord.working : StatusWord.idle }

    package var counts: String? {
        let parts = [workers > 0 ? "에이전트 \(workers)" : nil, approvals > 0 ? "허용 \(approvals)" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    package func chip(now: Date) -> String {
        guard let start = items.map(\.createdAt).min() else { return StatusWord.idle }
        return "\(StatusWord.working) · \(Self.elapsedText(now.timeIntervalSince(start)))"
    }

    package static func elapsedText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

package enum CallStopSource: String, Sendable { case button, shortcut }

@MainActor
package final class CallStopRoute {
    private let action: () -> Void
    package init(action: @escaping () -> Void) { self.action = action }
    package func request(_ source: CallStopSource) { action() }
}

enum CallCanvasTopBarMetrics {
    static let clearance: CGFloat = 64
}

struct CallCanvasTopBar: View {
    let model: DarvisViewModel
    @Bindable var call: CallWindowState
    var now: Date = Date()

    private var state: CallCanvasTopBarState {
        CallCanvasTopBarState.make(in: model.tasks, since: call.since, skipping: Set(model.callChatRecords.map(\.id)))
    }

    private var deskSummary: CanvasDesk.Summary {
        let board = CallCanvasBoardContent(board: call.canvasBoard, tasks: model.tasks, since: call.since, pictures: call.canvasBoardPictures)
        return CanvasDesk.summary(of: CanvasDesk.deliverables(in: board.jobs, since: board.since, now: now))
    }

    var body: some View {
        let state = state
        HStack(alignment: .center, spacing: DarvisSpace.regular.value) {
            leading
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(0)
            trailing(state)
                .fixedSize()
                .layoutPriority(1)
        }
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var leading: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            if let onCanvas = call.onCanvas {
                Button { onCanvas(false) } label: {
                    HStack(spacing: DarvisSpace.tight.value) {
                        Image(systemName: "chevron.left").font(.caption.weight(.semibold))
                        Text("통화로").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(CallPalette.star)
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(CallPalette.line))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("통화 화면으로 돌아가기")
                .accessibilityLabel("통화로")
                Rectangle().fill(CallPalette.line).frame(width: 1, height: 14) // design-ok:
            }
            if call.canvasBoard != nil {
                CallCanvasBoardStrip(call: call)
            } else {
                Text("통화 · \(call.startedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
                    .darvisPadding(.horizontal, .tight)
            }
        }
    }

    private func trailing(_ state: CallCanvasTopBarState) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            browserToggle
            modeSwitch
            chip(state)
            let countsLine = call.canvasViewMode == .deliverables ? deskSummary.countsText : state.counts
            if let counts = countsLine {
                Text(counts).font(.caption.monospacedDigit()).foregroundStyle(CallPalette.silver).lineLimit(1)
            }
            Button { call.stopRoute?.request(.button) } label: {
                Label("전부 멈춤", systemImage: "pause.fill").font(.caption.weight(.semibold))
                    .foregroundStyle(state.canStop ? CallPalette.star : CallPalette.dim).lineLimit(1)
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(state.canStop ? CallPalette.line : Color.clear))
                    .overlay(Capsule().strokeBorder(CallPalette.line))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!state.canStop)
            .help("전부 멈춤 · ⌃⌥S")
            .accessibilityLabel("전부 멈춤")
            if let move = call.onMoveCall {
                CallNotchButton { move(.lite) }
            }
        }
    }

    private var browserToggle: some View {
        let on = call.canvasBrowser.barOpen || call.canvasBrowser.hasContent
        let active = call.canvasBrowser.runState.isActive
        return Button {
            call.canvasBrowser.barOpen.toggle()
        } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "globe")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? CallPalette.browserCursor : (on ? CallPalette.star : CallPalette.dim))
                Text("브라우저")
                    .font(.caption.weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? CallPalette.star : CallPalette.dim)
                if active {
                    Circle().fill(CallPalette.browserCursor).frame(width: 6, height: 6) // design-ok:
                }
            }
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(Capsule().fill(on ? CallPalette.line : Color.clear))
            .overlay(Capsule().strokeBorder(active ? CallPalette.browserCursor.opacity(DarvisOpacity.half.value) : CallPalette.line))
            .contentShape(Capsule())
        }
        .buttonStyle(.darvisPress)
        .keyboardShortcut("l", modifiers: .command)
        .help("브라우저 열기 · ⌘L")
        .accessibilityLabel("브라우저")
    }

    private var modeSwitch: some View {
        HStack(spacing: DarvisSpace.hairline.value) {
            ForEach(CanvasViewMode.allCases, id: \.self) { mode in
                let selected = call.canvasViewMode == mode
                Button { call.setCanvasViewMode(mode) } label: {
                    Text(verbatim: mode.label)
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? CallPalette.star : CallPalette.dim)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(selected ? CallPalette.line : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.darvisPress)
            }
        }
        .darvisPadding(.hairline)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(Capsule().strokeBorder(CallPalette.line))
    }

    @ViewBuilder
    private func chip(_ state: CallCanvasTopBarState) -> some View {
        if state.isWorking, call.frozenNow == nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in chipLabel(state, now: context.date) }
        } else {
            chipLabel(state, now: call.frozenNow ?? Date())
        }
    }

    private func chipLabel(_ state: CallCanvasTopBarState, now: Date) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Circle().fill(state.isWorking ? CallPalette.run : CallPalette.dim).frame(width: 6, height: 6)
            Text(state.chip(now: now)).font(.caption.monospacedDigit()).foregroundStyle(CallPalette.star).lineLimit(1)
        }
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(Capsule().strokeBorder(CallPalette.line))
    }
}
#endif
