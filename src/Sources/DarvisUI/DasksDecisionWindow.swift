import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#endif

package enum DasksDecisionLinks {
    package static func prLink(for card: DasksCard) -> (label: String, url: URL)? {
        guard let raw = card.pr?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        let label = PhoneChatStatusCards.prNumber(raw).map { "PR #\($0) ↗" } ?? "PR ↗"
        return (label, url)
    }

    package static func boardCardURL(board: URL, cardID: String) -> URL? {
        DasksRequests.cardPage(board, card: cardID)
    }
}

package struct DasksCardLinkRow: View {
    let board: URL
    let card: DasksCard
    @Environment(\.colorScheme) private var scheme

    package var body: some View {
        let pr = DasksDecisionLinks.prLink(for: card)
        let cardURL = DasksDecisionLinks.boardCardURL(board: board, cardID: card.id)
        if pr != nil || cardURL != nil {
            HStack(spacing: DarvisSpace.tight.value) {
                if let pr {
                    linkPill(pr.label, destination: pr.url, accessibility: "\(card.displayTitle) \(pr.label)")
                }
                if let cardURL {
                    linkPill("보드 ↗", destination: cardURL, accessibility: "\(card.displayTitle) 보드 열기")
                }
            }
        }
    }

    private func linkPill(_ title: String, destination: URL, accessibility: String) -> some View {
        Link(destination: destination) {
            Text(verbatim: title)
                .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                .foregroundStyle(DarvisTheme.accent(for: scheme))
                .lineLimit(1)
                .darvisPadding(.horizontal, .compact)
                .darvisPadding(.vertical, .hairline)
                .background(Capsule().fill(DarvisTheme.accent(for: scheme).opacity(DarvisOpacity.wash.value)))
                .overlay(Capsule().strokeBorder(DarvisTheme.accent(for: scheme).opacity(DarvisOpacity.disabled.value), lineWidth: 1))
        }
        .accessibilityLabel(accessibility)
    }
}

public struct DasksDecisionScreen: View {
    public static let title = "Darvis 결재"
    public static let defaultSize = CGSize(width: 540, height: 500) // design-ok:
    public static let minSize = CGSize(width: 420, height: 360) // design-ok:

    @Bindable var dasks: DasksTurnsModel
    let onAskDarvis: ((DasksTurn) -> Void)?

    public init(dasks: DasksTurnsModel, onAskDarvis: ((DasksTurn) -> Void)? = nil) {
        self.dasks = dasks
        self.onAskDarvis = onAskDarvis
    }

    private var focusedIndex: Int? {
        guard let focused = dasks.focused else { return nil }
        return dasks.turns.firstIndex(where: { $0.id == focused.id })
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(.white.opacity(DarvisOpacity.edge.value)).frame(height: 1) // design-ok:
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !dasks.listOpen, let turn = dasks.focused, let onAskDarvis {
                Rectangle().fill(.white.opacity(DarvisOpacity.edge.value)).frame(height: 1) // design-ok:
                askFooter(turn: turn, onAskDarvis: onAskDarvis)
            }
        }
        .background(backgroundSurface.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(minWidth: Self.minSize.width, minHeight: Self.minSize.height)
        .dasksPolling(dasks)
    }

    @ViewBuilder private var backgroundSurface: some View {
        #if os(macOS)
        CallPalette.space
        #else
        DarvisTheme.screen(for: .dark)
        #endif
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            CallFaceIcon(diameter: DarvisSpace.section.value)
            Text("결재")
                .font(.system(size: DarvisTextSize.body.value, weight: .semibold))
                .foregroundStyle(.white)
            if !dasks.turns.isEmpty {
                Text(verbatim: dasks.listOpen ? "\(dasks.turns.count)" : positionText)
                    .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
            }
            Spacer(minLength: 0)
            if dasks.turns.count > 1 {
                HStack(spacing: DarvisSpace.hairline.value) {
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.darvisIcon(size: DarvisSpace.loose.value, hitWidth: DarvisTarget.compactMac, hitHeight: DarvisTarget.compactMac))
                        .accessibilityLabel("이전 결재")
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.darvisIcon(size: DarvisSpace.loose.value, hitWidth: DarvisTarget.compactMac, hitHeight: DarvisTarget.compactMac))
                        .accessibilityLabel("다음 결재")
                }
                .font(.system(size: DarvisTextSize.caption.value))
                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                Button(dasks.listOpen ? "카드" : "목록") {
                    withAnimation(.easeOut(duration: 0.15)) { dasks.listOpen.toggle() }
                }
                .buttonStyle(.darvisAction(.secondary, size: .compact, shape: .capsule))
            }
            if dasks.listOpen || dasks.focused == nil {
                Link("보드 ↗", destination: dasks.client.board)
                    .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                    .foregroundStyle(DarvisTheme.accent(for: .dark))
            }
        }
        .darvisPadding(.horizontal, .roomy)
        .darvisPadding(.vertical, .regular)
    }

    private var positionText: String {
        guard let idx = focusedIndex else { return "\(dasks.turns.count)" }
        return "\(idx + 1) / \(dasks.turns.count)"
    }

    @ViewBuilder private var content: some View {
        if dasks.listOpen || dasks.focused == nil {
            if dasks.turns.isEmpty && !dasks.needsLogin {
                emptyState
            } else {
                DasksTurnPanel(model: dasks, compact: true, onSelect: { turn in
                    dasks.focus(turn)
                    dasks.listOpen = false
                })
            }
        } else if let turn = dasks.focused {
            ScrollView {
                DasksDecisionCard(model: dasks, turn: turn, compact: false, flat: true)
                    .darvisPadding(.horizontal, .loose)
                    .darvisPadding(.vertical, .regular)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: DarvisSpace.regular.value) {
            Spacer(minLength: 0)
            Text("대기 중인 결재 없음")
                .font(.system(size: DarvisTextSize.body.value, weight: .medium))
                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
            HStack(spacing: DarvisSpace.compact.value) {
                Button("새로고침") { Task { await dasks.refresh() } }
                    .buttonStyle(DasksPillButton(primary: false))
                Link("보드 ↗", destination: dasks.client.board)
                    .font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                    .foregroundStyle(DarvisTheme.accent(for: .dark))
                    .darvisPadding(.horizontal, .regular)
                    .darvisPadding(.vertical, .compact)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func askFooter(turn: DasksTurn, onAskDarvis: @escaping (DasksTurn) -> Void) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text("추가 질문이 필요할 때")
                .font(.system(size: DarvisTextSize.caption.value))
                .foregroundStyle(.white.opacity(DarvisOpacity.half.value))
            Spacer(minLength: 0)
            Button("대화에서 묻기") { onAskDarvis(turn) }
                .buttonStyle(.plain)
                .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                .foregroundStyle(DarvisTheme.accent(for: .dark))
                .accessibilityLabel("\(turn.card.displayTitle) 대화에서 묻기")
        }
        .darvisPadding(.horizontal, .roomy)
        .darvisPadding(.vertical, .regular)
    }

    private func step(_ delta: Int) {
        guard !dasks.turns.isEmpty else { return }
        let current = focusedIndex ?? 0
        let next = (current + delta + dasks.turns.count) % dasks.turns.count
        dasks.focus(dasks.turns[next])
        dasks.listOpen = false
    }
}

#if os(macOS)
@MainActor
public final class DasksDecisionWindowController {
    public static let willShow = Notification.Name("DarvisDasksDecisionWillShow")

    public let dasks: DasksTurnsModel
    public private(set) var window: NSWindow?
    private var host: NSHostingView<DasksDecisionScreen>?
    private var parentShown: NSKeyValueObservation?

    public init(dasks: DasksTurnsModel) {
        self.dasks = dasks
    }

    public var isOpen: Bool { window?.isVisible ?? false }

    public func show(cardID: String, over parent: NSWindow? = nil, onAskDarvis: ((DasksTurn) -> Void)? = nil) {
        dasks.focusedID = cardID
        dasks.listOpen = cardID.isEmpty || !dasks.turns.contains { $0.id == cardID }
        present(onAskDarvis: onAskDarvis)
        guard let parent, let window else { return }
        if window.parent !== parent {
            window.parent?.removeChildWindow(window)
            let frame = parent.frame
            let centered = CGRect(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2,
                                  width: window.frame.width, height: window.frame.height)
            if let visible = (parent.screen ?? Self.targetScreen())?.visibleFrame {
                window.setFrame(AgentChatWindowController.clampedFrame(centered, in: visible), display: false)
            } else {
                window.setFrameOrigin(centered.origin)
            }
            parent.addChildWindow(window, ordered: .above)
            parentShown?.invalidate()
            parentShown = parent.observe(\.isVisible, options: [.new]) { [weak window] parent, change in
                guard change.newValue == false else { return }
                MainActor.assumeIsolated {
                    guard let window, window.parent === parent else { return }
                    parent.removeChildWindow(window)
                }
            }
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    public func close() {
        window?.orderOut(nil)
    }

    private func present(onAskDarvis: ((DasksTurn) -> Void)?) {
        NotificationCenter.default.post(name: Self.willShow, object: self)
        let screen = DasksDecisionScreen(dasks: dasks, onAskDarvis: onAskDarvis)
        let window: NSWindow
        if let existing = self.window, let host {
            host.rootView = screen
            window = existing
            if let parent = window.parent, !parent.isVisible {
                parent.removeChildWindow(window)
            }
            if !window.isVisible, let target = Self.targetScreen() {
                let visible = target.visibleFrame
                if window.screen !== target || !visible.intersects(window.frame) {
                    window.setFrame(AgentChatWindowController.centeredFrame(size: window.frame.size, in: visible), display: false)
                }
            }
        } else {
            let host = NSHostingView(rootView: screen)
            window = NSWindow(contentRect: NSRect(origin: .zero, size: DasksDecisionScreen.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = DasksDecisionScreen.title
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentMinSize = DasksDecisionScreen.minSize
            window.contentView = host
            if let visible = Self.targetScreen()?.visibleFrame {
                window.setFrame(AgentChatWindowController.centeredFrame(size: DasksDecisionScreen.defaultSize, in: visible), display: false)
            } else {
                window.center()
            }
            self.host = host
            self.window = window
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private static func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
    }
}
#endif
