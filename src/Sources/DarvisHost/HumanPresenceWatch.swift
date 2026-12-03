import Foundation

public enum HumanSignal: Sendable, Equatable {
    case pointerMove(travel: Double, pid: Int64?)
    case button(pid: Int64?)
    case scroll(pid: Int64?)
    case key(pid: Int64?)
    case blocked(HumanBlock, Bool)
    case watching(Bool)
}

public protocol HumanPresenceSource: AnyObject {
    func start(_ deliver: @escaping @Sendable (HumanSignal) -> Void)
}

public final class HumanPresenceWatch: @unchecked Sendable {
    public static let minimumTravel = 6.0
    public static let moveGrace: Duration = .milliseconds(250)

    private let lease: ScreenInputLease
    private let ownPID: Int64
    private var source: (any HumanPresenceSource)?

    public init(lease: ScreenInputLease, ownPID: Int64 = Int64(ProcessInfo.processInfo.processIdentifier)) {
        self.lease = lease
        self.ownPID = ownPID
    }

    public func start(_ source: any HumanPresenceSource) {
        self.source = source
        source.start { signal in self.deliver(signal) }
    }

    public func deliver(_ signal: HumanSignal) {
        switch signal {
        case .pointerMove(let travel, let pid):
            guard pid != ownPID, travel >= Self.minimumTravel else { return }
            lease.humanInput(pointerMove: true, moveGrace: Self.moveGrace)
        case .button(let pid), .scroll(let pid), .key(let pid):
            guard pid != ownPID else { return }
            lease.humanInput(pointerMove: false, moveGrace: Self.moveGrace)
        case .blocked(let block, let on):
            lease.setBlocked(block, on)
        case .watching(let working):
            lease.setWatching(working)
        }
    }
}
