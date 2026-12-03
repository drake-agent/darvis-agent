import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor func renderDasks(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let haloAsk = DasksAsk(card: "everest.t-halo-8", text: "가족방 여행 안건: 정리자가 한 번 승인하면, 가족 각자에게 고칠 수 없는 결정 사본을 줄까요?",
                           options: [.init(key: "A", text: "v1에 넣기", effect: "proceed"), .init(key: "B", text: "출시 뒤로", effect: "cancel")],
                           rec: .init(key: "B", why: "v1에 넣으면 출시 범위가 늘어나요"),
                           request: .init(card: "everest.t-halo-8", ask: "k1", revision: 5,
                                          scope: "card: everest.t-halo-8\nrevision: 5\nask: k1\nkind: product\n가족방 여행 안건 결정 사본\nchoices: A=proceed / B=cancel / none=respec",
                                          choices: ["A", "B", "none"]))
    let turns = DasksTurns.turns(dasksRenderCards, asks: [haloAsk])
    let decision = turns.first { $0.decision != nil }!
    let answer = turns.first { $0.decision == nil && $0.boardAsk == nil && $0.kind == .decide }!
    let askTurn = turns.first { $0.boardAsk != nil }!
    let model = DarvisViewModel()
    var written: [String] = []

    func shot(_ name: String, _ view: some View, _ size: CGSize) async throws {
        try await agentSnapshot(AnyView(view), size: size, to: directory.appendingPathComponent("\(name).png"))
        written.append(name)
    }

    let wide = DasksTurnsModel(previewTurns: turns, focusedID: decision.id, answered: ["dash.t-old"])
    try await shot("chat-wide", AgentChatScreen(model: model, dasks: wide), AgentChatScreen.openSize)
    let wideOpen = DasksTurnsModel(previewTurns: turns, focusedID: decision.id, answered: ["dash.t-old"])
    wideOpen.listOpen = true
    try await shot("chat-wide-list", AgentChatScreen(model: model, dasks: wideOpen), AgentChatScreen.openSize)
    let narrow = DasksTurnsModel(previewTurns: turns, focusedID: answer.id)
    narrow.listOpen = true
    try await shot("chat-narrow-list", AgentChatScreen(model: model, dasks: narrow), CGSize(width: 520, height: 760))
    try await shot("chat-min-width", AgentChatScreen(model: model, dasks: narrow), CGSize(width: 420, height: 760))
    try await shot("list", DasksTurnPanel(model: wide, onBack: {}, onAskAll: {}).frame(width: 540, height: 560)
        .background(Color(red: 12 / 255, green: 14 / 255, blue: 26 / 255)), CGSize(width: 540, height: 560))
    try await shot("card-decision", DasksDecisionCard(model: wide, turn: decision).frame(width: 600).padding(20), CGSize(width: 640, height: 360))
    let drafting = DasksTurnsModel(previewTurns: turns, focusedID: answer.id)
    drafting.drafts[answer.id] = "문구만 고쳐"
    try await shot("card-answer", DasksDecisionCard(model: drafting, turn: answer).frame(width: 600).padding(20), CGSize(width: 640, height: 220))
    try await shot("card-ask", DasksDecisionCard(model: wide, turn: askTurn).frame(width: 600).padding(20), CGSize(width: 640, height: 420))
    let login = DasksTurnsModel(previewTurns: turns, focusedID: decision.id)
    login.needsLogin = true
    try await shot("card-login", DasksDecisionCard(model: login, turn: decision).frame(width: 600).padding(20), CGSize(width: 640, height: 360))

    let asking = DasksTurnsModel(previewTurns: turns, focusedID: decision.id, previewQuestions: dasksRenderQuestions)
    try await shot("questions", DasksTurnPanel(model: asking, onBack: {}, onAskAll: {}).frame(width: 540, height: 760)
        .background(Color(red: 12 / 255, green: 14 / 255, blue: 26 / 255)), CGSize(width: 540, height: 760))
    asking.openQuestions = [dasksRenderQuestions[0].key]
    try await shot("questions-bundle-open", DasksTurnPanel(model: asking, onBack: {}, onAskAll: {}).frame(width: 540, height: 900)
        .background(Color(red: 12 / 255, green: 14 / 255, blue: 26 / 255)), CGSize(width: 540, height: 900))
    let condition = DasksTurnsModel(previewTurns: DasksTurns.turns(dasksRenderCards + [dasksRenderConditionCard], asks: [haloAsk]),
                                    focusedID: decision.id, previewQuestions: [dasksRenderConditionQuestion] + dasksRenderQuestions)
    condition.answeringQuestion = dasksRenderConditionCard.id
    condition.drafts[dasksRenderConditionCard.id] = "다음 주 배포 뒤에"
    try await shot("questions-turn-card", DasksTurnPanel(model: condition, onBack: {}, onAskAll: {}).frame(width: 540, height: 900)
        .background(Color(red: 12 / 255, green: 14 / 255, blue: 26 / 255)), CGSize(width: 540, height: 900))
    let progress = DasksCardProgress(
        id: "ember.t-ember-apps-append-only-version-store", title: "Ember 앱: 지울 수 없는 판 저장소", status: "review",
        now: "PR 리뷰 끝, 머지 기다림", pr: "https://github.com/acme-ax/ax-svc-acme-team-workspace/pull/2580",
        result: "판 저장소 표 5개와 저장 함수, 감사 기록은 해시와 ID만.",
        activity: [
            .init(at: "2026-11-29T23:01:13+09:00", actor: "claude-code@macbook", action: "status", detail: "doing → review"),
            .init(at: "2026-11-29T22:40:02+09:00", actor: "codex@studio", action: "review", detail: "교차 리뷰 깨끗함"),
            .init(at: "2026-11-29T21:12:45+09:00", actor: "claude-code@macbook", action: "note", detail: "PR #2580 열림"),
            .init(at: "2026-11-29T18:00:23+09:00", actor: "claude-code@macbook", action: "spec", detail: ""),
        ])
    try await shot("questions-progress", DasksProgressSheet(model: asking, cardID: progress.id, preview: progress)
        .background(Color(nsColor: .windowBackgroundColor)), CGSize(width: 460, height: 420))
    print("DARVIS_DASKS_RENDER_OK \(written.joined(separator: " "))")
}

private func dasksRenderRequest(_ card: String, _ pr: Int) -> DasksDecisionRequest {
    DasksDecisionRequest(card: card, revision: 4, scope: "card: \(card)\nrevision: 4\nstatus: review\nasks: approve or reject\npr: https://github.com/acme-ax/ax-svc-acme-team-workspace/pull/\(pr)\n",
                         offered: ["approve", "reject"])
}

private let dasksRenderQuestions: [DasksQuestion] = [
    DasksQuestion(key: "9ea57bd07a240c84", text: "[머지 승인] Ember PR 3개를 #2580부터 순서대로 머지 (카드 3개)", ageDays: 3.99, bundle: true, cards: [
        DasksQuestionCard(id: "ember.t-ember-apps-append-only-version-store", title: "Ember 앱: 지울 수 없는 판 저장소",
                          pr: "https://github.com/acme-ax/ax-svc-acme-team-workspace/pull/2580", status: "review",
                          decisionRequest: dasksRenderRequest("ember.t-ember-apps-append-only-version-store", 2580)),
        DasksQuestionCard(id: "ember.t-ember-desktop-movable-resizable-window", title: "Ember 데스크톱: 움직이고 크기 바꾸는 창",
                          pr: "https://github.com/acme-ax/ax-svc-acme-team-workspace/pull/2581", status: "review",
                          decisionRequest: dasksRenderRequest("ember.t-ember-desktop-movable-resizable-window", 2581)),
        DasksQuestionCard(id: "ember.t-ember-desktop-free-desktop-with-default-w", title: "Ember 데스크톱: 기본 창이 있는 자유 화면",
                          pr: "https://github.com/acme-ax/ax-svc-acme-team-workspace/pull/2582", status: "review",
                          decisionRequest: dasksRenderRequest("ember.t-ember-desktop-free-desktop-with-default-w", 2582)),
    ]),
    DasksQuestion(key: "35847851533f7f8d", text: "[회사] PR 2799를 보고 머지해 주세요.", ageDays: 0.01, cards: [
        DasksQuestionCard(id: "ember.t-ember-renewal-one-typed-feature-flag-read", title: "Ember 정리: 웹 기능 플래그 읽기 하나로",
                          pr: "https://github.com/acme-ax/ax-svc-acme-team-workspace/pull/2799", status: "review",
                          decisionRequest: dasksRenderRequest("ember.t-ember-renewal-one-typed-feature-flag-read", 2799)),
    ]),
    DasksQuestion(key: "halo8", text: "[취향] 가족방 안건 결정 사본을 Halo v1에 넣을까요?", ageDays: 1.5, cards: [
        DasksQuestionCard(id: "everest.t-halo-8", title: "Halo 안건 결정 사본", status: "blocked-on-user", hasAlexAsk: true),
    ]),
]

private let dasksRenderConditionRequest = DasksDecisionRequest(
    card: "darvis.t-deploy-after-the-release", revision: 6,
    scope: "card: darvis.t-deploy-after-the-release\nrevision: 6\nstatus: blocked-on-user\nasks: approve or reject\n", offered: ["approve", "reject"])
private let dasksRenderConditionCard = DasksCard(
    id: "darvis.t-deploy-after-the-release", title: "deploy", titleKo: "Darvis 새 판 배포", status: "blocked-on-user",
    needsUser: "새 판을 오늘 배포할까요?", version: 6, updated: "2026-11-29T01:00:00Z", decisionRequest: dasksRenderConditionRequest)
private let dasksRenderConditionQuestion = DasksQuestion(key: "deploy6", text: "[결정] Darvis 새 판을 오늘 배포할까요?", ageDays: 0.2, cards: [
    DasksQuestionCard(id: dasksRenderConditionCard.id, title: "Darvis 새 판 배포", status: "blocked-on-user", decisionRequest: dasksRenderConditionRequest),
])

private let dasksRenderCards: [DasksCard] = [
    DasksCard(id: "shared.t-disk-cleanup-failing-5-paths", title: "disk cleanup", titleKo: "디스크 정리 실패: 경로 5개", status: "blocked-on-user",
              needsUser: "깨진 저장소 2곳(4.1GB)을 지워도 될까요? 승인해 주세요.", version: 3, updated: "2026-10-29T01:00:00Z"),
    DasksCard(id: "dash.t-polish-settings-and-appearance", title: "polish: Settings and Appearance", titleKo: "다듬기: 설정과 화면 모양",
              status: "review", needsUser: "PR 머지 OK", pr: "https://github.com/example-org/dash/pull/186", prSummary: "설정과 화면 모양을 다듬은 PR이에요.",
              version: 21, updated: "2026-11-01T01:00:00Z",
              decisionRequest: DasksDecisionRequest(card: "dash.t-polish-settings-and-appearance", revision: 21,
                                                    scope: "card: dash.t-polish-settings-and-appearance\nrevision: 21\nasks: approve or reject\n")),
    DasksCard(id: "dash.t-fix-the-mac-steps-on-the-erase-everythin", title: "Fix the Mac steps", titleKo: "모든 데이터 지우기 페이지의 Mac 안내 고치기",
              status: "blocked-on-user", needsUser: "Mac 안내 3곳이 실제 앱과 달라요. 문구만 고칠지, 앱도 바꿀지 골라 주세요.", version: 7, updated: "2026-10-30T01:00:00Z"),
    DasksCard(id: "everest.t-halo-8", title: "Halo", titleKo: "Halo 안건 결정 사본", status: "blocked-on-user", needsUser: "가족방 안건 결정 사본을 Halo v1에 넣을지 정해 주세요.",
              hasAlexAsk: true, version: 5, updated: "2026-10-19T01:00:00Z"),
    DasksCard(id: "one.t-one-memory-ci-in-two-tiers", title: "CI two tiers", titleKo: "one-memory CI 두 단계", status: "blocked-on-user",
              needsUser: "PR 검사가 19–22분이라 12분 목표를 못 맞춰요. 목표를 바꿀지, 테스트를 줄일지 정해 주세요.", version: 4, updated: "2026-11-02T01:00:00Z"),
    DasksCard(id: "shared.t-don-t-run-pr-code-directly", title: "runners", titleKo: "PR 코드를 셀프호스트 러너에서 바로 실행하지 않기", status: "blocked-on-user",
              needsUser: "machine-1·eve에서 `bash deploy/ci-runners/add-isolated-runners.sh`를 실행해 주세요.", version: 2, updated: "2026-10-28T01:00:00Z")
]
