import Foundation
import UserNotifications
import DarvisCore

public enum DecisionPingPermission: Sendable, Equatable {
    case undecided, provisional, denied, allowed
}

@MainActor public protocol DecisionPingNotifier: AnyObject {
    func permission() async -> DecisionPingPermission
    func ask() async -> Bool
    func register(_ categories: [DecisionPingCategories.Category])
    func post(_ item: DecisionPingItem)
    func remove(_ ids: [String])
}

public enum DecisionPingTrigger: String, Sendable {
    case launch, morning, wake, awayOff
}

@MainActor @Observable
public final class DecisionPingCenter {
    public static let defaultAction = "darvis.decision.default"

    public private(set) var away: Bool
    public private(set) var allowed = false

    @ObservationIgnored public var releaseHooks: [(DecisionPingItem) -> Void] = []
    @ObservationIgnored public var expiredHooks: [(DecisionPingItem) -> Void] = []

    @ObservationIgnored private let model: DasksTurnsModel
    @ObservationIgnored private let notifier: DecisionPingNotifier
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let log: (String) -> Void
    @ObservationIgnored private let open: (String) -> Void
    @ObservationIgnored private var started = false

    public init(model: DasksTurnsModel, notifier: DecisionPingNotifier, defaults: UserDefaults = .standard,
                now: @escaping () -> Date = Date.init, log: @escaping (String) -> Void = { NSLog("%@", $0) },
                open: @escaping (String) -> Void) {
        self.model = model; self.notifier = notifier; self.defaults = defaults; self.now = now; self.log = log; self.open = open
        away = DecisionPingPlanner(board: model.board, defaults: defaults).away
    }

    private var planner: DecisionPingPlanner { DecisionPingPlanner(board: model.board, defaults: defaults) }
    private var enabled: Bool { !DarvisProfile.isGuest && allowed }

    public var held: [DecisionPingItem] { planner.held }

    public func start() async {
        guard !DarvisProfile.isGuest, !started else { return }
        started = true
        switch await notifier.permission() {
        case .allowed: allowed = true
        case .undecided, .provisional:
            _ = await notifier.ask()
            let after = await notifier.permission()
            allowed = after == .allowed || after == .provisional
        case .denied: allowed = false
        }
        guard allowed else { log("Darvis decision ping: notifications not allowed"); return }
        notifier.register(DecisionPingCategories.all)
        model.onRead = { [weak self] turns in self?.observe(turns) }
    }

    public func setAway(_ on: Bool) {
        planner.setAway(on)
        away = on
        if !on { Task { await release(.awayOff) } }
    }

    public func release(_ trigger: DecisionPingTrigger) async {
        guard enabled else { return }
        await model.refresh()
    }

    public func raise(_ item: DecisionPingItem) {
        guard enabled else { return }
        apply(planner.raise(item, now: now()), "raise")
    }

    public func handle(action: String, key: String, board: String?) async {
        let card = cardID(key)
        guard await Self.answer(action: action, key: key, board: board, model: model) else {
            let here = board.map { $0 == DasksRequests.origin(model.board) } ?? true
            open(here ? card : "")
            return
        }
    }

    public static func answer(action: String, key: String, board: String?, model: DasksTurnsModel) async -> Bool {
        let reads = { board != nil && board == DasksRequests.origin(model.board) }
        guard let choice = DecisionPingCategories.choice(fromAction: action), !DarvisProfile.isGuest, reads(),
              let fresh = await model.refresh(), let turn = fresh.first(where: { $0.answerKey == key }),
              let tap = tap(turn, choice), await model.client.hasPassphrase, reads() else { return false }
        guard (model.drafts[turn.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return await model.tap(tap, key: key)
    }

    static func tap(_ turn: DasksTurn, _ choice: String) -> DasksTap? {
        if let ask = turn.boardAsk {
            return ask.request.choices.contains(choice) ? .answerAsk(ask.request, choice: choice, comment: nil) : nil
        }
        if let decision = turn.decision, let pick = DasksChoice(rawValue: choice), decision.choices.contains(pick) {
            return .decide(decision, pick, comment: nil)
        }
        return nil
    }

    private func observe(_ turns: [DasksTurn], _ why: String = "read") {
        guard enabled else { return }
        apply(planner.observe(turns, now: now()), why)
    }

    private func apply(_ plan: DecisionPingPlan, _ why: String) {
        guard !plan.isEmpty else { return }
        if !plan.withdraw.isEmpty { notifier.remove(plan.withdraw) }
        for item in plan.deliver {
            notifier.post(item)
            releaseHooks.forEach { $0(item) }
        }
        for item in plan.expired { expiredHooks.forEach { $0(item) } }
        log("Darvis decision ping (\(why)): \(plan.deliver.count) out, \(plan.withdraw.count) withdrawn, \(plan.expired.count) expired")
    }

    private func cardID(_ key: String) -> String {
        let planner = planner
        if let item = (planner.shown + planner.held).first(where: { $0.key == key }) { return item.card }
        let parts = key.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count > 1 ? String(parts[1]) : key
    }
}

extension DecisionPingCategories {
    public static func notificationCategories(_ categories: [Category] = all,
                                              choiceOptions: UNNotificationActionOptions = []) -> Set<UNNotificationCategory> {
        Set(categories.map { category in
            let choices = category.choices.map { UNNotificationAction(identifier: action($0), title: label($0), options: choiceOptions) }
            let open = UNNotificationAction(identifier: openAction, title: "열기", options: [.foreground])
            return UNNotificationCategory(identifier: category.id, actions: choices + [open], intentIdentifiers: [], options: [])
        })
    }
}
