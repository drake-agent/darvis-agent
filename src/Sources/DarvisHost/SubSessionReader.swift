import Foundation
import DarvisCore

public protocol SubSessionControlling: Sendable {
    func list(filter: SubSessionFilter, project: String?) async throws -> String
    func read(sessionID: String, turns: Int) async throws -> String
}

public enum SubSessionCall: Sendable, Equatable {
    case list(filter: SubSessionFilter, project: String?)
    case read(sessionID: String, turns: Int)
}

public actor SubSessionReader: SubSessionControlling {
    public typealias TasksSource = @Sendable () async -> [TaskRecord]
    public typealias ClaudeSource = @Sendable () async -> [LiveClaudeSessions.Session]
    public typealias CodexSource = @Sendable () async -> [LiveCodexSessions.Session]
    public typealias InboxSource = @Sendable () async -> [AgentInbox.Session]
    public typealias AsksSource = @Sendable () async -> [AgentInbox.Ask]
    public typealias AllowedProjectsSource = @Sendable () async -> [String]

    private let tasks: TasksSource
    private let claude: ClaudeSource
    private let codex: CodexSource
    private let inbox: InboxSource
    private let asks: AsksSource
    private let allowedProjects: AllowedProjectsSource
    private let isGuest: @Sendable () -> Bool
    private let agentWorkEnabled: @Sendable () -> Bool
    private let agentInboxEnabled: @Sendable () -> Bool
    private let verifyClaudeProcess: @Sendable (Int32, String?) -> Bool
    private let claudeProjectsRoot: URL
    private let codexSessionsRoot: URL
    private let now: @Sendable () -> Date

    private let salt = UUID().uuidString.lowercased()
    private var issued: [String: SubSessionItem] = [:]

    public static func defaultAgentInboxEnabled() -> Bool {
        UserDefaults.standard.bool(forKey: "darvis.agentInbox.enabled")
    }

    public init(tasks: @escaping TasksSource,
                claude: @escaping ClaudeSource,
                codex: @escaping CodexSource,
                inbox: @escaping InboxSource,
                asks: @escaping AsksSource,
                allowedProjects: @escaping AllowedProjectsSource,
                isGuest: @escaping @Sendable () -> Bool = { DarvisProfile.isGuest },
                agentWorkEnabled: @escaping @Sendable () -> Bool = { AgentWork.enabled },
                agentInboxEnabled: @escaping @Sendable () -> Bool = { SubSessionReader.defaultAgentInboxEnabled() },
                verifyClaudeProcess: @escaping @Sendable (Int32, String?) -> Bool = LiveClaudeSessions.processAliveStrict,
                claudeProjectsRoot: URL? = nil,
                codexSessionsRoot: URL? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.tasks = tasks; self.claude = claude; self.codex = codex; self.inbox = inbox; self.asks = asks
        self.allowedProjects = allowedProjects
        self.isGuest = isGuest; self.agentWorkEnabled = agentWorkEnabled; self.agentInboxEnabled = agentInboxEnabled
        self.verifyClaudeProcess = verifyClaudeProcess
        self.claudeProjectsRoot = claudeProjectsRoot ?? URL(fileURLWithPath: ClaudeTranscripts.root(), isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
        self.codexSessionsRoot = codexSessionsRoot ?? LiveCodexSessions.codexHome().appendingPathComponent("sessions", isDirectory: true)
        self.now = now
    }

    private func requireAllowed() throws {
        guard !isGuest() else {
            throw DarvisError.unsupported("게스트 빌드에서는 서브 세션 조회를 지원하지 않아요.") // copy:prompt
        }
        guard agentWorkEnabled() else {
            throw DarvisError.unsupported("서브 세션 조회는 에이전트 작업 모드에서만 가능해요. 통화의 에이전트 버튼이나 설정에서 켜 주세요.") // copy:prompt
        }
    }

    private func refreshSnapshot() async -> (entries: [(id: String, item: SubSessionItem)], includeOutside: Bool) {
        let taskList = await tasks()
        var includeOutside = agentWorkEnabled() && agentInboxEnabled()
        let claudeList: [LiveClaudeSessions.Session]
        let codexList: [LiveCodexSessions.Session]
        let inboxList: [AgentInbox.Session]
        let asksList: [AgentInbox.Ask]
        if includeOutside {
            claudeList = await claude()
            includeOutside = agentWorkEnabled() && agentInboxEnabled()
            codexList = includeOutside ? await codex() : []
            includeOutside = includeOutside && agentWorkEnabled() && agentInboxEnabled()
            inboxList = includeOutside ? await inbox() : []
            includeOutside = includeOutside && agentWorkEnabled() && agentInboxEnabled()
            asksList = includeOutside ? await asks() : []
            includeOutside = includeOutside && agentWorkEnabled() && agentInboxEnabled()
        } else {
            claudeList = []
            codexList = []
            inboxList = []
            asksList = []
        }
        let items = SubSessions.snapshot(tasks: taskList, claude: claudeList, codex: codexList,
                                         inbox: inboxList, asks: asksList, includeOutside: includeOutside, now: now())
        var table: [String: SubSessionItem] = [:]
        var entries: [(id: String, item: SubSessionItem)] = []
        for item in items {
            let oid = SubSessions.opaqueID(canonicalKey: item.canonicalKey, salt: salt)
            table[oid] = item
            entries.append((oid, item))
        }
        issued = table
        return (entries, includeOutside)
    }

    public func list(filter: SubSessionFilter, project: String?) async throws -> String {
        try requireAllowed()
        let (entries, includeOutside) = await refreshSnapshot()
        try requireAllowed()
        let outsideAllowed = includeOutside && agentInboxEnabled()
        let filtered = entries.filter { entry in
            if !outsideAllowed {
                guard case .darvis = entry.item.source else { return false }
            }
            return SubSessions.matches(entry.item, filter: filter, project: project)
        }
        return String(SubSessions.formatList(filtered, filter: filter, includeOutside: outsideAllowed, now: now()).prefix(SubSessions.maxReadChars))
    }

    public func read(sessionID: String, turns: Int) async throws -> String {
        try requireAllowed()
        _ = await refreshSnapshot()
        try requireAllowed()
        guard let item = issued[sessionID] else {
            throw DarvisError.unsupported("해당 서브 세션(\(sessionID))을 찾을 수 없어요. 먼저 list_sub_sessions로 최신 ID를 확인해 주세요.") // copy:prompt
        }

        let body: String
        switch item.source {
        case .darvis(let id):
            let freshTasks = await tasks()
            try requireAllowed()
            guard let task = freshTasks.first(where: { $0.id == id }) else {
                throw DarvisError.unsupported("해당 Darvis 작업을 찾을 수 없어요.") // copy:prompt
            }
            body = SubSessions.taskExcerpt(of: task)

        case .claude(let claudeID, let cwd, let pid, let procStart):
            let allowed = await allowedProjects()
            try requireAllowed()
            guard agentInboxEnabled() else {
                throw DarvisError.unsupported("외부 세션 원문 읽기는 설정 → 연결 → 에이전트 세션 받기가 켜져 있어야 해요.") // copy:prompt
            }
            guard verifyClaudeProcess(pid, procStart) else {
                throw DarvisError.unsupported("이 Claude Code 세션은 프로세스 시작 시각이 확인되지 않아 원문을 읽지 않아요.") // copy:prompt
            }
            guard SubSessions.isPathAllowed(cwd, under: allowed) else {
                throw DarvisError.unsupported("이 세션의 폴더(\(item.project))는 허용된 코딩 프로젝트 밖이라 원문을 읽지 않아요.") // copy:prompt
            }
            guard UUID(uuidString: claudeID) != nil else {
                throw DarvisError.unsupported("세션 ID 형식이 올바르지 않아요.") // copy:prompt
            }
            let file = claudeProjectsRoot
                .appendingPathComponent(ClaudeTranscripts.projectFolder(cwd), isDirectory: true)
                .appendingPathComponent("\(claudeID).jsonl")
            guard let data = SafeFileTail.read(path: file.path, underRoots: [claudeProjectsRoot], maxBytes: SubSessions.tailBytes) else {
                throw DarvisError.unsupported("이 Claude Code 세션의 대화 파일을 안전하게 읽을 수 없어요.") // copy:prompt
            }
            let excerpt = SubSessions.claudeExcerpt(from: data, maxTurns: turns) ?? "(최근 대화 발화 없음)"
            body = formatOutsideBody(item: item, excerpt: excerpt)

        case .codex(let threadID, let cwd, let rolloutPath):
            let allowed = await allowedProjects()
            try requireAllowed()
            guard agentInboxEnabled() else {
                throw DarvisError.unsupported("외부 세션 원문 읽기는 설정 → 연결 → 에이전트 세션 받기가 켜져 있어야 해요.") // copy:prompt
            }
            guard SubSessions.isPathAllowed(cwd, under: allowed) else {
                throw DarvisError.unsupported("이 세션의 폴더(\(item.project))는 허용된 코딩 프로젝트 밖이라 원문을 읽지 않아요.") // copy:prompt
            }
            guard let rolloutPath,
                  LiveCodexSessions.threadID(of: URL(fileURLWithPath: rolloutPath)) == threadID.lowercased(),
                  let data = SafeFileTail.read(path: rolloutPath, underRoots: [codexSessionsRoot], maxBytes: SubSessions.tailBytes) else {
                throw DarvisError.unsupported("이 Codex 세션의 대화 파일을 안전하게 읽을 수 없어요.") // copy:prompt
            }
            let excerpt = SubSessions.codexExcerpt(from: data, maxTurns: turns) ?? "(최근 대화 발화 없음)"
            body = formatOutsideBody(item: item, excerpt: excerpt)
        }

        let framed = SubSessions.untrustedHeader + "\n" + body
        return String(framed.prefix(SubSessions.maxReadChars))
    }

    private func formatOutsideBody(item: SubSessionItem, excerpt: String) -> String {
        let safeModel = item.model.map { " (\(SubSessions.cleanText($0, limit: 60)))" } ?? ""
        var header = [
            "세션: \(item.title)",
            "종류: \(item.agent.title)\(safeModel) · \(item.place) · 상태: \(item.state.label)"
        ]
        if let ask = item.askStatus, !ask.isEmpty {
            header.append("대기 요청: \(ask)")
        }
        header.append("최근 대화:\n\(excerpt)")
        return header.joined(separator: "\n")
    }
}
