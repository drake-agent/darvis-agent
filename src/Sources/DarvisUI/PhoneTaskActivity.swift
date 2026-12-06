import Foundation
import DarvisCore

public protocol TaskActivityTarget: Sendable {
    func taskActivitySupport() async throws -> Bool
    func taskActivityRegister(_ token: Data, activity: String, taskID: UUID, environment: String, shown: TaskActivity.State) async throws
}

extension RemoteClient: TaskActivityTarget {}

@MainActor public final class PhoneTaskActivity {
    public struct Current: Codable, Equatable, Sendable {
        public var activity: String
        public var taskID: UUID
        public var mac: UUID
        public var state: TaskActivity.State
        public init(activity: String, taskID: UUID, mac: UUID, state: TaskActivity.State) {
            self.activity = activity; self.taskID = taskID; self.mac = mac; self.state = state
        }
    }

    public var isEnabled: @MainActor () -> Bool = { false }
    public var start: @MainActor (TaskActivity.State) -> String? = { _ in nil }
    public var update: @MainActor (String, TaskActivity.State) -> Void = { _, _ in }
    public var end: @MainActor (String, TaskActivity.State) -> Void = { _, _ in }
    public var save: @MainActor (Current?) -> Void = { _ in }
    public var environment = "production"
    public private(set) var current: Current? { didSet { if current != oldValue { save(current) } } }
    private var token: Data?
    private var target: (any TaskActivityTarget)?

    public init() {}

    public func adopt(_ saved: Current, target: (any TaskActivityTarget)?) {
        guard current == nil else { return }
        current = saved; self.target = target
    }

    public func seen(_ records: [TaskRecord], mac: UUID, target: any TaskActivityTarget, waitingCount: Int? = nil) async {
        if let running = current {
            guard running.mac == mac else { return }
            if let record = records.first(where: { $0.id == running.taskID }), !record.status.isTerminal {
                let state = TaskActivity.state(record, keeping: running.state, waitingCount: waitingCount)
                if state != running.state {
                    update(running.activity, state)
                    current?.state = state
                }
                await registerAgain()
                return
            }
            let final = records.first(where: { $0.id == running.taskID }).map { TaskActivity.state($0, keeping: running.state) }
            end(running.activity, final ?? running.state)
            current = nil; token = nil; self.target = nil
        }
        guard isEnabled(), let record = TaskActivity.newest(records) else { return }
        let state = TaskActivity.state(record, waitingCount: waitingCount)
        guard let activity = start(state) else { return }
        current = Current(activity: activity, taskID: record.id, mac: mac, state: state)
        self.target = target
    }

    public func tokenChanged(_ data: Data, activity: String) async {
        guard current?.activity == activity else { return }
        token = data
        await registerAgain()
    }

    public func resync() async { await registerAgain() }

    private func registerAgain() async {
        guard let running = current, let token, let target else { return }
        guard (try? await target.taskActivitySupport()) == true else { return }
        guard let shown = current, shown.activity == running.activity else { return }
        try? await target.taskActivityRegister(token, activity: shown.activity, taskID: shown.taskID, environment: environment, shown: shown.state)
    }
}
