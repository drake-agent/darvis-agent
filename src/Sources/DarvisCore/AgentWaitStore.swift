import Foundation

public struct AgentWaitState: Codable, Sendable, Equatable {
    public var waits: [AgentWait]
    public init(waits: [AgentWait] = []) { self.waits = waits }
}

public enum AgentWaitStoreHealth: Sendable, Equatable { case ok, damaged }

public enum AgentWaitStoreError: Error, LocalizedError, Equatable {
    case saveFailed, damaged
    public var errorDescription: String? {
        switch self {
        case .saveFailed: "기다림을 저장하지 못했어요. 바뀐 것은 없어요."
        case .damaged: "기다림 파일(waits.json)이 손상되어 열지 않았어요. 파일을 옮긴 뒤 앱을 다시 시작하세요."
        }
    }
}

public actor AgentWaitStore {
    static let maxBytes = 2_000_000

    public typealias Writer = @Sendable (Data, URL) throws -> Void

    public nonisolated let file: URL
    private let writer: Writer
    private var current: AgentWaitState
    private var status: AgentWaitStoreHealth

    public init(directory: URL, writer: Writer? = nil) {
        file = directory.appendingPathComponent("waits.json")
        self.writer = writer ?? { data, url in try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data: Data
        switch StoreFileRead.read(file) {
        case .missing: current = AgentWaitState(); status = .ok; return
        case .unreadable: current = AgentWaitState(); status = .damaged; return
        case .read(let bytes): data = bytes
        }
        guard data.count <= Self.maxBytes,
              let decoded = try? JSONDecoder.routines.decode(AgentWaitState.self, from: data),
              Set(decoded.waits.map(\.id)).count == decoded.waits.count else {
            current = AgentWaitState(); status = .damaged; return
        }
        current = decoded; status = .ok
    }

    public func state() -> AgentWaitState { current }
    public func health() -> AgentWaitStoreHealth { status }

    @discardableResult
    public func apply<T: Sendable>(_ change: @Sendable (inout AgentWaitState) throws -> T) throws -> T {
        guard status == .ok else { throw AgentWaitStoreError.damaged }
        var next = current
        let result = try change(&next)
        Self.trim(&next)
        do { try writer(try JSONEncoder.routines.encode(next), file) }
        catch { throw AgentWaitStoreError.saveFailed }
        current = next
        return result
    }

    static func trim(_ state: inout AgentWaitState) {
        let ended = state.waits.filter { $0.state != .open }
        guard ended.count > AgentWaits.kept else { return }
        let keep = Set(ended.sorted { ($0.endedAt ?? $0.createdAt) > ($1.endedAt ?? $1.createdAt) }.prefix(AgentWaits.kept).map(\.id))
        state.waits.removeAll { $0.state != .open && !keep.contains($0.id) }
    }
}
