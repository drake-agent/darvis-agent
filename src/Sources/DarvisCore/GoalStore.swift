import Foundation

public enum GoalStoreError: Error, LocalizedError, Equatable {
    case saveFailed, blocked, damaged, full
    public var errorDescription: String? {
        switch self {
        case .saveFailed: "목표 저장 실패 · 바뀐 것 없음"
        case .blocked: "목표 기록 저장 실패 · 앱 다시 시작 필요"
        case .damaged: "목표 파일(goals.json) 손상 · 파일을 옮긴 뒤 앱 다시 시작"
        case .full: "목표는 \(GoalStore.maxOpen)개까지 · 안 쓰는 목표 그만두기 필요"
        }
    }
}

public actor GoalStore {
    public static let maxOpen = 20
    public static let maxGoals = 200
    static let maxBytes = 4_000_000

    public typealias Writer = @Sendable (Data, URL) throws -> Void

    public nonisolated let file: URL
    private let writer: Writer
    private var current: GoalState
    private var status: RoutineStoreHealth
    private var onChange: (@Sendable () -> Void)?

    public func setOnChange(_ handler: (@Sendable () -> Void)?) {
        onChange = handler
    }

    public init(directory: URL, writer: Writer? = nil) {
        file = directory.appendingPathComponent("goals.json")
        self.writer = writer ?? { data, url in try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            current = GoalState(); status = .blocked; return
        }
        let data: Data
        switch StoreFileRead.read(file) {
        case .missing: current = GoalState(); status = .ok; return
        case .unreadable: current = GoalState(); status = .damaged; return
        case .read(let bytes): data = bytes
        }
        guard data.count <= Self.maxBytes, let decoded = try? JSONDecoder.routines.decode(GoalState.self, from: data),
              Set(decoded.goals.map(\.id)).count == decoded.goals.count else {
            current = GoalState(); status = .damaged; return
        }
        current = decoded; status = .ok
    }

    public func state() -> GoalState { current }
    public func health() -> RoutineStoreHealth { status }

    @discardableResult
    public func apply<T: Sendable>(_ change: @Sendable (inout GoalState) throws -> T) throws -> T {
        switch status {
        case .damaged: throw GoalStoreError.damaged
        case .blocked: throw GoalStoreError.blocked
        case .ok: break
        }
        var next = current
        let result = try change(&next)
        let open = next.goals.filter { $0.status.isOpen }.count
        guard open <= Self.maxOpen || open <= current.goals.filter({ $0.status.isOpen }).count else { throw GoalStoreError.full }
        guard next.goals.count <= Self.maxGoals || next.goals.count <= current.goals.count else { throw GoalStoreError.full }
        do {
            try writer(try JSONEncoder.routines.encode(next), file)
        } catch {
            status = .blocked
            throw GoalStoreError.saveFailed
        }
        current = next
        onChange?()
        return result
    }
}
