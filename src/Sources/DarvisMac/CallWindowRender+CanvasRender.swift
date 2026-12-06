import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
extension CallRenderScene {
    static let canvasBrief = CallRenderScene(name: "canvas-brief") {
        let asked = conversation("가계부 첫 화면 세 가지로 보여줘", result: "세 버전을 나란히 만들었어요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "가계부 첫 화면", prompt: "가계부 첫 화면 만들어줘", target: "Codex", status: .running,
                               createdAt: start.addingTimeInterval(14), updatedAt: start.addingTimeInterval(30))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "index.html", added: 80, removed: 4, state: .running)]
        var board = CanvasBoard(name: "가계부", folder: "/Users/alex/Projects/budget", taskIDs: [codex.id])
        var brief = CanvasBoardBrief()
        for line in ["합계를 맨 위에 둬", "B로", "카드형 목록은 두 줄까지만", "목록이 왜 이렇게 느려?"] { brief.note(line, target: "agent-\(codex.id)") }
        board.brief = brief
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        state.canvasBriefOpen = true
        state.canvasBoard = board
        state.canvasBoards = [board]
        state.onBoardOpen = { _ in }; state.onBoardMake = {}; state.onBoardPrevious = {}
        return AnyView(window(Self.model([asked, codex]), state))
    }

    static let canvasRouteChips = CallRenderScene(name: "canvas-route-chips") {
        let asked = conversation("가계부 앱 만들어서 보여줘", result: "Codex에 맡겼어요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "가계부 앱", prompt: "가계부 앱 만들어줘", target: "Codex", status: .completed,
                               result: "DARVIS-PREVIEW: http://localhost:5180\n작동해요.", createdAt: start.addingTimeInterval(14), updatedAt: start.addingTimeInterval(30))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "index.html", added: 120, removed: 0, state: .done)]
        var docs = TaskRecord(kind: .claude, title: "합계 문서", prompt: "합계 계산 문서로 정리해줘", target: "Claude Code", status: .running,
                              createdAt: start.addingTimeInterval(22), updatedAt: start.addingTimeInterval(30))
        docs.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "SUM.md", added: 12, removed: 0, state: .running)]
        let card = DasksCard(id: "darvis.t-login-copy", title: "로그인 문구 다듬기", status: "review", pr: "https://github.com/example-org/darvis/pull/700")
        var board = CanvasBoard(name: "가계부", folder: "/Users/alex/Projects/budget", taskIDs: [codex.id, docs.id], cardIDs: [card.id])
        board.drafts = [CanvasDraft(words: "아이콘도 나중에 바꿔야 돼", nodeID: "agent-\(codex.id)", createdAt: start)]
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        state.onOpenApp = { _ in }
        state.canvasBoard = board
        state.canvasBoards = [board]
        state.canvasBoardCards = [card]
        state.canvasMoves = ["card-\(card.id)": CGSize(width: 0, height: -380)]
        state.appShots[codex.id] = CallCanvasAppShot(image: AppPreviewRenderFixture.image(), failed: false)
        state.onBoardOpen = { _ in }; state.onBoardMake = {}; state.onBoardPrevious = {}
        state.onBatchApprove = {}; state.onBatchDecline = {}
        let at = start.addingTimeInterval(38)
        let agent = "agent-\(codex.id)", other = "agent-\(docs.id)", app = "app-\(codex.id)", cardNode = "card-\(card.id)"
        state.canvasRouteChips = [
            CanvasRouteChip(nodeID: agent, text: "2번에 이어서", at: at, anchor: CGPoint(x: 680, y: 32)),
            CanvasRouteChip(nodeID: cardNode, text: "카드 고치는 중", at: at, anchor: CGPoint(x: 340, y: 380)),
            CanvasRouteChip(nodeID: other, text: "새 작업 3번", at: at, anchor: CGPoint(x: 680, y: 274)),
            CanvasRouteChip(nodeID: app, text: "코드 찾는 중", at: at, anchor: CGPoint(x: 900, y: 32)),
            CanvasRouteChip(nodeID: agent, text: "초안 +1", at: at.addingTimeInterval(1), anchor: CGPoint(x: 680, y: 32)),
            CanvasRouteChip(nodeID: "turn-\(asked.id)", text: "대화", at: at, anchor: CGPoint(x: 300, y: 32)),
        ]
        return AnyView(window(Self.model([asked, codex, docs]), state))
    }

    static let canvasBoards = CallRenderScene(name: "canvas-boards") {
        let halo = "/Users/alex/Projects/halo", ember = "/Users/alex/Projects/ember"
        let asked = conversation("halo 로그인 화면 만들어줘", result: "Codex에 맡겼어요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "halo 로그인", prompt: "halo 로그인 화면 만들어줘", target: "Codex", status: .running,
                               createdAt: start.addingTimeInterval(14), updatedAt: start.addingTimeInterval(30))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "login.html", added: 64, removed: 0, state: .running)]
        let open = CanvasBoard(name: "halo 로그인", folder: halo, createdAt: start.addingTimeInterval(-3600), changedAt: start.addingTimeInterval(20),
                               taskIDs: [codex.id])
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        state.canvasBoard = open
        state.canvasBoards = [open,
                              CanvasBoard(name: "halo 알림", folder: halo, createdAt: start.addingTimeInterval(-7200), changedAt: start.addingTimeInterval(-600)),
                              CanvasBoard(name: "결제 화면", folder: ember, createdAt: start.addingTimeInterval(-86_400), changedAt: start.addingTimeInterval(-3600))]
        state.onBoardOpen = { _ in }; state.onBoardMake = {}; state.onBoardPrevious = {}
        return AnyView(window(Self.model([asked, codex]), state))
    }

    static let canvasBoardsReopened = CallRenderScene(name: "canvas-boards-reopened") {
        let halo = "/Users/alex/Projects/halo"
        var codex = TaskRecord(kind: .codex, title: "halo 알림", prompt: "알림 설정 화면 만들어줘", target: "Codex", status: .completed,
                               result: "알림 설정 화면을 만들었어요.", createdAt: start.addingTimeInterval(-86_000), updatedAt: start.addingTimeInterval(-85_000))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "alarm.html", added: 80, removed: 2, state: .done)]
        let gone = UUID()
        let board = CanvasBoard(name: "halo 알림", folder: halo, createdAt: start.addingTimeInterval(-90_000), changedAt: start.addingTimeInterval(-85_000),
                                taskIDs: [codex.id, gone], moves: ["app-\(codex.id)": .init(x: -380, y: 250)],
                                pictures: [codex.id: "http://localhost:5181", gone: "http://localhost:5182"])
        let state = Self.state(.canvas, seconds: 20, face: .idle)
        state.canvas = true
        state.onOpenApp = { _ in }
        state.canvasBoard = board
        state.canvasBoards = [board, CanvasBoard(name: "halo 로그인", folder: halo, createdAt: start.addingTimeInterval(-95_000))]
        state.canvasMoves = ["app-\(codex.id)": CGSize(width: -380, height: 250)]
        if let picture = AppPreviewRenderFixture.image() { state.canvasBoardPictures = [codex.id: picture, gone: picture] }
        state.canvasBoardNote = CallWindowController.notAllowedLine
        state.onBoardOpen = { _ in }; state.onBoardMake = {}; state.onBoardPrevious = {}
        return AnyView(window(Self.model([codex]), state))
    }

    static let canvasTurns = CallRenderScene(name: "canvas-turns") {
        let asked = conversation("오늘 남은 일 뭐 있어?", result: "세 개요. 4시 회의 전에 견적서부터 보내는 게 좋겠어요.", status: .completed, seconds: 10)
        let mail = conversation("견적서 메일 초안만 써 둬", result: "초안 써 뒀어요. 보내기 전에 한 번 봐 주세요.", status: .completed, seconds: 20)
        let task = working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", result: "네, 4단계로 할게요. 화면부터 볼게요.", status: .running,
                           plan: planned(1, seconds: 32), steps: [step("look_at_screen", "화면 보기", "", "화면 이미지 1440×900 픽셀이에요.")])
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        return AnyView(window(Self.model([asked, mail, task]), state))
    }

    static let canvasAgents = CallRenderScene(name: "canvas-agents") {
        let asked = conversation("README 오탈자 고치고 리뷰까지 맡겨줘", result: "Claude Code에 맡기고, 끝나면 Codex가 볼게요.", status: .completed, seconds: 10)
        var claude = TaskRecord(kind: .claude, title: "README 오탈자", prompt: "README 오탈자만 고쳐줘", target: "Claude Code", status: .running,
                                createdAt: start.addingTimeInterval(14), updatedAt: start.addingTimeInterval(30))
        claude.steps = [AgentStep(kind: .read, tool: "Read", detail: "README.md", state: .done),
                        AgentStep(kind: .search, tool: "Grep", detail: "teh ", state: .done),
                        AgentStep(kind: .edit, tool: "Edit", detail: "README.md", added: 3, removed: 3, state: .done),
                        AgentStep(kind: .run, tool: "Bash", detail: "swift build", state: .running)]
        var codex = TaskRecord(kind: .codex, title: "어제 PR 리뷰", prompt: "어제 PR 봐줘", target: "Codex", status: .completed,
                               createdAt: start.addingTimeInterval(12), updatedAt: start.addingTimeInterval(28))
        codex.steps = [AgentStep(kind: .read, tool: "read", detail: "CallCanvasView.swift", state: .done),
                       AgentStep(kind: .run, tool: "shell", detail: "git diff main", state: .done)]
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasPages = [LivePage(title: "SSD 비교표", kind: .note, blocks: [
            LiveBlock(key: "t", content: .table(header: ["제품", "가격", "속도"], rows: [["샌디스크 1TB", "10만 9천", "1050MB/s"], ["삼성 T7", "12만 4천", "1050MB/s"], ["WD My Passport", "11만 2천", "1050MB/s"]])),
            LiveBlock(key: "n", content: .markdown("제일 싼 건 **샌디스크**예요."))], created: start.addingTimeInterval(20), updated: start.addingTimeInterval(25))]
        return AnyView(window(Self.model([asked, claude, codex]), state))
    }

    static let canvasCode = CallRenderScene(name: "canvas-code") {
        let asked = conversation("가계부 앱 만들어서 보여줘", result: "Codex에 맡겼어요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "가계부 앱", prompt: "가계부 앱 만들어줘", target: "Codex", status: .completed,
                               result: "DARVIS-PREVIEW: http://localhost:5180\n작동해요.", createdAt: start.addingTimeInterval(14),
                               updatedAt: start.addingTimeInterval(36))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "index.html", added: 120, removed: 0, state: .done)]
        var trace = TaskRecord(kind: .codex, title: "코드 찾기", prompt: "어디서 나와?", target: "Codex", status: .completed,
                               createdAt: start.addingTimeInterval(38), updatedAt: start.addingTimeInterval(40))
        trace.traceOf = codex.id
        trace.agentMode = .review
        trace.codeTrace = [CodeTraceSnippet(path: "src/summary.js", line: 14, start: 9, snippet: [
            "export function summary(rows) {", "  const spent = rows.filter(r => r.kind === 'out')", "  const total = spent",
            "    .map(r => r.amount)", "    .reduce((a, b) => a + b, 0)", "  return `이번 달 합계 · ${won(total)}`",
            "}", "", "function won(n) {", "  return n.toLocaleString('ko-KR') + '원'", "}", ""].joined(separator: "\n"),
            why: "지출 줄만 더해서 합계 문구를 만들어요. 수입 줄은 빠져요.")]
        let state = Self.state(.canvas, seconds: 42, face: .idle)
        state.canvas = true
        state.onOpenApp = { _ in }
        state.appShots[codex.id] = CallCanvasAppShot(image: AppPreviewRenderFixture.image(), failed: false)
        state.canvasMoves = ["app-\(codex.id)": CGSize(width: -680, height: 248)]
        state.canvasPen.on = true
        let loop = (0...40).map { step -> CGPoint in
            let angle = Double(step) / 40 * 2 * .pi
            return CGPoint(x: 190 + 150 * cos(angle), y: 382 + 28 * sin(angle))
        }
        state.canvasPen.strokes = [CallCanvasPenState.Stroke(id: UUID(), points: loop, mark: UUID(), fadeFrom: nil)]
        return AnyView(window(Self.model([asked, codex, trace]), state))
    }

    static let canvasApp = CallRenderScene(name: "canvas-app") {
        let asked = conversation("가계부 앱 만들어서 보여줘", result: "Codex에 맡겼어요. 다 되면 캔버스에 화면이 떠요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "가계부 앱", prompt: "가계부 앱 만들어줘", target: "Codex", status: .completed,
                               result: "DARVIS-PREVIEW: http://localhost:5180\n작동해요. 합계가 맞아요.", createdAt: start.addingTimeInterval(14),
                               updatedAt: start.addingTimeInterval(36))
        codex.narration = "작동해요. 합계가 맞아요. 지출을 넣으면 위의 합계가 바로 바뀌어요."
        codex.crossReview = CrossReviewState(state: .findings, updatedAt: start.addingTimeInterval(38))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "index.html", added: 120, removed: 0, state: .done),
                       AgentStep(kind: .run, tool: "shell", detail: "python3 -m http.server 5180", state: .done)]
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        state.onOpenApp = { _ in }
        state.appShots[codex.id] = CallCanvasAppShot(image: AppPreviewRenderFixture.image(), failed: false)
        state.canvasMoves = ["app-\(codex.id)": CGSize(width: -380, height: 250)]
        return AnyView(window(Self.model([asked, codex]), state))
    }

    static func canvasVariants(picked: Bool) -> CallRenderScene {
        CallRenderScene(name: picked ? "canvas-variants-picked" : "canvas-variants") {
            let asked = conversation("가계부 첫 화면 세 가지로 보여줘", result: "세 버전을 나란히 만들고 있어요.", status: .completed, seconds: 10)
            let group = UUID()
            func version(_ letter: String, _ angle: String, status: TaskStatus, result: String?, state: CodingVariant.State) -> TaskRecord {
                var task = TaskRecord(kind: .codex, title: "가계부 첫 화면", prompt: "가계부 첫 화면\n\n버전 \(letter)/3: \(angle)", target: "Codex",
                                      status: status, result: result, createdAt: start.addingTimeInterval(14 + Double(letter.unicodeScalars.first!.value % 4)),
                                      updatedAt: start.addingTimeInterval(36))
                task.codingVariant = CodingVariant(group: group, letter: letter, count: 3, state: state)
                task.agentMode = .build
                task.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "index.html", added: 80, removed: 4, state: .done),
                              AgentStep(kind: .run, tool: "shell", detail: "open index.html", state: status.isTerminal ? .done : .running)]
                return task
            }
            let a = version("A", "표 한 장", status: .completed, result: "DARVIS-PREVIEW: http://localhost:5181\n표 한 장에 다 넣었어요.",
                            state: picked ? .folded : .open)
            let b = version("B", "카드형 목록", status: .completed, result: "DARVIS-PREVIEW: http://localhost:5182\n카드형으로 나눴어요.",
                            state: picked ? .picked : .open)
            let c = version("C", "차트 먼저", status: .running, result: nil, state: picked ? .folded : .open)
            let state = Self.state(.canvas, seconds: 40, face: .idle)
            state.canvas = true
            state.onOpenApp = { _ in }
            for task in [a, b] { state.appShots[task.id] = CallCanvasAppShot(image: AppPreviewRenderFixture.image(), failed: false) }
            return AnyView(window(Self.model([asked, a, b, c]), state))
        }
    }

    static let canvasDiagram = CallRenderScene(name: "canvas-diagram") {
        let asked = conversation("Dasks 카드 현황 대시보드 만들어줘", result: "이렇게 만들게요. 구조도를 봐 주세요.", status: .completed, seconds: 10)
        var claude = TaskRecord(kind: .claude, title: "진행 카드 수", prompt: "진행 카드 수 위젯 만들기", target: "Claude Code", status: .running,
                                createdAt: start.addingTimeInterval(18), updatedAt: start.addingTimeInterval(30))
        claude.canvasBox = "counts"
        claude.steps = [AgentStep(kind: .read, tool: "Read", detail: "BoardClient.swift", state: .done),
                        AgentStep(kind: .edit, tool: "Edit", detail: "CountsView.swift", added: 24, removed: 0, state: .running)]
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasDiagram = CanvasDiagram(groups: [.init(id: "data", label: "데이터"), .init(id: "ui", label: "화면"), .init(id: "ops", label: "운영")],
            boxes: [.init(id: "board-api", label: "Dasks 보드 API", group: "data", kind: "api"), .init(id: "cards", label: "카드 읽기", group: "data"),
                    .init(id: "counts", label: "진행 카드 수", group: "data"), .init(id: "chart", label: "차트", group: "ui"),
                    .init(id: "page", label: "대시보드 화면", group: "ui", kind: "page"), .init(id: "refresh", label: "1분마다 새로 고침", group: "ops")],
            edges: [.init(from: "board-api", to: "cards", label: "JSON"), .init(from: "cards", to: "counts"), .init(from: "counts", to: "chart"),
                    .init(from: "chart", to: "page"), .init(from: "refresh", to: "board-api", label: "1분")])
        return AnyView(window(Self.model([asked, claude]), state))
    }

    static func botDrawing(_ name: String, said: String, result: String?, status: TaskStatus, seconds: Double)
        -> (turn: TaskRecord, author: CanvasAuthor, profile: BotProfile) {
        let profile = BotProfile(id: UUID(uuidString: name == "설계자" ? "6A0B1C2D-0000-4000-8000-0000000000A1" : "6A0B1C2D-0000-4000-8000-0000000000B2")!, name: name)
        let bot = BotReference(namespace: UUID(uuidString: "6A0B1C2D-0000-4000-8000-000000000001")!, botID: profile.id)
        var turn = conversation(said, result: result, status: status, seconds: seconds)
        turn.botReference = bot
        return (turn, CanvasAuthor(bot: bot, name: name), profile)
    }

    static let canvasDrawnArchitecture = CallRenderScene(name: "canvas-drawn-architecture") {
        let asked = conversation("로그인 새로 만들자. 설계자한테 구조 그려 달라고 해", result: "설계자가 그리고 있어요.", status: .completed, seconds: 10)
        let architect = botDrawing("설계자", said: "로그인 구조 그려줘", result: "앱에서 인증 API, 그 뒤에 사용자 DB와 세션 캐시를 둘게요.",
                                   status: .running, seconds: 14)
        let by = architect.author
        var diagram = CanvasDiagram(groups: [.init(id: "client", label: "앱", author: by), .init(id: "server", label: "서버", author: by)],
            boxes: [.init(id: "login", label: "로그인 화면", group: "client", kind: "page", author: by),
                    .init(id: "auth", label: "인증 API", group: "server", kind: "api", author: by),
                    .init(id: "users", label: "사용자 DB", group: "server", author: by),
                    .init(id: "session", label: "세션 캐시", group: "server", author: by)],
            edges: [.init(from: "login", to: "auth", label: "HTTPS", author: by), .init(from: "auth", to: "users", author: by),
                    .init(from: "auth", to: "session", label: "토큰", author: by)])
        diagram.marks = [.init(bot: by.bot, turn: architect.turn.id, box: "session")]
        let model = Self.model([asked, architect.turn])
        try? model.callJobs.saveBotProfile(architect.profile)
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasDiagram = diagram
        return AnyView(window(model, state))
    }

    static let canvasDrawnMockups = CallRenderScene(name: "canvas-drawn-mockups") {
        let asked = conversation("로그인 화면 시안 두 개 만들어서 비교해 줘", result: "디자이너가 시안을 놓고 있어요.", status: .completed, seconds: 10)
        let designer = botDrawing("디자이너", said: "시안 A, B 나란히 놓아 줘", result: "B는 버튼이 커서 누르기 쉬워요.", status: .running, seconds: 30)
        func build(_ letter: String, at seconds: Double) -> TaskRecord {
            var job = TaskRecord(kind: .claude, title: "로그인 시안 \(letter)", prompt: "로그인 화면 시안 \(letter)", target: "Claude Code", status: .completed,
                                 createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds + 14))
            job.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "LoginView\(letter).swift", added: 42, removed: 0, state: .done)]
            return job
        }
        let a = build("A", at: 12), b = build("B", at: 13)
        let by = designer.author
        var diagram = CanvasDiagram(boxes: [
            .init(id: "mock-a", label: "시안 A", author: by, style: .frame, frame: CanvasGraph.agentID(a.id)),
            .init(id: "mock-b", label: "시안 B", author: by, style: .frame, frame: CanvasGraph.agentID(b.id)),
            .init(id: "why", label: "B는 버튼이 커서 누르기 쉬워요", author: by, style: .note)])
        diagram.marks = [.init(bot: by.bot, turn: designer.turn.id, box: "why")]
        let model = Self.model([asked, a, b, designer.turn])
        try? model.callJobs.saveBotProfile(designer.profile)
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasDiagram = diagram
        return AnyView(window(model, state))
    }

    static let canvasPen = CallRenderScene(name: "canvas-pen") {
        let asked = conversation("로그인 버그 Codex한테 맡겨줘", result: "Codex에 맡겼어요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "로그인 버그 고치기", prompt: "로그인 버그 고쳐줘", target: "Codex", status: .completed,
                               createdAt: start.addingTimeInterval(12), updatedAt: start.addingTimeInterval(28))
        codex.steps = [AgentStep(kind: .read, tool: "read", detail: "LoginView.swift", state: .done),
                       AgentStep(kind: .edit, tool: "apply_patch", detail: "LoginView.swift", added: 4, removed: 1, state: .done)]
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasPen.on = true
        let loop = (0...40).map { step -> CGPoint in
            let angle = Double(step) / 40 * 2 * .pi
            return CGPoint(x: 520 + 200 * cos(angle), y: 140 + 120 * sin(angle))
        }
        state.canvasPen.strokes = [CallCanvasPenState.Stroke(id: UUID(), points: loop, mark: UUID(), fadeFrom: nil)]
        return AnyView(window(Self.model([asked, codex]), state))
    }

    static func edgeWork() -> (tasks: [TaskRecord], pages: [LivePage]) {
        var asked = conversation("로그인 버그 고치고 다음 할 일 계획도 짜줘", result: "Claude Code가 고치고, Codex가 계획을 짤게요.", status: .completed, seconds: 10)
        asked.updatedAt = start.addingTimeInterval(13)
        var build = TaskRecord(kind: .claude, title: "로그인 버그", prompt: "로그인 버그 고쳐줘", target: "Claude Code", status: .completed,
                               createdAt: start.addingTimeInterval(12), updatedAt: start.addingTimeInterval(30))
        build.dispatchedBy = asked.id
        build.steps = [AgentStep(kind: .read, tool: "Read", detail: "LoginView.swift", state: .done),
                       AgentStep(kind: .edit, tool: "Edit", detail: "LoginView.swift", added: 6, removed: 2, state: .done),
                       AgentStep(kind: .run, tool: "Bash", detail: "swift test", state: .done)]
        var plan = TaskRecord(kind: .codex, title: "다음 할 일 계획", prompt: "계획 짜줘", target: "Codex", status: .completed,
                              createdAt: start.addingTimeInterval(12.5), updatedAt: start.addingTimeInterval(26))
        plan.dispatchedBy = asked.id
        plan.steps = [AgentStep(kind: .read, tool: "read", detail: "README.md", state: .done)]
        var review = TaskRecord(kind: .codex, title: "교차 리뷰", prompt: "리뷰", target: "Codex", status: .running,
                                createdAt: start.addingTimeInterval(31), updatedAt: start.addingTimeInterval(38))
        review.reviewOf = build.id
        review.steps = [AgentStep(kind: .run, tool: "shell", detail: "git diff main", state: .done),
                        AgentStep(kind: .read, tool: "read", detail: "LoginView.swift", state: .running)]
        let page = LivePage(title: "계획 메모", kind: .note, blocks: [LiveBlock(key: "n", content: .markdown("1. 로그인 테스트\n2. 오류 문구 정리"))],
                            created: start.addingTimeInterval(12.8), updated: start.addingTimeInterval(12.8))
        return ([asked, build, plan, review], [page])
    }

    static let canvasEdges = CallRenderScene(name: "canvas-edges") {
        let work = edgeWork()
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasPages = work.pages
        return AnyView(window(Self.model(work.tasks), state))
    }

    static let canvasTopBarIdle = CallRenderScene(name: "canvas-top-bar-idle") {
        let done = conversation("오늘 일정 알려줘", result: "오후 3시에 회의 하나 있어요.", status: .completed, seconds: 10)
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        return AnyView(window(Self.model([done]), state))
    }

    static let chatCanvas = CallRenderScene(name: "chat-canvas") {
        let work = edgeWork()
        let room = AgentRoomStore()
        room.showsCanvas = true
        let pages = work.pages
        return AnyView(AgentChatScreen(model: Self.model(work.tasks), dasks: DasksTurnsModel(previewTurns: []), room: room, canvasViewMode: .engine, pages: { pages })
            .frame(width: AgentChatScreen.openSize.width, height: AgentChatScreen.openSize.height))
    }

    static func compareWork() -> [TaskRecord] {
        var asked = conversation("@디자이너 @설계자 @리뷰어 로그인 화면 어떻게 바꿀지 비교해 줘", result: "세 봇에게 같은 질문을 보냈어요.", status: .completed, seconds: 10)
        asked.updatedAt = start.addingTimeInterval(12)
        let group = UUID(), question = "로그인 화면을 어떻게 바꾸면 좋을까?"
        let bots: [(String, TaskKind, String)] = [
            ("디자이너", .codex, "버튼을 키우고 입력 칸을 하나로 합쳐요. 비밀번호 보기 토글을 넣어요."),
            ("설계자", .claude, "로그인 상태를 한 곳에서 관리하게 나누고, 오류 문구를 서버 코드별로 정리했어요. 테스트 6개 통과."),
            ("리뷰어", .codex, "지금 화면은 오류가 나면 입력이 지워져요. 그 부분만 고치면 충분해요.")]
        let synthesis = "B가 구조와 테스트까지 갖춰서 추천해요. A는 화면만, C는 버그 하나만 다뤄요."
        return [asked] + bots.enumerated().map { slot, bot in
            var task = TaskRecord(kind: bot.1, title: "로그인 화면 비교", prompt: question, target: bot.1 == .claude ? "Claude Code" : "Codex",
                                  status: .completed, result: bot.2, createdAt: start.addingTimeInterval(12 + Double(slot)),
                                  updatedAt: start.addingTimeInterval(30 + Double(slot)))
            task.dispatchedBy = asked.id
            task.agentMode = .plan
            task.agentOutcome = .succeeded
            task.compare = CompareMark(group: group, slot: slot, size: 3, question: question, bot: bot.0)
            task.compareOutcome = CompareOutcome(synthesis: synthesis, recommended: 1, summarizedAt: start.addingTimeInterval(36))
            return task
        }
    }

    static let canvasCompare = CallRenderScene(name: "canvas-compare") {
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        return AnyView(window(Self.model(compareWork()), state))
    }

    static let canvasBadge = CallRenderScene(name: "canvas-badge") {
        let first = conversation("견적서 메일 초안만 써 둬", result: nil, status: .running, seconds: 10)
        let second = conversation("내일 회의 자료 찾아줘", result: nil, status: .running, seconds: 20)
        return AnyView(window(Self.model([first, second]), Self.state(.call, seconds: 25, face: .thinking)))
    }

    static let canvasApproval = CallRenderScene(name: "canvas-approval") {
        let state = Self.state(.canvas, seconds: 63, face: .needsYou)
        state.canvas = true
        return AnyView(window(Self.model([canvasApprovalTask(expires: start.addingTimeInterval(120))]), state))
    }

    static let canvasDeliverables = CallRenderScene(name: "canvas-deliverables") {
        var build = TaskRecord(kind: .codex, title: "결제 화면 개편", prompt: "결제 화면 개편해줘", target: "Codex", status: .completed,
                               result: "결제 화면을 정리했어요.", createdAt: start.addingTimeInterval(10), updatedAt: start.addingTimeInterval(26))
        build.workReceipt = WorkReceipt(count: 3, added: 64, removed: 18, paths: ["Pay.swift"], whole: true)
        var review = TaskRecord(kind: .claude, title: "결제 화면 리뷰", prompt: "리뷰", target: "Claude Code", status: .completed,
                                createdAt: start.addingTimeInterval(27), updatedAt: start.addingTimeInterval(33))
        review.reviewOf = build.id
        var followUp = TaskRecord(kind: .codex, title: "테스트 확인", prompt: "테스트", target: "Codex", status: .awaitingApproval,
                                  createdAt: start.addingTimeInterval(34), updatedAt: start.addingTimeInterval(38))
        followUp.parentTaskID = build.id
        followUp.pendingApproval = CodexApprovalRequest(kind: .command, command: "swift test", cwd: "/Users/alex/Projects/darvis",
                                                        reason: "결제 테스트 실행 확인", expiresAt: start.addingTimeInterval(180))
        var running = TaskRecord(kind: .claude, title: "설정 검색 개선", prompt: "개선", target: "Claude Code", status: .running,
                                 createdAt: start.addingTimeInterval(15), updatedAt: start.addingTimeInterval(36))
        running.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "SettingsSidebar.swift", state: .running)]
        var quiet = TaskRecord(kind: .codex, title: "오타 정리", prompt: "정리", target: "Codex", status: .completed,
                               createdAt: start.addingTimeInterval(12), updatedAt: start.addingTimeInterval(20))
        quiet.attention = AttentionVerdict(kind: .quiet, judgedAt: start.addingTimeInterval(21))
        let state = Self.state(.canvas, seconds: 40, face: .needsYou)
        state.canvas = true
        state.canvasViewMode = .deliverables
        return AnyView(window(Self.model([build, review, followUp, running, quiet]), state))
    }
}
