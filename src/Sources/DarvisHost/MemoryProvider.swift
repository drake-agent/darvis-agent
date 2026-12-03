import Foundation
import DarvisCore

public enum MemoryProviderKind: String, Sendable { case local, estate }

public protocol MemoryProvider: Sendable {
    var kind: MemoryProviderKind { get }
    var recallLabel: String { get }
    func save(_ fact: ConversationMemory.Fact) async
    func forget(_ fact: ConversationMemory.Fact) async
    func forget(matching query: String) async -> [String]
    func search(_ query: String) async -> [EstateRecallHit]
    func hotSet() async -> [ConversationMemory.EstateFact]?
    func start(memory: ConversationMemory)
}

public struct EstateMemoryProvider: MemoryProvider {
    public let services: EstateServices
    public init(services: EstateServices) { self.services = services }

    public var kind: MemoryProviderKind { .estate }
    public var recallLabel: String { "estate 정본" }
    public func save(_ fact: ConversationMemory.Fact) async { await services.proposer?.propose(MemoryProposal(kind: .remember, fact: fact)) }
    public func forget(_ fact: ConversationMemory.Fact) async { await services.proposer?.propose(MemoryProposal(kind: .forget, fact: fact)) }
    public func forget(matching query: String) async -> [String] { [] }
    public func search(_ query: String) async -> [EstateRecallHit] { await services.recall(query) }
    public func hotSet() async -> [ConversationMemory.EstateFact]? { await services.hotSet?.fetch() }
    public func start(memory: ConversationMemory) { services.start(memory: memory) }
}

public enum MemoryProviders {
    public static func make(estate: EstateServices, directory: URL) -> any MemoryProvider {
        estate.proposer != nil ? EstateMemoryProvider(services: estate) : SQLiteMemory(directory: directory)
    }
}
