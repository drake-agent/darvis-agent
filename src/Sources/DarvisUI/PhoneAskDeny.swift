import Foundation
import UserNotifications
import DarvisCore

public protocol AgentAskDenyTarget: Sendable {
    func decideAgentPermission(id: String, digest: String, allow: Bool) async throws
}

extension RemoteClient: AgentAskDenyTarget {}

public enum PhoneAskDeny {
    public enum Outcome: Equatable, Sendable {
        case denied
        case unconfirmed
        case nothingSent
    }

    public static let noticeWords = "거절 확인 필요"
    public static let timeout: Duration = .seconds(20)

    @MainActor
    public static func run(userInfo: [AnyHashable: Any], deny: (AgentInbox.PushAsk) async -> Outcome,
                           post: (AgentInbox.PushAsk) async -> Void) async -> Outcome {
        guard let push = AgentInbox.PushAsk(userInfo: userInfo) else { return .nothingSent }
        let outcome = await deny(push)
        if outcome == .unconfirmed { await post(push) }
        return outcome
    }

    @MainActor
    public static func deny(_ push: AgentInbox.PushAsk, timeout: Duration = PhoneAskDeny.timeout) async -> Outcome {
        await deny(push, storage: PhonePairingKeychain(), makeClient: { RemoteClient(endpoint: $0) }, timeout: timeout)
    }

    @MainActor
    package static func deny(_ push: AgentInbox.PushAsk, storage: any PhonePairingStorage,
                             makeClient: (PairingEndpoint) -> any DarvisClient, timeout: Duration) async -> Outcome {
        guard let saved = try? PhonePairingRepository(storage: storage).load() else { return .unconfirmed }
        guard let computer = saved.computers.first(where: { $0.isAgentHub != true && $0.endpoint.pushID == push.mac }),
              let target = makeClient(computer.endpoint) as? any AgentAskDenyTarget else { return .nothingSent }
        let confirmed = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await target.decideAgentPermission(id: push.id, digest: push.digest, allow: false)) != nil }
            group.addTask { try? await Task.sleep(for: timeout); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        return confirmed ? .denied : .unconfirmed
    }

    public static func notice(_ push: AgentInbox.PushAsk) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.body = noticeWords
        content.sound = .default
        content.userInfo = [AgentInbox.PushAsk.key: push.fields]
        return UNNotificationRequest(identifier: "darvis.agent-ask-unconfirmed.\(push.id)", content: content, trigger: nil)
    }

    public static func category() -> UNNotificationCategory {
        let deny = UNNotificationAction(identifier: AgentInbox.PushAsk.denyAction, title: "거절",
                                        options: [.destructive, .authenticationRequired])
        let open = UNNotificationAction(identifier: AgentInbox.PushAsk.openAction, title: "열어서 보기", options: [.foreground])
        return UNNotificationCategory(identifier: AgentInbox.PushAsk.category, actions: [deny, open], intentIdentifiers: [])
    }
}

extension PhonePairing {
    public func openPushed(mac: String) {
        restore()
        guard canChangeComputer, let computer = macs.first(where: { $0.endpoint.pushID == mac }), computer.id != selectedID else { return }
        _ = select(computer.id)
    }
}
