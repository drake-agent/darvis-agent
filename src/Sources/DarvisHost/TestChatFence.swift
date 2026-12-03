import Foundation
import DarvisCore

public final class TestChatFence: @unchecked Sendable {
    private let lock = NSLock()
    private var generations: [AgentProvider: UInt64] = [:]

    public init() {}

    public func ticket(_ provider: AgentProvider) -> TestChatTicket {
        TestChatTicket(fence: self, provider: provider, generation: lock.withLock { generations[provider, default: 0] })
    }

    public func close(_ provider: AgentProvider) {
        lock.withLock { generations[provider, default: 0] &+= 1 }
    }

    fileprivate func open(_ ticket: TestChatTicket) -> Bool {
        generations[ticket.provider, default: 0] == ticket.generation
    }

    fileprivate func withLock<T>(_ body: () throws -> T) rethrows -> T { try lock.withLock(body) }
}

public struct TestChatTicket: AgentSendGate {
    fileprivate let fence: TestChatFence
    public let provider: AgentProvider
    fileprivate let generation: UInt64

    public var isOpen: Bool { fence.withLock { fence.open(self) } }

    @discardableResult public func whileOpen(_ body: () -> Void) -> Bool {
        fence.withLock {
            guard fence.open(self) else { return false }
            body()
            return true
        }
    }

    public func admit(_ start: () -> Void) -> Bool { whileOpen(start) }

    public func publication(of result: Result<String, any Error>) -> TestChatPublication {
        guard isOpen else { return .dropped }
        switch result {
        case .success(let reply): return .reply(reply)
        case .failure(let error as APIKeyConversationError):
            return .error(error.reason.title + " " + error.reason.advice(for: provider))
        case .failure(let error): return .error(error.localizedDescription)
        }
    }
}

public enum TestChatPublication: Equatable, Sendable {
    case reply(String)
    case error(String)
    case dropped
}
