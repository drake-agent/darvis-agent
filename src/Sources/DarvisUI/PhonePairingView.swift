#if os(iOS)
import SwiftUI
import AVFoundation
import UIKit
import DarvisCore

public struct PhonePairingView: View {
    @Bindable var pairing: PhonePairing
    @State private var adding = false
    @State private var scans = false
    @State private var code = ""
    @State private var advanced = false
    @State private var away = PhoneDecisionAway()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PhonePrefs.themeKey) private var theme = "night"
    @AppStorage(PhonePrefs.deskFaceKey) private var deskFace = true
    @AppStorage(PhonePrefs.answerSourceKey) private var answerSource = false
    @AppStorage(PhonePrefs.workDetailsKey) private var workDetails = false
    @AppStorage(PhonePrefs.hapticsKey) private var haptics = true
    @AppStorage(DarvisCharacterColor.storageKey) private var characterColor = DarvisCharacterColor.night.hex

    public init(pairing: PhonePairing) { self.pairing = pairing }

    public var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.section.value) {
                    group("연결") { connection }
                    if !pairing.computers.isEmpty { group("음성") { voice } }
                    group("모양") { look }
                    if pairing.thoughts.supports {
                        Button {
                            pairing.showSettings = false
                            Task { try? await Task.sleep(for: .milliseconds(450)); pairing.showThoughts = true }
                        } label: {
                            Label("생각 녹음", systemImage: "waveform").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.foregroundStyle(.primary).phoneTapTick()
                    }
                    if pairing.pages.supports {
                        Button {
                            pairing.showSettings = false
                            Task { try? await Task.sleep(for: .milliseconds(450)); pairing.showPages = true }
                        } label: {
                            Label("페이지", systemImage: "doc.text").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.foregroundStyle(.primary).phoneTapTick()
                    }
                    Button {
                        pairing.showSettings = false
                        Task { try? await Task.sleep(for: .milliseconds(450)); pairing.showGuide = true }
                    } label: {
                        Label("사용 가이드", systemImage: "book").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.foregroundStyle(.primary).phoneTapTick()
                    advancedGroup
                    Color.clear.frame(height: 1).id("settings-end")
                }.padding(DarvisTheme.horizontalPadding).frame(maxWidth: 520).frame(maxWidth: .infinity)
            }
            #if targetEnvironment(simulator)
            .task {
                guard ProcessInfo.processInfo.environment["DARVIS_PHONE_SETTINGS"] == "bottom" else { return }
                advanced = true
                try? await Task.sleep(for: .milliseconds(600))
                proxy.scrollTo("settings-end", anchor: .bottom)
            }
            #endif
            }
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
                        .navigationTitle("Mac의 연결 코드 스캔")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) {
                            Button("닫기", systemImage: "xmark") { scans = false }
                                .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                        } }
                }
                .tint(DarvisTheme.accent(for: scheme))
            }
            .task(id: pairing.selectedID) { await pairing.thoughts.checkSupport(); await pairing.pages.checkSupport() }
            .task(id: pairing.selectedID) { await readAway() }
            .onChange(of: pairing.computers.count) { _, _ in adding = false; code = "" }
            .onDisappear { pairing.cancelPairing(); code = "" }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await pairing.pages.checkSupport(); await readAway() } }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(.darvisSecondary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) { content() }
                .toggleStyle(SwitchToggleStyle(tint: DarvisTheme.phoneSwitch(for: scheme)))
        }
    }

    @ViewBuilder private var connection: some View {
        PairedComputersView(pairing: pairing, showsTitle: false)
        if !pairing.computers.isEmpty {
            Button { adding.toggle() } label: {
                Label(adding ? "추가 닫기" : "다른 Mac 추가", systemImage: adding ? "minus" : "plus")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.darvisGlass(Capsule())).foregroundStyle(.primary)
                .disabled(!pairing.canChangeComputer)
        }
        if pairing.computers.isEmpty || adding {
            VStack(spacing: DarvisTheme.sectionSpacing) {
                Button { scans = true } label: {
                    Label("연결 코드 스캔", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.darvisPrimaryAction()
                PairingPasteControl { value in pairing.pair(code: value) }
                .id(scheme)
                .frame(maxWidth: .infinity, minHeight: 44).darvisGlass(in: Capsule())
                .accessibilityLabel("연결 코드 붙여넣기")
                DisclosureGroup("코드 직접 입력") {
                    VStack(spacing: DarvisSpace.regular.value) {
                        SecureField("Mac에서 복사한 연결 코드", text: $code)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.plain).darvisPadding(.regular).frame(minHeight: 44)
                            .darvisFieldSurface()
                        Button("연결") {
                            pairing.pair(code: code)
                        }.frame(minHeight: 44).darvisPrimaryAction()
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.darvisPadding(.top, .regular)
                }.font(.callout).darvisPadding(.top, .compact)
            }.disabled(!pairing.canChangeComputer)
        }
    }

    @ViewBuilder private var voice: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Toggle("음성으로 답하기", isOn: $pairing.voiceRepliesEnabled)
                .frame(minHeight: 44).phoneSelectionHaptic(pairing.voiceRepliesEnabled)
            Text("말로 보낸 것만 읽기 · 마이크를 누르면 멈춤")
                .font(.caption).foregroundStyle(.darvisSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button {
            if pairing.model.isSpeaking { pairing.model.stopSpeaking() }
            else { pairing.model.previewVoiceReply() }
        } label: {
            Label(pairing.model.isSpeaking ? "읽기 중지" : "목소리 들어보기",
                  systemImage: pairing.model.isSpeaking ? "stop.fill" : "speaker.wave.2")
                .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.darvisGlass(Capsule())).foregroundStyle(.primary)
            .disabled(!pairing.voiceRepliesEnabled || pairing.model.isListening || pairing.model.isDemo)
    }

    @ViewBuilder private var look: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("테마").font(.body)
            Picker("테마", selection: $theme) {
                ForEach(PhonePrefs.themes, id: \.id) { choice in Text(verbatim: choice.title).tag(choice.id) }
            }
            .pickerStyle(.segmented)
            .phoneSelectionHaptic(theme)
        }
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
                            .frame(width: 34, height: 34)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.18)))
                            .padding(3)  // design-ok:
                            .overlay(Circle().strokeBorder(selected ? DarvisTheme.accent(for: scheme) : .clear, lineWidth: 2))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.darvisPress)
                    .accessibilityLabel("캐릭터 색 \(preset.name)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        Toggle("가로로 두면 책상 얼굴", isOn: $deskFace).frame(minHeight: 44).phoneSelectionHaptic(deskFace)
        Toggle("답한 모델 표시", isOn: $answerSource).frame(minHeight: 44).phoneSelectionHaptic(answerSource)
        Toggle("진동", isOn: $haptics).frame(minHeight: 44).phoneSelectionHaptic(haptics)
        if away.state != .hidden {
            Toggle(isOn: Binding(get: { away.isOn }, set: { on in
                Task { await away.set(on, mac: pairing.selectedID, target: awayTarget) }
            })) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text("외출")
                    if away.state == .offline { Text("끊김").font(.caption).foregroundStyle(.darvisSecondary) }
                }
            }
            .frame(minHeight: 44).phoneSelectionHaptic(away.isOn).disabled(!away.isReady)
        }
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Toggle("작업 과정 자세히", isOn: $workDetails).frame(minHeight: 44).phoneSelectionHaptic(workDetails)
            Text("진행 문구·실행 정보·이어서 지시·실행 확인 기록")
                .font(.caption).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
        }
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

    private var advancedGroup: some View {
        DisclosureGroup("고급", isExpanded: $advanced) {
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                Label("같은 Wi-Fi · Mac마다 ‘휴대폰 연결’ 켜기", systemImage: "wifi")
                    .font(.caption).foregroundStyle(.darvisSecondary).symbolRenderingMode(.hierarchical)
                Text("Tailscale은 Mac에서 100.x 주소")
                    .font(.caption).foregroundStyle(.darvisSecondary)
                if pairing.computers.isEmpty {
                    Button("화면 미리보기") { pairing.model.loadDemo(); pairing.showSettings = false }
                        .buttonStyle(.bordered).phoneTapTick().disabled(pairing.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).darvisPadding(.top, .compact)
        }
        .font(.callout).tint(.secondary)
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
