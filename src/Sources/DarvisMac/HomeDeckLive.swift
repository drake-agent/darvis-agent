import AppKit
import SwiftUI
import CoreGraphics
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor final class HomeDeckLive {
    private static var shared: HomeDeckLive?

    private let open: (String) -> Void
    private let openGoals: () -> Void
    private let panel = HomeDeckPanelController()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var sleptAt: Date?
    private var waking: Task<Void, Never>?

    static func start(open: @escaping (String) -> Void, openGoals: @escaping () -> Void) {
        guard !DarvisProfile.isGuest, LaunchMode.isPlain, shared == nil else { return }
        let live = HomeDeckLive(open: open, openGoals: openGoals)
        live.observe()
        shared = live
    }

    private init(open: @escaping (String) -> Void, openGoals: @escaping () -> Void) {
        self.open = open; self.openGoals = openGoals
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sleptAt = Date()
                self?.waking?.cancel()
                self?.panel.dismiss()
            }
        }))
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.woke() }
        }))
    }

    private func woke() {
        guard let sleptAt else { return }
        let now = Date()
        let slept = now.timeIntervalSince(sleptAt)
        self.sleptAt = nil
        waking?.cancel()
        waking = Task { @MainActor [weak self] in
            var waited: Duration = .zero
            while Self.screenLocked(), waited < .seconds(600), !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                waited += .seconds(2)
            }
            guard !Task.isCancelled, !Self.screenLocked() else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await self?.consider(slept: slept)
        }
    }

    static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true || (session["CGSSessionScreenIsLocked"] as? Int) == 1
    }

    private func consider(slept: TimeInterval) async {
        let defaults = UserDefaults.standard
        let now = Date()
        let lastShown = (defaults.object(forKey: HomeDeck.lastShownKey) as? Double).map(Date.init(timeIntervalSince1970:))
        guard HomeDeck.shouldShow(enabled: HomeDeck.enabled, cardCount: 1, slept: slept, lastShown: lastShown, now: now) else { return }
        let dasks = DasksTurnsModel.shared
        if AgentWork.enabled { _ = await Self.within(.seconds(6)) { _ = await dasks.refresh() } }
        let goals = await GoalCenter.shared.heartbeat?.snapshot().goals ?? []
        let turns = dasks.turns.map {
            HomeDeck.Turn(id: $0.card.id, title: $0.card.displayTitle, ask: $0.ask, since: $0.card.updated.flatMap(Self.parse))
        }
        let desk = PlateOfferDesk.shared
        let offer = desk.alreadyStarted ? nil : desk.current.map(HomeDeck.Offer.init)
        let input = HomeDeck.Input(turns: turns, offer: offer, goals: goals,
                                   later: HomeDeck.laterToday(Self.laterStore(defaults), now: now), now: now)
        let cards = HomeDeck.cards(input)
        guard HomeDeck.shouldShow(enabled: HomeDeck.enabled, cardCount: cards.count, slept: slept, lastShown: lastShown, now: Date()) else { return }
        guard !Task.isCancelled, !Self.screenLocked() else { return }
        show(cards, now: now)
    }

    private func show(_ cards: [HomeCard], now: Date) {
        let model = HomeDeckModel(cards: cards, dayLine: HomeDeck.dayLine(now))
        model.act = { [weak self] card in self?.act(card) }
        model.later = { card in Self.putOff(card, now: Date()) }
        model.close = { [weak self] in self?.panel.dismiss() }
        model.hover = { [weak self] inside in self?.panel.pointer(inside: inside) }
        guard panel.show(model) else { return }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: HomeDeck.lastShownKey)
        if cards.contains(where: { $0.kind == .offer }) { PlateOfferDesk.shared.shown() }
    }

    private func act(_ card: HomeCard) {
        panel.dismiss()
        switch card.primary {
        case .openDasksCard(let id): open(id)
        case .takeOffer(let id):
            let open = open
            Task { await PlateOfferDesk.shared.takeFromHome(id) { open("") } }
        case .openGoal: openGoals()
        }
    }

    private static func laterStore(_ defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: HomeDeck.laterKey) as? [String: String] ?? [:]
    }

    private static func putOff(_ card: HomeCard, now: Date) {
        let defaults = UserDefaults.standard
        let today = HomeDeck.dayKey(now)
        var stored = laterStore(defaults).filter { $0.value == today }
        stored[card.id] = today
        defaults.set(stored, forKey: HomeDeck.laterKey)
    }

    private static func parse(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    private static func within(_ limit: Duration, _ work: @escaping @MainActor () async -> Void) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in await work(); return true }
            group.addTask { try? await Task.sleep(for: limit); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}

@MainActor final class HomeDeckPanelController {
    private var window: HomeDeckPanel?
    private var fold: Task<Void, Never>?
    private var monitors: [Any] = []
    var isShowing: Bool { window?.isVisible == true }

    @discardableResult
    func show(_ model: HomeDeckModel) -> Bool {
        guard let screen = Self.notchScreen() else { return false }
        dismiss()
        let panel = HomeDeckPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Darvis 홈"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = NotchPanelController.hidesFromCapture ? .none : .readOnly
        panel.onCancel = { [weak self] in self?.dismiss() }
        let host = ClickThroughHostingView(rootView: HomeDeckView(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY) - CGFloat(DarvisSpace.regular.value)
        panel.setFrame(CGRect(x: (screen.frame.midX - size.width / 2).rounded(), y: (top - size.height).rounded(),
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        window = panel
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.window { self.dismiss() }
            }
            return event
        }) { monitors.append(local) }
        startFold()
        return true
    }

    func pointer(inside: Bool) {
        if inside { fold?.cancel(); fold = nil } else if isShowing { startFold() }
    }

    func dismiss() {
        fold?.cancel(); fold = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        window?.orderOut(nil)
        window = nil
    }

    private func startFold() {
        fold?.cancel()
        fold = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(HomeDeck.foldAfter))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    static func notchScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }
}

private final class HomeDeckPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
