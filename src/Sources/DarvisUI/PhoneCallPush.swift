import Foundation
import UserNotifications

public enum PhoneCallPush {
    public enum Kind: Sendable { case done, decision }

    public static func shouldNotify(appActive: Bool, callOpen: Bool, authorized: Bool) -> Bool {
        !appActive && !callOpen && authorized
    }

    public static func shouldAskPermission(status: UNAuthorizationStatus, workRunning: Bool, appActive: Bool) -> Bool {
        status == .notDetermined && workRunning && appActive
    }

    public static func request(_ text: String, appActive: Bool, callOpen: Bool,
                               status: UNAuthorizationStatus) -> UNNotificationRequest? {
        guard shouldNotify(appActive: appActive, callOpen: callOpen,
                           authorized: status == .authorized || status == .provisional) else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "Darvis"
        content.body = text
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    }
}

public struct PhoneCallPermissionWait: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public let text: String
        public let appActive: Bool
        public let callOpen: Bool

        public init(text: String, appActive: Bool, callOpen: Bool) {
            self.text = text; self.appActive = appActive; self.callOpen = callOpen
        }
    }

    public private(set) var waiting: Int?
    public private(set) var kept: [Line] = []
    private var lastID = 0

    public init() {}

    public mutating func begin() -> Int {
        if let waiting { return waiting }
        lastID += 1
        waiting = lastID
        return lastID
    }

    public mutating func keep(_ line: Line, waitAtReceipt: Int?, status: UNAuthorizationStatus) -> Bool {
        guard [.notDetermined, .authorized, .provisional].contains(status), let waiting, waitAtReceipt == waiting,
              PhoneCallPush.shouldNotify(appActive: line.appActive, callOpen: line.callOpen, authorized: true)
        else { return false }
        kept.append(line)
        return true
    }

    public mutating func answered(status: UNAuthorizationStatus) -> [Line] {
        let lines = kept
        kept = []
        waiting = nil
        return status == .authorized || status == .provisional ? lines : []
    }
}

public enum PhoneCallRefresh {
    public static let identifier = "app.darvis.phone.callRefresh"
    public static let interval: TimeInterval = 15 * 60
    public static let budget: Duration = .seconds(25)

    @MainActor
    public static func active(_ model: DarvisViewModel) -> Bool {
        model.client != nil && model.callJobs.jobs.contains { $0.state.isActive }
    }

    public static func request(at now: Date, active: Bool) -> Date? {
        active ? now.addingTimeInterval(interval) : nil
    }
}

@MainActor
public final class PhoneCallRefreshRun {
    public private(set) var completed: Bool?
    private let budget: Duration
    private let complete: @MainActor (Bool) -> Void
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    public init(budget: Duration = PhoneCallRefresh.budget, complete: @escaping @MainActor (Bool) -> Void) {
        self.budget = budget
        self.complete = complete
    }

    public func start(refresh: @escaping @MainActor () async -> Bool, notify: @escaping @MainActor () async -> Void) {
        guard work == nil, completed == nil else { return }
        work = Task { @MainActor [weak self] in
            let read = await refresh()
            guard self?.completed == nil else { return }
            await notify()
            self?.finish(read)
        }
        let budget = budget
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: budget) } catch { return }
            self?.finish(false)
        }
    }

    public func expire() { finish(false) }

    private func finish(_ success: Bool) {
        guard completed == nil else { return }
        completed = success
        work?.cancel(); timer?.cancel()
        complete(success)
    }
}
