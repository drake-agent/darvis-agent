import Foundation
import DarvisCore

@MainActor public final class AgentInboxSwitch {
    public static let enabledKey = "darvis.agentInbox.enabled"
    nonisolated public static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    public static let shared = AgentInboxSwitch()

    private var server: AgentInboxServer?
    private var store: AgentInboxStore?
    private var bound = false
    private var installer: AgentHookInstaller = .live()
    public var onSnapshot: (@MainActor (AgentInbox.Snapshot) -> Void)?
    public var onAsks: (@MainActor ([AgentInbox.Ask]) -> Void)?
    private var deskListener: UUID?
    private var courierListener: UUID?
    public private(set) var failure: String?
    public private(set) var status = AgentHookInstaller.Status(claude: false, codex: false)
    public static let changed = Notification.Name("darvis.agentInbox.changed")
    private var serverFailure: String?
    private var repair: AgentHookRepair?
    private var repairTimer: Task<Void, Never>?

    public func bind(installer: AgentHookInstaller = .live()) {
        self.installer = installer
        bound = true
        if courierListener == nil {
            courierListener = CourierDesk.shared.listen { ask in
                if AgentInboxSwitch.isEnabled { AgentPush.shared.courierAsked(ask) }
            }
        }
        if deskListener == nil {
            deskListener = AgentPermissionDesk.shared.listen { asks in
                if AgentInboxSwitch.isEnabled { AgentPush.shared.asksChanged(asks) }
                Task { @MainActor in AgentInboxSwitch.shared.onAsks?(AgentInboxSwitch.isEnabled ? asks : []) }
            }
            AgentPermissionDesk.shared.persist(to: AgentPermissionDesk.defaultDecisionFile())
        }
        apply()
    }

    public var isOpen: Bool { server != nil }
    public var currentStore: AgentInboxStore? { store }

    public func stopForQuit() -> AgentInboxStore? {
        server?.stop()
        server = nil
        return store
    }

    public func apply() {
        guard bound else { return }
        failure = nil
        serverFailure = nil
        if Self.isEnabled {
            if server == nil {
                let store = self.store ?? AgentInboxStore(file: AgentInboxStore.defaultFile())
                self.store = store
                AgentPush.shared.prime(store.loaded, asks: AgentPermissionDesk.shared.asks)
                let next = AgentInboxServer(store: store) { snapshot in
                    AgentPush.shared.snapshotChanged(snapshot)
                    Task { @MainActor in AgentInboxSwitch.shared.publish(snapshot) }
                }
                do {
                    try next.start()
                    server = next
                    let kept = AgentPermissionDesk.shared.asks
                    Task { @MainActor in AgentInboxSwitch.shared.onAsks?(kept) }
                    Task { @MainActor in self.publish(await store.snapshot) }
                } catch {
                    serverFailure = Self.describe(error)
                    failure = serverFailure
                }
            }
            do { try installer.install() } catch { failure = failure ?? Self.describe(error) }
            repair = AgentHookRepair(installer: installer, isOn: { AgentInboxSwitch.isEnabled })
            startRepairTimer()
        } else {
            repairTimer?.cancel()
            repairTimer = nil
            repair = nil
            do { try installer.uninstall() } catch { failure = Self.describe(error) }
            server?.stop()
            server = nil
            if let store { Task { await store.flush() } }
            publish(AgentInbox.Snapshot())
        }
        status = installer.status()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func startRepairTimer() {
        guard repairTimer == nil else { return }
        repairTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(AgentHookRepair.interval))
                guard !Task.isCancelled else { return }
                self?.repairCheck()
            }
        }
    }

    public func repairCheck() {
        guard bound, Self.isEnabled, let repair else { return }
        repair.check()
        let lines = [serverFailure, repair.failure].compactMap { $0 }
        failure = lines.isEmpty ? nil : lines.joined(separator: "\n")
        status = installer.status()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func publish(_ snapshot: AgentInbox.Snapshot) {
        let shown = Self.isEnabled ? snapshot : AgentInbox.Snapshot()
        AgentInboxBoard.shared.snapshot = shown
        onSnapshot?(shown)
    }

    @discardableResult
    public func decide(_ ask: AgentInbox.Ask, _ decision: AgentInbox.Decision, answer: String? = nil) -> Bool {
        AgentPermissionDesk.shared.decide(ask.id, digest: ask.digest, decision: decision, answer: answer)
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "에이전트 세션 받기 실패"
    }
}

public final class AgentInboxBoard: @unchecked Sendable {
    public static let shared = AgentInboxBoard()
    private let lock = NSLock()
    private var stored = AgentInbox.Snapshot()
    public var snapshot: AgentInbox.Snapshot {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    public func phoneView(desk: AgentPermissionDesk = .shared, now: Date = Date()) -> AgentInbox.PhoneView? {
        guard AgentInboxSwitch.isEnabled else { return nil }
        let compatible = AgentInbox.Snapshot(sessions: snapshot.sessions.filter { $0.agent != .agy })
        let summary = compatible.summary(now: now)
        return AgentInbox.PhoneView(total: summary.total, waiting: summary.waiting, asks: desk.asks.filter { $0.agent != .agy })
    }
}
