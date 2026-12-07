import Foundation
import DarvisCore

public enum InstantFinishAction: Sendable, Equatable {
    case cancel(taskID: String?)
    case discard
    case promote(kind: InstantPromotion.Kind, target: String, taskIDs: [String])

    public var isGated: Bool {
        switch self {
        case .cancel: false
        case .discard, .promote: true
        }
    }
}

public enum InstantRunCall: Sendable, Equatable {
    case start(objective: String, rootFolder: String, tasks: [InstantTask], maxConcurrency: Int)
    case status(runID: UUID?)
    case resume(runID: UUID, taskID: String, followUp: String)
    case finish(runID: UUID, action: InstantFinishAction)
}

extension ConversationTools {
    public static let instantRunStartName = "instant_run_start"
    public static let instantRunStatusName = "instant_run_status"
    public static let instantRunResumeName = "instant_run_resume"
    public static let instantRunFinishName = "instant_run_finish"
    public static let instantRunNames: Set<String> = [
        instantRunStartName, instantRunStatusName, instantRunResumeName, instantRunFinishName,
    ]

    static var instantRunDefinitions: [[String: Any]] {
        [
            tool(instantRunStartName,
                 "Dasks 순번을 기다리지 않고 경량 즉시 실행(DAG)을 바로 시작한다. 아이디어 탐색·병렬 목업·빠른 시안 구현에 쓰며, 작업은 격리된 scratch 또는 worktree에서 돌아간다.",
                 ["objective": ["type": "string", "description": "이번 즉시 실행의 한 줄 목표"],
                  "folder": ["type": "string", "description": "기준 프로젝트 폴더 경로(scratch만 쓰면 빈 문자열 가능)"],
                  "tasks_json": ["type": "string", "description": "작업 배열 JSON: [{\"id\":\"a\",\"title\":\"시안 A\",\"spec\":\"...\",\"depends_on\":[],\"worker\":\"claude|codex|agy\",\"workspace\":\"scratch|worktree|shared\"}]"],
                  "max_concurrency": ["type": "integer", "description": "동시 실행 수(1–6, 기본 3)"]]),
            tool(instantRunStatusName,
                 "진행 중이거나 완료된 즉시 실행의 DAG 상태와 결과물 목록을 본다.",
                 ["run_id": ["type": "string", "description": "실행 UUID. 비우면 최근 실행 목록을 돌려준다"]]),
            tool(instantRunResumeName,
                 "완료 후 절전(hibernated)되었거나 대기 중인 즉시 실행 작업을 저장된 세션 ID로 이어서 실행한다.",
                 ["run_id": ["type": "string", "description": "실행 UUID"],
                  "task_id": ["type": "string", "description": "재개할 작업 ID"],
                  "follow_up": ["type": "string", "description": "추가 수정 지시 또는 질문 답"]]),
            tool(instantRunFinishName,
                 "즉시 실행을 중단(cancel), 작업 공간 정리 후 폐기(discard), 또는 PR·Dasks 카드 승격 기록(promote_pr/promote_dasks)을 남긴다. 폐기와 승격은 사용자 확인을 받는다.",
                 ["run_id": ["type": "string", "description": "실행 UUID"],
                  "action": ["type": "string", "enum": ["cancel", "discard", "promote_pr", "promote_dasks"], "description": "수행할 동작"],
                  "task_id": ["type": "string", "description": "특정 작업만 지정할 때 ID(전체면 빈 문자열; discard에서는 비워야 함)"],
                  "target": ["type": "string", "description": "promote 시 PR URL/브랜치 또는 Dasks 카드 제목(그 외 빈 문자열)"]]),
        ]
    }

    static func instantRunFinishCommand(runID: UUID, action: InstantFinishAction) -> String {
        switch action {
        case .cancel:
            return ""
        case .discard:
            return "즉시 실행 폐기 및 임시 작업 공간 삭제: \(runID.uuidString)"
        case .promote(let kind, let dest, let taskIDs):
            let kindLabel = kind == .pullRequest ? "PR" : "Dasks 카드"
            let taskPart = taskIDs.isEmpty ? "전체 완료 작업" : taskIDs.sorted().joined(separator: ",")
            return "즉시 실행 \(kindLabel) 승격 기록: \(runID.uuidString) [\(taskPart)] → \(dest)"
        }
    }

    static func parseInstantRun(_ tool: String, object: [String: Any], invalid: (String) -> Error) throws -> ConversationToolCall {
        func only(_ keys: Set<String>) throws {
            guard Set(object.keys).isSubset(of: keys) else { throw invalid(tool) }
        }
        func text(_ key: String, limit: Int, required: Bool = true, allowNewlines: Bool = false) throws -> String {
            let value: String
            if let raw = object[key] {
                guard let str = raw as? String else { throw invalid(tool) }
                value = str
            } else {
                guard !required else { throw invalid(tool) }
                value = ""
            }
            guard value.utf8.count <= limit else { throw invalid(tool) }
            if allowNewlines {
                let forbidden = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n\r\t"))
                guard value.rangeOfCharacter(from: forbidden) == nil else { throw invalid(tool) }
            } else {
                guard value.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid(tool) }
            }
            guard !required || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid(tool) }
            return value
        }
        func uuid(_ key: String, required: Bool = true) throws -> UUID? {
            let raw = try text(key, limit: 64, required: required).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                guard !required else { throw invalid(tool) }
                return nil
            }
            guard let id = UUID(uuidString: raw) else { throw invalid(tool) }
            return id
        }

        switch tool {
        case instantRunStartName:
            try only(["objective", "folder", "tasks_json", "max_concurrency"])
            let objective = try text("objective", limit: 400).trimmingCharacters(in: .whitespacesAndNewlines)
            let folderRaw = try text("folder", limit: 1_024, required: false).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !folderRaw.split(separator: "/").contains("..") else { throw invalid(tool) }
            let tasksJSON = try text("tasks_json", limit: 16_000, allowNewlines: true)
            let concurrency: Int
            if let rawConc = object["max_concurrency"] {
                guard let num = rawConc as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(),
                      num.doubleValue.isFinite, num.doubleValue == num.doubleValue.rounded(),
                      (1...InstantRun.hardMaxConcurrency).contains(num.intValue) else { throw invalid(tool) }
                concurrency = num.intValue
            } else {
                concurrency = InstantRun.defaultMaxConcurrency
            }
            guard let rawArray = try? JSONSerialization.jsonObject(with: Data(tasksJSON.utf8)) as? [[String: Any]],
                  !rawArray.isEmpty else { throw invalid(tool) }
            let allowedTaskKeys: Set<String> = ["id", "title", "spec", "depends_on", "worker", "workspace", "model", "effort"]
            var tasks: [InstantTask] = []
            for item in rawArray {
                guard Set(item.keys).isSubset(of: allowedTaskKeys) else { throw invalid(tool) }
                guard let id = item["id"] as? String,
                      let title = item["title"] as? String,
                      let spec = item["spec"] as? String else { throw invalid(tool) }
                let deps: [String]
                if let rawDeps = item["depends_on"] {
                    guard let arr = rawDeps as? [String] else { throw invalid(tool) }
                    deps = arr
                } else {
                    deps = []
                }
                let workerRaw: String
                if let rawWorker = item["worker"] {
                    guard let s = rawWorker as? String else { throw invalid(tool) }
                    workerRaw = s.lowercased()
                } else {
                    workerRaw = "claude"
                }
                guard let worker = InstantWorkerKind(rawValue: workerRaw) else { throw invalid(tool) }
                let wsRaw: String
                if let rawWS = item["workspace"] {
                    guard let s = rawWS as? String else { throw invalid(tool) }
                    wsRaw = s.lowercased()
                } else {
                    wsRaw = "scratch"
                }
                guard let workspace = InstantWorkspaceMode(rawValue: wsRaw) else { throw invalid(tool) }
                let model: String?
                if let rawModel = item["model"] {
                    guard let s = rawModel as? String, s.utf8.count <= 120,
                          s.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid(tool) }
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    model = t.isEmpty ? nil : t
                } else {
                    model = nil
                }
                let effort: String?
                if let rawEffort = item["effort"] {
                    guard let s = rawEffort as? String, s.utf8.count <= 64,
                          s.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid(tool) }
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    effort = t.isEmpty ? nil : t
                } else {
                    effort = nil
                }
                tasks.append(InstantTask(id: id.trimmingCharacters(in: .whitespaces),
                                         title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                         spec: spec.trimmingCharacters(in: .whitespacesAndNewlines),
                                         dependencies: deps,
                                         workerKind: worker,
                                         model: model,
                                         effort: effort,
                                         workspaceMode: workspace))
            }
            if folderRaw.isEmpty, tasks.contains(where: { $0.workspaceMode != .scratch }) {
                throw invalid(tool)
            }
            let rootFolder = folderRaw.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : folderRaw
            do {
                try InstantDAG.validate(objective: objective, tasks: tasks, maxDepth: InstantRun.defaultMaxDepth, rootFolder: rootFolder)
            } catch InstantRunError.secretDetected {
                throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 실행 스펙에 넣지 않아요.") // copy:prompt
            } catch {
                throw invalid(tool)
            }
            return .instantRun(.start(objective: objective, rootFolder: rootFolder, tasks: tasks, maxConcurrency: concurrency))

        case instantRunStatusName:
            try only(["run_id"])
            return .instantRun(.status(runID: try uuid("run_id", required: false)))

        case instantRunResumeName:
            try only(["run_id", "task_id", "follow_up"])
            guard let runID = try uuid("run_id", required: true) else { throw invalid(tool) }
            let taskID = try text("task_id", limit: 64).trimmingCharacters(in: .whitespaces)
            guard InstantDAG.isValidTaskID(taskID) else { throw invalid(tool) }
            let followUp = try text("follow_up", limit: 4_000, allowNewlines: true).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !InstantDAG.containsSecret(followUp) else {
                throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 입력하지 않아요.") // copy:prompt
            }
            return .instantRun(.resume(runID: runID, taskID: taskID, followUp: followUp))

        case instantRunFinishName:
            try only(["run_id", "action", "task_id", "target"])
            guard let runID = try uuid("run_id", required: true) else { throw invalid(tool) }
            let actionRaw = try text("action", limit: 32)
            let taskID = try text("task_id", limit: 64, required: false).trimmingCharacters(in: .whitespaces)
            let target = try text("target", limit: 300, required: false).trimmingCharacters(in: .whitespacesAndNewlines)
            if !taskID.isEmpty, !InstantDAG.isValidTaskID(taskID) { throw invalid(tool) }
            switch actionRaw {
            case "cancel":
                guard target.isEmpty else { throw invalid(tool) }
                return .instantRun(.finish(runID: runID, action: .cancel(taskID: taskID.isEmpty ? nil : taskID)))
            case "discard":
                guard taskID.isEmpty, target.isEmpty else { throw invalid(tool) }
                return .instantRun(.finish(runID: runID, action: .discard))
            case "promote_pr":
                guard !target.isEmpty, !InstantDAG.containsSecret(target) else { throw invalid(tool) }
                return .instantRun(.finish(runID: runID, action: .promote(kind: .pullRequest, target: target,
                                                                         taskIDs: taskID.isEmpty ? [] : [taskID])))
            case "promote_dasks":
                guard !target.isEmpty, !InstantDAG.containsSecret(target) else { throw invalid(tool) }
                return .instantRun(.finish(runID: runID, action: .promote(kind: .dasksCard, target: target,
                                                                         taskIDs: taskID.isEmpty ? [] : [taskID])))
            default:
                throw invalid(tool)
            }

        default:
            throw DarvisError.unsupported(unregisteredTool)
        }
    }

    func performApprovedInstantRun(_ call: ConversationToolCall, approved: CodexApprovalRequest?) async throws -> String? {
        guard case .instantRun(.finish(let runID, let action)) = call, action.isGated else { return nil }
        let expected = Self.instantRunFinishCommand(runID: runID, action: action)
        guard let approved,
              approved.irreversible == Self.instantRunFinishName,
              approved.command == expected else {
            let card: CodexApprovalRequest? = if let approved { approved } else { await prepare(call).approval }
            Self.noConfirmer(card)
            throw DarvisError.unsupported(Self.unconfirmed)
        }
        guard let instantRuns else {
            throw DarvisError.unsupported("이 대화에서는 즉시 실행을 쓸 수 없어요.") // copy:prompt
        }
        switch action {
        case .cancel:
            return nil
        case .discard:
            let run = try await instantRuns.discard(runID: runID)
            return "즉시 실행을 폐기하고 임시 작업 공간을 정리했어요.\n" + InstantDAG.formatStatus(run)
        case .promote(let kind, let target, let taskIDs):
            let run = try await instantRuns.promote(runID: runID, taskIDs: taskIDs, kind: kind, target: target)
            let label = kind == .pullRequest ? "PR" : "Dasks 카드"
            let chosen = run.promotions.last?.sourceTaskIDs.joined(separator: ", ") ?? ""
            return "승격 기록을 저장했어요(\(label): \(target), 대상 작업: \(chosen)).\n" + InstantDAG.formatStatus(run)
        }
    }

    static func performInstantRun(_ call: InstantRunCall, engine: InstantRunEngine) async throws -> String {
        switch call {
        case .start(let objective, let rootFolder, let tasks, let maxConcurrency):
            let run = try await engine.startRun(objective: objective, rootFolder: rootFolder, tasks: tasks,
                                                maxConcurrency: maxConcurrency)
            return InstantDAG.formatStatus(run)
        case .status(let runID):
            if let runID {
                guard let run = await engine.run(runID) else {
                    throw DarvisError.unsupported("해당 즉시 실행을 찾지 못했어요.") // copy:prompt
                }
                return InstantDAG.formatStatus(run)
            }
            let runs = await engine.allRuns()
            guard !runs.isEmpty else { return "진행 중이거나 최근 완료된 즉시 실행이 없어요." }
            return runs.prefix(8).map { InstantDAG.formatStatus($0) }.joined(separator: "\n\n")
        case .resume(let runID, let taskID, let followUp):
            let run = try await engine.resumeTask(runID: runID, taskID: taskID, followUp: followUp)
            return InstantDAG.formatStatus(run)
        case .finish(let runID, let action):
            switch action {
            case .cancel(let taskID):
                let run = if let taskID { try await engine.cancelTask(runID: runID, taskID: taskID) }
                          else { try await engine.cancelRun(runID: runID) }
                return InstantDAG.formatStatus(run)
            case .discard, .promote:
                throw DarvisError.unsupported(ConversationTools.unconfirmed)
            }
        }
    }
}
