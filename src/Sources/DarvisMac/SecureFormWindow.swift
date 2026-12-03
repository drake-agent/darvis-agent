#if os(macOS)
import AppKit
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor final class SecureFormModel: ObservableObject {
    let prompt: SecureFormPrompt
    @Published var values: [Int: String] = [:]
    @Published var phase: SecureFormPhase = .editing

    init(prompt: SecureFormPrompt) { self.prompt = prompt }

    var canFill: Bool { phase == .editing && prompt.fields.contains { $0.role != .payment && !(values[$0.id] ?? "").isEmpty } }

    func takeEntries() -> [SecureFormEntry] {
        let entries = prompt.fields.compactMap { field -> SecureFormEntry? in
            guard field.role != .payment, let value = values[field.id], !value.isEmpty else { return nil }
            return SecureFormEntry(id: field.id, value: value)
        }
        values = [:]
        return entries
    }

    func drop() { values = [:] }
}

struct SecureFormView: View {
    @ObservedObject var model: SecureFormModel
    let onAction: (SecureFormAction) -> Void

    private func placeholder(_ role: SecureFormRole) -> String {
        switch role {
        case .username: "아이디"
        case .email: "이메일"
        case .password: "비밀번호"
        case .otp: "인증 코드"
        case .payment: "결제 정보"
        case .other: "입력"
        }
    }

    private func binding(_ id: Int) -> Binding<String> {
        Binding(get: { model.values[id] ?? "" }, set: { model.values[id] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
                Image(systemName: "globe").font(.system(size: DarvisTextSize.display.value, weight: .regular)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {  // design-ok:
                    Text(verbatim: model.prompt.host).font(.system(size: 22, weight: .semibold)).lineLimit(1).truncationMode(.middle)  // design-ok:
                    if !model.prompt.title.isEmpty {
                        Text(verbatim: model.prompt.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                ForEach(model.prompt.fields.filter { $0.role != .payment }) { field in
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        Text(verbatim: field.label.isEmpty ? placeholder(field.role) : field.label).font(.caption).foregroundStyle(.secondary)
                        if field.role.isSecret {
                            SecureField(placeholder(field.role), text: binding(field.id))
                        } else {
                            TextField(placeholder(field.role), text: binding(field.id)).autocorrectionDisabled()
                        }
                    }
                    .disabled(model.phase != .editing)
                }
                if model.prompt.fields.contains(where: { $0.role == .payment }) {
                    Text("결제 정보 입력은 지원하지 않아요").font(.caption).foregroundStyle(.secondary) // copy:voice
                }
            }
            .textFieldStyle(.roundedBorder)
            if model.phase == .onePassword {
                Label(SecureForm.onePasswordHint, systemImage: "key.fill").font(.callout)
            }
            HStack(spacing: DarvisSpace.compact.value) {
                if model.prompt.offersOnePassword, model.phase == .editing {
                    Button("1Password로 채우기") { onAction(.onePassword) } // copy:voice
                }
                Spacer(minLength: 0)
                Button("취소") { onAction(.cancel) }.keyboardShortcut(.cancelAction)
                if model.phase == .editing {
                    Button("채우기") { onAction(.fill(model.takeEntries())) }
                        .keyboardShortcut(.defaultAction).disabled(!model.canFill)
                }
            }
        }
        .padding(22)  // design-ok:
        .frame(width: 440)
    }
}

@MainActor final class SecureFormWindowController: NSObject, SecureFormPresenting, NSWindowDelegate {
    private var window: NSWindow?
    private var model: SecureFormModel?
    private var onAction: ((SecureFormAction) -> Void)?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func show(_ prompt: SecureFormPrompt, onAction: @escaping @MainActor (SecureFormAction) -> Void) {
        dismiss(sending: .cancel)
        let model = SecureFormModel(prompt: prompt)
        self.model = model
        self.onAction = onAction
        let view = SecureFormView(model: model) { [weak self] action in self?.send(action) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 320), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Darvis 로그인 입력"
        window.level = .floating
        window.contentView = NSHostingView(rootView: view)
        window.delegate = self
        window.center()
        self.window = window
        let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss(sending: .cancel) }
            }))
        }
        observers.append((distributed, distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss(sending: .cancel) }
        }))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func setPhase(_ phase: SecureFormPhase, for id: UUID) {
        guard let model, model.prompt.id == id else { return }
        model.phase = phase
    }

    func close(_ id: UUID) {
        guard model?.prompt.id == id else { return }
        dismiss(sending: nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        window = nil
        dismiss(sending: .cancel)
    }

    private func send(_ action: SecureFormAction) {
        if case .cancel = action { dismiss(sending: .cancel); return }
        onAction?(action)
    }

    private func dismiss(sending action: SecureFormAction?) {
        let handler = onAction
        onAction = nil
        model?.drop(); model = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        if let window { self.window = nil; window.delegate = nil; window.close() }
        if let action, let handler { handler(action) }
    }
}

@MainActor func renderSecureForm(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let prompt = SecureFormPrompt(host: "login.example.com", title: "Example · 로그인", fields: [
        SecureFormField(id: 0, role: .username, label: "이메일 또는 아이디"),
        SecureFormField(id: 1, role: .password, label: "비밀번호"),
        SecureFormField(id: 2, role: .payment, label: "카드 번호"),
    ], offersOnePassword: true)
    let model = SecureFormModel(prompt: prompt)
    model.values = [0: "alex@example.com", 1: "fixture-only"]
    let view = SecureFormView(model: model) { _ in }.background(Color(nsColor: .windowBackgroundColor))
    try await agentSnapshot(AnyView(view), size: CGSize(width: 440, height: 312), to: directory.appendingPathComponent("secure-form.png"))
    let onePassword = SecureFormModel(prompt: prompt)
    onePassword.phase = .onePassword
    let waiting = SecureFormView(model: onePassword) { _ in }.background(Color(nsColor: .windowBackgroundColor))
    try await agentSnapshot(AnyView(waiting), size: CGSize(width: 440, height: 344), to: directory.appendingPathComponent("secure-form-1password.png"))
}
#endif
