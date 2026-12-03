import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
func renderCallLite(to directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var written: [String] = []
    try CallPillRenderScene.answerChecks()
    for scene in CallPillRenderScene.all {
        let renderer = ImageRenderer(content: scene.build().environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw PanelCheckError.failed("\(scene.name) did not render") }
        let url = directory.appendingPathComponent("lite-\(scene.name).png")
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw PanelCheckError.failed("\(scene.name) did not encode")
        }
        try png.write(to: url)
        written.append("\(url.lastPathComponent) \(image.width)×\(image.height)")
    }
    print("DARVIS_CALL_LITE_RENDER_OK: \(written.joined(separator: ", "))")
}

@MainActor
struct CallPillRenderScene {
    let name: String
    let build: () -> AnyView

    static let start = CallRenderScene.start

    static let voice: [Double] = (0..<CallPillMetrics.bars).map { index in
        let x = Double(index) / Double(CallPillMetrics.bars - 1)
        guard x > 0.18 else { return 0 }
        return max(0, min(1, 0.25 + 0.55 * abs(sin(Double(index) * 1.27)) * (0.4 + 0.6 * sin(.pi * x))))
    }
    static let trailing: [Double] = Array(repeating: 0, count: CallPillMetrics.bars - 5) + [0.15, 0.35, 0.55, 0.42, 0.3]

    static func state(card: CallLiteCard = .none, seconds: Double, face: DarvisCharacterState, speaking: Bool = false,
                      levels: [Double]? = nil, island: Bool = true) -> CallWindowState {
        let state = CallWindowState()
        state.onRedline = {}
        state.onMoveCall = { _ in }
        state.lite = true
        state.layout = .pill
        state.liteCard = card
        state.liteIsland = island
        state.liteNotch = CGSize(width: notchWidth, height: menuBar)
        state.startedAt = start
        state.since = start
        state.frozenNow = start.addingTimeInterval(seconds)
        state.previewFace = face
        state.previewSpeaking = speaking
        state.previewLevels = levels ?? Array(repeating: 0, count: CallPillMetrics.bars)
        state.micLive = true
        return state
    }

    static func talk() -> (DarvisViewModel, [UUID: Date]) {
        let first = CallRenderScene.conversation("오늘 남은 일 뭐 있어?", result: "세 개요. 4시 회의 전에 견적서부터 보내는 게 좋겠어요.",
                                                 status: .completed, seconds: 3)
        let second = CallRenderScene.conversation("견적서 초안 열어줘", result: "열었어요. 금액 칸만 비어 있어요.", status: .completed, seconds: 14)
        let third = CallRenderScene.conversation("금액은 지난번이랑 같게 채워 줘", result: "네, 지난달 견적서 기준으로 280만 원을 넣고 있어요",
                                                 status: .running, seconds: 27)
        let seen = [first.id: start.addingTimeInterval(5), second.id: start.addingTimeInterval(16), third.id: start.addingTimeInterval(29)]
        return (CallRenderScene.model([first, second, third]), seen)
    }

    static var all: [CallPillRenderScene] {
        [
            CallPillRenderScene(name: "1-pill-idle") {
                AnyView(stage(CallRenderScene.model([]), state(seconds: 2, face: .idle)))
            },
            CallPillRenderScene(name: "2-pill-listening") {
                AnyView(stage(CallRenderScene.model([]), state(seconds: 4, face: .listening, levels: voice)))
            },
            CallPillRenderScene(name: "3-settings") {
                AnyView(stage(CallRenderScene.model([]), state(card: .settings, seconds: 9, face: .listening, levels: voice)))
            },
            CallPillRenderScene(name: "4-transcript") {
                let (model, seen) = talk()
                let state = state(card: .transcript, seconds: 31, face: .speaking, speaking: true, levels: voice)
                state.answerSeen = seen
                return AnyView(stage(model, state))
            },
            CallPillRenderScene(name: "5-muted") {
                let state = state(seconds: 40, face: .idle, levels: trailing)
                state.mic = .muted
                return AnyView(stage(CallRenderScene.model([]), state))
            },
            CallPillRenderScene(name: "6-opening") {
                let state = state(seconds: 0, face: .listening, levels: voice)
                state.morph = 0.5
                return AnyView(stage(CallRenderScene.model([]), state))
            },
            CallPillRenderScene(name: "7-light-wallpaper-settings") {
                AnyView(stage(CallRenderScene.model([]), state(card: .settings, seconds: 9, face: .idle, levels: trailing), light: true))
            },
            CallPillRenderScene(name: "8-no-notch-pill") {
                AnyView(stage(CallRenderScene.model([]), state(seconds: 4, face: .listening, levels: voice, island: false), notched: false))
            },
            CallPillRenderScene(name: "9-no-notch-transcript") {
                let (model, seen) = talk()
                let state = state(card: .transcript, seconds: 31, face: .speaking, speaking: true, levels: voice, island: false)
                state.answerSeen = seen
                return AnyView(stage(model, state, notched: false))
            }
        ] + answerScenes.map { name, fixture in
            CallPillRenderScene(name: name) {
                let (tasks, pages, seconds) = fixture()
                return AnyView(stage(CallRenderScene.model(tasks), answerState(tasks: tasks, pages: pages, seconds: seconds)))
            }
        }
    }

    static func answerState(tasks: [TaskRecord], pages: [LivePage], seconds: Double) -> CallWindowState {
        let state = state(card: .answer, seconds: seconds, face: .idle, levels: trailing)
        state.canvasPages = pages
        let content = CallLiteAnswer.content(tasks: tasks, pages: pages, since: start, sticky: nil)
        state.liteAnswerTurn = content?.turn
        state.liteAnswerHeight = CallLiteAnswer.height(content)
        return state
    }

    static func ssdPage(rows: Int, at seconds: Double) -> LivePage {
        let products = ["샌디스크 1TB", "삼성 T7", "WD My Passport", "씨게이트 One Touch", "크루셜 X9", "LaCie Rugged"]
        let body = (0..<rows).map { index in
            [products[index % products.count], "\(10 + index)만 \(index % 10)천", "\(1050 - 50 * (index % 4))MB/s"]
        }
        return LivePage(title: rows > CallLiteAnswer.maxRows ? "외장 SSD 12종 비교" : "SSD 비교표", kind: .note,
                        blocks: [LiveBlock(key: "t", content: .table(header: ["제품", "가격", "속도"], rows: body))],
                        created: start.addingTimeInterval(seconds), updated: start.addingTimeInterval(seconds))
    }

    static func asking(_ prompt: String, progress: String, seconds: Double) -> TaskRecord {
        var record = CallRenderScene.conversation(prompt, result: nil, status: .awaitingApproval, seconds: seconds)
        var approval = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Mail · 보내기", cwd: CallApproval.screenTarget, reason: "견적서 메일")
        approval.proposalDigest = String(repeating: "ab", count: 32)
        record.pendingApproval = approval
        record.progress = progress
        return record
    }

    static let answerScenes: [(String, () -> ([TaskRecord], [LivePage], Double))] = [
        ("10-answer-text", {
            let turn = CallRenderScene.conversation("내일 날씨 어때?", result: "내일은 맑고 낮 최고 18도예요. 오후에 바람이 조금 불어요.",
                                                    status: .completed, seconds: 4)
            return ([turn], [], 9)
        }),
        ("10-answer-table", {
            let first = CallRenderScene.conversation("외장 SSD 찾아줘", result: "세 개 골랐어요.", status: .completed, seconds: 3)
            let turn = CallRenderScene.conversation("제일 싼 거 뭐야?", result: "샌디스크가 제일 싸요. 표로 정리했어요.", status: .completed, seconds: 14)
            return ([first, turn], [ssdPage(rows: 3, at: 15)], 20)
        }),
        ("10-answer-md-table", {
            let first = CallRenderScene.conversation("외장 SSD 찾아줘", result: "세 개 골랐어요.", status: .completed, seconds: 3)
            let turn = CallRenderScene.conversation("제일 싼 거 뭐야?", result: "샌디스크가 제일 싸요. 표로 정리했어요.", status: .completed, seconds: 14)
            let markdown = "## SSD 비교\n\n| 제품 | 가격 | 속도 |\n|---|---:|---|\n| **샌디스크** | 9만 | 1050MB/s |\n"
                + "| 삼성 T7 | 10만 5천 | 1050MB/s |\n| WD | 9만 9천 | 1000MB/s |"
            let page = LivePage(title: "SSD 비교", kind: .note, blocks: [LiveBlock(key: "m", content: .markdown(markdown))],
                                created: start.addingTimeInterval(15), updated: start.addingTimeInterval(15))
            return ([first, turn], [page], 20)
        }),
        ("10-answer-page-chip", {
            let turn = CallRenderScene.conversation("외장 SSD 다 비교해줘", result: "12개 중 샌디스크가 가격 대비 제일 나아요. 페이지에 정리했어요.",
                                                    status: .completed, seconds: 4)
            return ([turn], [ssdPage(rows: 12, at: 5)], 12)
        }),
        ("10-answer-approval", {
            let turn = asking("견적서 메일 보내줘", progress: "김 대리에게 견적서 메일을 보낼게요. 첨부는 견적서 한 개예요.", seconds: 4)
            return ([turn], [], 8)
        })
    ]

    static func answerChecks() throws {
        func content(_ name: String) throws -> CallLiteAnswer.Content {
            guard let fixture = answerScenes.first(where: { $0.0 == name })?.1 else { throw PanelCheckError.failed("\(name) missing") }
            let (tasks, pages, _) = fixture()
            guard let content = CallLiteAnswer.content(tasks: tasks, pages: pages, since: start, sticky: nil) else {
                throw PanelCheckError.failed("\(name) has no answer card")
            }
            return content
        }
        let text = try content("10-answer-text")
        guard text.judgment == "내일은 맑고 낮 최고 18도예요.", text.table == nil, text.page == nil, text.approval == nil, text.earlier == 0 else {
            throw PanelCheckError.failed("10-answer-text: only the judgment line")
        }
        let table = try content("10-answer-table")
        guard table.judgment == "샌디스크가 제일 싸요.", table.table?.header == ["제품", "가격", "속도"], table.table?.rows.count == 3,
              table.approval == nil, CallLiteAnswer.earlierLabel(table.earlier) == "지난 답 1" else {
            throw PanelCheckError.failed("10-answer-table: 지난 답 1, the judgment and a 3-row table")
        }
        let mdTable = try content("10-answer-md-table")
        guard mdTable.judgment == "샌디스크가 제일 싸요.", mdTable.table?.header == ["제품", "가격", "속도"], mdTable.table?.rows.count == 3,
              mdTable.table?.rows.first?.first == "**샌디스크**", mdTable.approval == nil else {
            throw PanelCheckError.failed("10-answer-md-table: the judgment and the note's 3-row Markdown table")
        }
        let chip = try content("10-answer-page-chip")
        guard chip.table == nil, let page = chip.page, page.blocks.count == 1, chip.approval == nil else {
            throw PanelCheckError.failed("10-answer-page-chip: a 12-row page is the chip, no table")
        }
        let approval = try content("10-answer-approval")
        guard approval.judgment != nil, approval.approval == CallLiteTranscript.approval, approval.table == nil, approval.page == nil else {
            throw PanelCheckError.failed("10-answer-approval: the judgment and the approval line, no table, no chip")
        }
    }

    static let menuBar: CGFloat = 32
    static let notchWidth: CGFloat = 200

    static func stage(_ model: DarvisViewModel, _ state: CallWindowState, light: Bool = false, notched: Bool = true) -> some View {
        let answer = state.liteAnswerHeight
        let panel = state.liteIsland ? CallPillMetrics.islandSize(state.liteCard, notch: CGSize(width: notchWidth, height: menuBar), answer: answer)
            : CallPillMetrics.panelSize(state.liteCard, answer: answer)
        return ZStack(alignment: .top) {
            if light {
                LinearGradient(colors: [Color(red: 0.86, green: 0.88, blue: 0.93), Color(red: 0.74, green: 0.79, blue: 0.88)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.10, green: 0.09, blue: 0.17), Color(red: 0.05, green: 0.05, blue: 0.09)],
                                   startPoint: .top, endPoint: .bottom)
                    Ellipse().stroke(Color(red: 0.45, green: 0.42, blue: 0.85).opacity(0.55), lineWidth: 2)
                        .frame(width: 900, height: 560).offset(x: -260, y: 140)
                    Ellipse().fill(Color(red: 0.35, green: 0.30, blue: 0.62).opacity(0.25)).blur(radius: 60)
                        .frame(width: 520, height: 300).offset(x: -180, y: 60)
                }
            }
            HStack(spacing: 16) {
                Text("Safari").fontWeight(.semibold); Text("파일"); Text("편집")
                Spacer()
                Text("10월 28일 (수) 오후 3:12")
            }
            .font(.system(size: 12.5)).foregroundStyle(light ? Color.black.opacity(0.8) : Color.white.opacity(0.9))
            .padding(.horizontal, 14).frame(height: menuBar)
            .background(light ? Color.white.opacity(0.35) : Color.black.opacity(0.35))
            if notched {
                UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(Color.black).frame(width: notchWidth, height: menuBar)
                Circle().fill(Color(white: 0.09)).frame(width: 7, height: 7).offset(y: 12).zIndex(2)
            }
            CallPillView(model: model, call: state, onCard: { _ in }, onMute: {}, onEnd: {})
                .frame(width: panel.width, height: panel.height)
                .offset(y: state.liteIsland ? 0 : menuBar + 6 - CallPillMetrics.margin)
        }
        .frame(width: 900, height: menuBar + 6 + CallPillMetrics.cardHeight(.transcript) + 40, alignment: .top)
        .clipped()
    }
}
