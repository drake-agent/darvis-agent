import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
func renderCallWindow(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var written: [String] = []
    let scenes = CallRenderScene.all + CallRenderScene.heard + CallRenderScene.realtime + CallRenderScene.diagramExamples
    for scene in scenes {
        let image = try scene.render()
        let url = directory.appendingPathComponent("call-\(scene.name).png")
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw PanelCheckError.failed("\(scene.name) did not encode")
        }
        try png.write(to: url)
        written.append("\(url.lastPathComponent) \(image.width)×\(image.height)")
    }
    print("DARVIS_CALL_WINDOW_RENDER_OK: \(written.joined(separator: ", "))")
}

@MainActor
struct CallRenderScene {
    let name: String
    let build: () -> AnyView

    static let start = Date(timeIntervalSince1970: 1_791_440_000)

    static func model(_ tasks: [TaskRecord]) -> DarvisViewModel {
        let model = DarvisViewModel()
        model.isDemo = true
        model.tasks = tasks
        return model
    }

    static var heard: [CallRenderScene] {
        typealias Line = AddresseeGate.Line
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        let base: [Line] = [
            Line(text: "여보 저녁 뭐 먹을까?", state: .ignored(AddresseeReason.person), heardAt: at(5)),
            Line(text: "음… 파스타 괜찮은데", state: .ignored(AddresseeReason.otherVoice), heardAt: at(8)),
            Line(text: "근처 파스타집 찾아줘", state: .sent(AddresseeReason.toMe), heardAt: at(11)),
            Line(text: "걸어서 8분 안에 두 곳 있어요. 리뷰는 \u{201C}오스테리아 도우\u{201D}가 더 좋아요.", state: .reply, heardAt: at(14))
        ]
        let reply = { Self.model([Self.conversation("근처 파스타집 찾아줘", result: "걸어서 8분 안에 두 곳 있어요. 리뷰는 \u{201C}오스테리아 도우\u{201D}가 더 좋아요.",
                                                    status: .completed, seconds: 11)]) }
        func heardState(_ layout: CallLayout, _ lines: [Line], seconds: Double, face: DarvisCharacterState?, speaking: Bool = false) -> CallWindowState {
            let state = Self.state(layout, seconds: seconds, face: face, speaking: speaking)
            state.showsHeard = true
            state.heard = lines
            state.heardCount = lines.filter { $0.state != .reply }.count
            state.sentCount = lines.filter { if case .sent = $0.state { return true }; return false }.count
            return state
        }
        let room = Line(text: "오 거기 가봤어 맛있어", state: .ignored(AddresseeReason.person), heardAt: at(19))
        return [
            CallRenderScene(name: "16-heard-sent") { AnyView(window(reply(), heardState(.call, base, seconds: 16, face: .speaking, speaking: true))) },
            CallRenderScene(name: "17-heard-ignored-hover") {
                let state = heardState(.call, base + [room], seconds: 20, face: .idle)
                state.previewHeardHover = room.id
                state.aside = true
                state.asideAt = at(20)
                return AnyView(window(reply(), state))
            },
            CallRenderScene(name: "18-heard-judging") {
                let judging = Line(text: "아 근데 내일 회의가 몇 시였더라", state: .judging, heardAt: at(24))
                return AnyView(window(reply(), heardState(.call, base + [room, judging], seconds: 25, face: .listening)))
            },
            CallRenderScene(name: "19-heard-unsure") {
                let asking = Line(text: "아 근데 내일 회의가 몇 시였더라", state: .unsure(AddresseeReason.selfTalk), heardAt: at(24))
                return AnyView(window(reply(), heardState(.call, base + [room, asking], seconds: 26, face: .idle)))
            },
            CallRenderScene(name: "21-heard-long") {
                var lines = base + [room]
                for index in 0..<9 {
                    lines.append(Line(text: index.isMultiple(of: 3) ? "볼륨 좀 줄여줘" : "응 그래 그렇게 하자 \(index + 1)",
                                      state: index.isMultiple(of: 3) ? .sent(AddresseeReason.toMe) : .ignored(AddresseeReason.person),
                                      heardAt: at(Double(30 + index * 3))))
                }
                lines.append(Line(text: "아 근데 내일 회의가 몇 시였더라", state: .unsure(AddresseeReason.selfTalk), heardAt: at(60)))
                return AnyView(window(reply(), heardState(.call, lines, seconds: 61, face: .idle)))
            },
            CallRenderScene(name: "20-heard-work") {
                let task = working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", result: "네, 4단계로 할게요. 화면부터 볼게요.", status: .running,
                                   plan: planned(0, seconds: 32), steps: [])
                let lines = base + [Line(text: "장바구니 거 비교표로 만들어서 Numbers에 넣어줘", state: .sent(AddresseeReason.toMe), heardAt: at(30)),
                                    Line(text: "그거 금방 하겠다", state: .ignored(AddresseeReason.person), heardAt: at(33))]
                return AnyView(window(Self.model([task]), heardState(.work, lines, seconds: 34, face: .thinking)))
            }
        ]
    }

    static func state(_ layout: CallLayout, seconds: Double, face: DarvisCharacterState? = nil, speaking: Bool = false) -> CallWindowState {
        let state = CallWindowState()
        state.canvasViewMode = .engine
        state.onAgentMode = {}
        state.onRedline = {}
        state.onMoveCall = { _ in }
        state.onCanvas = { _ in }
        state.onCanvasPen = { _ in }
        state.layout = layout
        state.startedAt = start
        state.since = start
        state.frozenNow = start.addingTimeInterval(seconds)
        state.moment = "Safari · 쿠팡 장바구니"
        state.previewFace = face
        state.previewSpeaking = speaking
        return state
    }

    static func conversation(_ prompt: String, result: String?, status: TaskStatus, seconds: Double) -> TaskRecord {
        var record = TaskRecord(kind: .conversation, title: "대화", prompt: prompt, target: "Darvis", status: status,
                                result: result, createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds + 2))
        record.requestID = UUID()
        return record
    }

    static var realtime: [CallRenderScene] {
        let cases: [(String, XAIRealtimeState, DarvisCharacterState)] = [
            ("50-realtime-connecting", .connecting, .thinking),
            ("51-realtime-listening", .listening, .listening),
            ("52-realtime-needs-key", .needsKey, .idle),
            ("53-realtime-blocked", .blocked(reason: "HTTP 403"), .idle)]
            + [("54-realtime-reconnecting", .reconnecting(attempt: 1), .thinking)]
        return cases.map { name, value, face in
            CallRenderScene(name: name) {
                let state = Self.state(.call, seconds: 7, face: face)
                state.realtime = value
                state.onOpenVoiceSettings = {}
                return AnyView(window(Self.model([]), state))
            }
        }
    }

    static var all: [CallRenderScene] { [call, workStart, column, approval, done, morph(0.0, "6-morph-start"), morph(0.35, "7-morph-mid"),
                                    morph(0.7, "8-morph-late"), morph(1.0, "9-morph-end"), heldCard, canvasTurns, canvasApproval, canvasAskOpen, canvasBadge, canvasAgents, canvasDiagram, canvasSkeleton(filled: false), canvasSkeleton(filled: true), canvasPen, canvasEdges, canvasDetailAgent, canvasDetailPage, canvasPenText, chatCanvas, canvasApp, canvasLiveApp, canvasCode, canvasVariants(picked: false), canvasVariants(picked: true), canvasCompare, canvasBoards, canvasBoardsReopened, canvasRouteChips, canvasLayoutContext, canvasBrief,
                                    canvasDrawnArchitecture, canvasDrawnMockups, canvasTopBarIdle, canvasSinceLook, canvasDeliverables] + canvasGrids }

    static let heldCard = CallRenderScene(name: "61-held-card") {
        let send = CallVisible.makeSend(kind: .steer(jobID: "1", text: "그 PR 머지해줘"), jobs: [], nextID: "1", say: "1번에 머지하라고 할게요")
        let session = CallVisibleSession()
        session.present(.held(send), jobs: [], decidedAt: start, now: start)
        let state = Self.state(.call, seconds: 40, face: .listening)
        state.visible = session.face
        return AnyView(window(Self.model([]), state))
    }

    static let plan = ["쿠팡 장바구니 화면 읽기", "상품 6개 가격·종류 정리", "Numbers에 비교표 만들기", "제일 싼 SSD 짚어주기"]

    static func planned(_ current: Int, seconds: Double) -> ConversationPlan {
        ConversationPlan(title: "장바구니 비교표 만들기",
                         steps: plan.enumerated().map { index, text in
                             AgentPlanItem(text: text, status: index < current ? .completed : index == current ? .inProgress : .pending)
                         },
                         startedAt: start.addingTimeInterval(seconds))
    }

    static func step(_ tool: String, _ verb: String, _ target: String, _ result: String?, _ state: ConversationStep.State = .done,
                     thumbnail: Bool = false) -> ConversationStep {
        ConversationStep(tool: tool, verb: verb, target: target, result: result, state: state,
                         acts: ConversationStep.actingTools.contains(tool), thumbnail: thumbnail ? sampleThumbnail : nil)
    }

    static let sampleThumbnail: Data? = {
        let size = NSSize(width: 300, height: 168)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor(red: 0.965, green: 0.965, blue: 0.973, alpha: 1).setFill(); rect.fill()
            NSColor(red: 0.914, green: 0.914, blue: 0.933, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 300, height: 24).fill()
            for row in 0..<5 {
                NSColor.white.setFill()
                NSBezierPath(roundedRect: NSRect(x: 16, y: 36 + row * 26, width: 268, height: 20), xRadius: 4, yRadius: 4).fill()
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    }()

    static func working(_ prompt: String, result: String?, status: TaskStatus, plan: ConversationPlan?, steps: [ConversationStep],
                        approval: CodexApprovalRequest? = nil) -> TaskRecord {
        var record = conversation(prompt, result: result, status: status, seconds: 30)
        record.conversationPlan = plan
        record.conversationSteps = steps
        record.pendingApproval = approval
        if status == .completed { record.updatedAt = start.addingTimeInterval(74) }
        if status == .completed { record.answeredBy = AnswerSource(model: "gpt", requested: "gpt") }
        return record
    }

    static func window(_ model: DarvisViewModel, _ state: CallWindowState, backdrop: Bool = true) -> some View {
        let margin = CallShellMetrics.margin
        return CallShell(call: state, faceState: state.previewFace ?? .idle, color: DarvisCharacterColor.night) {
            CallWindowView(model: model, call: state, onMute: {}, onShareScreen: {}, onEnd: {}) {
                CallWorkPanel(model: model, call: state)
            }
        }
        .frame(width: state.cardWidth + 2 * margin, height: state.cardHeight + state.cardTop + margin)
        .background(backdrop ? Color(red: 0.11, green: 0.13, blue: 0.18) : .clear)
    }

    static func morph(_ progress: Double, _ name: String) -> CallRenderScene {
        CallRenderScene(name: name) {
            let model = Self.model([])
            let state = Self.state(.call, seconds: 0, face: .idle)
            state.previewHover = progress >= 1
            let screen = CGRect(x: 0, y: 0, width: 1280, height: 800), visible = CGRect(x: 0, y: 0, width: 1280, height: 770)
            let card = CallWindowController.cardFrame(layout: .call, screen: screen, visible: visible)
            let margin = CallShellMetrics.margin
            let cardTop = screen.maxY - card.maxY
            let window = CGRect(x: card.minX - margin, y: 0, width: card.width + 2 * margin, height: cardTop + card.height + margin)
            state.cardTop = cardTop
            state.morph = progress
            state.notchRect = CGRect(x: 540 - window.minX, y: 0, width: 200, height: 30)
            state.notchFaceRect = CGRect(x: 540 - window.minX + 10, y: 5, width: 20, height: 20)
            return AnyView(ZStack(alignment: .topLeading) {
                RadialGradient(colors: [Color(red: 0.23, green: 0.29, blue: 0.39), Color(red: 0.07, green: 0.08, blue: 0.11)],
                               center: UnitPoint(x: 0.7, y: 1.2), startRadius: 0, endRadius: 1100)
                HStack(spacing: 18) {
                    Text("Safari").fontWeight(.semibold); Text("파일"); Text("편집")
                    Spacer()
                    Text("10월 8일 (수) 오후 3:12")
                }
                .font(.system(size: 13)).foregroundStyle(Color(white: 0.9)).padding(.horizontal, 14)
                .frame(width: 1280, height: 30).background(Color.black.opacity(0.35))
                CallShell(call: state, faceState: .idle, color: DarvisCharacterColor.night) {
                    CallWindowView(model: model, call: state, onMute: {}, onShareScreen: {}, onEnd: {}) { CallWorkPanel(model: model, call: state) }
                }
                .frame(width: window.width, height: window.height)
                .offset(x: window.minX, y: window.minY)
            }
            .frame(width: 1280, height: 800, alignment: .topLeading)
            .clipped())
        }
    }

    static let call = CallRenderScene(name: "1-call") {
        let model = Self.model([Self.conversation("요즘 외장 SSD 뭐가 괜찮아?",
                                        result: "T7은 빠르고 튼튼해요. 지금 장바구니에 두 개 담겨 있네요 — 샌디스크가 1만 9천 원 싸요.",
                                        status: .running, seconds: 30)])
        let state = Self.state(.call, seconds: 42, face: .speaking, speaking: true)
        return AnyView(window(model, state))
    }

    static let workStart = CallRenderScene(name: "2-work-start") {
        let task = working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", result: "네, 4단계로 할게요. 화면부터 볼게요.", status: .running,
                           plan: planned(0, seconds: 32), steps: [])
        let state = Self.state(.work, seconds: 34, face: .thinking)
        return AnyView(window(Self.model([task]), state))
    }

    static let columnTask = working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", result: "상품 6개 읽는 중…", status: .running,
                                    plan: planned(1, seconds: 32), steps: [
                                        step("look_at_screen", "화면 보기", "", "화면 이미지 1440×900 픽셀이에요.", thumbnail: true),
                                        step("scroll", "스크롤 ↓ 1", "", "상품 6개 전부 보임"),
                                        step("read_lines", "읽기", "3–14줄", "6줄 · 가격 6개 · 종류 5개", .running)])

    static let column = CallRenderScene(name: "3-column-frame") {
        let state = Self.state(.column, seconds: 51, face: .thinking)
        return AnyView(DesktopStage(framed: true) { window(Self.model([columnTask]), state, backdrop: false) })
    }

    static let approval = CallRenderScene(name: "4-approval") {
        let request = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget,
                                           reason: "Darvis 대화에서 요청한 동작이에요.", expiresAt: start.addingTimeInterval(120))
        let task = working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", result: "Numbers에 새 문서를 만들어도 될까요? 말로 \u{201C}응 해줘\u{201D} 해도 돼요.",
                           status: .awaitingApproval, plan: planned(2, seconds: 32), steps: [
                            step("look_at_screen", "화면 보기", "", "화면 이미지 1440×900 픽셀이에요."),
                            step("read_lines", "읽기", "3–14줄", "6줄 · 가격 6개 · 종류 5개"),
                            step("open_any_app", "앱 열기", "Numbers", "Numbers 앱을 열었어요."),
                            step("press_element", "누르기", "Numbers · 새 문서", nil, .running)], approval: request)
        let state = Self.state(.column, seconds: 63, face: .needsYou)
        return AnyView(DesktopStage(framed: false) { window(Self.model([task]), state, backdrop: false) })
    }

    static let done = CallRenderScene(name: "5-done") {
        let task = working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘",
                           result: "다 했어요. Numbers에 표 넣었고, 제일 싼 SSD는 샌디스크 10만 9천 원이에요.", status: .completed,
                           plan: planned(4, seconds: 32), steps: [
                            step("read_lines", "읽기", "3–14줄", "6줄 · 가격 6개"),
                            step("approval", "확인", "앱 버튼 누르기: Numbers · 새 문서", "허락 받음 (이번만)"),
                            step("type_text", "입력", "212자 입력", "212자 입력했어요"),
                            step("press_element", "누르기", "Numbers · 붙여넣기", "표 붙여넣기 · 6행 × 3열")])
        let state = Self.state(.work, seconds: 76, face: .done)
        return AnyView(window(Self.model([task]), state))
    }

    func render() throws -> CGImage {
        let renderer = ImageRenderer(content: build().environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw PanelCheckError.failed("\(name) did not render") }
        return image
    }
}
