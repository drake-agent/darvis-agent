import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DarvisCore

public struct ConversationWorkReporter: Sendable {
    public let plan: @Sendable (String, [AgentPlanItem]) async -> Void
    public let started: @Sendable (ConversationStep) async -> Void
    public let finished: @Sendable (UUID, String, Bool, Data?) async -> Void

    public init(plan: @escaping @Sendable (String, [AgentPlanItem]) async -> Void,
                started: @escaping @Sendable (ConversationStep) async -> Void,
                finished: @escaping @Sendable (UUID, String, Bool, Data?) async -> Void) {
        self.plan = plan; self.started = started; self.finished = finished
    }
}

extension ConversationTools {
    @TaskLocal public static var work: ConversationWorkReporter?

    public static let planName = "set_plan"
    public static let planReply = "단계를 화면에 보여 줬어요. 단계가 끝날 때마다 set_plan을 다시 불러 상태를 갱신하세요."
    public static let planInstruction = "화면이나 앱을 다루는 작업을 시작하기 전에 set_plan으로 단계(2–6개)를 먼저 밝히세요. 한 단계가 끝날 때마다 set_plan을 다시 불러 그 단계를 completed로, 다음 단계를 in_progress로 바꾸세요. 말로 답하면 되는 질문에는 쓰지 마세요."

    static var planDefinition: [String: Any] {
        ["type": "function", "name": planName,
         "description": "화면·앱 작업의 단계 목록을 사용자의 작업 패널에 보여 준다. 작업을 시작하기 전에 한 번, 단계가 끝날 때마다 다시 불러 상태를 갱신한다.",
         "inputSchema": ["type": "object", "properties": [
            "title": ["type": "string", "description": "작업 이름(짧게, 예: 장바구니 비교표 만들기)"],
            "steps": ["type": "array", "description": "단계 목록, 순서대로 2–12개",
                      "items": ["type": "object", "properties": [
                        "step": ["type": "string", "description": "단계 한 줄"],
                        "status": ["type": "string", "enum": ["pending", "in_progress", "completed"]]],
                                "required": ["status", "step"], "additionalProperties": false]]],
                         "required": ["steps", "title"], "additionalProperties": false]]
    }

    static func parsePlan(_ object: [String: Any]) throws -> ConversationToolCall {
        guard Set(object.keys).isSubset(of: ["title", "steps"]), let title = object["title"] as? String,
              title.utf8.count <= 300, title.rangeOfCharacter(from: .controlCharacters) == nil,
              !title.trimmingCharacters(in: .whitespaces).isEmpty,
              let raw = object["steps"] as? [[String: Any]], (1...12).contains(raw.count),
              raw.allSatisfy({ Set($0.keys).isSubset(of: ["step", "status"]) && ($0["step"] as? String)?.utf8.count ?? 0 <= 400 }),
              let steps = AgentPlan.codexPlan(raw), steps.count == raw.count else {
            throw DarvisError.unsupported("set_plan 도구의 인수가 올바르지 않아요. title과 steps[{step, status}]로 다시 호출하세요.") // copy:prompt
        }
        let cleanTitle = ConversationWork.redacted(title.trimmingCharacters(in: .whitespaces), limit: 80)
        let cleanSteps = steps.map { AgentPlanItem(text: ConversationWork.redacted($0.text, limit: AgentPlan.itemLimit), status: $0.status) }
        return .setPlan(title: cleanTitle, steps: cleanSteps)
    }
}

public enum ConversationWork {
    public static func redacted(_ text: String, limit: Int = 60) -> String {
        let cut = SecretText.redact(text)
        var line = cut.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if cut.removed > 0 { line = line.isEmpty ? "(가림)" : line + " (가림)" }
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    public static func step(for call: ConversationToolCall, tool: String) -> ConversationStep {
        let (verb, target) = describe(call, tool: tool)
        return ConversationStep(tool: tool, verb: verb, target: redacted(target), acts: ConversationStep.actingTools.contains(tool))
    }

    static func describe(_ call: ConversationToolCall, tool: String) -> (String, String) {
        switch call {
        case .computer(let action):
            switch action {
            case .look: return ("화면 보기", "")
            case .point(_, _, let label): return ("가리키기", label)
            case .click(let x, let y): return ("클릭", "(\(Int(x)), \(Int(y)))")
            case .type(let text): return ("입력", "\(text.count)자 입력")
            case .key(let key): return ("키 누르기", key.rawValue)
            case .openApp(let name): return ("앱 열기", name)
            case .openAppBackground(let name): return ("백그라운드 앱 열기", name)
            case .readText: return ("화면 글 읽기", "")
            case .readLines(let first, let last): return ("읽기", "\(first)–\(last)줄")
            case .scroll(_, _, let direction, let pages):
                let arrow = ["up": "↑", "down": "↓", "left": "←", "right": "→"][direction.rawValue] ?? ""
                return ("스크롤 \(arrow) \(pages == pages.rounded() ? String(Int(pages)) : String(format: "%.1f", pages))", "")
            case .pressElement(let app, _, let title): return ("누르기", [app, title].compactMap { $0 }.joined(separator: " · "))
            case .pressElementBackground(let app, let index, _, let title, _):
                let target = title ?? index.map { "#\($0)" } ?? ""
                return ("누르기", [app, target.isEmpty ? nil : target].compactMap { $0 }.joined(separator: " · "))
            case .listElements(let app), .listElementsDiff(let app): return ("버튼 목록 보기", app ?? "맨 앞 앱")
            case .setElementValue(let app, let index, _, let title, let text, _):
                let field = title ?? index.map { "#\($0)" } ?? "\(text.count)자"
                return ("백그라운드 입력", [app, field].compactMap { $0 }.joined(separator: " · "))
            case .waitForElement(let app, let text, let title, _, _, _):
                let target = title ?? text ?? ""
                return ("요소 기다리기", [app, target.isEmpty ? nil : target].compactMap { $0 }.joined(separator: " · "))
            case .calendarEvents(let days): return ("일정 보기", "\(days)일")
            case .createEvent(let title, _, _, _): return ("일정 추가", title)
            case .media(let action): return ("재생 조절", "\(action)")
            case .findFiles(let query, _): return ("파일 찾기", query)
            case .openFile(let path): return ("파일 열기", (path as NSString).lastPathComponent)
            }
        case .weather(let place): return ("날씨", place)
        case .readPage(let url): return ("페이지 읽기", url.host ?? url.absoluteString)
        case .openApp(let app): return ("앱 열기", app.rawValue)
        case .openBrowser(let action): return ("브라우저 열기", action.value)
        case .calculate: return ("계산", "")
        case .appState: return ("앱 확인", "")
        case .hide(let app): return ("앱 숨기기", app.rawValue)
        case .windows(let command):
            switch command {
            case .tile(let count): return ("창 나란히 놓기", count.map { "\($0)개" } ?? "")
            case .next: return ("다음 창", "")
            case .previous: return ("이전 창", "")
            case .accessibilitySettings: return ("손쉬운 사용 설정", "")
            }
        case .readChromeTab: return ("Chrome 탭 읽기", "")
        case .newDocument: return ("새 문서", "텍스트 편집기")
        case .write(let text): return ("문서에 입력", "\(text.count)자 입력")
        case .remember: return ("기억하기", "")
        case .forget: return ("잊기", "")
        case .recall(let query): return ("기억 찾기", query)
        case .startMission(let goal): return ("임무 시작", goal)
        case .settings: return ("설정", "")
        case .setPlan(let title, _): return ("단계 정하기", title)
        case .dasksTurns: return ("Dasks 내 차례 읽기", "")
        case .dasksStatus(let app): return ("Dasks 현황 읽기", app ?? "")
        case .dasksReady(let app): return ("Dasks 시작할 카드 읽기", app ?? "")
        case .dasksDoing(let app, let card): return ("Dasks 진행 중 작업 읽기", card ?? app ?? "")
        case .dasksCreate(let draft): return ("Dasks 카드 만들기", draft.project)
        case .dasksSteer(let draft): return ("Dasks 에이전트 지시", draft.target.rawValue)
        case .dasksStop(let draft): return ("Dasks 작업 \(draft.action.label)", draft.card)
        case .dasksReprioritize(let draft): return ("Dasks 우선순위 변경", "\(draft.card) → \(draft.priority.rawValue)")
        case .dasksHandoff(let draft): return ("Dasks 머신 인계", "\(draft.card) → \(draft.machine)")
        case .dasksTriageBatch(let draft): return ("Dasks 일괄 처리", "\(draft.items.count)건")
        case .dispatchCoding(let dispatch): return ("\(dispatch.agent.title) 작업 맡기기", (dispatch.folder as NSString).lastPathComponent)
        case .codingStatus(let filter): return ("코딩 에이전트 상태 보기", filter.agent ?? "전체")
        case .codingFollowUp(let draft): return ("코딩 에이전트 추가 지시", draft.target.rawValue)
        case .codingStop(let draft): return ("코딩 에이전트 작업 중지", draft.taskID.uuidString)
        case .codingHandoff(let draft): return ("코딩 세션 머신 인계", "\(draft.target.rawValue) → \(draft.machine)")
        case .t3Status: return ("T3 Code 상태 보기", "")
        case .t3Dispatch(let draft): return ("T3 Code 작업 보내기", draft.project ?? draft.mode.rawValue)
        case .grokBotStatus: return ("Grok Bot 상태 보기", "")
        case .grokBotSend(let draft): return ("Grok Bot \(draft.action.label)", draft.text ?? "")
        case .canvasDiagram(.draw(let diagram)): return ("구조도 그리기", "상자 \(diagram.boxes.count)개")
        case .canvasDiagram(.update): return ("구조도 고치기", "")
        case .diagramExamples(let query): return ("구조도 예시 보기", query)
        case .compareAgents(let request): return ("비교 실행", (request.folder as NSString).lastPathComponent)
        case .comparePick(_, let slot): return ("비교 결과 고르기", CompareRun.letter(slot))
        case .pickVariant(let pick): return ("버전 고르기", pick.letter)
        case .subSession(.list): return ("서브 세션 목록 보기", "")
        case .subSession(.read(let id, _)): return ("서브 세션 읽기", id)
        case .routine(let request):
            switch request {
            case .create(let routine): return ("루틴 만드는 중", routine.title)
            case .list: return ("루틴 목록 보기", "")
            case .pause(let target): return ("루틴 일시정지", target)
            case .resume(let target): return ("루틴 다시 켜기", target)
            case .delete(let target): return ("루틴 지우기", target)
            case .listPlaybooks: return ("절차서 목록 보기", "")
            case .adoptPlaybook(let request): return ("절차서 채택", request.id)
            }
        case .trigger(let request):
            switch request {
            case .create(let trigger): return ("트리거 만드는 중", trigger.target)
            case .list: return ("트리거 목록 보기", "")
            case .pause(let target): return ("트리거 일시정지", target)
            case .resume(let target): return ("트리거 다시 켜기", target)
            case .delete(let target): return ("트리거 지우기", target)
            }
        case .goal(let request):
            switch request {
            case .create(let title, _, _, _): return ("목표 저장", title)
            case .list: return ("목표 목록 보기", "")
            case .update(let target, _, _, _, _, _): return ("목표 바꾸기", target)
            }
        case .darvisSelf(let request):
            switch request {
            case .status: return ("본체 상태 보기", "")
            case .setOrder(let presets): return ("본체 모델 순서 바꾸기", presets.map(\.title).joined(separator: " → "))
            case .newGeneration(let reason, _): return ("본체 새 세대 요청", reason)
            case .instruction(.list): return ("지속 지시 보기", "")
            case .instruction(.add(let text)): return ("지속 지시 저장", text)
            case .instruction(.remove(let target)): return ("지속 지시 지우기", target)
            }
        case .wait(let request):
            switch request {
            case .create(let wait): return ("기다림 만드는 중", wait.event)
            case .list: return ("기다림 목록 보기", "")
            case .close(let target): return ("기다림 닫기", target)
            }
        case .livePage(let request):
            switch request {
            case .open(.board): return ("페이지 열기", "Darvis 보드")
            case .open(.waiting): return ("페이지 열기", "기다리는 카드")
            case .open(.card(let id)): return ("페이지 열기", id)
            case .open(.note(let title, _)): return ("메모 페이지", title)
            case .list: return ("페이지 목록 보기", "")
            case .refresh(let page): return ("페이지 새로 고침", page)
            case .save(let page): return ("페이지 저장", page)
            case .reopen(let page, _): return ("페이지 다시 열기", page)
            }
        case .instantRun(let request):
            switch request {
            case .start(let objective, _, _, _): return ("즉시 실행 시작", objective)
            case .status: return ("즉시 실행 상태", "")
            case .resume(_, let taskID, _): return ("즉시 실행 재개", taskID)
            case .finish(_, .cancel): return ("즉시 실행 중단", "")
            case .finish(_, .discard): return ("즉시 실행 폐기", "")
            case .finish(_, .promote(_, let target, _)): return ("즉시 실행 승격", target)
            }
        }
    }

    public static func resultLine(for call: ConversationToolCall?, text: String, success: Bool) -> String {
        if case .computer(.type(let typed))? = call { return success ? "\(typed.count)자 입력했어요" : redacted(firstLine(text), limit: 80) }
        if case .write(let typed)? = call { return success ? "\(typed.count)자 입력했어요" : redacted(firstLine(text), limit: 80) }
        return redacted(firstLine(text), limit: 80)
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    }

    public static func thumbnail(_ jpeg: Data, longSide: Int = 320) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: longSide,
                                                                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    public static func decisionLine(_ decision: CodexApprovalDecision) -> String {
        switch decision {
        case .accept: return "허락 받음 (이번만)"
        case .acceptForSession, .acceptAlways: return "허락 받음 (이 작업 동안 계속)"
        case .decline: return "거절 · 다르게 할게요"
        }
    }
}
