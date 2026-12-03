import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callRouteFixCheck() async throws {
    let callSteps: Set<RequestRoute.Step> = [.workPlan, .agent, .textOnly, .appControl, .launchableApp, .mission, .browser,
                                             .webRead, .research, .chromeTab, .coding]
    for line in ["Codex로 canvas-demo index.html 화면 캔버스에 띄워줘", "Codex 코딩 작업으로 canvas-demo 폴더 index.html 리뷰해줘",
                 "클로드 코드로 로그인 고쳐줘", "코덱스한테 canvas-demo 화면 캔버스에 띄워 줘", "Claude Code로 크롬 탭 버그 고쳐줘",
                 "코딩 작업으로 canvas-demo index.html 크롬에서 열리게 고쳐줘",
                 "Codex로 README.md를 수정해서 한국어로 번역해 줘"] {
        let route = RequestRoute.first(line, among: callSteps)
        try require(route == .agent || route == .coding, "a named coding agent takes the line (got \(String(describing: route))): \(line)")
        try require(RequestRoute.namesCodingWorker(line), "names a coding worker: \(line)")
    }
    for line in ["크롬 새 탭 열어줘", "Codex 화면 열어줘", "클로드 앱 띄워서 읽어줘", "크롬 열어줘"] {
        try require(!RequestRoute.namesCodingWorker(line), "names no coding worker: \(line)")
        let route = RequestRoute.first(line, among: callSteps)
        try require(route != .agent && route != .coding, "keeps its route (got \(String(describing: route))): \(line)")
    }
    print("PASS: call-route-fix a named coding agent is claimed by the agent/coding route")

    let line = "Codex로 canvas-demo index.html 화면 캔버스에 띄워줘"
    let rig = try CallCodingRig(preference: "codex")
    defer { rig.close() }
    rig.model.draft = "메모 초안"
    try require(rig.model.callLineNeedsRouting(line), "the call routes the line")
    rig.model.sendRoutedCallLine(line)
    try require(rig.model.draft == "메모 초안", "the panel draft stays as typed right after the send (draft \(rig.model.draft))")
    let deadline = Date().addingTimeInterval(5)
    while rig.model.codexDraft == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    try require(rig.model.showCodexPrompt && rig.model.promptAgentKind == .codex,
                "the coding prompt opens for Codex (error \(rig.model.errorMessage ?? "-"))")
    let instruction = try AgentCommand.parse(line)?.instruction
    try require(instruction == "canvas-demo index.html 화면 캔버스에 띄워줘" && rig.model.codexDraft?.original == instruction,
                "the request text is the line alone (got \(rig.model.codexDraft?.original ?? "-"))")
    try require(rig.model.draft == "메모 초안", "the panel draft is still 메모 초안 (draft \(rig.model.draft))")
    try require(rig.client.submitted.isEmpty, "nothing is sent before the prompt is confirmed")
    print("PASS: call-route-fix a routed call line goes alone and the panel draft stays")

    rig.model.sendRoutedCallLine("코덱스한테 README 고쳐 달라고 해")
    try require(rig.model.codexDraft?.original == instruction && rig.model.draft == "메모 초안" && rig.model.callNotice != nil,
                "a line said over an open prompt neither joins it nor the panel draft")
    print("PASS: call-route-fix a line over an open prompt is refused with a notice")

    for spoken in ["코덱스한테 canvas-demo 화면 캔버스에 띄워 줘", "Codex로 README.md를 수정해서 한국어로 번역해 줘"] {
        let call = try CallCodingRig(preference: "claude")
        defer { call.close() }
        call.model.sendRoutedCallLine(spoken)
        let until = Date().addingTimeInterval(5)
        while call.model.codexDraft == nil, Date() < until { try await Task.sleep(for: .milliseconds(20)) }
        try require(call.model.showCodexPrompt && call.model.promptAgentKind == .codex && call.client.submitted.isEmpty,
                    "a named Codex line opens the Codex coding prompt (error \(call.model.errorMessage ?? "-")): \(spoken)")
    }
    print("PASS: call-route-fix a named worker without a project word or with 번역해 줘 opens the coding prompt")

    do {
        let same = try CallCodingRig(preference: "codex")
        defer { same.close() }
        same.model.draft = "canvas-demo index.html 화면 캔버스에 띄워줘"
        same.model.sendRoutedCallLine("Codex로 canvas-demo index.html 화면 캔버스에 띄워줘")
        let until = Date().addingTimeInterval(5)
        while same.model.codexDraft == nil || same.model.isBusy, Date() < until { try await Task.sleep(for: .milliseconds(20)) }
        same.model.sendPreparedCodex()
        while same.client.submitted.isEmpty || same.model.showCodexPrompt, Date() < until { try await Task.sleep(for: .milliseconds(20)) }
        try require(same.client.submitted.count == 1 && same.model.draft == "canvas-demo index.html 화면 캔버스에 띄워줘",
                    "sending a call line's prompt leaves the same panel words (draft \(same.model.draft), sent \(same.client.submitted.count))")
    }
    print("PASS: call-route-fix sending a call line's coding prompt keeps the panel draft")

    func answered(_ rig: CallCodingRig) async throws -> TaskRequest {
        let until = Date().addingTimeInterval(5)
        while rig.model.lastSubmittedRequestID == nil || rig.model.lastSubmittedRequestID != rig.client.submitted.last?.requestID,
              Date() < until { try await Task.sleep(for: .milliseconds(20)) }
        guard let sent = rig.client.submitted.last, rig.client.submitted.count == 1, rig.model.lastSubmittedRequestID == sent.requestID
        else { throw CheckError.failed("the 대화로 답 send did not complete (sent \(rig.client.submitted.count), error \(rig.model.errorMessage ?? "-"))") }
        return sent
    }
    let spoken = "미션 두 사이트를 비교해서 보고서를 문서로 정리해 줘"
    do {
        let route = try CallCodingRig(preference: "codex")
        defer { route.close() }
        try require(route.model.callLineNeedsRouting(spoken) && WorkPlanSuggestion.shouldSuggest(spoken),
                    "the call routes the line and it is offered as a work plan")
    }

    for (panel, label) in [("메모 초안", "other words"), (spoken, "the same words"), ("", "nothing")] {
        let plan = try CallCodingRig(preference: "codex")
        defer { plan.close() }
        plan.model.draft = panel
        plan.model.sendRoutedCallLine(spoken)
        try require(plan.model.showWorkPlan && plan.model.draft == panel, "the plan offer opens and keeps the panel draft (\(label))")
        plan.model.answerWorkPlanInConversation()
        try require(plan.model.draft == panel, "대화로 답 keeps the panel draft right after the call (\(label), draft \(plan.model.draft))")
        let sent = try await answered(plan)
        try require(sent.prompt == spoken, "대화로 답 sends the call's words (\(label), sent \(sent.prompt))")
        try require(plan.model.draft == panel,
                    "the panel draft is unchanged after the send completed (\(label), draft \(plan.model.draft))")
        print("PASS: call-route-fix 대화로 답 on a call line's plan keeps the panel draft when it holds \(label)")
    }

    do {
        let composer = try CallCodingRig(preference: "codex")
        defer { composer.close() }
        composer.model.draft = spoken
        composer.model.send()
        try require(composer.model.showWorkPlan && composer.model.draft == spoken, "the composer's line opens the plan offer and stays until sent")
        composer.model.answerWorkPlanInConversation()
        let sent = try await answered(composer)
        try require(sent.prompt == spoken && composer.model.draft.isEmpty,
                    "a composer-origin 대화로 답 clears the composer after the send (draft \(composer.model.draft))")
        print("PASS: call-route-fix 대화로 답 on a composer line's plan clears the composer")
    }
}
