import SwiftUI
import DarvisCore

struct NotchWorkerChipsRow: View {
    let chips: [WorkerChips.Chip]
    let selectedID: UUID?
    var reduceMotion = false
    let onSelect: (UUID) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.notchWorkspaceProbe) private var probe

    static let height: CGFloat = 44

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DarvisSpace.compact.value) {
                    ForEach(chips) { chip in
                        chipButton(chip, now: context.date)
                    }
                }
                .padding(.horizontal, DarvisTheme.notchInset)
            }
        }
        .frame(height: Self.height)
        .onChange(of: chips.map(\.id), initial: true) { _, ids in
            probe?.chipIDs = ids
            probe?.select = onSelect
        }
    }

    private func chipButton(_ chip: WorkerChips.Chip, now: Date) -> some View {
        let selected = chip.id == selectedID
        let question = chip.state == .question || chip.state == .approval
        return Button { onSelect(chip.id) } label: {
            HStack(spacing: 7) {  // design-ok:
                WorkerChipDot(state: chip.state, reduceMotion: reduceMotion)
                AgentGlyph(kind: chip.acp ? .acp : chip.agent.taskKind, size: 16, font: .system(size: DarvisTextSize.caption.value, weight: .medium))  // design-ok:
                    .environment(\.colorScheme, .dark)
                Text(verbatim: chip.title)
                    .font(.system(size: DarvisTextSize.body.value, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 180, alignment: .leading)
                Text(verbatim: chip.trailing(now: now))
                    .font(.system(size: DarvisTextSize.callout.value).monospacedDigit())
                    .foregroundStyle(question ? DarvisTheme.attention(for: scheme) : .white.opacity(0.45))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)  // design-ok:
            .frame(height: 30)
            .background(Capsule().fill(.white.opacity(selected ? 0.12 : 0.06)))
            .overlay(Capsule().strokeBorder(question ? DarvisTheme.attention(for: scheme).opacity(0.55) : .white.opacity(selected ? 0.22 : 0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel(chip.accessibilityLabel(now: now))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(chip.title)
    }
}

struct WorkerChipDot: View {
    let state: WorkerChips.State
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var scheme
    private let size: CGFloat = 9

    var body: some View {
        Group {
            switch state {
            case .working:
                ZStack {
                    Circle().stroke(.white.opacity(0.22), lineWidth: 1.5)
                    if reduceMotion {
                        arc
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                            arc.rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 360))
                        }
                    }
                }
            case .waiting:
                Circle().stroke(.white.opacity(0.5), lineWidth: 1.5)
            case .question, .approval:
                Circle().fill(DarvisTheme.attention(for: scheme))
            case .finished:
                Circle().fill(DarvisTheme.success(for: scheme))
            case .failed:
                Circle().fill(DarvisTheme.error(for: scheme))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var arc: some View {
        Circle().trim(from: 0, to: 0.3).stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }
}

@MainActor package final class NotchWorkspaceProbe {
    package var chipIDs: [UUID] = []
    package var select: ((UUID) -> Void)?
    package var shownTaskIDs: [UUID] = []
    package init() {}
}

private struct NotchWorkspaceProbeKey: EnvironmentKey { static let defaultValue: NotchWorkspaceProbe? = nil }

extension EnvironmentValues {
    package var notchWorkspaceProbe: NotchWorkspaceProbe? {
        get { self[NotchWorkspaceProbeKey.self] }
        set { self[NotchWorkspaceProbeKey.self] = newValue }
    }
}
