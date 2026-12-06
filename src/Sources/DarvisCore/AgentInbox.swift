import Foundation

public enum AgentInbox {
    public enum Agent: String, Codable, Sendable, CaseIterable {
        case claude, codex, agy
        public var name: String {
            switch self {
            case .claude: return "Claude Code"
            case .codex: return "Codex"
            case .agy: return "Antigravity"
            }
        }
    }

    public enum CompletionOutcome: String, Codable, Sendable, CaseIterable {
        case succeeded, failed, blocked
        public var label: String {
            switch self {
            case .succeeded: return "완료"
            case .failed: return "실패"
            case .blocked: return "막힘"
            }
        }
    }

    public struct CompletionReport: Codable, Sendable, Equatable {
        public static let maxSummaryCharacters = 500
        public static let maxFiles = 32
        public static let maxFilePathCharacters = 300

        public var outcome: CompletionOutcome
        public var summary: String
        public var files: [String]
        public var taskID: String?
        public var runID: String?

        public init(outcome: CompletionOutcome, summary: String, files: [String] = [],
                    taskID: String? = nil, runID: String? = nil) {
            self.outcome = outcome; self.summary = summary; self.files = files
            self.taskID = taskID; self.runID = runID
        }

        public func validated() -> CompletionReport? {
            let cleanSummary = AgentInbox.clean(summary, limit: Self.maxSummaryCharacters).map(SecretText.scrub)
            guard let cleanSummary, !cleanSummary.isEmpty else { return nil }
            guard files.count <= Self.maxFiles else { return nil }
            var cleanFiles: [String] = []
            var seen: Set<String> = []
            for raw in files {
                guard !raw.contains("\0"), let cleaned = AgentInbox.clean(raw, limit: Self.maxFilePathCharacters) else { return nil }
                let scrubbed = SecretText.scrub(cleaned)
                if seen.insert(scrubbed).inserted { cleanFiles.append(scrubbed) }
            }
            let idAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
            func validID(_ raw: String?) -> String?? {
                guard let raw else { return .some(nil) }
                guard !raw.isEmpty, raw.utf8.count <= AgentInbox.maxSessionIDBytes,
                      raw.unicodeScalars.allSatisfy(idAllowed.contains) else { return nil }
                return .some(raw)
            }
            guard let validTask = validID(taskID), let validRun = validID(runID) else { return nil }
            return CompletionReport(outcome: outcome, summary: cleanSummary, files: cleanFiles,
                                    taskID: validTask, runID: validRun)
        }

        public var previewLine: String {
            let suffix = files.isEmpty ? "" : " (\(files.count)개 파일)"
            return "[\(outcome.label)] \(summary)\(suffix)"
        }
    }

    public enum State: String, Codable, Sendable {
        case working, waiting, blocked, done, ended
        public var needsYou: Bool { self == .waiting || self == .blocked }
    }

    public static let staleAfter: TimeInterval = 30 * 60
    public static let forgetAfter: TimeInterval = 24 * 60 * 60
    public static let maxSessions = 100
    public static let maxBodyBytes = 16 * 1024
    public static let maxMessageCharacters = 300
    public static let maxSessionIDBytes = 128
    public static let maxCwdBytes = 4096

    public struct Event: Codable, Sendable, Equatable {
        public var agent: Agent
        public var sessionID: String
        public var cwd: String
        public var state: State
        public var message: String?
        public var hook: String?
        public var report: CompletionReport?

        public init(agent: Agent, sessionID: String, cwd: String, state: State, message: String? = nil,
                    hook: String? = nil, report: CompletionReport? = nil) {
            self.agent = agent; self.sessionID = sessionID; self.cwd = cwd; self.state = state
            self.message = message; self.hook = hook; self.report = report
        }

        public func validated() -> Event? {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
            guard !sessionID.isEmpty, sessionID.utf8.count <= AgentInbox.maxSessionIDBytes,
                  sessionID.unicodeScalars.allSatisfy(allowed.contains),
                  cwd.hasPrefix("/"), cwd.utf8.count <= AgentInbox.maxCwdBytes, !cwd.contains("\0") else { return nil }
            var copy = self
            if let report {
                guard let validReport = report.validated() else { return nil }
                copy.report = validReport
                if copy.message == nil { copy.message = validReport.previewLine }
            }
            copy.message = AgentInbox.clean(copy.message)
            if let hook {
                let hookAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
                copy.hook = hook.count <= 64 && hook.unicodeScalars.allSatisfy(hookAllowed.contains) ? hook : nil
            }
            return copy
        }
    }

    static func clean(_ text: String?, limit: Int = maxMessageCharacters) -> String? {
        guard let text else { return nil }
        let scalars = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
        let folded = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !folded.isEmpty else { return nil }
        return String(folded.prefix(limit))
    }

    public static func claudeEvent(_ payload: Data) -> Event? {
        guard payload.count <= 1_048_576, let row = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let session = row["session_id"] as? String, let cwd = row["cwd"] as? String,
              let hook = row["hook_event_name"] as? String else { return nil }
        let state: State
        var message = row["message"] as? String
        switch hook {
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStop", "SessionStart", "PermissionDenied": state = .working
        case "Notification":
            let type = row["notification_type"] as? String ?? ""
            let text = (message ?? "").lowercased()
            state = type == "permission_prompt" || (type.isEmpty && text.contains("permission")) ? .blocked : .waiting
        case "PermissionRequest":
            state = .blocked
            if message == nil, let tool = row["tool_name"] as? String { message = tool }
        case "Stop", "StopFailure": state = .done
        case "SessionEnd": state = .ended
        default: return nil
        }
        return Event(agent: .claude, sessionID: session, cwd: cwd, state: state, message: message, hook: hook).validated()
    }

    public static func codexEvent(_ payload: Data) -> Event? {
        guard payload.count <= 1_048_576, let row = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let type = row["type"] as? String,
              let thread = (row["thread-id"] as? String) ?? (row["thread_id"] as? String) ?? (row["session-id"] as? String),
              let cwd = row["cwd"] as? String else { return nil }
        switch type {
        case "agent-turn-complete":
            return Event(agent: .codex, sessionID: thread, cwd: cwd, state: .done,
                         message: row["last-assistant-message"] as? String, hook: type).validated()
        case "approval-requested":
            return Event(agent: .codex, sessionID: thread, cwd: cwd, state: .blocked, message: row["message"] as? String, hook: type).validated()
        default: return nil
        }
    }

    public struct Session: Codable, Sendable, Equatable, Identifiable {
        public var agent: Agent
        public var sessionID: String
        public var cwd: String
        public var state: State
        public var message: String?
        public var lastSeen: Date
        public var stateSince: Date
        public var report: CompletionReport?

        public var id: String { "\(agent.rawValue):\(sessionID)" }
        public var folderName: String { (cwd as NSString).lastPathComponent }

        public init(agent: Agent, sessionID: String, cwd: String, state: State, message: String?, lastSeen: Date,
                    stateSince: Date, report: CompletionReport? = nil) {
            self.agent = agent; self.sessionID = sessionID; self.cwd = cwd; self.state = state; self.message = message
            self.lastSeen = lastSeen; self.stateSince = stateSince; self.report = report
        }

        public func effectiveState(now: Date) -> State? {
            if state == .done { return .done }
            return now.timeIntervalSince(lastSeen) > AgentInbox.staleAfter ? nil : state
        }
    }

    public struct Snapshot: Codable, Sendable, Equatable {
        public var version = 1
        public var sessions: [Session] = []
        public init(sessions: [Session] = []) { self.sessions = sessions }

        public func applying(_ event: Event, now: Date) -> Snapshot {
            var next = self
            let key = "\(event.agent.rawValue):\(event.sessionID)"
            if event.state == .ended {
                next.sessions.removeAll { $0.id == key }
            } else if let index = next.sessions.firstIndex(where: { $0.id == key }) {
                var session = next.sessions[index]
                if session.state != event.state { session.stateSince = now }
                session.state = event.state
                session.cwd = event.cwd
                session.message = event.state == .working ? nil : (event.message ?? session.message)
                session.report = event.state == .working ? nil : (event.report ?? session.report)
                session.lastSeen = now
                next.sessions[index] = session
            } else {
                next.sessions.append(Session(agent: event.agent, sessionID: event.sessionID, cwd: event.cwd, state: event.state,
                                             message: event.state == .working ? nil : event.message, lastSeen: now, stateSince: now,
                                             report: event.state == .working ? nil : event.report))
            }
            return next.pruned(now: now)
        }

        public func pruned(now: Date) -> Snapshot {
            var next = self
            next.sessions = sessions.filter { now.timeIntervalSince($0.lastSeen) <= AgentInbox.forgetAfter }
                .sorted { $0.lastSeen > $1.lastSeen }
                .prefix(AgentInbox.maxSessions).map { $0 }
            return next
        }

        public func summary(now: Date) -> Summary {
            let live = sessions.compactMap { session -> (Session, State)? in
                guard now.timeIntervalSince(session.lastSeen) <= AgentInbox.forgetAfter else { return nil }
                return session.effectiveState(now: now).map { (session, $0) }
            }
            let waiting = live.filter { $0.1.needsYou }
                .sorted { ($0.1 == .blocked ? 0 : 1, $0.0.stateSince) < ($1.1 == .blocked ? 0 : 1, $1.0.stateSince) }
                .map(\.0)
            return Summary(total: live.count, waiting: waiting)
        }
    }

    public struct Summary: Sendable, Equatable {
        public var total: Int
        public var waiting: [Session]
        public init(total: Int, waiting: [Session]) { self.total = total; self.waiting = waiting }

        public var line: String? {
            guard !waiting.isEmpty else { return nil }
            return "세션 \(total)개 중 \(waiting.count)개 답 기다리는 중"
        }
    }

    public struct Endpoint: Codable, Sendable, Equatable {
        public var port: UInt16
        public var token: String
        public var pid: Int32
        public init(port: UInt16, token: String, pid: Int32) { self.port = port; self.token = token; self.pid = pid }
    }

    public static func endpointURL(support: URL = DarvisProfile.supportDirectory) -> URL {
        support.appendingPathComponent("run", isDirectory: true).appendingPathComponent("agent-inbox.json")
    }

    public static let tokenHeader = "X-Darvis-Token"
    public static let eventPath = "/v1/agent-event"
}
