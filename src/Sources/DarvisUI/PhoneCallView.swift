#if os(iOS)
import SwiftUI
import DarvisCore

package struct PhoneCallPalette {
    package let ground: Color
    package let text: Color
    package let end: Color
    package let light: Bool
    package static let orange = DarvisTheme.attention(for: .dark)

    package static let night = PhoneCallPalette(ground: DarvisTheme.notchCanvas, text: DarvisTheme.accentDark,
                                                end: DarvisTheme.error(for: .dark), light: false)
    package static let day = PhoneCallPalette(ground: DarvisTheme.screen(for: .light), text: DarvisTheme.accentLight,
                                              end: DarvisTheme.error(for: .light), light: true)
    package var secondary: Color { text.opacity(0.58) }
    package var line: Color { text.opacity(0.12) }

    package static let toneKey = PhonePrefs.themeKey
    package static func current(_ scheme: ColorScheme, defaults: UserDefaults = .standard) -> PhoneCallPalette {
        switch defaults.string(forKey: toneKey) ?? "night" {
        case "day": return day
        case "auto": return UITraitCollection.current.userInterfaceStyle == .light ? day : night
        default: return night
        }
    }
}

package struct PhoneCallScreen: View {
    @Bindable var call: PhoneCallController
    var palette: PhoneCallPalette
    var onEnd: () -> Void
    @Bindable var dasks: DasksTurnsModel = .shared
    @Bindable var dasksLive: DasksLiveModel = .shared
    @State private var liveWatching = false
    @State private var showKeyboard = false
    @State private var typedLine = ""
    @FocusState private var inputFocused: Bool
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String

    package init(call: PhoneCallController, palette: PhoneCallPalette, onEnd: @escaping () -> Void) {
        self.call = call; self.palette = palette; self.onEnd = onEnd
    }

    package var body: some View {
        GeometryReader { geometry in
            let compactLandscape = geometry.size.width > geometry.size.height && geometry.size.height < 520  // design-ok:
            TimelineView(.periodic(from: call.startedAt, by: 1)) { context in
                if compactLandscape {
                    landscapeBody(now: context.date)
                } else {
                    portraitBody(now: context.date)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.ground.ignoresSafeArea())
        .sheet(isPresented: $dasks.listOpen) {
            DasksTurnPanel(model: dasks)
                .background(DarvisTheme.notchCanvas.ignoresSafeArea())
                .environment(\.colorScheme, .dark)
                .presentationDetents([.large, .medium])
                .presentationDragIndicator(.visible)
        }
        .dasksPolling(dasks, shown: !isCallPreview && call.waiting == nil)
        .onAppear { syncLiveWatch(shown: !isCallPreview && call.waiting == nil) }
        .onDisappear { syncLiveWatch(shown: false) }
        .onChange(of: call.waiting == nil) { _, shown in syncLiveWatch(shown: !isCallPreview && shown) }
        .animation(.easeInOut(duration: 0.25), value: call.waiting)
        .animation(.easeInOut(duration: 0.25), value: call.ignored)
        .animation(.easeInOut(duration: 0.2), value: showKeyboard)
    }

    private func portraitBody(now: Date) -> some View {
        VStack(spacing: 0) {
            header(now: now).darvisPadding(.top, .loose)
            GeometryReader { area in
                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: DarvisSpace.regular.value)
                        if let said = call.lastSaid, call.isSpeaking || call.lastReply != nil {
                            Text(verbatim: "“\(said)”").font(.caption).foregroundStyle(palette.secondary)
                                .lineLimit(2).multilineTextAlignment(.center).darvisPadding(.horizontal, .gutter).darvisPadding(.bottom, .compact)
                        }
                        face(diameter: showKeyboard ? 120 : faceDiameter)
                        lineView.darvisPadding(.top, .roomy).darvisPadding(.horizontal, .section)
                        permissionAction
                        lastReplyCaption
                        if let waiting = call.waiting {
                            card(waiting).darvisPadding(.top, .loose).darvisPadding(.horizontal, .loose)
                        } else if let ignored = call.ignored {
                            pill(ignored).darvisPadding(.top, .roomy)
                        }
                        Spacer(minLength: DarvisSpace.roomy.value)
                        dasksStrip
                    }
                    .frame(maxWidth: .infinity, minHeight: area.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            if showKeyboard {
                quickInputBar.darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .compact)
            }
            controls.padding(.bottom, showKeyboard ? DarvisSpace.regular.value : 36)  // design-ok:
        }
    }

    private func landscapeBody(now: Date) -> some View {
        HStack(spacing: DarvisSpace.loose.value) {
            VStack(spacing: DarvisSpace.compact.value) {
                header(now: now)
                face(diameter: 140)  // design-ok:
            }
            .frame(maxWidth: 260)  // design-ok:
            VStack(spacing: DarvisSpace.regular.value) {
                ScrollView {
                    VStack(spacing: DarvisSpace.regular.value) {
                        if let said = call.lastSaid, call.isSpeaking || call.lastReply != nil {
                            Text(verbatim: "“\(said)”").font(.caption).foregroundStyle(palette.secondary)
                                .lineLimit(2).multilineTextAlignment(.center)
                        }
                        lineView
                        permissionAction
                        lastReplyCaption
                        if let waiting = call.waiting {
                            card(waiting)
                        } else if let ignored = call.ignored {
                            pill(ignored)
                        }
                        dasksStrip
                    }
                    .frame(maxWidth: .infinity)
                    .darvisPadding(.vertical, .compact)
                }
                if showKeyboard { quickInputBar }
                controls
            }
            .frame(maxWidth: .infinity)
        }
        .darvisPadding(.horizontal, .section)
        .darvisPadding(.vertical, .roomy)
    }

    @ViewBuilder private var dasksStrip: some View {
        if call.waiting == nil, let turn = dasks.focused {
            DasksDecisionCard(model: dasks, turn: turn, compact: true).darvisPadding(.horizontal, .loose)
            let label = dasksLive.doing.isEmpty ? "정할 것 \(dasks.turns.count)개 보기" : "정할 것 \(dasks.turns.count) · 진행 \(dasksLive.doing.count)"
            Button(label) { dasks.listOpen = true }
                .buttonStyle(.plain).font(.caption).foregroundStyle(palette.secondary)
                .frame(minHeight: DarvisTarget.minimum)
        } else if call.waiting == nil, !dasksLive.doing.isEmpty {
            Button("진행 중 \(dasksLive.doing.count)개") { dasks.listOpen = true }
                .buttonStyle(.plain).font(.caption).foregroundStyle(palette.secondary)
                .frame(minHeight: DarvisTarget.minimum)
        }
    }

    @ViewBuilder private var permissionAction: some View {
        if call.listener?.lastError == PhoneCallFailure.permission.localizedDescription,
           let url = URL(string: UIApplication.openSettingsURLString) {
            Button("설정 열기") { UIApplication.shared.open(url) }
                .font(.callout.weight(.medium))
                .buttonStyle(.bordered)
                .tint(palette.text)
                .darvisPadding(.top, .compact)
        } else if [PhoneCallFailure.recognizer.localizedDescription, PhoneCallListener.recognizerFailed].contains(call.listener?.lastError), !showKeyboard {
            Button("글로 말하기") {
                showKeyboard = true
                inputFocused = true
            }
            .font(.callout.weight(.medium))
            .buttonStyle(.bordered)
            .tint(palette.text)
            .darvisPadding(.top, .compact)
        }
    }

    @ViewBuilder private var lastReplyCaption: some View {
        if !call.isSpeaking, call.waiting == nil, let reply = call.lastReply, !reply.isEmpty, reply != call.line {
            Text(verbatim: reply)
                .font(.callout)
                .foregroundStyle(palette.text.opacity(DarvisOpacity.secondary.value))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .darvisPadding(.top, .compact)
                .darvisPadding(.horizontal, .section)
        }
    }

    private var quickInputBar: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            TextField("메시지", text: $typedLine)
                .textFieldStyle(.plain)
                .foregroundStyle(palette.text)
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { sendTyped() }
                .darvisPadding(.horizontal, .regular)
                .frame(minHeight: DarvisTarget.minimum)
                .background(Capsule().fill(palette.text.opacity(DarvisOpacity.line.value)))
            Button(action: sendTyped) {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.ground)
                    .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                    .background(Circle().fill(palette.text))
            }
            .buttonStyle(.darvisPress)
            .disabled(typedLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("보내기")
        }
    }

    private func sendTyped() {
        let words = typedLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        typedLine = ""
        inputFocused = false
        showKeyboard = false
        call.sendTyped(words)
    }

    private var isCallPreview: Bool {
        UserDefaults.standard.string(forKey: "darvisCallPreview") != nil
    }

    private func syncLiveWatch(shown: Bool) {
        guard shown != liveWatching else { return }
        liveWatching = shown
        if shown { dasksLive.start() } else { dasksLive.stop() }
    }

    private func header(now: Date) -> some View {
        VStack(spacing: DarvisSpace.tight.value) {
            Text("Darvis").font(.body.weight(.medium)).foregroundStyle(palette.text)
            Text(verbatim: ElapsedClock.text(now.timeIntervalSince(call.startedAt)))
                .font(.caption.monospacedDigit()).foregroundStyle(palette.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var faceDiameter: CGFloat { call.waiting != nil ? 168 : 216 }

    private func face(diameter: CGFloat) -> some View {
        ZStack {
            DarvisCharacter(state: call.characterState, diameter: diameter, color: DarvisCharacterColor.body(colorHex),
                            gaze: { [call] in
                                guard call.aside, let at = call.asideAt else { return nil }
                                return DarvisCharacterGaze(offset: CGSize(width: -200, height: 18),
                                                           age: max(0, Date().timeIntervalSince(at)) + DarvisCharacterMotion.gazeHold - 1.6)
                            })
                .frame(width: diameter, height: diameter)
        }
        .frame(height: diameter + 48)  // design-ok:
        .animation(.spring(duration: 0.35), value: diameter)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var lineView: some View {
        let line = call.line
        if call.isSpeaking, let sentence = call.sentence, line == sentence {
            Text(verbatim: sentence).font(.title3.weight(.medium)).foregroundStyle(palette.text)
                .multilineTextAlignment(.center).lineLimit(4)
        } else {
            Text(verbatim: line).font(.body).foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center).lineLimit(3)
        }
    }

    private func pill(_ ignored: PhoneCallController.Ignored) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Text(verbatim: "“\(ignored.text)”").font(.caption).foregroundStyle(palette.secondary).lineLimit(1)
            Button { call.sendIgnored() } label: {
                Text("보내기").font(.caption.weight(.medium)).foregroundStyle(palette.text)
                    .darvisPadding(.horizontal, .regular).frame(minHeight: 32)
                    .background(Capsule().fill(palette.text.opacity(0.12)))
            }
            .buttonStyle(.darvisPress)
            .accessibilityHint("이 말을 Darvis에게 보내기")
        }
        .darvisPadding(.leading, .roomy).darvisPadding(.trailing, .compact).darvisPadding(.vertical, .compact)
        .background(Capsule().fill(palette.text.opacity(0.06)))
        .darvisPadding(.horizontal, .section)
        .frame(minHeight: 44)
    }

    private func card(_ waiting: PhoneCallWaiting) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            Text(verbatim: waiting.who).font(.caption.weight(.medium)).foregroundStyle(palette.secondary).lineLimit(1)
                .accessibilityLabel("\(waiting.who), 답 기다림")
            ScrollView {
                Text(verbatim: waiting.question).font(.body.weight(.medium)).foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
            if waiting.options.isEmpty {
                Text("대화 화면에서 답하기").font(.caption).foregroundStyle(palette.secondary)
            }
            VStack(spacing: 0) {
                ForEach(waiting.options) { option in
                    if option.number != waiting.options.first?.number {
                        Rectangle().fill(palette.line).frame(height: 1)
                    }
                    Button { call.choose(option.number, shown: waiting) } label: {
                        HStack(spacing: DarvisSpace.regular.value) {
                            Text(verbatim: "\(option.number)").font(.callout.weight(.medium).monospacedDigit())
                                .foregroundStyle(palette.secondary).frame(width: 20)
                            Text(verbatim: option.label).font(.callout.weight(.medium)).foregroundStyle(palette.text)
                                .lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.darvisPress)
                    .accessibilityLabel("\(option.number)번, \(option.label)")
                }
            }
            if waiting.speakable {
                Text("“응 해줘”로도 답").font(.caption).foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .darvisPadding(.roomy)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).fill(palette.text.opacity(palette.light ? 0.04 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).stroke(PhoneCallPalette.orange, lineWidth: 1.5))
    }

    private var controls: some View {
        HStack(spacing: 36) {  // design-ok:
            Button { call.toggleMute() } label: {
                Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: DarvisTextSize.display.value, weight: .medium))
                    .foregroundStyle(call.muted ? palette.ground : palette.text)
                    .frame(width: 64, height: 64)  // design-ok:
                    .background(Circle().fill(call.muted ? palette.text : palette.text.opacity(0.12)))
            }
            .buttonStyle(.darvisPress)
            .accessibilityLabel(call.muted ? "마이크 켜기" : "음소거")
            Button {
                showKeyboard.toggle()
                if showKeyboard { inputFocused = true } else { inputFocused = false }
            } label: {
                Image(systemName: showKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.system(size: DarvisTextSize.heading.value, weight: .medium))
                    .foregroundStyle(showKeyboard ? palette.ground : palette.text)
                    .frame(width: 56, height: 56)  // design-ok:
                    .background(Circle().fill(showKeyboard ? palette.text : palette.text.opacity(DarvisOpacity.line.value)))
            }
            .buttonStyle(.darvisPress)
            .accessibilityLabel(showKeyboard ? "키보드 닫기" : "글로 말하기")
            Button(action: onEnd) {
                Image(systemName: "phone.down.fill").font(.system(size: DarvisTextSize.display.value, weight: .semibold)).foregroundStyle(DarvisTheme.accentDark)
                    .frame(width: 64, height: 64).background(Circle().fill(palette.end))  // design-ok:
            }
            .buttonStyle(.darvisPress)
            .accessibilityLabel("통화 끝내기")
        }
    }
}

package struct PhoneCallEndLine: View {
    var model: DarvisViewModel
    @State private var showIgnored = false
    package init(model: DarvisViewModel) { self.model = model }

    package var body: some View {
        if let summary = PhoneCallRecord.shared.last, !model.tasks.contains(where: { $0.createdAt > summary.endedAt }) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: "phone.fill").font(.caption2)
                Text(verbatim: summary.line).font(.caption)
                if !summary.ignored.isEmpty {
                    Button("보기") { showIgnored = true }.font(.caption.weight(.medium)).buttonStyle(.darvisPress)
                        .frame(minHeight: 44).accessibilityHint("통화에서 안 보낸 말 보기")
                }
            }
            .foregroundStyle(.darvisSecondary)
            .frame(maxWidth: .infinity)
            .darvisPadding(.vertical, .compact)
            .sheet(isPresented: $showIgnored) { PhoneCallIgnoredList(lines: summary.ignored) }
        }
    }
}

private struct PhoneCallIgnoredList: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(Array(lines.enumerated()), id: \.offset) { _, line in Text(verbatim: line) }
                .navigationTitle("안 보낸 말")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

package struct PhoneCallButton: View {
    var action: () -> Void
    package init(action: @escaping () -> Void) { self.action = action }
    package var body: some View {
        Button(action: action) { Image(systemName: "phone").font(.system(size: 21, weight: .regular)).frame(width: 44, height: 44) }  // design-ok:
            .buttonStyle(.darvisPress)
            .accessibilityLabel("통화")
            .accessibilityHint("손 없이 Darvis와 통화")
    }
}

public extension View {
    func darvisPhoneCall(model: DarvisViewModel, isPresented: Binding<Bool>) -> some View {
        modifier(PhoneCallPresenter(model: model, isPresented: isPresented))
    }
}

package struct PhoneCallPresenter: ViewModifier {
    var model: DarvisViewModel
    @Binding var isPresented: Bool
    @State var call: PhoneCallController?
    @State var lightPreview = false
    @State var debugStarted = false
    @Environment(\.colorScheme) private var scheme

    package init(model: DarvisViewModel, isPresented: Binding<Bool>) { self.model = model; _isPresented = isPresented }

    package func body(content: Content) -> some View {
        let palette = lightPreview ? PhoneCallPalette.day : PhoneCallPalette.current(scheme)
        content
            .onChange(of: isPresented) { _, open in if open, call == nil { start() } }
            .fullScreenCover(isPresented: $isPresented, onDismiss: { end() }) {
                if let call {
                    PhoneCallScreen(call: call, palette: palette) { isPresented = false }
                        .preferredColorScheme(lightPreview ? .light : nil)
                } else {
                    palette.ground.ignoresSafeArea()
                        .onAppear { if call == nil { start() } }
                }
            }
            .task { await debugLaunch() }
    }

    private func start() {
        let host = model.remoteClient.map(PhoneCallJudgeHost.remote)
        let call = PhoneCallController(model: model, host: host)
        call.awaitingMicrophone = true
        call.awaitingGate = host != nil
        if let client = model.remoteClient {
            call.waker = MacWaker(mac: model.storedWakeMAC(for: client.endpoint), host: client.endpoint.host,
                                  probe: { (try? await client.hostInfo()) != nil })
        }
        self.call = call
        call.run()
        call.wakeIfNeeded()
        Task { await call.start() }
        Task { await call.listen(transcriber: PhoneSegmentTranscriber()) }
    }

    private func end() {
        call?.end()
        call = nil
    }
}
#endif
