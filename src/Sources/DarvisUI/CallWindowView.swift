#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

package enum CallLayout: String, Sendable, Equatable {
    case call, work, column, bubble, pill, canvas

    package var size: CGSize {
        switch self {
        case .call: return CGSize(width: 760, height: 560)
        case .work: return CGSize(width: 1060, height: 640)
        case .column: return CGSize(width: 380, height: 730)
        case .bubble: return CGSize(width: 380, height: 150)
        case .pill: return CGSize(width: CallPillMetrics.width, height: CallPillMetrics.rowHeight)
        case .canvas: return CGSize(width: 1240, height: 780)
        }
    }

    package var faceDiameter: CGFloat {
        switch self {
        case .call: return 230
        case .work: return 150
        case .column: return 84
        case .bubble, .pill, .canvas: return 0
        }
    }

    package static func resolved(_ layout: CallLayout, desktop: Bool) -> CallLayout {
        desktop && layout != .column ? .bubble : layout
    }

    package static func resolved(_ layout: CallLayout, desktop: Bool, lite: Bool, ladder: CallLiteLadder.Step = .notch) -> CallLayout {
        guard lite else { return resolved(layout, desktop: desktop) }
        switch ladder {
        case .notch: return .pill
        case .column: return .column
        case .canvas: return .canvas
        }
    }

    package static func opening(style: CallMode.Style, desktop: Bool) -> CallLayout {
        style == .lite ? .pill : (desktop ? .bubble : .call)
    }
}

@MainActor @Observable
package final class CallWindowState {
    package var layout: CallLayout = .call
    package var mic = CallMic.live
    package var muted: Bool { mic.isOff }
    package var sharesScreen = true
    package var showsKeyboard = false
    package var typed = ""
    package var startedAt = Date()
    package var moment: String?
    package var since = Date()
    package var frozenNow: Date?
    package var listenLine: String?
    package var hearing = false
    package var realtime: XAIRealtimeState = .off
    package var onOpenVoiceSettings: (() -> Void)?
    package var previewSpeaking = false
    package func speaking(darvis: Bool) -> Bool { darvis || previewSpeaking || realtime == .speaking }
    package var previewFace: DarvisCharacterState?
    package var morph: Double = 1
    package var notchRect: CGRect = .zero
    package var notchFaceRect: CGRect = .zero
    package var cardTop: CGFloat = CallShellMetrics.margin
    package var previewHover = false
    package var playing = false
    package var desktop = false
    package var micLive = false
    package var facesYou: Bool { false }
    package var lightScene: Bool { false }
    package var showsHeard = false
    package var showsIgnored = true
    package var heardColumnWidth: CGFloat = CallWindowState.heardColumn
    package var faceScale: CGFloat = 1
    package var heard: [AddresseeGate.Line] = []
    package var heardCount = 0
    package var sentCount = 0
    package var agentMode = false
    package var onAgentMode: (() -> Void)?
    package var canvas = false
    package var canvasMoves: [String: CGSize] = [:]
    package var canvasLive: [String: CGSize] = [:]
    package var canvasPages: [LivePage] = []
    package var canvasDetail: CanvasDetailTarget?
    package var onOpenTask: ((UUID) -> Void)?
    package var stopRoute: CallStopRoute?
    package var canvasDiagram: CanvasDiagram?
    package let canvasPen = CallCanvasPenState()
    package var onCanvas: ((Bool) -> Void)?
    package var canvasBoard: CanvasBoard?
    package var canvasBoards: [CanvasBoard] = []
    package var canvasBoardTies: Set<UUID> = []
    package var canvasBoardExpanded: Set<String> = []
    package var canvasBoardNote: String?
    package var canvasBoardPictures: [UUID: CGImage] = [:]
    package var canvasSince: CanvasSinceLook?
    @ObservationIgnored package var canvasNodeRects: [String: CGRect] = [:]
    package var onBoardOpen: ((UUID) -> Void)?
    package var onBoardMake: (() -> Void)?
    package var onBoardPrevious: (() -> Void)?
    package var canvasBoardCards: [DasksCard] = []
    package var canvasRouteChips: [CanvasRouteChip] = []
    package var canvasContextNote: CanvasContextNote?
    package var canvasBatchBusy = false
    package var canvasBatchNote: String?
    package var onBatchApprove: (() -> Void)?
    package var onBatchDecline: (() -> Void)?
    package var onOpenLink: ((URL) -> Void)?
    package var onCanvasPicked: ((String) -> Void)?
    package var canvasBriefOpen = false
    package var appShots: [UUID: CallCanvasAppShot] = [:]
    package var liveAppState = CallLiveAppState()
    package var onRedline: (() -> Void)?
    package var onMoveCall: ((CallMode.Style) -> Void)?
    package var onHeardSend: ((UUID) -> Void)?
    package var onHeardDismiss: ((UUID) -> Void)?
    package var aside = false
    package var asideAt: Date?
    package var previewHeardHover: UUID?

    package nonisolated static let heardColumn: CGFloat = 340
    package static let asideLine = "옆 대화 · 답 건너뜀"

    package var onTyped: ((String) -> Bool)?
    @ObservationIgnored package var liveShownApproval: (() -> ShownApproval?)?
    package var visible: CallVisibleFace = .none
    package var onVisibleSendNow: ((UInt64) -> Void)?
    package var onVisibleCancel: (() -> Void)?
    package var onVisibleConfirm: ((UInt64) -> Void)?
    package var onVisiblePick: ((Int, UInt64) -> Void)?
    package var onVisibleOpen: (() -> Void)?
    package var onVisibleContinue: (() -> Void)?
    package var showsHeardColumn: Bool { showsHeard && (layout == .call || layout == .work) }
    package var cardWidth: CGFloat { layout.size.width + (showsHeardColumn ? heardColumnWidth : 0) }
    package var cardHeight: CGFloat { layout.size.height }

    package var lite = false
    package var liteStep: CallLiteLadder.Step = .notch
    package var liteCard: CallLiteCard = .none
    package var liteIsland = false
    package var liteNotch = CGSize(width: 200, height: 32)
    package var answerSeen: [UUID: Date] = [:]
    package var liteAnswerTurn: UUID?
    package var liteAnswerHeight: CGFloat = 0
    package var liteAnswerOpener = CallLiteAnswer.Opener()
    package var liteTranscriptClick: Date?
    package func resetLiteAnswer() {
        liteAnswerTurn = nil; liteAnswerHeight = 0; liteAnswerOpener = CallLiteAnswer.Opener(); liteTranscriptClick = nil
    }
    package var previewLevels: [Double]?

    package init() {}

    package func now() -> Date { frozenNow ?? Date() }

    package var isStill: Bool { frozenNow != nil }

    package var drawsOffscreen: Bool { frozenNow != nil }

    package func animates(reduceMotion: Bool) -> Bool { !isStill && !reduceMotion }
}

package enum CallLiteCard: String, Sendable, Equatable {
    case none, settings, transcript, answer
}

package struct CallWindowView<Work: View>: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let onMute: () -> Void
    let onShareScreen: () -> Void
    let onEnd: () -> Void
    let work: Work
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(model: DarvisViewModel, call: CallWindowState, onMute: @escaping () -> Void, onShareScreen: @escaping () -> Void,
                 onEnd: @escaping () -> Void, @ViewBuilder work: () -> Work) {
        self.model = model; self.call = call; self.onMute = onMute; self.onShareScreen = onShareScreen; self.onEnd = onEnd
        self.work = work()
    }

    package var body: some View {
        HStack(spacing: 0) {
            stage
            if call.showsHeardColumn {
                CallDasksColumn(model: model, call: call).frame(width: call.heardColumnWidth)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(call.layout == .bubble ? Color.clear : CallPalette.space)
        .onHover { hovering = $0 }
        .environment(\.colorScheme, call.lightScene ? .light : .dark)
        .animation(reduceMotion ? DarvisNotchMotion.reducedFade : .timingCurve(0.77, 0, 0.175, 1, duration: 0.28), value: call.lightScene)
    }

    private var stage: some View {
        let layout = call.layout
        return ZStack(alignment: .topLeading) {
            if layout == .bubble || layout == .canvas { Color.clear } else { CallBackground(light: CallPalette.light(faceState), animates: call.animates(reduceMotion: reduceMotion)) }
            if layout == .bubble {
                CallBubble(model: model, call: call, faceState: faceState, darvisLine: darvisLine(answer: true), stateLine: stateLine,
                           timer: timer, onMute: onMute, onEnd: onEnd)
            } else if layout == .column {
                VStack(spacing: 0) {
                    callColumn(layout).frame(height: 228)
                    Rectangle().fill(CallPalette.line).frame(height: 1)
                    work
                }
                .darvisPadding(.top, .gutter)
            } else if layout == .canvas {
                CallCanvasView(model: model, call: call, caption: darvisLine(answer: true) ?? stateLine, faceState: faceState,
                               color: DarvisCharacterColor.body(colorHex), faceSpace: faceSpace,
                               avatar: canvasAvatar,
                               onMute: onMute, onEnd: onEnd) { work }
                    .darvisPadding(.top, .page)
            } else if layout == .work {
                HStack(spacing: 0) {
                    callColumn(layout).frame(width: 400)
                    Rectangle().fill(CallPalette.line).frame(width: 1)
                    work
                }
                .darvisPadding(.top, .page)
            } else {
                callColumn(layout).darvisPadding(.top, .page)
            }
            if layout != .bubble { titleBar(layout) }
        }
        .overlay(alignment: .bottom) {
            if layout == .call || layout == .work || layout == .canvas {
                CallVisibleOverlay(call: call)
                    .darvisPadding(.horizontal, .loose)
                    .padding(.bottom, 80)  // design-ok:
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }

    @State private var hovering = false
    @Namespace private var faceSpace
    @State private var showsBotProfiles = false

    private var canvasAvatar: String? { nil }

    private func titleBar(_ layout: CallLayout) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Button(action: onEnd) {
                Image(systemName: "xmark").font(.system(size: DarvisTextSize.caption.value, weight: .medium)).foregroundStyle(CallPalette.star.opacity(0.8))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(CallPalette.star.opacity(0.1)))
                    .overlay(Circle().strokeBorder(CallPalette.line))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || call.previewHover ? 1 : 0)
            .accessibilityLabel("통화 끝내기")
            .help("통화 끝내기 · esc")
            .darvisPadding(.leading, .tight)
            if call.facesYou { CallLiveBadge(state: faceState, speaking: call.speaking(darvis: model.isSpeaking), showsWord: layout == .column) }
            Spacer(minLength: 8)
            Button("담당 고르기") { showsBotProfiles = true }
                .buttonStyle(.plain)
                .font(.system(size: DarvisTextSize.caption.value))
                .foregroundStyle(CallPalette.silver)
                .popover(isPresented: $showsBotProfiles, arrowEdge: .bottom) {
                    BotProfilesView(model: model).darvisCanvas().environment(\.colorScheme, .dark)
                }
            if layout != .column, call.sharesScreen, let moment = call.moment {
                Label(moment, systemImage: "eye")
                    .font(.callout).foregroundStyle(CallPalette.silver).lineLimit(1)
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(CallPalette.star.opacity(0.07)))
                    .overlay(Capsule().strokeBorder(CallPalette.line))
                    .accessibilityLabel("Darvis가 보고 있는 것: \(moment)")
            }
        }
        .darvisPadding(.horizontal, .roomy)
        .frame(height: layout == .column ? 32 : 40)
    }

    private var conversation: TaskRecord? {
        model.tasks.last { $0.kind == .conversation && $0.createdAt >= call.since }
    }

    private var faceState: DarvisCharacterState {
        if let face = call.previewFace { return face }
        if call.hearing || model.isListening { return .listening }
        return model.characterState
    }

    @ViewBuilder private func callColumn(_ layout: CallLayout) -> some View {
        let compact = layout == .column
        let diameter = (layout.faceDiameter * (compact ? 1 : call.faceScale)).rounded()
        VStack(spacing: 0) {
            if compact { Spacer().frame(height: 8) } else { Spacer(minLength: 0) }
            if !call.facesYou {
                CallFace(state: faceState, diameter: diameter, color: DarvisCharacterColor.body(colorHex),
                         speaking: call.speaking(darvis: model.isSpeaking), animates: call.animates(reduceMotion: reduceMotion), rings: !compact,
                         glance: call.aside ? glance : nil)
                    .matchedGeometryEffect(id: CallCanvasMetrics.faceID, in: faceSpace)
                    .opacity(call.morph < 1 ? 0 : 1)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: CallFaceFrameKey.self,
                                               value: CallFaceFrame(center: CGPoint(x: geometry.frame(in: .named(CallShellMetrics.space)).midX,
                                                                                    y: geometry.frame(in: .named(CallShellMetrics.space)).midY),
                                                                    diameter: diameter))
                    })
            }
            captions(compact: compact, layout: layout)
            if !compact {
                Text(stateLine).font(.callout).foregroundStyle(CallPalette.dim)
                    .lineLimit(1).frame(height: 16)
                    .callVideoPlate(call.facesYou, vertical: 4)
                    .darvisPadding(.top, .regular)
                    .accessibilityLabel(stateLine)
                if call.realtime == .needsKey, let open = call.onOpenVoiceSettings {
                    Button("설정 열기", action: open)
                        .buttonStyle(.bordered).controlSize(.small)
                        .darvisPadding(.top, .compact)
                        .accessibilityLabel("설정: xAI 키 연결")
                }
                if call.facesYou { Spacer().frame(height: 14) } else { Spacer(minLength: 0) }
            }
            if call.showsKeyboard { keyboardField.padding(.horizontal, compact ? DarvisSpace.roomy.value : DarvisSpace.section.value).darvisPadding(.bottom, .regular) }
            controls(compact: compact)
                .padding(.bottom, compact ? DarvisSpace.compact.value : DarvisSpace.loose.value)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dialogueInColumn: Bool { call.showsHeardColumn }

    private func captions(compact: Bool, layout: CallLayout) -> some View {
        let said = darvisLine(answer: compact || !dialogueInColumn)
        let heard = compact || dialogueInColumn ? nil : userLine
        return VStack(spacing: compact ? 0 : DarvisSpace.compact.value) {
            if let me = heard {
                Text("“\(me)”").font(.body).foregroundStyle(CallPalette.dim)
                    .lineLimit(2).multilineTextAlignment(.center)
            }
            if let line = said {
                Text(line).font(compact ? .body : (layout == .work ? .title3 : .title2))
                    .foregroundStyle(CallPalette.star).tracking(-0.2)
                    .lineSpacing(compact ? 1 : 4)
                    .lineLimit(compact ? 2 : 4).multilineTextAlignment(.center)
            }
        }
        .callVideoPlate(call.facesYou && (heard != nil || said != nil))
        .frame(width: compact ? 340 : layout == .work ? 360 : 560)
        .frame(minHeight: compact ? 0 : 86, alignment: .top)
        .padding(.top, compact ? DarvisSpace.compact.value : DarvisSpace.loose.value)
    }

    private var userLine: String? {
        guard let task = conversation else { return nil }
        let words = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    private func darvisLine(answer: Bool) -> String? {
        if let caption = CallVisible.caption(call.visible) { return caption }
        if let notice = model.callNotice { return notice }
        switch call.realtime {
        case .off: break
        case .needsKey: return "xAI 키 필요 · 설정 → 모델 → 에이전트 연결"
        case .blocked, .failed: return "xAI 실시간 실패 · 설정 → 통화에서 끄기"
        case .connecting, .listening, .speaking, .reconnecting: return "Grok 실시간 · Darvis 도구 꺼짐"
        }
        guard let task = conversation else { return nil }
        if task.status == .awaitingApproval { return call.layout == .column ? StatusWord.awaitingApproval : nil }
        if call.layout == .work, !task.status.isTerminal { return nil }
        if let now = ConversationPlan.nowLine(steps: task.conversationSteps ?? [], plan: task.conversationPlan, running: !task.status.isTerminal) {
            return now
        }
        if answer, let text = task.result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return AgentNarration.leading(text, count: 2, limit: 160) ?? String(text.prefix(160))
        }
        if let activity = task.activity, activity != ToolActivity.directAnswer { return activity }
        return task.status.isTerminal || call.layout != .column ? nil : "생각하는 중…"
    }

    private var glance: DarvisCharacterGaze? {
        guard let at = call.asideAt else { return nil }
        let age = max(0, call.now().timeIntervalSince(at)) + DarvisCharacterMotion.gazeHold - 1.6
        return DarvisCharacterGaze(offset: CGSize(width: -200, height: 18), age: age)
    }

    private var stateLine: String {
        if model.isListening { return "누른 채 말하는 중" }
        if let line = call.realtime.line { return line }
        if let line = call.listenLine, !line.isEmpty { return line }
        if call.aside { return CallWindowState.asideLine }
        if call.showsHeardColumn, call.heard.contains(where: { if case .unsure = $0.state { return true }; return false }) {
            return "나한테 한 말이에요?"
        }
        if model.isSpeaking || call.previewSpeaking { return "말하는 중" }
        if call.hearing { return "듣는 중" }
        if model.hasPendingDecision { return "답 기다리는 중" }
        if let task = conversation, !task.status.isTerminal { return "생각하는 중" }
        return CallStateLine.listening
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(timer).font(.system(.callout, design: .monospaced)).foregroundStyle(CallPalette.star)
                .callVideoPlate(call.facesYou, vertical: 4).darvisPadding(.trailing, .compact)
                .accessibilityLabel("통화 시간 \(timer)")
            CallRoundButton(symbol: call.muted ? "mic.slash.fill" : "mic.fill", on: false, label: call.muted ? "마이크 켜기" : "마이크 끄기", action: onMute)
            CallRoundButton(symbol: call.sharesScreen ? "eye.fill" : "eye.slash", on: call.sharesScreen,
                            label: call.sharesScreen ? "화면 같이 보기 끄기" : "화면 같이 보기 켜기", action: onShareScreen)
            CallRoundButton(symbol: call.agentMode ? "terminal.fill" : "terminal", on: call.agentMode,
                            label: call.agentMode ? "에이전트 작업 모드 끄기" : "에이전트 작업 모드 켜기") { call.onAgentMode?() }
            if !compact, let canvas = call.onCanvas {
                CallRoundButton(symbol: "rectangle.3.group", on: false, label: "캔버스 열기") { canvas(true) }
                    .overlay(alignment: .topTrailing) { CallCanvasBadge(model: model, call: call) }
            }
            CallRoundButton(symbol: "keyboard", on: call.showsKeyboard, label: call.showsKeyboard ? "글로 쓰기 닫기" : "글로 쓰기") {
                call.showsKeyboard.toggle()
            }
            if let redline = call.onRedline, call.realtime == .off {
                CallRoundButton(symbol: "pencil", on: false, label: "리드라인 · ⌃⌥L", ring: CallPalette.red, action: redline)
            }
            if !compact, let move = call.onMoveCall {
                CallRoundButton(symbol: "rectangle.topthird.inset.filled", on: false, label: "노치로") { move(.lite) }
            }
            CallRoundButton(symbol: "phone.down.fill", on: false, label: "통화 끝내기 · esc", fill: CallPalette.red, action: onEnd)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("통화 끝내기")
        }
    }

    private var timer: String {
        let seconds = max(0, Int(call.now().timeIntervalSince(call.startedAt)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private var keyboardField: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            TextField("Darvis에게 글로 말하기", text: $call.typed)
                .textFieldStyle(.plain).font(.body).foregroundStyle(CallPalette.star)
                .onSubmit(sendTyped)
            Button(action: sendTyped) { Image(systemName: "arrow.up.circle.fill").font(.system(size: DarvisTextSize.title.value)) }
                .buttonStyle(.plain).foregroundStyle(CallPalette.star)
                .disabled(call.typed.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("보내기")
        }
        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.star.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
    }

    private func sendTyped() {
        let text = call.typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        call.typed = ""
        if call.onTyped?(text) == true { return }
        model.sendHandsFree(text, shown: call.liveShownApproval?())
    }
}

package enum CallStateLine {
    package static let listening = "듣는 중"
}

package struct CallRoundButton: View {
    let symbol: String
    let on: Bool
    let label: String
    var ring: Color?
    var fill: Color?
    let action: () -> Void

    package init(symbol: String, on: Bool, label: String, ring: Color? = nil, fill: Color? = nil, action: @escaping () -> Void) {
        self.symbol = symbol; self.on = on; self.label = label; self.ring = ring; self.fill = fill; self.action = action
    }

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 38

    package var body: some View {
        let diameter = min(48, max(38, side))
        Button(action: action) {
            Image(systemName: symbol).font(.callout.weight(.medium))
                .foregroundStyle(fill != nil ? Color.white : on ? CallPalette.onAccent : ring ?? CallPalette.star)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(fill ?? (on ? CallPalette.accent : CallPalette.star.opacity(0.08))))
                .overlay(Circle().strokeBorder(fill ?? (on ? CallPalette.accent : ring ?? CallPalette.line), lineWidth: ring == nil ? 1 : 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(CallRoundPressStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct CallRoundPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.97)
            .opacity(reduceMotion && configuration.isPressed ? 0.8 : 1)
            .animation(reduceMotion ? nil : DarvisNotchMotion.strongEaseOut(duration: 0.16), value: configuration.isPressed)
    }
}

package struct CallFace: View {
    let state: DarvisCharacterState
    let diameter: CGFloat
    let color: DarvisRGB
    let speaking: Bool
    let animates: Bool
    let rings: Bool
    let glance: DarvisCharacterGaze?

    package init(state: DarvisCharacterState, diameter: CGFloat, color: DarvisRGB, speaking: Bool, animates: Bool, rings: Bool,
                 glance: DarvisCharacterGaze? = nil) {
        self.state = state; self.diameter = diameter; self.color = color; self.speaking = speaking; self.animates = animates; self.rings = rings
        self.glance = glance
    }

    package var body: some View {
        ZStack {
            DarvisCharacter(state: state, diameter: diameter, color: color, animates: animates,
                            pointerMovedAt: glance.map { Date().addingTimeInterval(-$0.age) }, gaze: { [glance] in glance }, canvasDiameter: 230)
                .environment(\.darvisCharacterPlain, true)
                .environment(\.darvisCharacterPainted, true)
            if animates, state == .listening {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
                    let level = MicLevel.shared.value
                    let light = CallPalette.light(state)
                    Circle().strokeBorder(Color(red: light.red, green: light.green, blue: light.blue).opacity(0.06 + 0.22 * level), lineWidth: 1.5)
                        .frame(width: diameter, height: diameter)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(width: diameter * 1.4, height: diameter * (rings ? 1.25 : 1.15))
        .accessibilityHidden(true)
    }
}

package struct CallBackground: View {
    let light: DarvisRGB
    let animates: Bool
    let thumbnail: Bool

    package init(light: DarvisRGB, animates: Bool, thumbnail: Bool = false) {
        self.light = light; self.animates = animates; self.thumbnail = thumbnail
    }

    package static let image: NSImage? = {
        if let path = ProcessInfo.processInfo.environment["DARVIS_CALL_BACKGROUND"], let image = NSImage(contentsOfFile: path) { return image }
        for ext in ["png", "jpg", "jpeg", "heic"] {
            if let url = Bundle.main.url(forResource: "CallBackground", withExtension: ext), let image = NSImage(contentsOf: url) { return image }
        }
        return NSImage(named: "CallBackground")
    }()

    private static let stars: [(x: Double, y: Double, r: Double, phase: Double)] = {
        var seed: UInt64 = 0x44_52_56_53
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (0..<120).map { _ in (next(), next() * 0.75, next() * 1.3 + 0.3, next() * .pi * 2) }
    }()

    package var body: some View {
        if let image = Self.image {
            if animates, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                CallDriftBackground(image: cg, animates: true).allowsHitTesting(false)
            } else {
                Color.clear.overlay {
                    GeometryReader { geometry in
                        ZStack {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                                .saturation(0.5).colorMultiply(Color(white: 0.55)).contrast(1.05) // design-ok:
                                .frame(width: geometry.size.width * 1.16, height: geometry.size.height * 1.16)
                                .scaleEffect(1.08)
                            if thumbnail {
                                Canvas { context, size in drawThumbnailStars(&context, size: size) }
                            } else if let stars = CallDriftBackground.starField() {
                                Image(decorative: stars, scale: 1).resizable()
                                    .frame(width: geometry.size.width * 1.2, height: geometry.size.height * 1.2).opacity(0.9)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .clipped()
                .allowsHitTesting(false)
            }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !animates)) { timeline in
                Canvas { context, size in draw(&context, size: size, time: animates ? timeline.date.timeIntervalSinceReferenceDate : 2) } // design-ok:
            }
            .allowsHitTesting(false)
        }
    }

    private func drawThumbnailStars(_ context: inout GraphicsContext, size: CGSize) {
        for star in Self.stars.prefix(20) {
            let diameter = 0.8 + star.r * 0.65
            let rect = CGRect(x: star.x * size.width - diameter / 2, y: star.y * size.height * 0.24 - diameter / 2,
                              width: diameter, height: diameter)
            context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.65 + star.r * 0.18)))
        }
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let w = size.width, h = size.height
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(CallPalette.space))
        if thumbnail {
            drawThumbnailStars(&context, size: size)
        } else {
            for star in Self.stars {
                let alpha = 0.25 + 0.35 * sin(time * 0.8 + star.phase)
                context.fill(Path(ellipseIn: CGRect(x: star.x * w - star.r / 2, y: star.y * h - star.r / 2, width: star.r, height: star.r)),
                             with: .color(CallPalette.star.opacity(max(0.05, alpha))))
            }
        }
        let planet = w * 1.4
        let top = h * 0.92
        context.fill(Path(ellipseIn: CGRect(x: w / 2 - planet, y: top, width: planet * 2, height: planet * 2)),
                     with: .color(CallPalette.graphite))
    }
}

package struct CallVisibleOverlay: View {
    @Bindable var call: CallWindowState

    package var body: some View {
        switch call.visible {
        case .none:
            EmptyView()
        case .routing(let card):
            routing(card)
        case .picker(let card):
            picker(card)
        case .status(let card):
            status(card)
        case .sent:
            banner(CallVisible.sentBanner)
        case .closed(let line):
            banner(line)
        }
    }

    private func routing(_ card: CallRoutingCard) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(card.recipient).font(.callout.weight(.medium)).foregroundStyle(CallPalette.dim)
            Text(card.say).font(.title3.weight(.medium)).foregroundStyle(CallPalette.star).lineLimit(2)
            Text(card.countdown).font(.body).foregroundStyle(card.phase == .held ? CallPalette.corona : CallPalette.silver)
            if card.showsTimer {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(CallPalette.line)
                        Capsule().fill(CallPalette.corona).frame(width: max(0, geo.size.width * card.progress))
                    }
                }
                .frame(height: 3)
                .accessibilityLabel(card.countdown)
            }
            HStack(spacing: DarvisSpace.compact.value) {
                if card.showsTimer {
                    visibleButton(CallVisible.sendNowTitle, primary: true) { call.onVisibleSendNow?(card.token) }
                } else if card.phase == .held {
                    visibleButton(CallVisible.confirmTitle, primary: true) { call.onVisibleConfirm?(card.token) }
                }
                visibleButton(CallVisible.cancelTitle, primary: false) { call.onVisibleCancel?() }
            }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: 420, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value).strokeBorder(card.phase == .held ? CallPalette.corona.opacity(0.7) : CallPalette.line))
    }

    private func picker(_ card: CallPickerCard) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(card.head).font(.title3.weight(.medium)).foregroundStyle(CallPalette.star)
            Text(card.hint).font(.callout).foregroundStyle(CallPalette.dim).lineLimit(2)
            ForEach(card.rows) { row in
                Button { call.onVisiblePick?(row.id, card.token) } label: {
                    Text(row.line).font(.body).foregroundStyle(CallPalette.star).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                        .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value).fill(CallPalette.star.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.line)
            }
            visibleButton(CallVisible.cancelTitle, primary: false) { call.onVisibleCancel?() }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value).strokeBorder(CallPalette.line))
    }

    private func status(_ card: CallStatusCard) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(card.head).font(.body.weight(.medium)).foregroundStyle(CallPalette.dim).lineLimit(2)
            Text(card.body).font(.title3).foregroundStyle(CallPalette.star).lineLimit(3)
            HStack(spacing: DarvisSpace.compact.value) {
                visibleButton(CallVisible.openTitle, primary: true) { call.onVisibleOpen?() }
                visibleButton(CallVisible.continueTitle, primary: false) { call.onVisibleContinue?() }
            }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: 420, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value).strokeBorder(CallPalette.line))
    }

    private func banner(_ line: String) -> some View {
        Text(line).font(.body.weight(.medium)).foregroundStyle(CallPalette.star)
            .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
            .background(Capsule().fill(CallPalette.panelOpaque))
            .overlay(Capsule().strokeBorder(CallPalette.line))
    }

    private func visibleButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.medium)).foregroundStyle(primary ? CallPalette.onAccent : CallPalette.star)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                .background(Capsule().fill(primary ? CallPalette.accent : CallPalette.star.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

#endif
