import AppKit
import Carbon
import SwiftUI
import Observation
import DarvisCore
import DarvisUI

@MainActor @Observable
final class RunningSessionsController {
    static let shared = RunningSessionsController()
    static let keyCode = UInt32(kVK_ANSI_A)
    static let modifiers = UInt32(controlKey | optionKey)

    private(set) var claude: [LiveClaudeSessions.Session] = []
    private(set) var codex: [LiveCodexSessions.Session] = []
    @ObservationIgnored private var panel: RunningSessionsPanel?
    @ObservationIgnored private var hosting: ClickThroughHostingView<AnyView>?
    @ObservationIgnored private var model: DarvisViewModel?
    @ObservationIgnored private var openTask: ((UUID) -> Void)?
    @ObservationIgnored private var showConversation: (() -> Void)?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var resizeObserver: NSObjectProtocol?
    var isShowing: Bool { panel?.isVisible == true }

    func configure(model: DarvisViewModel, openTask: @escaping (UUID) -> Void, showConversation: @escaping () -> Void) {
        self.model = model
        self.openTask = openTask
        self.showConversation = showConversation
    }

    func installHotKey() -> Bool {
        guard hotKey == nil else { return true }
        guard HotKeyRegistry.installHandler() else { return false }
        HotKeyRegistry.route(.sessions) { RunningSessionsController.shared.toggle() }
        let registered = HotKeyRegistry.register(.sessions, keyCode: Self.keyCode, modifiers: Self.modifiers, &hotKey) == noErr
        if !registered { hotKey = nil; HotKeyRegistry.unroute(.sessions) }
        return registered
    }

    func toggle() { isShowing ? hide() : show() }

    func show() {
        guard let model else { return }
        let panel = self.panel ?? makePanel(model: model)
        claude = Self.readClaude()
        codex = Self.readCodex()
        place(panel)
        panel.orderFrontRegardless()
        panel.makeKey()
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.isShowing else { return }
                let (fresh, freshCodex) = await Task.detached { (Self.readClaude(), Self.readCodex()) }.value
                if fresh != self.claude { self.claude = fresh }
                if freshCodex != self.codex { self.codex = freshCodex }
            }
        }
    }

    func hide() {
        refreshTask?.cancel(); refreshTask = nil
        panel?.orderOut(nil)
    }

    nonisolated static func readClaude() -> [LiveClaudeSessions.Session] {
        LiveClaudeSessions.read(directory: LiveClaudeSessions.defaultDirectory()) { session in
            transcripts.file(for: session.sessionID).flatMap { LiveClaudeSessions.lastModel(of: $0) }
        }
    }

    nonisolated static func readCodex() -> [LiveCodexSessions.Session] {
        let home = LiveCodexSessions.codexHome()
        let names = LiveCodexSessions.threadNames(index: home.appendingPathComponent("session_index.jsonl"))
        return LiveCodexSessions.read(open: LiveCodexSessions.openRollouts(), threadNames: names) { codexHeads.head(of: $0) }
    }

    nonisolated static let codexHeads = CodexHeadCache()

    final class CodexHeadCache: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: LiveCodexSessions.Head] = [:]

        func head(of url: URL) -> LiveCodexSessions.Head? {
            if let head = lock.withLock({ known[url.path] }) { return head }
            guard let head = LiveCodexSessions.readHead(of: url) else { return nil }
            lock.withLock {
                if known.count > 200 { known.removeAll() }
                if head.firstPrompt != nil { known[url.path] = head }
            }
            return head
        }
    }

    nonisolated static let transcripts = TranscriptIndex()

    final class TranscriptIndex: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: URL] = [:]

        func file(for sessionID: String) -> URL? {
            if let url = lock.withLock({ known[sessionID] }), FileManager.default.fileExists(atPath: url.path) { return url }
            guard let url = LiveClaudeSessions.transcript(sessionID: sessionID) else { return nil }
            lock.withLock {
                if known.count > 500 { known.removeAll() }
                known[sessionID] = url
            }
            return url
        }
    }

    private func place(_ panel: NSPanel) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen, let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        let inset = DarvisSpace.regular.value
        panel.setFrame(CGRect(x: visible.maxX - size.width - inset, y: visible.maxY - size.height - inset,
                              width: size.width, height: size.height).integral, display: true)
    }

    private func makePanel(model: DarvisViewModel) -> RunningSessionsPanel {
        let window = RunningSessionsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "일하는 세션"
        window.isReleasedWhenClosed = false
        window.isOpaque = false; window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false; window.isFloatingPanel = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onEscape = { [weak self] in self?.hide() }
        let root = RunningSessionsRoot(controller: self, model: model,
                                       openTask: { [weak self] id in self?.openTask?(id) },
                                       showConversation: { [weak self] in self?.showConversation?() },
                                       close: { [weak self] in self?.hide() })
        let host = ClickThroughHostingView(rootView: AnyView(root))
        host.sizingOptions = [.intrinsicContentSize]
        window.contentView = host
        hosting = host
        panel = window
        resizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let size = host.fittingSize
                let frame = panel.frame
                guard abs(frame.height - size.height) > 0.5 else { return }
                panel.setFrame(CGRect(x: frame.maxX - size.width, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
            }
        }
        host.postsFrameChangedNotifications = true
        return window
    }
}

final class RunningSessionsPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

private struct RunningSessionsRoot: View {
    let controller: RunningSessionsController
    @Bindable var model: DarvisViewModel
    let openTask: (UUID) -> Void
    let showConversation: () -> Void
    let close: () -> Void

    var body: some View {
        let rows = RunningSessions.rows(tasks: model.tasks, claude: controller.claude, codex: controller.codex,
                                        inbox: AgentInboxModel.shared.snapshot.sessions)
        RunningSessionsView(model: model, rows: rows, openTask: { id in openTask(id) },
                            openOutside: { row in
                                guard case .outside(let agent, let sessionID, let cwd) = row.source else { return }
                                AgentInboxOpener.open(AgentInbox.Session(agent: agent == .claude ? .claude : .codex,
                                                                         sessionID: sessionID, cwd: cwd, state: .working, message: nil,
                                                                         lastSeen: Date(), stateSince: Date()))
                            },
                            outsideExcerpt: { row in
                                switch row.source {
                                case .outside(.claude, let sessionID, _):
                                    return RunningSessionsController.transcripts.file(for: sessionID).flatMap { LiveClaudeSessions.excerpt(of: $0) }
                                case .outside(.codex, let sessionID, _):
                                    return controller.codex.first { $0.sessionID == sessionID }.flatMap { LiveCodexSessions.excerpt(of: $0.rollout) }
                                case .darvis: return nil
                                }
                            },
                            showConversation: showConversation,
                            close: close)
    }
}
