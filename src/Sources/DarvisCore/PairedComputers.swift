import Foundation

public struct PairedComputer: Codable, Identifiable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let id: UUID
    package let endpoint: PairingEndpoint
    public var name: String { endpoint.name }
    public var address: String { "\(endpoint.host):\(endpoint.port)" }
    public var isAgentHub: Bool?
    public var description: String { "PairedComputer(redacted)" }
    public var debugDescription: String { description }

    public init(id: UUID = UUID(), endpoint: PairingEndpoint, isAgentHub: Bool? = nil) {
        self.id = id; self.endpoint = endpoint; self.isAgentHub = isAgentHub
    }
}

package struct PairedComputers: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    package var version = 1
    package var computers: [PairedComputer] = []
    package var selectedID: UUID?
    package var description: String { "PairedComputers(redacted)" }
    package var debugDescription: String { description }

    package init(computers: [PairedComputer] = [], selectedID: UUID? = nil) {
        self.computers = computers; self.selectedID = selectedID
    }

    package func validate() throws {
        guard version == 1, computers.count <= 32,
              Set(computers.map(\.id)).count == computers.count,
              Set(computers.map { $0.endpoint.identity }).count == computers.count,
              Set(computers.map(\.address)).count == computers.count,
              selectedID == nil || computers.contains(where: { $0.id == selectedID && $0.isAgentHub != true }),
              computers.filter({ $0.isAgentHub == true }).count <= 1 else {
            throw DarvisError.unpaired
        }
        for computer in computers { try computer.endpoint.validate() }
    }
}

@MainActor package protocol PhonePairingStorage {
    func read() throws -> Data?
    func write(_ data: Data) throws
    func readLegacy() throws -> PairingEndpoint?
    func removeLegacy() throws
}

@MainActor package struct PhonePairingKeychain: PhonePairingStorage {
    package init() {}
    package func read() throws -> Data? { try PairingKeychain.loadData(account: "phone-computers", limit: 131_072) }
    package func write(_ data: Data) throws { try PairingKeychain.saveData(data, account: "phone-computers") }
    package func readLegacy() throws -> PairingEndpoint? { try PairingKeychain.load(account: "phone") }
    package func removeLegacy() throws { try PairingKeychain.remove(account: "phone") }
}

@MainActor package struct PhonePairingRepository {
    private let storage: any PhonePairingStorage
    package init(storage: any PhonePairingStorage) { self.storage = storage }

    package func load() throws -> PairedComputers {
        if let data = try storage.read() {
            guard data.count <= 131_072 else { throw DarvisError.unpaired }
            let saved = try JSONDecoder().decode(PairedComputers.self, from: data)
            try saved.validate()
            return saved
        }
        guard let endpoint = try storage.readLegacy() else { return PairedComputers() }
        let computer = PairedComputer(id: endpoint.identity, endpoint: endpoint)
        return PairedComputers(computers: [computer], selectedID: computer.id)
    }

    package func save(_ value: PairedComputers) throws {
        try value.validate()
        let data = try JSONEncoder().encode(value)
        guard data.count <= 131_072 else { throw DarvisError.unpaired }
        try storage.write(data)
        guard (try? storage.readLegacy()) != nil, let saved = try? storage.read(),
              (try? JSONDecoder().decode(PairedComputers.self, from: saved)) == value else { return }
        try? storage.removeLegacy()
    }
}
