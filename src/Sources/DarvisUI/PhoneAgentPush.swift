import Foundation
import DarvisCore

public protocol AgentPushTarget: Sendable {
    func agentPushSupport() async throws -> Bool
    func agentPushRegister(_ token: Data, environment: String) async throws
    func agentPushUnregister(_ token: Data) async throws
}

extension RemoteClient: AgentPushTarget {}

public protocol DecisionPushTarget: Sendable {
    func decisionPushSupport() async throws -> Bool
    func decisionPushRegister(_ token: Data, environment: String) async throws
    func decisionPushUnregister(_ token: Data) async throws
    func decisionAway() async throws -> Bool?
    func setDecisionAway(_ on: Bool) async throws -> Bool
}

extension RemoteClient: DecisionPushTarget {}

@MainActor public final class PhoneAgentPush {
    public enum Permission: Sendable, Equatable { case notDetermined, allowed, denied }
    public struct Mac: Sendable {
        public let key: UUID
        public let target: any AgentPushTarget
        public init(key: UUID, target: any AgentPushTarget) { self.key = key; self.target = target }
    }

    public var readPermission: @MainActor () async -> Permission = { .denied }
    public var askPermission: @MainActor () async -> Permission = { .denied }
    public var isInFront: @MainActor () -> Bool = { false }
    public var registerRemote: @MainActor () -> Void = {}
    public var selected: @MainActor () -> UUID? = { nil }
    public var environment = "production"
    public private(set) var token: Data?
    private var running = false
    private var again: [Mac]?
    private var servedMac: UUID?
    private let defaults: UserDefaults
    static let decisionMacKey = "darvis.decisionPush.mac"
    static let decisionLeftKey = "darvis.decisionPush.left"
    private var decisionMac: UUID? {
        get { defaults.string(forKey: Self.decisionMacKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: Self.decisionMacKey) }
    }
    private var decisionLeft: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Self.decisionLeftKey) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString).sorted(), forKey: Self.decisionLeftKey) }
    }

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func sync(_ macs: [Mac]) async {
        guard !running else { again = macs; return }
        running = true
        defer { running = false }
        var pending: [Mac]? = macs
        while let list = pending {
            again = nil
            await syncOnce(list)
            pending = again
        }
    }

    private func syncOnce(_ macs: [Mac]) async {
        var permission: Permission?
        func allowed() async -> Bool {
            if permission == nil {
                var read = await readPermission()
                if read == .notDetermined, isInFront() { read = await askPermission() }
                permission = read
                if read == .allowed { registerRemote() }
            }
            return permission == .allowed
        }
        for mac in macs {
            guard (try? await mac.target.agentPushSupport()) == true else { continue }
            guard await allowed(), let token else { continue }
            try? await mac.target.agentPushRegister(token, environment: environment)
        }
        await syncDecision(macs, allowed: allowed)
    }

    private func syncDecision(_ macs: [Mac], allowed: () async -> Bool) async {
        let chosen = selected()
        if let held = decisionMac, held != chosen { decisionLeft.insert(held); decisionMac = nil }
        let paired = Set(macs.map(\.key))
        let left = decisionLeft.filter { paired.contains($0) && $0 != chosen }
        if left != decisionLeft { decisionLeft = left }
        if let token {
            for old in macs where decisionLeft.contains(old.key) {
                guard let target = old.target as? any DecisionPushTarget, (try? await target.decisionPushUnregister(token)) != nil else { continue }
                decisionLeft.remove(old.key)
            }
        }
        guard let mac = macs.first(where: { $0.key == chosen }), let target = mac.target as? any DecisionPushTarget,
              (try? await target.decisionPushSupport()) == true, await allowed(), let token else { return }
        decisionMac = mac.key
        try? await target.decisionPushRegister(token, environment: environment)
    }

    public func inboxPolled(_ mac: UUID, served: Bool, macs: [Mac]) async {
        let before = servedMac
        servedMac = served ? mac : nil
        guard served, before != mac, isInFront() else { return }
        await sync(macs)
    }

    public func keepSynced(every: Duration = .seconds(30), macs: @escaping @MainActor () -> [Mac]) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: every) } catch { return }
            guard isInFront() else { continue }
            await sync(macs())
        }
    }

    public func tokenChanged(_ data: Data, macs: [Mac]) async {
        guard data != token else { return }
        token = data
        await sync(macs)
    }

    public func forget(_ mac: Mac) {
        guard let token else { return }
        let target = mac.target
        Task {
            try? await target.agentPushUnregister(token)
            if let decisions = target as? any DecisionPushTarget { try? await decisions.decisionPushUnregister(token) }
        }
    }

    public nonisolated static func environment(profile: Data?) -> String {
        guard let profile, let text = String(data: profile, encoding: .isoLatin1),
              let key = text.range(of: "<key>aps-environment</key>") else { return "production" }
        let rest = text[key.upperBound...].prefix(200)
        guard let open = rest.range(of: "<string>"), let close = rest.range(of: "</string>"), open.upperBound <= close.lowerBound else {
            return "production"
        }
        return rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines) == "development"
            ? "development" : "production"
    }
}
