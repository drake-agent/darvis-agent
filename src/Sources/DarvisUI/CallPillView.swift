#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import DarvisCore

package enum CallPillMetrics {
    package static let width: CGFloat = 400
    package static let rowHeight: CGFloat = 44
    package static let button: CGFloat = 30
    package static let radius: CGFloat = 22
    package static let cardRadius: CGFloat = 18
    package static let settingsHeight: CGFloat = 184
    package static let transcriptHeight: CGFloat = 236
    package static let margin: CGFloat = 12
    package static let bars = 30
    package static let shoulder: CGFloat = 16
    package static let islandRadius: CGFloat = 22
    package static let notchRadius: CGFloat = 10
    package static let islandButton: CGFloat = 22
    package static let islandSpacing: CGFloat = 4
    package static let islandSide: CGFloat = 6 + 5 * islandButton + 4 * islandSpacing + 8
    package static let islandBars = 16

    package static func cardHeight(_ card: CallLiteCard, answer: CGFloat = transcriptHeight) -> CGFloat {
        card == .none ? rowHeight : rowHeight + islandCardHeight(card, answer: answer)
    }

    package static func contentHeight(_ card: CallLiteCard, answer: CGFloat = transcriptHeight) -> CGFloat {
        switch card {
        case .none: return 0
        case .settings: return settingsHeight
        case .transcript: return transcriptHeight
        case .answer: return min(transcriptHeight, answer)
        }
    }

    package static func panelSize(_ card: CallLiteCard, answer: CGFloat = transcriptHeight) -> CGSize {
        CGSize(width: width + 2 * margin, height: cardHeight(card, answer: answer) + 2 * margin)
    }

    package static func islandBody(notch: CGSize) -> CGFloat { notch.width + 2 * islandSide }

    package static func islandCardHeight(_ card: CallLiteCard, answer: CGFloat = transcriptHeight) -> CGFloat {
        card == .none ? 0 : 1 + contentHeight(card, answer: answer)
    }

    package static func islandCorner(height: CGFloat, band: CGFloat) -> CGFloat {
        notchRadius + (islandRadius - notchRadius) * min(1, max(0, (height - band) / 60))
    }

    package static func islandShoulder(height: CGFloat, corner: CGFloat) -> CGFloat {
        max(0, min(shoulder, 0.22 * height, height - min(corner, height / 2.2)))
    }

    package static func islandSize(_ card: CallLiteCard, notch: CGSize, answer: CGFloat = transcriptHeight) -> CGSize {
        CGSize(width: islandBody(notch: notch) + 2 * shoulder, height: notch.height + islandCardHeight(card, answer: answer))
    }

    package static func islandOutline(_ card: CallLiteCard, notch: CGSize, p: Double, answer: CGFloat = transcriptHeight) -> (size: CGSize, radius: CGFloat) {
        let height = notch.height + islandCardHeight(card, answer: answer)
        let corner = islandCorner(height: height, band: notch.height)
        let flare = islandShoulder(height: height, corner: corner)
        let start = notch.width + 2 * flare, full = islandBody(notch: notch) + 2 * flare
        let e = CGFloat(CallShell<EmptyView>.ease(p))
        return (CGSize(width: p >= 1 ? full : start + (full - start) * e, height: height), corner)
    }
}

package enum CallLiteTranscript {
    package struct Line: Identifiable, Equatable {
        package enum Speaker: Equatable { case darvis, me }
        package let id: String
        package let speaker: Speaker
        package let text: String
        package let at: TimeInterval
        package let streaming: Bool
    }

    package static let empty = "대화 없음"
    package static let thinking = "생각하는 중…"
    package static let hearing = "듣는 중…"
    package static let approval = "\(StatusWord.awaitingApproval) · ‘응 해줘’ 또는 ‘아니’"
    package static let tabReadApproval = "Chrome 탭 제목·주소·본문 읽기 · ‘응 해줘’ 또는 ‘아니’"

    package static func lines(tasks: [TaskRecord], since: Date, startedAt: Date, answerSeen: [UUID: Date], hearing: Bool, now: Date) -> [Line] {
        let turns = tasks.filter { $0.kind == .conversation && $0.createdAt >= since }.sorted { $0.createdAt < $1.createdAt }
        var lines: [Line] = []
        func seconds(_ date: Date) -> TimeInterval { max(0, date.timeIntervalSince(startedAt)) }
        for (index, task) in turns.enumerated() {
            let newest = index == turns.count - 1
            let prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prompt.isEmpty { lines.append(Line(id: "\(task.id)-me", speaker: .me, text: prompt, at: seconds(task.createdAt), streaming: false)) }
            let result = task.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let answerAt = seconds(answerSeen[task.id] ?? task.createdAt)
            if task.status == .awaitingApproval {
                let read = task.pendingApproval.map(ChromeTabConsent.isRead) == true
                lines.append(Line(id: "\(task.id)-ask", speaker: .darvis, text: read ? tabReadApproval : approval, at: answerAt, streaming: false))
            } else if !result.isEmpty {
                lines.append(Line(id: "\(task.id)-darvis", speaker: .darvis, text: result, at: answerAt, streaming: newest && !task.status.isTerminal))
            } else if newest, !task.status.isTerminal {
                lines.append(Line(id: "\(task.id)-darvis", speaker: .darvis, text: thinking, at: answerAt, streaming: true))
            }
        }
        if hearing { lines.append(Line(id: "hearing", speaker: .me, text: Self.hearing, at: seconds(now), streaming: true)) }
        return lines
    }

    package static func stamp(_ seconds: TimeInterval) -> String { ElapsedClock.text(seconds) }
}

package struct CallPillView: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let onCard: (CallLiteCard) -> Void
    let onMute: () -> Void
    let onEnd: () -> Void
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(model: DarvisViewModel, call: CallWindowState, onCard: @escaping (CallLiteCard) -> Void,
                 onMute: @escaping () -> Void, onEnd: @escaping () -> Void) {
        self.model = model; self.call = call; self.onCard = onCard; self.onMute = onMute; self.onEnd = onEnd
    }

    private var animates: Bool { call.animates(reduceMotion: reduceMotion) }
    private var speaking: Bool { (model.isSpeaking || call.previewSpeaking) && !model.isSpeechMuted }

    private var faceState: DarvisCharacterState {
        if let face = call.previewFace { return face }
        if call.hearing || model.isListening { return .listening }
        return model.characterState
    }

    package var body: some View {
        Group {
            if call.liteIsland { island } else { floating }
        }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.25, bounce: 0.18), value: call.liteCard)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.25, bounce: 0.18), value: call.liteAnswerHeight)
    }

    private var island: some View {
        let notch = call.liteNotch
        let body = CallPillMetrics.islandBody(notch: notch)
        let p = min(1, max(0, call.morph))
        let outline = CallPillMetrics.islandOutline(call.liteCard, notch: notch, p: p, answer: call.liteAnswerHeight)
        let shape = CallIslandShape(band: notch.height)
        let card = call.liteCard
        return ZStack(alignment: .top) {
            shape.fill(Color.black)
                .frame(width: outline.size.width, height: outline.size.height)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    islandLeft.frame(width: CallPillMetrics.islandSide)
                    Color.clear.frame(width: notch.width)
                    islandRight.frame(width: CallPillMetrics.islandSide)
                }
                .frame(height: notch.height)
                if card != .none {
                    Rectangle().fill(CallPalette.line).frame(height: 1).darvisPadding(.horizontal, .roomy)
                    cardContent(card)
                }
            }
            .frame(width: body, height: outline.size.height, alignment: .top)
            .opacity(CallShell<EmptyView>.contentOpacity(p))
            .frame(width: outline.size.width, height: outline.size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var islandLeft: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            DarvisCharacter(state: faceState, diameter: 18, color: DarvisCharacterColor.body(colorHex), animates: animates)
                .frame(width: 22, height: 22)
                .accessibilityElement()
                .accessibilityLabel("Darvis \(CallLiveWord.word(for: faceState, speaking: speaking))")
            Group {
                if let line = statusLine {
                    Text(line).font(.callout).foregroundStyle(CallPalette.dim).lineLimit(1).truncationMode(.tail).help(line)
                } else {
                    CallPillWave(speaking: speaking, listening: (call.micLive || model.isListening) && !call.muted, animates: animates,
                                 preview: call.previewLevels.map { Array($0.suffix(CallPillMetrics.islandBars)) },
                                 bars: CallPillMetrics.islandBars, spacing: DarvisSpace.hairline.value, maxHeight: 14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .darvisPadding(.leading, .compact).darvisPadding(.trailing, .compact)
    }

    private var islandRight: some View {
        HStack(spacing: CallPillMetrics.islandSpacing) { buttons(size: CallPillMetrics.islandButton) }
            .darvisPadding(.leading, .compact).darvisPadding(.trailing, .tight)
    }

    private var floating: some View {
        let card = call.liteCard
        let shape = RoundedRectangle(cornerRadius: card == .none ? CallPillMetrics.radius : CallPillMetrics.cardRadius, style: .continuous)
        return content
            .frame(width: CallPillMetrics.width, height: CallPillMetrics.cardHeight(card, answer: call.liteAnswerHeight), alignment: .top)
            .background(shape.fill(Color.black))
            .clipShape(shape)
            .overlay(shape.strokeBorder(CallPalette.line))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, CallPillMetrics.margin)
    }

    private var content: some View {
        let card = call.liteCard
        return VStack(spacing: 0) {
            strip.frame(height: CallPillMetrics.rowHeight)
            if card != .none {
                Rectangle().fill(CallPalette.line).frame(height: 1).darvisPadding(.horizontal, .roomy)
                cardContent(card)
            }
        }
    }

    private func cardContent(_ card: CallLiteCard) -> some View {
        Group {
            switch card {
            case .settings: CallLiteSettingsCard(model: model, still: call.isStill, lite: call.lite, onMoveCall: call.onMoveCall)
            case .answer: CallLiteAnswerCard(model: model, call: call, faceState: faceState, onCard: onCard)
            default: CallLiteTranscriptCard(model: model, call: call, speaking: speaking)
            }
        }
        .id(card)
        .transition(.opacity)
        .frame(height: CallPillMetrics.contentHeight(card, answer: call.liteAnswerHeight), alignment: .top)
        .clipped()
    }

    @ViewBuilder private func buttons(size: CGFloat) -> some View {
        CallPillButton(symbol: "gearshape.fill", label: call.liteCard == .settings ? "설정 닫기" : "설정",
                       active: call.liteCard == .settings, size: size) { onCard(.settings) }
        CallPillButton(symbol: "ellipsis.bubble.fill", label: call.liteCard == .transcript ? "대화 닫기" : "대화 보기",
                       active: call.liteCard == .transcript, size: size) { onCard(.transcript) }
        if let redline = call.onRedline, call.realtime == .off {
            CallPillButton(symbol: "pencil", label: "리드라인 · ⌃⌥L", size: size, action: redline)
        }
        CallPillButton(symbol: call.muted ? "mic.slash.fill" : "mic.fill", label: call.muted ? "마이크 켜기" : "음소거",
                       active: call.muted, size: size, action: onMute)
        CallPillButton(symbol: "phone.down.fill", label: "끊기", fill: CallPillButton.hangUp, size: size, action: onEnd)
            .keyboardShortcut(.cancelAction)
    }

    private var strip: some View {
        HStack(spacing: 0) {
            DarvisCharacter(state: faceState, diameter: 24, color: DarvisCharacterColor.body(colorHex), animates: animates)
                .frame(width: 30, height: 30)
                .darvisPadding(.leading, .compact)
                .accessibilityElement()
                .accessibilityLabel("Darvis \(CallLiveWord.word(for: faceState, speaking: speaking))")
            middle
                .frame(maxWidth: .infinity, alignment: .leading)
                .darvisPadding(.leading, .regular)
                .darvisPadding(.trailing, .compact)
            HStack(spacing: DarvisSpace.compact.value) { buttons(size: CallPillMetrics.button) }
                .darvisPadding(.trailing, .compact)
        }
    }

    @ViewBuilder private var middle: some View {
        if let line = statusLine {
            Text(line).font(.callout).foregroundStyle(CallPalette.dim).lineLimit(1).truncationMode(.tail)
                .help(line)
        } else {
            CallPillWave(speaking: speaking, listening: (call.micLive || model.isListening) && !call.muted,
                         animates: animates, preview: call.previewLevels)
        }
    }

    private var statusLine: String? {
        if let caption = CallVisible.caption(call.visible), !caption.isEmpty { return caption }
        if let notice = model.callNotice, !notice.isEmpty { return notice }
        guard !call.muted, let line = call.listenLine, !line.isEmpty, line != "알아듣는 중…" else { return nil }
        return line
    }
}

struct CallIslandShape: Shape {
    let band: CGFloat
    func path(in rect: CGRect) -> Path {
        DarvisNotchShape(lowerCorner: CallPillMetrics.islandCorner(height: rect.height, band: band), shoulder: CallPillMetrics.shoulder)
            .path(in: rect)
    }
}

package struct CallPillButton: View {
    let symbol: String
    let label: String
    var active = false
    var fill: Color?
    var size: CGFloat = CallPillMetrics.button
    let action: () -> Void

    package static let hangUp = CallPalette.red

    package init(symbol: String, label: String, active: Bool = false, fill: Color? = nil, size: CGFloat = CallPillMetrics.button,
                 action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.active = active; self.fill = fill; self.size = size; self.action = action
    }

    package var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size >= CallPillMetrics.button ? DarvisTextSize.callout.value : DarvisTextSize.caption.value, weight: .semibold))
                .foregroundStyle(fill == nil ? CallPalette.star : .white)
                .frame(width: size, height: size)
                .background(Circle().fill(fill ?? CallPalette.star.opacity(active ? 0.26 : 0.11)))
                .overlay(Circle().strokeBorder(fill == nil ? CallPalette.line : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(CallPillPressStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct CallPillPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CallPillPressBody(configuration: configuration)
    }

    private struct CallPillPressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool { hovering && isEnabled }

        var body: some View {
            configuration.label
                .brightness(isPressed ? -0.10 : (isHovered ? 0.12 : 0))
                .scaleEffect(reduceMotion || !isPressed ? 1 : 0.93)
                .opacity(isEnabled ? (reduceMotion && isPressed ? 0.82 : 1) : DarvisOpacity.disabled.value) // design-ok:
                .animation(reduceMotion ? nil : (isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release), value: isPressed)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

package struct CallPillWave: View {
    let speaking: Bool
    let listening: Bool
    let animates: Bool
    let preview: [Double]?
    var bars = CallPillMetrics.bars
    var spacing: CGFloat = 3
    var maxHeight: CGFloat = 22
    @State private var history: CallPillLevelHistory

    package init(speaking: Bool, listening: Bool, animates: Bool, preview: [Double]?, bars: Int = CallPillMetrics.bars,
                 spacing: CGFloat = 3, maxHeight: CGFloat = 22) {
        self.speaking = speaking; self.listening = listening; self.animates = animates; self.preview = preview
        self.bars = bars; self.spacing = spacing; self.maxHeight = maxHeight
        _history = State(initialValue: CallPillLevelHistory(count: bars))
    }

    package var body: some View {
        let live = speaking || listening
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !animates || (!live && history.isQuiet))) { timeline in
            let levels = preview ?? history.push(level(timeline.date))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<bars, id: \.self) { index in
                    let value = index < levels.count ? levels[index] : 0
                    let loud = value > 0.04
                    Capsule().fill(CallPalette.star.opacity(loud ? 0.55 + 0.4 * value : 0.28))
                        .frame(width: 2, height: loud ? 3 + (maxHeight - 4) * value : 2)
                }
            }
            .frame(height: maxHeight + 2)
        }
        .accessibilityHidden(true)
    }

    @MainActor private func level(_ date: Date) -> Double {
        if speaking {
            return Self.speakingLevel(rms: PlayedVoiceLevel.read())
        }
        guard listening else { return 0 }
        return max(0, min(1, (MicLevel.shared.value - 0.14) / 0.7))
    }
}

extension CallPillWave {
    package static func speakingLevel(rms: Float) -> Double {
        let played = rms <= 0.012 ? 0 : Double(min(1, (rms - 0.012) * 6))
        return played > 0.02 ? played : 0.3
    }
}

package final class CallPillLevelHistory {
    private var values: [Double]
    package init(count: Int) { values = Array(repeating: 0, count: count) }
    package var isQuiet: Bool { values.allSatisfy { $0 <= 0.04 } }
    @discardableResult package func push(_ value: Double) -> [Double] {
        values.removeFirst()
        values.append(value)
        return values
    }
}

struct CallLiteSettingsCard: View {
    @Bindable var model: DarvisViewModel
    var still = false
    var lite = true
    var onMoveCall: ((CallMode.Style) -> Void)?
    @AppStorage(ReplyVoices.key("ko-KR")) private var voice = ""
    @AppStorage(CloudVoice.providerKey) private var providerRaw = ""
    @AppStorage(CortexConfig.enabledKey) private var cortexEnabled = false
    @AppStorage(CortexConfig.urlKey) private var cortexURL = ""
    @AppStorage(CortexConfig.ttsVoiceKey) private var cortexVoice = CortexConfig.defaultTTSVoice
    @AppStorage(ModelPreferences.deepReasoning) private var deepReasoning: Bool
    @AppStorage(SpeechLanguages.key) private var languagesRaw = ""
    @AppStorage(ModelPreferences.speechKey) private var speechRaw = ""

    var body: some View {
        VStack(spacing: 0) {
            row("통화 화면") {
                HStack(spacing: DarvisSpace.hairline.value) {
                    segment("노치", on: lite) { onMoveCall?(.lite) }
                    segment("큰 창", on: !lite) { onMoveCall?(.full) }
                }
                .darvisPadding(.hairline)
                .background(Capsule().fill(CallPalette.star.opacity(0.08)))
            }
            row("목소리") {
                HStack(spacing: DarvisSpace.compact.value) {
                    if still { chip(voiceTitle) } else {
                        Menu {
                            Picker("목소리", selection: voiceSelection) {
                                ForEach(voiceOptions, id: \.id) { option in Text(option.title).tag(option.id) }
                            }
                            .pickerStyle(.inline)
                        } label: { chip(voiceTitle) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("목소리 \(voiceTitle)")
                    }
                    let previewing = model.isSpeaking && !model.isListening
                    Button {
                        if previewing { model.stopSpeaking() } else { model.previewVoiceReply(language: "ko-KR") }
                    } label: {
                        Image(systemName: previewing ? "stop.fill" : "play.fill").font(.system(size: 10, weight: .bold))  // design-ok:
                            .foregroundStyle(CallPalette.star)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(CallPalette.star.opacity(0.12)))
                            .darvisPadding(.tight).contentShape(Rectangle()).padding(-4)  // design-ok:
                    }
                    .buttonStyle(.darvisPress)
                    .disabled(!model.voiceRepliesEnabled || model.isDemo)
                    .help(previewing ? "그만 듣기" : "목소리 들어보기")
                    .accessibilityLabel(previewing ? "그만 듣기" : "목소리 들어보기")
                }
            }
            row("답하는 방식") {
                HStack(spacing: DarvisSpace.hairline.value) {
                    segment("빠르게", on: !deepReasoning) { deepReasoning = false }
                    segment("깊게", on: deepReasoning) { deepReasoning = true }
                }
                .darvisPadding(.hairline)
                .background(Capsule().fill(CallPalette.star.opacity(0.08)))
            }
            row("알아들을 언어") {
                if still { chip(languageTitle) } else {
                Menu {
                    ForEach(SpeechLanguages.options, id: \.code) { option in
                        Toggle(option.title, isOn: Binding(get: { languages.contains(option.code) }, set: { setLanguage(option.code, on: $0) }))
                            .disabled(languages == [option.code])
                    }
                } label: { chip(languageTitle) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("알아들을 언어 \(languageTitle)")
                }
            }
        }
        .darvisPadding(.vertical, .regular)
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Text(label).font(.body).foregroundStyle(CallPalette.star)
            Spacer(minLength: 8)
            control()
        }
        .darvisPadding(.horizontal, .roomy)
        .frame(height: 40)
    }

    private func chip(_ title: String) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Text(title).font(.body.weight(.medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(CallPalette.dim)  // design-ok:
        }
        .foregroundStyle(CallPalette.star)
        .darvisPadding(.horizontal, .regular).frame(height: 26)
        .background(Capsule().fill(CallPalette.star.opacity(0.12)))
        .frame(maxWidth: 170)
        .fixedSize()
    }

    private func segment(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.callout.weight(on ? .medium : .regular))
                .foregroundStyle(on ? CallPalette.star : CallPalette.dim)
                .darvisPadding(.horizontal, .regular).frame(height: 22)
                .background(Capsule().fill(on ? CallPalette.star.opacity(0.18) : .clear))
                .darvisPadding(.vertical, .tight).contentShape(Rectangle()).padding(.vertical, -4)  // design-ok:
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var cortexVoiceActive: Bool {
        _ = cortexEnabled; _ = cortexURL
        return !DarvisProfile.isGuest && CortexConfig.isEnabled()
    }

    private var voiceSelection: Binding<String> {
        Binding(
            get: {
                if cortexVoiceActive && voice.isEmpty {
                    return "cortex:\(CortexConfig.ttsVoice())"
                }
                return voice
            },
            set: { picked in
                if picked.hasPrefix("cortex:") {
                    cortexVoice = String(picked.dropFirst("cortex:".count))
                    voice = ""
                } else {
                    voice = picked
                }
            }
        )
    }

    private var voiceOptions: [(id: String, title: String)] {
        _ = providerRaw
        let voices = ReplyVoices.choices(for: "ko-KR")
        var options: [(id: String, title: String)] = []
        if cortexVoiceActive {
            options += CortexConfig.ttsVoiceChoices.map { ("cortex:\($0.id)", "Cortex · \($0.title)") }
        } else {
            options.append(("", "자동 · \(voices.first.map(ReplyVoices.label) ?? "기본")"))
        }
        options.append((ReplyVoices.system, "Mac 시스템 음성 (Siri 포함)"))
        if !DarvisProfile.isGuest { options.append((QwenSpeechOutput.voiceID, "Qwen")) }
        if let cloud = CloudVoice.current() { options.append((CloudVoice.voiceID, "외부 목소리 · \(cloud.title)")) }
        else if voice == CloudVoice.voiceID { options.append((CloudVoice.voiceID, "외부 목소리 · 연결 안 됨")) }
        options += voices.map { ($0.identifier, ReplyVoices.label($0)) }
        return options
    }

    private var voiceTitle: String {
        _ = cortexVoice
        if voice.isEmpty { return cortexVoiceActive ? "Cortex · \(CortexConfig.ttsVoiceTitle())" : "자동" }
        if voice == ReplyVoices.system { return "Mac 시스템 음성" }
        if voice == QwenSpeechOutput.voiceID { return "Qwen" }
        if voice == CloudVoice.voiceID { return CloudVoice.current()?.title ?? "외부 목소리" }
        return AVSpeechSynthesisVoice(identifier: voice).map(ReplyVoices.label) ?? "자동"
    }

    private var languages: [String] { SpeechLanguages.parse(languagesRaw.isEmpty ? nil : languagesRaw) }

    private var languageTitle: String {
        let titles = languages.compactMap { code in SpeechLanguages.options.first { $0.code == code }?.title }
        return titles.count > 2 ? "\(titles[0]) 외 \(titles.count - 1)" : titles.joined(separator: " · ")
    }

    private var oneLanguage: Bool { ModelPreferences.hearsOneLanguage(guest: DarvisProfile.isGuest, speech: speechRaw) }

    private func setLanguage(_ code: String, on: Bool) {
        var next = languages.filter { $0 != code }
        if on { next = oneLanguage ? [code] : next + [code] }
        guard !next.isEmpty else { return }
        SpeechLanguages.save(next)
    }
}

struct CallLiteTranscriptCard: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let speaking: Bool

    var body: some View {
        let lines = CallLiteTranscript.lines(tasks: model.tasks, since: call.since, startedAt: call.startedAt, answerSeen: call.answerSeen,
                                             hearing: call.hearing, now: call.now())
        Group {
            if lines.isEmpty {
                Text(CallLiteTranscript.empty).font(.body).foregroundStyle(CallPalette.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                    ForEach(lines.suffix(8)) { line in row(line, live: line.streaming || (line.speaker == .darvis && line.id == lines.last?.id && speaking)) }
                }
                .darvisPadding(.horizontal, .roomy).darvisPadding(.bottom, .regular)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottomLeading)
                .clipped()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("대화")
    }

    private func row(_ line: CallLiteTranscript.Line, live: Bool) -> some View {
        let me = line.speaker == .me
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Text(me ? "나" : "Darvis").font(.callout.weight(.medium))
                    .foregroundStyle(me ? CallPalette.dim : CallPalette.star)
                if live {
                    Image(systemName: "waveform").font(.system(size: DarvisTextSize.caption.value, weight: .medium)).foregroundStyle(CallPalette.dim)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 6)
                Text(CallLiteTranscript.stamp(line.at)).font(.callout.monospacedDigit()).foregroundStyle(CallPalette.faint)
            }
            body(line)
                .font(.body).lineSpacing(DarvisLeading.tight.value)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func body(_ line: CallLiteTranscript.Line) -> Text {
        let base = line.speaker == .me ? CallPalette.star.opacity(0.86) : CallPalette.star
        guard line.streaming, let split = line.text.lastIndex(of: " ") else {
            return Text(line.text).foregroundColor(line.streaming ? CallPalette.dim : base)
        }
        return Text(line.text[..<split]).foregroundColor(base) + Text(line.text[split...]).foregroundColor(CallPalette.faint)
    }
}

struct CallLiteAnswerCard: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let faceState: DarvisCharacterState
    let onCard: (CallLiteCard) -> Void
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Part = CallLiteAnswer.Part

    var body: some View {
        let content = CallLiteAnswer.content(tasks: model.tasks, pages: call.canvasPages, since: call.since, sticky: call.liteAnswerTurn)
        VStack(alignment: .leading, spacing: Part.gap) {
            header(content?.earlier ?? 0)
            if let judgment = content?.judgment {
                Text(judgment).font(.body.weight(.medium)).foregroundStyle(CallPalette.star)
                    .lineLimit(2).truncationMode(.tail).lineSpacing(DarvisLeading.tight.value)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            if let table = content?.table {
                tableView(table)
            } else if let page = content?.page {
                chip(page)
            }
            if let approval = content?.approval { approvalLine(approval) }
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("답")
    }

    private func header(_ earlier: Int) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            DarvisCharacter(state: faceState, diameter: 16, color: DarvisCharacterColor.body(colorHex), animates: call.animates(reduceMotion: reduceMotion))
                .frame(width: Part.header, height: Part.header)
                .accessibilityHidden(true)
            Text("Darvis").font(.callout.weight(.medium)).foregroundStyle(CallPalette.star)
            Spacer(minLength: DarvisSpace.compact.value)
            if let label = CallLiteAnswer.earlierLabel(earlier) {
                Button { onCard(.transcript) } label: {
                    Text(label).font(.callout).foregroundStyle(CallPalette.dim)
                        .darvisPadding(.horizontal, .compact).frame(height: Part.header)
                        .background(Capsule().fill(CallPalette.star.opacity(0.08)))
                }
                .buttonStyle(.darvisPress)
                .help("대화 보기")
                .accessibilityLabel("\(label), 대화 보기")
            }
            Button { onCard(.answer) } label: {
                Image(systemName: "xmark").font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                    .foregroundStyle(CallPalette.dim)
                    .frame(width: Part.header, height: Part.header)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.darvisPress)
            .help("닫기")
            .accessibilityLabel("닫기")
        }
        .frame(height: Part.header)
    }

    private func tableView(_ table: CallLiteAnswer.Table) -> some View {
        let columns = max(table.header.count, table.rows.map(\.count).max() ?? 0)
        func cells(_ values: [String], head: Bool) -> some View {
            HStack(spacing: DarvisSpace.compact.value) {
                ForEach(0..<columns, id: \.self) { index in
                    Text(AnswerText.attributed(index < values.count ? values[index] : ""))
                        .font(head ? .caption.weight(.medium) : .callout)
                        .foregroundStyle(head ? CallPalette.dim : CallPalette.star)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(height: Part.tableRow)
        }
        return VStack(spacing: 0) {
            cells(table.header, head: true)
            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                Rectangle().fill(CallPalette.line).frame(height: 1).opacity(0.6)
                cells(row, head: false)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func chip(_ page: LivePage) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(CallLiteAnswer.chip(page.title)).font(.callout).foregroundStyle(CallPalette.star).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: DarvisSpace.compact.value)
            Button { NotificationCenter.default.post(name: LivePages.showRequest, object: page.id) } label: {
                Text("열기").font(.callout.weight(.medium)).foregroundStyle(CallPalette.onAccent)
                    .darvisPadding(.horizontal, .regular).frame(height: Part.header)
                    .background(Capsule().fill(CallPalette.accent))
            }
            .buttonStyle(.darvisPress)
            .accessibilityLabel("\(page.title) 열기")
        }
        .darvisPadding(.horizontal, .regular)
        .frame(height: Part.chip)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(CallPalette.star.opacity(0.08)))
    }

    private func approvalLine(_ text: String) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: "hand.raised.fill").font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                .foregroundStyle(CallPalette.corona)
                .accessibilityHidden(true)
            Text(text).font(.callout.weight(.medium)).foregroundStyle(CallPalette.star).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .darvisPadding(.horizontal, .regular)
        .frame(height: Part.approval)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(CallPalette.corona.opacity(0.16)))
    }
}
#endif
