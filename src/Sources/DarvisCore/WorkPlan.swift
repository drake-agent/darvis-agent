import Foundation

public enum WorkStepKind: String, Codable, Sendable, CaseIterable {
    case readPage, readChromeTab, readWindow, research, draft, saveDocument, document, coding, unsupported
    public var title: String {
        switch self {
        case .readPage: "웹 읽기"
        case .readChromeTab: "연결된 Chrome 탭 읽기"
        case .readWindow: "선택한 창 읽기"
        case .research: "웹 비교"
        case .draft: "초안 작성"
        case .saveDocument: "파일 저장"
        case .document: "Mac 문서"
        case .coding: "코딩"
        case .unsupported: "연결 필요"
        }
    }
}

public struct WorkStep: Identifiable, Codable, Sendable, Equatable {
    public var id: Int
    public var title: String
    public var kind: WorkStepKind
    public var instruction: String
    public var dependencies: [Int]
    public var agent: CodingAgent?
    public init(id: Int, title: String, kind: WorkStepKind, instruction: String, dependencies: [Int] = [], agent: CodingAgent? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.instruction = instruction; self.dependencies = dependencies
        self.agent = agent
    }
}

public struct WorkPlan: Codable, Sendable, Equatable {
    public var goal: String
    public var steps: [WorkStep]
    public var projectPath: String?
    public init(goal: String, steps: [WorkStep], projectPath: String? = nil) { self.goal = goal; self.steps = steps; self.projectPath = projectPath }
    public static let maximumSteps = 20
    public static let maximumCodingSteps = 6
    public static let codingInstructionLimit = 2_000
    public var codingSteps: [WorkStep] { steps.filter { $0.kind == .coding } }
    public var codingIssue: String? {
        let coding = codingSteps
        guard !coding.isEmpty else { return nil }
        if coding.count > Self.maximumCodingSteps { return "코딩 단계 최대 \(Self.maximumCodingSteps)개 · 단계 합치기" }
        if coding.contains(where: { $0.instruction.utf8.count > Self.codingInstructionLimit }) {
            return "코딩 지시 2,000바이트 초과 · 지시 줄이기"
        }
        if coding.contains(where: { $0.agent == nil }) { return "코딩 단계 에이전트 필요" }
        return nil
    }
    public func validate() throws {
        guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, goal.utf8.count <= 3000,
              (1...Self.maximumSteps).contains(steps.count), Set(steps.map(\.id)).count == steps.count else {
            throw DarvisError.invalidRequest
        }
        let ids = Set(steps.map(\.id))
        for step in steps {
            guard (1...1_000_000).contains(step.id), !step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  step.title.utf8.count <= 180, !step.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  step.instruction.utf8.count <= 3000, Set(step.dependencies).count == step.dependencies.count,
                  !step.dependencies.contains(step.id), Set(step.dependencies).isSubset(of: ids) else { throw DarvisError.invalidRequest }
            if step.kind == .readPage { _ = try WebReadCommand.validatedURL(step.instruction) }
            if step.kind == .research {
                guard step.instruction.utf8.count <= 1000, step.instruction.rangeOfCharacter(from: .controlCharacters) == nil,
                      step.dependencies.isEmpty else { throw DarvisError.unsupported("웹 비교는 선행 작업 없이 1,000바이트 이내 한 줄 질문") }
            }
            if [.document, .saveDocument].contains(step.kind) && step.dependencies.isEmpty { throw DarvisError.unsupported("문서 단계에 초안 연결 필요") }
            guard step.kind == .coding || step.agent == nil else { throw DarvisError.invalidRequest }
        }
        if let projectPath { guard projectPath.hasPrefix("/"), projectPath.utf8.count <= 4096 else { throw DarvisError.invalidRequest } }
        var visited = Set<Int>()
        while visited.count < steps.count {
            let ready = steps.filter { !visited.contains($0.id) && Set($0.dependencies).isSubset(of: visited) }
            guard !ready.isEmpty else { throw DarvisError.unsupported("작업 순서 순환 · 선행 작업 고치기") }
            visited.formUnion(ready.map(\.id))
        }
        guard try JSONEncoder().encode(self).count <= 48_000 else { throw DarvisError.invalidRequest }
    }
}

public enum WorkStepStatus: String, Codable, Sendable {
    case queued, running, completed, failed, blocked, cancelled, unknown
    public var title: String {
        switch self {
        case .queued: StatusWord.waiting
        case .running: StatusWord.working
        case .completed: StatusWord.done
        case .failed: StatusWord.failed
        case .blocked: "진행 불가"
        case .cancelled: StatusWord.stopped
        case .unknown: "확인 필요"
        }
    }
    public var isTerminal: Bool { self != .queued && self != .running }
}

public struct WorkStepResult: Identifiable, Codable, Sendable, Equatable {
    public var id: Int
    public var status: WorkStepStatus = .queued
    public var output: String = ""
    public var error: String?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var artifact: WorkArtifact?
    public var documentVersion: Int?
    public var draftCheck: WorkDraftCheck?
    public var screenEvidence: ScreenEvidence?
    public var taskID: UUID?
    public init(id: Int) { self.id = id }
}

public struct WorkCodingApproval: Codable, Sendable, Equatable {
    public static let cardName = "work_plan_coding"
    public var steps: [Grant]
    public struct Grant: Codable, Sendable, Equatable {
        public var id: Int
        public var digest: String
        public init(id: Int, digest: String) { self.id = id; self.digest = digest }
    }
    public init(plan: WorkPlan) { steps = plan.codingSteps.map { .init(id: $0.id, digest: Self.digest($0, projectPath: plan.projectPath)) } }
    public func covers(_ step: WorkStep, projectPath: String?) -> Bool {
        steps.contains { $0.id == step.id && $0.digest == Self.digest(step, projectPath: projectPath) }
    }
    public static func digest(_ step: WorkStep, projectPath: String?) -> String {
        let fields = [String(step.id), step.agent?.rawValue ?? "", projectPath ?? "", step.instruction, step.dependencies.map(String.init).joined(separator: ",")]
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return data.sha256Hex
    }
}

public struct WorkArtifact: Codable, Sendable, Equatable {
    public var path: String
    public var sha256: String
    public init(path: String, sha256: String) { self.path = path; self.sha256 = sha256 }
}

public struct WorkPlanState: Codable, Sendable, Equatable {
    public var plan: WorkPlan
    public var results: [WorkStepResult]
    public var codingApproval: WorkCodingApproval?
    public init(plan: WorkPlan) { self.plan = plan; results = plan.steps.map { WorkStepResult(id: $0.id) } }
    public var completedCount: Int { results.filter { $0.status == .completed }.count }
    public var isComplete: Bool { completedCount == plan.steps.count }
    public var progress: String { "\(plan.steps.count)개 중 \(completedCount)개 완료" }
    public func validate() throws {
        try plan.validate()
        guard results.map(\.id) == plan.steps.map(\.id), results.allSatisfy({ $0.output.utf8.count <= 160_000 && ($0.error?.utf8.count ?? 0) <= 4000 }),
              zip(plan.steps, results).allSatisfy({ $0.kind == .coding || $1.taskID == nil }),
              (codingApproval?.steps.count ?? 0) <= WorkPlan.maximumSteps else { throw DarvisError.invalidRequest }
        for result in results {
            if let screen = result.screenEvidence {
                guard screen.regions.count <= 1200, (0...64).contains(screen.viewports), screen.frames.count <= 64,
                      screen.scrollOffsets.count == screen.frames.count,
                      screen.regions.allSatisfy({ $0.text.utf8.count <= 32_000 && $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0 }),
                      (try JSONEncoder().encode(screen)).count <= 500_000 else { throw DarvisError.invalidRequest }
            }
            if let artifact = result.artifact {
                guard artifact.path.utf8.count <= 4096, artifact.path.hasPrefix("/"),
                      artifact.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw DarvisError.invalidRequest }
            }
        }
    }
    public mutating func prepareToResume() throws {
        try validate()
        for index in results.indices where results[index].status != .completed {
            if plan.steps[index].kind == .document, results[index].startedAt != nil, results[index].documentVersion != 2 {
                results[index].status = .blocked
                results[index].error = "이전 문서 실행 결과를 확인할 파일 기록이 없어요. Mac에서 문서를 확인한 뒤 새 작업으로 요청해 주세요."
            } else {
                let task = plan.steps[index].kind == .coding ? results[index].taskID : nil
                results[index] = WorkStepResult(id: results[index].id)
                results[index].taskID = task
            }
        }
    }
    public mutating func interrupt() {
        for index in results.indices where !results[index].status.isTerminal {
            results[index].status = results[index].status == .running ? .unknown : .cancelled
            results[index].error = "자동으로 다시 실행하지 않았어요. 이미 일어난 동작은 되돌리지 않았습니다."
            results[index].finishedAt = Date()
        }
    }
}

public enum WorkPlanCommand {
    public static func parse(_ text: String) -> String? {
        for prefix in ["작업 묶음:", "작업묶음:", "여러 작업:", "work plan:"] where text.lowercased().hasPrefix(prefix) {
            let goal = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return goal.isEmpty ? nil : goal
        }
        return nil
    }
}

public enum WorkPlanSuggestion {
    public static func shouldSuggest(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 3000, WorkPlanCommand.parse(text) == nil, !CodingCommand.matches(text) else { return false }
        if has(#"클로드|글로드|코덱스|\bclaude\b|\bcodex\b"#, text) { return false }
        switch Result(catching: { try AgentCommand.parse(text) }) {
        case .success(.some), .failure: return false
        case .success(.none): break
        }
        let urls = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }
        let several = has(#"(?:^|[^가-힣])(?:두|세|여러|몇)\s*(?:개의?|가지|군데)?\s*(?:자료|사이트|페이지|제품|글|문서|곳)"#, text)
            || text.contains("비교") || urls.count >= 2
        let produce = has(#"정리|요약|작성|만들|써\s?줘|초안|보고서|표로"#, text)
        let keep = has(#"저장|문서로|파일로|파일에|텍스트\s?편집기|textedit|메모로|문서에"#, text)
        return several && produce && keep
    }
    private static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
