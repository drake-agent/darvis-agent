import Foundation

public struct RestorePoint: Codable, Sendable, Equatable {
    public var id: String
    public var commit: String
    public var head: String
    public var branch: String
    public var directory: String
    public var undo: RestoreUndo?
    public var ref: String { RestorePoint.ref(id) }
    public init(id: String, commit: String, head: String, branch: String, directory: String, undo: RestoreUndo? = nil) {
        self.id = id; self.commit = commit; self.head = head; self.branch = branch; self.directory = directory; self.undo = undo
    }

    public static func ref(_ id: String) -> String { "refs/darvis/restore/\(id)" }

    public static func offersUndo(_ record: TaskRecord) -> Bool {
        record.kind.isCodingAgent && record.restorePoint != nil && record.restorePoint?.undo == nil
            && record.status.isTerminal && record.status != .unknown
    }

    public enum Copy {
        public static let action = "되돌리기"
        public static let confirm = "이 실행 전으로 폴더를 되돌릴까요?"
        public static let confirmDetail = "실행 결과는 복원 지점에 보관"
        public static let cancel = "취소"
        public static let working = "되돌리는 중…"
        public static let done = "되돌림 · 실행 결과는 복원 지점에 보관"
        public static let stopped = "되돌리기 멈춤 · 실행 결과는 복원 지점에 보관"
        public static let macOnly = "되돌리기는 Mac Darvis에서만"
        public static let none = "복원 지점 없음"
        public static let notEnded = "일하는 중 · 끝난 뒤 되돌리기"
        public static let already = "이미 되돌림"
        public static let busy = "이 폴더에서 일하는 중 · 끝난 뒤 되돌리기"
        public static let folderGone = "작업 폴더 없음"
        public static let otherRepository = "다른 저장소로 바뀜 · 되돌리기 꺼짐"
        public static let missing = "복원 지점 기록 없음 · 되돌리기 꺼짐"
        public static let branch = "브랜치 바뀜 · 되돌리기 꺼짐"
        public static let gitBusy = "git 작업 진행 중 · 끝난 뒤 다시"
        public static let changing = "폴더가 바뀌는 중 · 다시 되돌리기"
        public static let ignoredInWay = "무시된 파일이 자리 차지 · 되돌리기 꺼짐"
        public static let unreadable = "이름 읽기 실패 · 되돌리기 꺼짐"
        public static let failed = "되돌리기 실패 · 실행 결과는 복원 지점에 보관"
        public static let takeFailed = "복원 지점 만들기 실패 · 실행 안 함"
    }
}

public struct RestoreUndo: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case started, done }
    public var state: State
    public var id: String
    public var commit: String
    public var at: Date
    public var ref: String { RestorePoint.ref(id) }
    public init(state: State, id: String, commit: String, at: Date = Date()) {
        self.state = state; self.id = id; self.commit = commit; self.at = at
    }
}

extension TaskStore {
    @discardableResult
    public func setRestorePoint(_ id: UUID, generation: Int, point: RestorePoint) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard current.generation == generation, current.kind.isCodingAgent, !current.status.isTerminal, current.restorePoint == nil else { return false }
        guard point.directory.utf8.count <= 4096, [point.id, point.commit, point.head].allSatisfy({ $0.utf8.count <= 128 }),
              point.branch.utf8.count <= 1024, point.undo == nil else { throw DarvisError.invalidRequest }
        var next = records
        next[index].restorePoint = point
        try persist(next)
        records = next
        return true
    }

    @discardableResult
    public func markRestoreUndo(_ id: UUID, expected: RestoreUndo.State?, undo: RestoreUndo) throws -> TaskRecord? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard let point = records[index].restorePoint, point.undo?.state == expected else { return nil }
        if let previous = point.undo, previous.id != undo.id { return nil }
        guard undo.id.utf8.count <= 128, undo.commit.utf8.count <= 128 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].restorePoint?.undo = undo
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return next[index]
    }
}
