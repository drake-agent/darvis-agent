import AppKit
import Foundation
import UserNotifications
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor enum DecisionPingLive {
    private static var notifier: SystemDecisionPingNotifier?
    private static var morning: Task<Void, Never>?
    private static var wake: NSObjectProtocol?

    static func start(open: @escaping (String) -> Void) -> DecisionPingCenter? {
        guard !DarvisProfile.isGuest, notifier == nil else { return nil }
        let system = SystemDecisionPingNotifier()
        let center = DecisionPingCenter(model: .shared, notifier: system, open: open)
        system.onResponse = { action, key, board in Task { @MainActor in await center.handle(action: action, key: key, board: board) } }
        notifier = system
        center.releaseHooks.append(AgentPush.shared.sendDecision)
        HostDecisionPush.bind(HostDecisionPush.Binding(away: { center.away }, setAway: { center.setAway($0) }))
        Task { @MainActor in
            await center.start()
            await center.release(.launch)
        }
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await center.release(.wake) }
        }
        morning = Task { @MainActor in
            while !Task.isCancelled {
                let wait = DecisionPingClock.nextMorning(after: Date()).timeIntervalSinceNow // pattern-ok:
                try? await Task.sleep(for: .seconds(max(1, wait)))
                await center.release(.morning)
            }
        }
        return center
    }
}

@MainActor final class SystemDecisionPingNotifier: NSObject, DecisionPingNotifier, UNUserNotificationCenterDelegate {
    var onResponse: ((String, String, String?) -> Void)?
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    func permission() async -> DecisionPingPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .undecided
        case .provisional: .provisional
        case .denied: .denied
        default: .allowed
        }
    }

    func ask() async -> Bool { (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }

    func register(_ categories: [DecisionPingCategories.Category]) {
        center.setNotificationCategories(DecisionPingCategories.notificationCategories(categories))
    }

    func post(_ item: DecisionPingItem) {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.body = item.body
        content.categoryIdentifier = item.category
        content.threadIdentifier = "darvis.decision"
        content.sound = .default
        var info = ["key": item.key]
        if let board = item.board { info["board"] = board }
        content.userInfo = info
        center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: nil)) { error in
            if let error { NSLog("Darvis decision ping: post failed: %@", error.localizedDescription) }
        }
    }

    func remove(_ ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier == UNNotificationDefaultActionIdentifier ? DecisionPingCenter.defaultAction : response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let key = info["key"] as? String, board = info["board"] as? String
        completionHandler()
        guard let key else { return }
        Task { @MainActor in self.onResponse?(action, key, board) }
    }
}
