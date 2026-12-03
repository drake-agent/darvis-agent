import Foundation

extension LocalAsk {
    public static let protocolVersion = 2

    public enum Verb: String, Codable, Sendable, CaseIterable {
        case ask
        case task
        case status
        case tasks
        case inbox
        case usage
    }

    public enum ErrorCode: String, Codable, Sendable, CaseIterable {
        case darvisNotRunning = "darvis_not_running"
        case incompatibleVersion = "incompatible_version"
        case badInput = "bad_input"
        case busy
        case timeout
        case refused

        public var fix: String {
            switch self {
            case .darvisNotRunning: "Darvis 앱을 켜고 설정 → 연결 → 스크립트 맡기기를 켜요"
            case .incompatibleVersion: "darvis-ask와 Darvis 앱을 같은 빌드로 맞춰요 (앱 업데이트 또는 다시 설치)"
            case .badInput: "darvis-ask --help로 명령과 옵션을 확인해요"
            case .busy: "잠시 뒤 다시 시도해요"
            case .timeout: "Darvis가 응답하는지 확인하고 다시 시도해요"
            case .refused: "Darvis 화면에서 직접 해요"
            }
        }

        public var outcome: Outcome {
            switch self {
            case .darvisNotRunning: .unreachable
            case .incompatibleVersion: .incompatible
            case .badInput: .usage
            case .busy: .busy
            case .timeout: .timedOut
            case .refused: .failed
            }
        }
    }

    public struct Failure: Codable, Sendable, Equatable, Error {
        public var code: ErrorCode
        public var message: String
        public var nextSteps: [String]
        public var taskId: UUID?
        public init(_ code: ErrorCode, _ message: String, taskId: UUID? = nil) {
            self.code = code
            self.message = message
            self.taskId = taskId
            nextSteps = taskId.map { ["darvis-ask --json task \($0.uuidString)로 나중에 확인해요"] } ?? [code.fix]
        }
    }

    public struct Request: Codable, Sendable, Equatable {
        public var v: Int
        public var verb: String
        public var text: String?
        public var id: UUID?
        public var limit: Int?
        public init(verb: Verb, text: String? = nil, id: UUID? = nil, limit: Int? = nil, v: Int = LocalAsk.protocolVersion) {
            self.v = v; self.verb = verb.rawValue; self.text = text; self.id = id; self.limit = limit
        }
    }

    public struct TaskState: Codable, Sendable, Equatable {
        public var id: UUID
        public var status: TaskStatus
        public var result: String?
        public var error: String?
        public var needsPerson: Bool
        public init(id: UUID, status: TaskStatus, result: String? = nil, error: String? = nil) {
            self.id = id; self.status = status; self.result = result; self.error = error
            needsPerson = status == .awaitingInput || status == .awaitingApproval
        }
    }

    public struct AppStatus: Codable, Sendable, Equatable {
        public var app: String
        public var protocolVersion: Int
        public var inbox: Bool
        public var usage: Bool
        public init(app: String, inbox: Bool, usage: Bool) {
            self.app = app; protocolVersion = LocalAsk.protocolVersion; self.inbox = inbox; self.usage = usage
        }
    }

    public struct TaskSummary: Codable, Sendable, Equatable {
        public var id: UUID
        public var kind: TaskKind
        public var status: TaskStatus
        public var title: String
        public var target: String
        public var createdAt: Date
        public var updatedAt: Date
        public var needsPerson: Bool
        public static let titleScalars = 120
        public init(_ record: TaskRecord) {
            id = record.id; kind = record.kind; status = record.status
            title = String(String.UnicodeScalarView(record.title.unicodeScalars.prefix(Self.titleScalars))); target = record.target
            createdAt = record.createdAt; updatedAt = record.updatedAt
            needsPerson = record.status == .awaitingInput || record.status == .awaitingApproval
        }
    }

    public struct TaskList: Codable, Sendable, Equatable {
        public var tasks: [TaskSummary]
        public init(tasks: [TaskSummary]) { self.tasks = tasks }
    }

    public struct InboxSession: Codable, Sendable, Equatable {
        public var agent: AgentInbox.Agent
        public var sessionId: String
        public var cwd: String
        public var state: AgentInbox.State
        public var message: String?
        public var since: Date
        public var lastSeen: Date
        public init(_ session: AgentInbox.Session, state: AgentInbox.State) {
            agent = session.agent; sessionId = session.sessionID; cwd = session.cwd; self.state = state
            message = session.message; since = session.stateSince; lastSeen = session.lastSeen
        }
    }

    public struct InboxResult: Codable, Sendable, Equatable {
        public var enabled: Bool
        public var total: Int
        public var waiting: [InboxSession]
        public static let maxWaiting = 50
        public init(enabled: Bool, total: Int, waiting: [InboxSession]) {
            self.enabled = enabled; self.total = total; self.waiting = waiting
        }
        public init(snapshot: AgentInbox.Snapshot?, now: Date) {
            guard let snapshot else { self.init(enabled: false, total: 0, waiting: []); return }
            let summary = snapshot.summary(now: now)
            let waiting = summary.waiting.prefix(Self.maxWaiting).map { session in
                InboxSession(session, state: session.effectiveState(now: now) ?? session.state)
            }
            self.init(enabled: true, total: summary.total, waiting: Array(waiting))
        }
    }

    public struct UsageResult: Codable, Sendable, Equatable {
        public struct Window: Codable, Sendable, Equatable {
            public var id: String
            public var title: String
            public var minutes: Int?
            public var usedPercent: Double
            public var resetsAt: Date?
        }
        public struct Reading: Codable, Sendable, Equatable {
            public var agent: UsageAgent
            public var readAt: Date
            public var stale: Bool
            public var windows: [Window]
        }
        public var available: Bool
        public var readings: [Reading]
        public init(available: Bool, readings: [Reading]) { self.available = available; self.readings = readings }
        public init(snapshot: PlanUsageSnapshot?, now: Date) {
            guard let snapshot else { self.init(available: false, readings: []); return }
            self.init(available: true, readings: snapshot.readings.map { reading in
                Reading(agent: reading.agent, readAt: reading.readAt, stale: reading.isStale(at: now),
                        windows: reading.windows.filter { !$0.hasReset(at: now) && $0.usedPercent.isFinite }.map {
                            Window(id: $0.id, title: $0.title, minutes: $0.minutes, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
                        })
            })
        }
    }

    public struct Payload: Codable, Sendable, Equatable {
        public var task: TaskState?
        public var status: AppStatus?
        public var tasks: TaskList?
        public var inbox: InboxResult?
        public var usage: UsageResult?
        public init(task: TaskState? = nil, status: AppStatus? = nil, tasks: TaskList? = nil, inbox: InboxResult? = nil, usage: UsageResult? = nil) {
            self.task = task; self.status = status; self.tasks = tasks; self.inbox = inbox; self.usage = usage
        }
    }

    public struct Response: Codable, Sendable, Equatable {
        public var v: Int
        public var app: String
        public var result: Payload?
        public var error: Failure?
        public init(app: String, result: Payload? = nil, error: Failure? = nil, v: Int = LocalAsk.protocolVersion) {
            self.v = v; self.app = app; self.result = result; self.error = error
        }
    }

    public static var wireEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static var wireDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
