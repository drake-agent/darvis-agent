import SwiftUI
import AppKit
import CoreAudio
import AudioToolbox
import Observation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor @Observable final class AgentConnectModel {
    static let shared = AgentConnectModel(mock: AgentConnectMode.isMock || CommandLine.arguments.contains { $0.hasPrefix("--render") })

    let mock: Bool
    private(set) var phases: [AgentProvider: AgentConnectPhase] = [:]
    var selected: AgentProvider?
    var keyDraft = ""
    private(set) var arrivals: [AgentProvider: Int] = [:]
    @ObservationIgnored private var connectors: [AgentProvider: AgentConnector] = [:]
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let chime = ArrivalChimePlayer()
    @ObservationIgnored private let mockSuite: String?
    @ObservationIgnored let store: AgentKeyStore
    @ObservationIgnored let transport: AgentPingTransport
    @ObservationIgnored var ignoresMutedOutput = false

    init(mock: Bool, store: AgentKeyStore? = nil, transport: AgentPingTransport? = nil, defaults: UserDefaults? = nil) {
        self.mock = mock
        let suite = mock && defaults == nil ? "app.darvis.agent-connect-mock.\(UUID().uuidString)" : nil
        mockSuite = suite
        self.defaults = defaults ?? suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        let store = store ?? (mock ? MemoryAgentKeyStore() : KeychainAgentKeyStore())
        let transport = transport ?? (mock ? MockPingTransport() : URLSessionPingTransport())
        self.store = store
        self.transport = transport
        courier = mock ? nil : CourierKeys.installed()
        for provider in AgentProvider.allCases {
            let connector = AgentConnector(provider: provider, store: store, transport: transport, defaults: self.defaults)
            connector.onChange = { [weak self] phase in self?.changed(provider, to: phase) }
            connectors[provider] = connector
            phases[provider] = .idle
        }
        for connector in connectors.values { connector.restore() }
    }

    deinit {
        if let mockSuite { defaults.removePersistentDomain(forName: mockSuite) }
    }

    func phase(_ provider: AgentProvider) -> AgentConnectPhase { phases[provider] ?? .idle }

    func isConnected(_ provider: AgentProvider) -> Bool {
        if case .connected = phase(provider) { return true }
        return false
    }

    func tap(_ provider: AgentProvider) {
        if selected == provider, phase(provider) != .testing {
            if phase(provider) == .enteringKey { connectors[provider]?.cancel() }
            selected = nil
            return
        }
        if let open = selected, open != provider, phase(open) == .enteringKey { connectors[open]?.cancel() }
        selected = provider
        keyDraft = ""
        courierError = nil
        if phase(provider) == .idle { connectors[provider]?.begin() }
    }

    @discardableResult func submit() -> Task<Void, Never>? {
        guard let provider = selected else { return nil }
        let text = keyDraft
        keyDraft = ""
        return connectors[provider]?.submit(text)
    }

    @ObservationIgnored let courier: URL?
    private(set) var courierBusy = false
    private(set) var courierError: String?

    @discardableResult func fetchFromCourier() -> Task<Void, Never>? {
        guard let provider = selected, let courier, let sink = Bundle.main.executableURL, !courierBusy else { return nil }
        courierBusy = true
        courierError = nil
        let label = CourierKeys.label(for: provider)
        return Task { @MainActor in
            defer { courierBusy = false }
            switch await CourierKeys.fetch(label: label, for: .provider(provider), courier: courier, sink: sink) {
            case .success(let key):
                guard selected == provider, phase(provider) == .enteringKey else { return }
                await connectors[provider]?.submit(key.reveal())?.value
            case .failure(let failure):
                courierError = failure.message(label: label)
            }
        }
    }

    @discardableResult func retry() -> Task<Void, Never>? { selected.flatMap { connectors[$0]?.retry() } }
    func editKey() { keyDraft = ""; selected.map { connectors[$0]?.editKey() } }
    func cancel() { keyDraft = ""; selected.map { connectors[$0]?.cancel() }; selected = nil }

    var chatDraft = ""
    private(set) var replies: [AgentProvider: String] = [:]
    private(set) var chatErrors: [AgentProvider: String] = [:]
    private(set) var asking: AgentProvider?
    @ObservationIgnored private let testChatFence = TestChatFence()

    static func hasTestChat(_ provider: AgentProvider) -> Bool { provider != .claude }

    @discardableResult func ask() -> Task<Void, Never>? {
        guard let provider = selected, Self.hasTestChat(provider), asking == nil, isConnected(provider) else { return nil }
        let text = chatDraft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        chatDraft = ""
        asking = provider
        chatErrors[provider] = nil
        let ticket = testChatFence.ticket(provider)
        let engine = APIKeyConversation(provider: provider, store: store, transport: transport, defaults: defaults, ticket: ticket)
        return Task { @MainActor in
            defer { asking = nil }
            let result: Result<String, any Error>
            do { result = .success(try await engine.turn(prompt: text, history: [])) } catch { result = .failure(error) }
            switch ticket.publication(of: result) {
            case .reply(let reply): replies[provider] = reply
            case .error(let message): chatErrors[provider] = message
            case .dropped: break
            }
        }
    }

    func model(_ provider: AgentProvider) -> String? { connectors[provider]?.model }

    var disconnectError: String?
    func disconnect() {
        guard let provider = selected else { return }
        testChatFence.close(provider)
        do {
            try connectors[provider]?.disconnect()
            disconnectError = nil; replies[provider] = nil; chatErrors[provider] = nil; selected = nil
        }
        catch { disconnectError = error.title + " " + error.advice(for: provider) }
    }

    var soundEnabled: Bool {
        get { defaults.object(forKey: AgentConnectMode.soundKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: AgentConnectMode.soundKey) }
    }

    private func changed(_ provider: AgentProvider, to phase: AgentConnectPhase) {
        let before = phases[provider]
        phases[provider] = phase
        if case .connected = phase, before == .testing {
            arrivals[provider, default: 0] += 1
            let cue = AgentArrivalCue.plan(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                           outputMuted: !ignoresMutedOutput && SystemOutput.isMuted, soundEnabled: soundEnabled)
            if cue.sound { chime.play(provider) }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(provider.title) 연결됨", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
}

enum SystemOutput {
    static var isMuted: Bool {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return true }
        var mute: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                             mElement: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(device, &address), AudioObjectGetPropertyData(device, &address, 0, nil, &size, &mute) == noErr, mute != 0 {
            return true
        }
        var volume: Float32 = 1
        size = UInt32(MemoryLayout<Float32>.size)
        address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                             mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(device, &address), AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr {
            return volume < 0.01
        }
        return false
    }
}

@MainActor final class ArrivalChimePlayer {
    private var playing: NSSound?
    func play(_ provider: AgentProvider) {
        guard let sound = NSSound(data: AgentArrivalChime.wav(for: provider)) else { return }
        playing?.stop()
        sound.volume = 0.7
        playing = sound
        sound.play()
    }
}

struct AgentConnectSection: View {
    @Bindable var model: AgentConnectModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
                VStack(spacing: 0) {
                    ForEach(AgentProvider.allCases) { provider in
                        AgentProviderTile(provider: provider, phase: model.phase(provider), selected: model.selected == provider,
                                          arrival: model.arrivals[provider] ?? 0) { model.tap(provider) }
                    }
                }
                if let provider = model.selected {
                    AgentConnectPanel(model: model, provider: provider)
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
                }
            }
            .darvisPadding(.vertical, .tight)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.28), value: model.selected)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.28), value: model.replies)
        } header: {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(SettingsRowTitle.agentConnect)
                if model.mock {
                    Text("테스트 모드").font(.callout).foregroundStyle(DarvisTheme.attention(for: scheme))
                        .accessibilityLabel("테스트 모드 · 실제 키 안 씀")
                }
            }
        } footer: {
            if !model.mock {
                Text("키는 확인 뒤 이 Mac 키체인에만 저장").foregroundStyle(.darvisSecondary)
            }
        }
    }
}

struct AgentProviderMark: View {
    let provider: AgentProvider
    var size: CGFloat = 40
    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.08))
            Text(Self.glyph(provider)).font(.system(size >= 30 ? Font.TextStyle.title2 : .callout, design: .rounded).weight(.medium))
                .foregroundStyle(.primary)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
    static func glyph(_ provider: AgentProvider) -> String {
        switch provider { case .claude: "C"; case .chatGPT: "G"; case .grok: "Gk" }
    }
}

struct AgentProviderTile: View {
    let provider: AgentProvider
    let phase: AgentConnectPhase
    let selected: Bool
    let arrival: Int
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: DarvisSpace.regular.value) {
                mark
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(provider.title).font(.body.weight(.medium))
                    Text(statusText).font(.caption).foregroundStyle(statusColor).lineLimit(1)
                }
                Spacer(minLength: 0)
                if isConnected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DarvisTheme.success(for: scheme))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                        .accessibilityHidden(true)
                } else if phase == .idle {
                    Text("연결").font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                Image(systemName: selected ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .darvisPadding(.vertical, .compact).darvisPadding(.horizontal, .compact)
            .frame(minHeight: DarvisTarget.minimum)
            .background(selected ? DarvisTheme.accent(for: scheme).opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35), value: isConnected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(provider.title), \(statusText)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("agent-connect-tile-\(provider.rawValue)")
    }

    private var isConnected: Bool { if case .connected = phase { true } else { false } }

    @ViewBuilder private var mark: some View {
        let base = AgentProviderMark(provider: provider, size: 28)
            .opacity(phase == .testing ? 0.55 : 1)
            .overlay {
                if phase == .testing {
                    Circle().trim(from: 0, to: 0.28).stroke(DarvisTheme.accent(for: scheme), style: .init(lineWidth: 2, lineCap: .round))
                        .frame(width: 34, height: 34)  // design-ok:
                        .rotationEffect(.degrees(reduceMotion ? 0 : 360))
                        .animation(reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false), value: phase)
                }
            }
        if reduceMotion {
            base
        } else {
            base
                .keyframeAnimator(initialValue: ArrivalPose(), trigger: arrival) { view, pose in
                    view.scaleEffect(pose.scale).offset(y: pose.lift).rotationEffect(.degrees(pose.tilt))
                } keyframes: { _ in
                    KeyframeTrack(\.lift) {
                        LinearKeyframe(-26, duration: 0.01)
                        SpringKeyframe(0, duration: 0.55, spring: .smooth(duration: 0.5))
                    }
                    KeyframeTrack(\.scale) {
                        LinearKeyframe(0.55, duration: 0.01)
                        SpringKeyframe(1.0, duration: 0.5, spring: .smooth(duration: 0.45))
                    }
                    KeyframeTrack(\.tilt) {
                        LinearKeyframe(-10, duration: 0.01)
                        SpringKeyframe(0, duration: 0.6, spring: .smooth(duration: 0.5))
                    }
                }
        }
    }

    private var statusText: String {
        switch phase {
        case .idle: "연결 안 됨"
        case .enteringKey: "키 입력 중"
        case .testing: "확인 중…"
        case .connected(let masked): masked
        case .failed: "연결 안 됨 · 확인 필요"
        }
    }
    private var statusColor: Color {
        switch phase {
        case .connected: DarvisTheme.success(for: scheme)
        case .failed: DarvisTheme.attention(for: scheme)
        case .idle: .secondary
        default: .secondary
        }
    }
}

struct ArrivalPose { var lift: CGFloat = 0; var scale: CGFloat = 1; var tilt: Double = 0 }

struct AgentConnectPanel: View {
    @Bindable var model: AgentConnectModel
    let provider: AgentProvider
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var keyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            switch model.phase(provider) {
            case .idle, .enteringKey: entry
            case .testing: testing
            case .connected(let masked): connected(masked)
            case .failed(let error): failed(error)
            }
        }
        .darvisPadding(.top, .roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Divider() }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.25), value: model.phase(provider))
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            Text("\(provider.title) API 키").font(.headline)
            HStack(spacing: DarvisSpace.compact.value) {
                SecureField("\(provider.title) API 키", text: $model.keyDraft, prompt: Text("\(provider.keyPrefix)… 붙여넣기"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .focused($keyFocused)
                    .onSubmit { model.submit() }
                    .accessibilityIdentifier("agent-connect-key")
                Button("연결") { model.submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("agent-connect-submit")
            }
            HStack {
                Link("\(provider.company) 키 만들기", destination: provider.keyPage).font(.callout)
                Spacer()
                if model.courier != nil {
                    Button(model.courierBusy ? "코리어 승인 중…" : "코리어에서 받기") { model.fetchFromCourier() }
                        .disabled(model.courierBusy)
                        .accessibilityIdentifier("agent-connect-courier")
                }
                Button("취소") { model.cancel() }.buttonStyle(.borderless)
            }
            if let error = model.courierError {
                Text(error).font(.caption).foregroundStyle(DarvisTheme.attention(for: scheme))
            }
        }
        .onAppear { keyFocused = true }
    }

    private var testing: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            ProgressView().controlSize(.small)
            Text("\(provider.title) 키 확인 중…").font(.headline)
        }
        .accessibilityElement(children: .combine)
    }

    private func connected(_ masked: String) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack(alignment: .center, spacing: DarvisSpace.regular.value) {
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text("\(provider.title) 연결됨").font(.headline)
                    if let name = model.model(provider) {
                        Text(name).font(.callout).foregroundStyle(.darvisSecondary)
                    }
                    if let error = model.disconnectError { Text(error).font(.callout).foregroundStyle(DarvisTheme.attention(for: scheme)) }
                }
                Spacer()
                Button("다시 확인") { model.retry() }.buttonStyle(.bordered)
                Button("연결 끊기", role: .destructive) { model.disconnect() }.buttonStyle(.bordered)
            }
            if AgentConnectModel.hasTestChat(provider) { chat }
            Text(provider.usage).font(.callout).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("agent-connect-connected")
    }

    @ViewBuilder private var chat: some View {
        if let reply = model.replies[provider] {
            HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                AgentProviderMark(provider: provider, size: 22)
                Text(reply).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(provider.title)의 답: \(reply)")
        }
        if let error = model.chatErrors[provider] {
            Text(error).font(.callout).foregroundStyle(DarvisTheme.attention(for: scheme))
        }
        HStack(spacing: DarvisSpace.compact.value) {
            TextField("\(provider.title)에게 말 걸기", text: $model.chatDraft, prompt: Text("\(provider.title)에게 말 걸기"))
                .labelsHidden().textFieldStyle(.roundedBorder)
                .onSubmit { model.ask() }
                .disabled(model.asking != nil)
                .accessibilityIdentifier("agent-connect-chat")
            if model.asking == provider {
                ProgressView().controlSize(.small)
            } else {
                Button("보내기") { model.ask() }
                    .disabled(model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func failed(_ error: AgentConnectError) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Label(error.title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(DarvisTheme.attention(for: scheme))
            Text(error.advice(for: provider)).font(.callout).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DarvisSpace.compact.value) {
                if error.retryable {
                    Button("다시 시도") { model.retry() }.buttonStyle(.borderedProminent)
                    Button("키 다시 입력") { model.editKey() }.buttonStyle(.bordered)
                } else {
                    Button("키 다시 입력") { model.editKey() }.buttonStyle(.borderedProminent)
                }
                if error.needsNewKey, error != .malformed, error != .empty {
                    Link("키 만들기", destination: provider.keyPage).font(.callout)
                }
                Spacer()
                Button("닫기") { model.cancel() }.buttonStyle(.borderless)
            }
        }
        .accessibilityIdentifier("agent-connect-error")
    }
}
