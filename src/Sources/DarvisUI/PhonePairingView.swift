#if os(iOS)
import SwiftUI
import AVFoundation
import Speech
import UIKit
import DarvisCore

public struct PhonePairingView: View {
    public enum ToolDestination: Equatable, Sendable {
        case thoughts, pages, browser, guide
    }

    @Bindable var pairing: PhonePairing
    var onOpenTool: ((ToolDestination) -> Void)?
    @State private var adding = false
    @State private var scans = false
    @State private var code = ""
    @State private var removing: PairedComputer?
    @State private var away = PhoneDecisionAway()
    @State private var speechLanguage: String = PhonePrefs.speechCode()
    @State private var micPermission: AVAudioApplication.recordPermission = AVAudioApplication.shared.recordPermission
    @State private var speechPermission: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PhonePrefs.themeKey) private var theme = "night"
    @AppStorage(PhonePrefs.deskFaceKey) private var deskFace = PhonePrefs.deskFaceDefault
    @AppStorage(PhonePrefs.answerSourceKey) private var answerSource = false
    @AppStorage(PhonePrefs.workDetailsKey) private var workDetails = false
    @AppStorage(PhonePrefs.hapticsKey) private var haptics = true
    @AppStorage(AddresseeSettings.enabledSetting) private var callAddressee: Bool
    @AppStorage(DarvisCharacterColor.storageKey) private var characterColor = DarvisCharacterColor.night.hex

    public init(pairing: PhonePairing, onOpenTool: ((ToolDestination) -> Void)? = nil) {
        self.pairing = pairing
        self.onOpenTool = onOpenTool
    }

    public var body: some View {
        NavigationStack {
            List {
                connectionSection
                voiceSection
                behaviorSection
                lookSection
                toolsSection
                if pairing.computers.isEmpty {
                    Section {
                        Button("화면 미리보기") {
                            pairing.model.loadDemo()
                            pairing.showSettings = false
                        }
                        .disabled(pairing.isBusy)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .toggleStyle(SwitchToggleStyle(tint: DarvisTheme.phoneSwitch(for: scheme)))
            .darvisCanvas()
            .navigationTitle("설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { pairing.showSettings = false }
                        .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                        .accessibilityLabel("설정 닫기")
                }
            }
            .sheet(isPresented: $scans) {
                NavigationStack {
                    QRScanner { value in scans = false; pairing.pair(code: value) }
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle("Mac 연결 코드 스캔")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) {
                            Button("닫기", systemImage: "xmark") { scans = false }
                                .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                        } }
                }
                .tint(DarvisTheme.accent(for: scheme))
            }
            .confirmationDialog("이 Mac을 목록에서 지울까요?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible) {
                if let computer = removing {
                    Button("지우기", role: .destructive) { pairing.remove(computer.id); removing = nil }
                }
            } message: {
                if let computer = removing {
                    Text("\(computer.name) · \(computer.address)\n저장한 연결·안 보낸 글 삭제 · Mac 작업은 계속")
                }
            }
            .task(id: pairing.selectedID) {
                async let t: Void = pairing.thoughts.checkSupport()
                async let p: Void = pairing.pages.checkSupport()
                async let a: Void = readAway()
                _ = await (t, p, a)
            }
            .onAppear {
                speechLanguage = PhonePrefs.speechCode()
                refreshPermissions()
            }
            .onChange(of: pairing.computers.count) { _, _ in adding = false; code = "" }
            .onDisappear { pairing.cancelPairing(); code = "" }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshPermissions()
                    Task {
                        async let p: Void = pairing.pages.checkSupport()
                        async let a: Void = readAway()
                        _ = await (p, a)
                    }
                }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
    }

    private var connectionSection: some View {
        Section {
            if pairing.computers.isEmpty {
                HStack(spacing: DarvisSpace.regular.value) {
                    Image(systemName: "desktopcomputer").font(.title3).foregroundStyle(.darvisSecondary)
                    Text("연결된 Mac 없음").foregroundStyle(.darvisSecondary)
                }
                .darvisPadding(.vertical, .tight)
            } else {
                ForEach(pairing.macs) { computer in
                    macRow(computer)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("지우기", role: .destructive) { removing = computer }
                                .disabled(!pairing.canChangeComputer)
                        }
                }
                if let hub = pairing.agentHub {
                    HStack(spacing: DarvisSpace.regular.value) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.darvisSecondary)
                        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                            Text(verbatim: hub.name).font(.body)
                            Text(verbatim: hub.address).font(.caption).foregroundStyle(.darvisSecondary)
                        }
                        Spacer(minLength: 0)
                        Button { removing = hub } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.darvisSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(!pairing.canChangeComputer)
                        .accessibilityLabel("\(hub.name) 지우기")
                    }
                }
                if pairing.selectedComputer != nil && !pairing.model.isConnected && !pairing.isBusy {
                    Button {
                        PhoneHaptics.play(.tap)
                        pairing.model.refresh()
                    } label: {
                        Label("다시 연결", systemImage: "arrow.clockwise")
                    }
                }
            }

            if pairing.isBusy {
                HStack(spacing: DarvisSpace.regular.value) {
                    ProgressView()
                    Text("Mac 확인 중")
                    Spacer(minLength: 0)
                    Button("취소") { pairing.cancelPairing() }
                        .font(.callout)
                }
            }

            if let error = pairing.error {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text(error).font(.callout).foregroundStyle(DarvisTheme.error(for: scheme))
                    if pairing.needsRestore {
                        Button("다시 시도", systemImage: "arrow.clockwise") { pairing.restore() }
                            .font(.callout)
                    }
                }
            }

            if !pairing.computers.isEmpty {
                Button {
                    withAnimation { adding.toggle() }
                } label: {
                    Label(adding ? "추가 닫기" : "다른 Mac 추가", systemImage: adding ? "minus.circle" : "plus.circle")
                }
                .disabled(!pairing.canChangeComputer)
            }

            if pairing.computers.isEmpty || adding {
                Button { scans = true } label: {
                    Label("연결 코드 스캔", systemImage: "qrcode.viewfinder")
                }
                .disabled(!pairing.canChangeComputer)

                PairingPasteControl { value in pairing.pair(code: value) }
                    .id(scheme)
                    .frame(maxWidth: .infinity, minHeight: DarvisTarget.minimum)
                    .disabled(!pairing.canChangeComputer)
                    .accessibilityLabel("연결 코드 붙여넣기")

                DisclosureGroup("코드 직접 입력") {
                    VStack(spacing: DarvisSpace.regular.value) {
                        SecureField("연결 코드", text: $code)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.plain).darvisPadding(.regular).frame(minHeight: DarvisTarget.minimum)
                            .darvisFieldSurface()
                        Button("연결") {
                            pairing.pair(code: code)
                        }
                        .frame(maxWidth: .infinity, minHeight: DarvisTarget.minimum)
                        .darvisPrimaryAction()
                        .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pairing.canChangeComputer)
                    }
                    .darvisPadding(.vertical, .compact)
                }
                .disabled(!pairing.canChangeComputer)
            }
        } header: {
            Text("연결")
        } footer: {
            Text("같은 Wi-Fi · Tailscale 100.x · Mac ‘휴대폰 연결’ 켜기")
        }
        .listRowBackground(DarvisTheme.cardFill(for: scheme))
    }

    private func macRow(_ computer: PairedComputer) -> some View {
        let selected = computer.id == pairing.selectedID
        let connected = selected && pairing.model.isConnected
        let dotColor: Color = selected
            ? (connected ? DarvisTheme.success(for: scheme) : DarvisTheme.attention(for: scheme))
            : Color.secondary.opacity(DarvisOpacity.disabled.value)
        return HStack(spacing: DarvisSpace.regular.value) {
            Button {
                PhoneHaptics.play(.tap)
                if selected { pairing.model.refresh() } else { _ = pairing.select(computer.id) }
            } label: {
                HStack(spacing: DarvisSpace.regular.value) {
                    Circle().fill(dotColor).frame(width: 8, height: 8)  // design-ok:
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text(verbatim: computer.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                        Text(verbatim: computer.address).font(.caption).foregroundStyle(.darvisSecondary)
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Text(connected ? "연결됨" : "끊김")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(connected ? DarvisTheme.success(for: scheme) : Color.secondary)
                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(DarvisTheme.accent(for: scheme))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!pairing.canChangeComputer)
            Button { removing = computer } label: {
                Image(systemName: "minus.circle").foregroundStyle(.darvisSecondary)
                    .frame(width: 32, height: 32)  // design-ok:
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!pairing.canChangeComputer)
            .accessibilityLabel("\(computer.name) 지우기")
        }
    }

    private var voiceSection: some View {
        Section {
            if !pairing.computers.isEmpty {
                Toggle("음성으로 답하기", isOn: $pairing.voiceRepliesEnabled)
                    .phoneSelectionHaptic(pairing.voiceRepliesEnabled)
                Toggle("긴 답은 앞부분만 말하기", isOn: $pairing.speaksOpeningOnly)
                    .phoneSelectionHaptic(pairing.speaksOpeningOnly)
                    .disabled(!pairing.voiceRepliesEnabled)
                Toggle("말 가려듣기", isOn: $callAddressee)
                    .phoneSelectionHaptic(callAddressee)
                Button {
                    if pairing.model.isSpeaking { pairing.model.stopSpeaking() }
                    else { pairing.model.previewVoiceReply() }
                } label: {
                    Label(pairing.model.isSpeaking ? "읽기 중지" : "목소리 들어보기",
                          systemImage: pairing.model.isSpeaking ? "stop.fill" : "speaker.wave.2")
                }
                .disabled(!pairing.voiceRepliesEnabled || pairing.model.isListening || pairing.model.isDemo)
            }
            Picker("인식 언어", selection: $speechLanguage) {
                ForEach(SpeechLanguages.options, id: \.code) { option in
                    Text(verbatim: option.title).tag(option.code)
                }
            }
            .onChange(of: speechLanguage) { _, code in
                PhoneHaptics.play(.selection)
                PhonePrefs.saveSpeechCode(code)
            }
            permissionRow(title: "마이크 권한", granted: micPermission == .granted, denied: micPermission == .denied) {
                if micPermission == .undetermined {
                    Task {
                        _ = await AVAudioApplication.requestRecordPermission()
                        refreshPermissions()
                    }
                } else {
                    openSystemSettings()
                }
            }
            permissionRow(title: "음성 인식 권한", granted: speechPermission == .authorized, denied: speechPermission == .denied || speechPermission == .restricted) {
                if speechPermission == .notDetermined {
                    SFSpeechRecognizer.requestAuthorization { _ in
                        Task { @MainActor in refreshPermissions() }
                    }
                } else {
                    openSystemSettings()
                }
            }
        } header: {
            Text("음성 및 통화")
        } footer: {
            Text("말로 보낸 답 읽기 · 통화는 항상 음성 출력")
        }
        .listRowBackground(DarvisTheme.cardFill(for: scheme))
    }

    private func permissionRow(title: String, granted: Bool, denied: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: title).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Text(granted ? "허용됨" : (denied ? "설정 필요" : "권한 필요"))
                    .font(.callout)
                    .foregroundStyle(granted ? DarvisTheme.success(for: scheme) : DarvisTheme.attention(for: scheme))
                if !granted {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                }
            }
        }
        .disabled(granted)
    }

    private var behaviorSection: some View {
        Section("동작") {
            Toggle("가로로 두면 책상 얼굴", isOn: $deskFace)
                .phoneSelectionHaptic(deskFace)
            Toggle("진동", isOn: $haptics)
                .phoneSelectionHaptic(haptics)
            Toggle("답한 모델 표시", isOn: $answerSource)
                .phoneSelectionHaptic(answerSource)
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Toggle("작업 과정 자세히", isOn: $workDetails)
                    .phoneSelectionHaptic(workDetails)
                Text("진행 문구 · 실행 정보 · 이어서 지시")
                    .font(.caption).foregroundStyle(.darvisSecondary)
            }
            if away.state != .hidden {
                Toggle(isOn: Binding(get: { away.isOn }, set: { on in
                    Task { await away.set(on, mac: pairing.selectedID, target: awayTarget) }
                })) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Text("외출")
                        if away.state == .offline { Text("끊김").font(.caption).foregroundStyle(.darvisSecondary) }
                    }
                }
                .phoneSelectionHaptic(away.isOn)
                .disabled(!away.isReady)
            }
        }
        .listRowBackground(DarvisTheme.cardFill(for: scheme))
    }

    private var lookSection: some View {
        Section("모양") {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                Text("테마").font(.body)
                Picker("테마", selection: $theme) {
                    ForEach(PhonePrefs.themes, id: \.id) { choice in Text(verbatim: choice.title).tag(choice.id) }
                }
                .pickerStyle(.segmented)
                .phoneSelectionHaptic(theme)
            }
            .darvisPadding(.vertical, .tight)
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                Text("캐릭터 색").font(.body)
                HStack(spacing: DarvisSpace.regular.value) {
                    ForEach(DarvisCharacterColor.presets, id: \.name) { preset in
                        let selected = DarvisCharacterColor.body(characterColor).hex == preset.color.hex
                        Button {
                            if characterColor != preset.color.hex { PhoneHaptics.play(.selection) }
                            characterColor = preset.color.hex
                        } label: {
                            Circle().fill(Color(red: preset.color.red, green: preset.color.green, blue: preset.color.blue))
                                .frame(width: 32, height: 32)  // design-ok:
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18)))
                                .padding(3)  // design-ok:
                                .overlay(Circle().strokeBorder(selected ? DarvisTheme.accent(for: scheme) : .clear, lineWidth: 2))
                                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("캐릭터 색 \(preset.name)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .darvisPadding(.vertical, .tight)
        }
        .listRowBackground(DarvisTheme.cardFill(for: scheme))
    }

    private var toolsSection: some View {
        Section("도구") {
            if pairing.thoughts.supports {
                toolRow("생각 녹음", systemImage: "waveform", destination: .thoughts)
            }
            if pairing.pages.supports {
                toolRow("페이지", systemImage: "doc.text", destination: .pages)
            }
            toolRow("실시간 브라우저", systemImage: "globe", destination: .browser)
            toolRow("사용 가이드", systemImage: "book", destination: .guide)
        }
        .listRowBackground(DarvisTheme.cardFill(for: scheme))
    }

    private func toolRow(_ title: String, systemImage: String, destination: ToolDestination) -> some View {
        Button {
            PhoneHaptics.play(.tap)
            if let onOpenTool {
                onOpenTool(destination)
                pairing.showSettings = false
            } else {
                pairing.showSettings = false
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    switch destination {
                    case .thoughts: pairing.showThoughts = true
                    case .pages: pairing.showPages = true
                    case .browser: pairing.showBrowser = true
                    case .guide: pairing.showGuide = true
                    }
                }
            }
        } label: {
            HStack {
                Label(title, systemImage: systemImage).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
            }
        }
    }

    private func refreshPermissions() {
        micPermission = AVAudioApplication.shared.recordPermission
        speechPermission = SFSpeechRecognizer.authorizationStatus()
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private var awayTarget: (any DecisionPushTarget)? {
        pairing.pushMacs.first { $0.key == pairing.selectedID }?.target as? any DecisionPushTarget
    }

    private func readAway() async {
        #if targetEnvironment(simulator)
        switch ProcessInfo.processInfo.environment["DARVIS_PHONE_AWAY"] {
        case "on"?: away.preview(.ready(true)); return
        case "off"?: away.preview(.ready(false)); return
        case "offline"?: away.preview(.offline); return
        default: break
        }
        #endif
        await away.refresh(mac: pairing.selectedID, target: awayTarget)
    }
}

private struct PairingPasteControl: UIViewRepresentable {
    var onPaste: (String) -> Void
    func makeUIView(context: Context) -> PairingPasteTarget {
        PairingPasteTarget(scheme: context.environment.colorScheme, onPaste: onPaste)
    }
    func updateUIView(_ view: PairingPasteTarget, context: Context) {
        view.onPaste = onPaste
        view.isUserInteractionEnabled = context.environment.isEnabled
        view.alpha = context.environment.isEnabled ? 1 : 0.5
    }
}

private final class PairingPasteTarget: UIView {
    var onPaste: (String) -> Void
    init(scheme: ColorScheme, onPaste: @escaping (String) -> Void) {
        self.onPaste = onPaste
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        let configuration = UIPasteControl.Configuration()
        configuration.baseBackgroundColor = UIColor(DarvisTheme.cardFill(for: scheme))
        configuration.baseForegroundColor = scheme == .dark ? .white : .black
        configuration.cornerStyle = .capsule
        configuration.displayMode = .iconAndLabel
        let control = UIPasteControl(configuration: configuration)
        control.target = self
        control.translatesAutoresizingMaskIntoConstraints = false
        control.accessibilityLabel = "연결 코드 붙여넣기"
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor),
            control.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            guard let value = object as? String else { return }
            Task { @MainActor in self?.onPaste(value) }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController { ScannerController(onCode: onCode) }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}
    static func dismantleUIViewController(_ controller: ScannerController, coordinator: ()) { controller.stop() }
}

private final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "darvis.camera")
    private var preview: AVCaptureVideoPreviewLayer?
    private var hasResult = false
    private var stopped = false
    private let onCode: (String) -> Void
    init(onCode: @escaping (String) -> Void) { self.onCode = onCode; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        Task { @MainActor in
            let authorized = await AVCaptureDevice.requestAccess(for: .video)
            guard !self.stopped else { return }
            guard authorized, let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
                showError("카메라를 사용할 수 없어요. 설정에서 권한을 허용하거나 연결 코드를 붙여넣어 주세요."); return
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { showError("카메라를 시작하지 못했어요."); return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            queue.async { [session] in session.startRunning() }
        }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
    func stop() { stopped = true; queue.async { [session] in session.stopRunning() } }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !hasResult, !stopped, let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        hasResult = true; stop(); onCode(code)
    }
    private func showError(_ message: String) {
        let label = UILabel(); label.text = message
        label.textColor = .white; label.numberOfLines = 0; label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(label)
        NSLayoutConstraint.activate([label.centerYAnchor.constraint(equalTo: view.centerYAnchor), label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28), label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28)])
    }
}
#endif
