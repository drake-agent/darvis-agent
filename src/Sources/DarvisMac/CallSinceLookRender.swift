import SwiftUI
import DarvisCore
import DarvisUI

extension CallRenderScene {
    static let canvasSinceLook = CallRenderScene(name: "canvas-since-look") {
        let asked = conversation("로그인 화면을 애플 로그인 위주로 다시 짜줘", result: "Codex와 Claude에 나눠 맡겼어요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "LoginView 다시 짜기", prompt: "로그인 화면 다시 짜줘", target: "Codex", status: .completed,
                               result: "테스트 통과", createdAt: start.addingTimeInterval(14), updatedAt: start.addingTimeInterval(1400))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "LoginView.swift", added: 48, removed: 21, state: .done)]
        var claude = TaskRecord(kind: .claude, title: "키체인 이전 방식", prompt: "키체인 이전 방식 정해줘", target: "Claude Code",
                                status: .awaitingInput, createdAt: start.addingTimeInterval(16), updatedAt: start.addingTimeInterval(1500))
        claude.steps = [AgentStep(kind: .read, tool: "Read", detail: "Keychain.swift", added: 0, removed: 0, state: .done)]
        var expiry = TaskRecord(kind: .codex, title: "세션 만료 처리", prompt: "세션 만료 처리 넣어줘", target: "Codex", status: .running,
                                createdAt: start.addingTimeInterval(1600), updatedAt: start.addingTimeInterval(1650))
        expiry.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "Session.swift", added: 12, removed: 0, state: .running)]
        var oldDone = TaskRecord(kind: .codex, title: "온보딩 문구 검토", prompt: "온보딩 문구 봐줘", target: "Codex", status: .completed,
                                 result: "그대로", createdAt: start.addingTimeInterval(-600), updatedAt: start.addingTimeInterval(-300))
        oldDone.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "Onboarding.strings", added: 3, removed: 3, state: .done)]
        var board = CanvasBoard(name: "로그인 개편", folder: "/Users/alex/Projects/halo", createdAt: start.addingTimeInterval(-3600),
                                taskIDs: [oldDone.id, codex.id, claude.id, expiry.id])
        board.markSeen(start.addingTimeInterval(20))
        let state = Self.state(.canvas, seconds: 1700, face: .idle)
        state.canvas = true
        state.canvasBoard = board
        state.canvasBoards = [board]
        state.onBoardOpen = { _ in }; state.onBoardMake = {}; state.onBoardPrevious = {}
        state.canvasSince = CanvasSinceLook.make(board: board, jobs: [oldDone, codex, claude, expiry], pages: [], pictures: [:])
        return AnyView(window(Self.model([asked, oldDone, codex, claude, expiry]), state))
    }
}
