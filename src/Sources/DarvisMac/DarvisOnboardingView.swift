import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

struct DarvisOnboardingView: View {
    static let completedKey = "darvis.onboarding.completed"

    enum Step: Int, CaseIterable { case hello, permissions, connections, personal, done, learn, name, taste, instructions, profile }

    static var steps: [Step] {
        WorkHistoryLearnSession.isAvailable
            ? [.hello, .permissions, .connections, .name, .taste, .instructions, .learn, .personal, .profile, .done]
            : [.hello, .permissions, .connections, .personal, .done]
    }

    static let ownButtons: Set<Step> = [.instructions, .learn, .profile]

    @AppStorage private var characterColor: String
    @Environment(\.colorScheme) private var colorScheme
    @State var step: Step = .hello
    @State private var granted: [PermissionItem: Bool] = [:]
    @State private var connections: [ConnectionItem: ConnectionStatus] = [:]
    @State private var viewportHeight: CGFloat = 0
    @State private var availability: ModelAvailability?
    @State private var checking = false
    @Bindable var model: DarvisViewModel
    var shortcutAvailable: Bool
    var defaults: UserDefaults = .standard
    var injected: ConnectionReport? = nil
    var learnSession: WorkHistoryLearnSession? = nil
    var instructionsSession: GuestInstructionsSession? = nil
    @State private var draft: GuestProfileDraft
    @State private var profileText: String?
    var onFinish: () -> Void

    init(step: Step = .hello, model: DarvisViewModel, shortcutAvailable: Bool,
         defaults: UserDefaults = .standard, injected: ConnectionReport? = nil, learnSession: WorkHistoryLearnSession? = nil,
         instructionsSession: GuestInstructionsSession? = nil, draft: GuestProfileDraft? = nil,
         onFinish: @escaping () -> Void) {
        _step = State(initialValue: step)
        self.model = model; self.shortcutAvailable = shortcutAvailable
        self.defaults = defaults; self.injected = injected; self.learnSession = learnSession; self.onFinish = onFinish
        self.instructionsSession = instructionsSession
        _draft = State(initialValue: draft ?? GuestProfileDraft())
        _characterColor = AppStorage(DarvisCharacterColor.setting, store: defaults)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            HStack {
                Text("\((Self.steps.firstIndex(of: step) ?? 0) + 1)/\(Self.steps.count)")
                    .font(.caption).foregroundStyle(.darvisSecondary)
                Spacer()
                if step != .done {
                    Button("나중에 하기") { finish() }.buttonStyle(.borderless).foregroundStyle(.darvisSecondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: viewportHeight, alignment: .center)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
            if !Self.ownButtons.contains(step) {
            HStack {
                if step != .hello && step != .done {
                    Button("이전") { move(-1) }
                }
                Spacer()
                if step == .done {
                    Button("가이드 보기") { finish(); UsageGuideWindowController.shared.show() }
                }
                Button(step == .done ? "시작하기" : "다음") { step == .done ? finish() : move(1) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            }
        }
        .darvisPadding(.loose)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tint(DarvisTheme.accent(for: colorScheme))
        .onAppear {
            refreshPermissions()
            if step == .connections && connections.isEmpty { Task { await check() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
            if step == .connections && !checking { Task { await check() } }
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .hello:
            DarvisCharacterSwatch(hex: characterColor).frame(width: 104, height: 104).padding(-12)  // design-ok:
            Text("안녕하세요, Darvis예요.").font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)  // copy:voice
            NotchHowTo().darvisPadding(.vertical, .compact)
            if DarvisProfile.newUser {
                guestKeys
            } else {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if TalkShortcutCenter.shared.isRegistered(.voice) {
                    Label("\(TalkShortcutCenter.shared.display(.voice)) 누른 채 말하기 · 떼면 보내기", systemImage: "keyboard")
                    Label("\(TalkShortcutCenter.shared.display(.point)) 누른 채 가리키며 말하기", systemImage: "hand.point.up.left")
                } else {
                    Label("패널의 얼굴을 누른 채 말하기 · 떼면 보내기", systemImage: "keyboard")
                }
                Label("보내기·결제·비밀번호는 늘 먼저 확인", systemImage: "hand.raised")
                Label("⌃⌥S: 하던 조작 바로 멈춤", systemImage: "stop.circle")
            }
            .labelStyle(OnboardingBulletStyle())
            .foregroundStyle(.darvisSecondary)
            }
        case .permissions:
            Text("권한 세 가지").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            ForEach(PermissionItem.allCases) { item in
                HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
                    Image(systemName: item.symbol).frame(width: DarvisTheme.iconColumn).foregroundStyle(.darvisSecondary)
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text(item.title).font(.body.weight(.medium))
                        Text(item.purpose).font(.callout).foregroundStyle(.darvisSecondary)
                        if item == .screen && granted[item] != true {
                            Text("켠 뒤 Darvis 다시 열기 필요").font(.caption).foregroundStyle(.darvisSecondary)
                        }
                    }
                    Spacer()
                    if granted[item] == true {
                        Label("켜짐", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon)
                            .foregroundStyle(DarvisTheme.success(for: colorScheme))
                    } else {
                        Button("켜기…") { Task { await item.request(); refreshPermissions() } }
                    }
                }
            }
        case .connections:
            Text("연결 확인").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            if DarvisProfile.newUser {
                guestConnections
            } else {
                ConnectionRows(statuses: connections, checking: checking) { await check() }
            }
            Button { Task { await check() } } label: {
                Label(checking ? "확인하는 중…" : "다시 확인", systemImage: "arrow.clockwise")
            }
            .disabled(checking)
        case .personal:
            Text("내 Darvis").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            DarvisCharacterSwatch(hex: characterColor).frame(width: 84, height: 84).padding(-8)  // design-ok:
            DarvisColorPad(hex: $characterColor)
            Toggle("말로 물으면 음성으로 답하기", isOn: $model.voiceRepliesEnabled)
            Button { model.isSpeaking ? model.stopSpeaking() : model.previewVoiceReply() } label: {
                Label(model.isSpeaking ? "읽기 중지" : "목소리 들어보기", systemImage: model.isSpeaking ? "stop.fill" : "speaker.wave.2")
            }
            .disabled(!model.voiceRepliesEnabled)
        case .name:
            GuestNameStep(draft: draft)
        case .taste:
            GuestTasteStep(draft: draft)
        case .instructions:
            GuestInstructionsView(draft: draft, session: instructionsSession) { move(1) }
        case .learn:
            WorkHistoryLearnView(draft: draft, session: learnSession) { move(1) }
        case .profile:
            GuestProfileEditor(text: Binding(get: { profileText ?? draft.document }, set: { profileText = $0 }),
                               title: "이렇게 기억할게요 — 고쳐도 돼요",  // copy:voice
                               saveHelp: "대화에 쓰는 내 소개 · 이 Mac에만 저장",
                               onSaved: { move(1) }, onLater: { move(1) })
        case .done:
            Text("준비됐어요.").font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)  // copy:voice
        }
    }

    @ViewBuilder private var guestKeys: some View {
        let talk = TalkShortcutCenter.shared
        let voice = talk.spoken(.voice), point = talk.spoken(.point)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Label("\(voice) 누른 채 말하기 · 떼면 보내기", systemImage: "keyboard")
            Label("\(point) 누른 채 가리키며 말하기", systemImage: "hand.point.up.left")
            Label("⌃⌥S: 하던 일 멈춤", systemImage: "stop.circle")
            Label("보내기·결제·비밀번호는 늘 먼저 확인", systemImage: "hand.raised")
        }
        .labelStyle(OnboardingBulletStyle())
        .foregroundStyle(.darvisSecondary)
    }

    private var guestReady: Bool { availability.map { $0.codex || $0.claude } ?? true }

    @ViewBuilder private var guestConnections: some View {
        if !guestReady, let availability {
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                Label("대화 모델 필요: ChatGPT·Claude", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                    .font(.body.weight(.medium))
                Text("하나만 있어도 됨 · 아래에서 설치").font(.callout)
                if availability.codexInstalled && !availability.codex { AgentInstallActions(item: .codex, loggedOut: true) }
                if availability.claudeInstalled && !availability.claude { AgentInstallActions(item: .claude, loggedOut: true) }
            }
            .darvisPadding(.roomy)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DarvisTheme.attention(for: colorScheme).opacity(0.12), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(DarvisTheme.attention(for: colorScheme).opacity(0.45)))
        }
        ConnectionRows(statuses: connections, checking: checking, recheck: { await check() }, items: [.codex, .claude])
        DisclosureGroup("Chrome 연결 (선택)") {
            ConnectionRows(statuses: connections, checking: checking, recheck: { await check() }, items: [.chrome])
                .darvisPadding(.top, .compact)
        }
    }

    private func move(_ delta: Int) {
        let steps = Self.steps
        guard let index = steps.firstIndex(of: step), steps.indices.contains(index + delta) else { return }
        let next = steps[index + delta]
        step = next
        if next == .connections && connections.isEmpty { Task { await check() } }
        if next == .permissions { refreshPermissions() }
    }

    private func refreshPermissions() {
        granted = Dictionary(uniqueKeysWithValues: PermissionItem.allCases.map { ($0, $0.granted) })
    }

    private func check() async {
        checking = true
        let report: ConnectionReport
        if let injected { report = injected } else {
            report = await ConnectionChecks.all()
            WorkHistoryLearnCenter.shared.relocate()
        }
        connections = report.statuses
        availability = report.availability
        checking = false
    }

    private func finish() {
        defaults.set(true, forKey: Self.completedKey)
        onFinish()
    }
}

struct ConnectionRows: View {
    var statuses: [ConnectionItem: ConnectionStatus]
    var checking: Bool
    var recheck: () async -> Void = {}
    var items: [ConnectionItem] = ConnectionItem.visible
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ForEach(items) { item in
            let status = statuses[item] ?? .init(state: .checking, detail: checking ? "" : "아직 확인 안 됨")
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                row(item, status)
                ConnectionActions(item: item, status: status, recheck: recheck)
            }
        }
    }

    private func row(_ item: ConnectionItem, _ status: ConnectionStatus) -> some View {
            HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
                Image(systemName: item.symbol).frame(width: DarvisTheme.iconColumn).foregroundStyle(.darvisSecondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(item.title).font(.body.weight(.medium))
                    if !status.detail.isEmpty {
                        Text(status.detail).font(.callout).foregroundStyle(.darvisSecondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 8)
                badge(status.state)
            }
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func badge(_ state: ConnectionStatus.State) -> some View {
        switch state {
        case .checking: ProgressView().controlSize(.small).accessibilityLabel("확인하는 중")
        case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(DarvisTheme.success(for: colorScheme)).accessibilityLabel("연결됨")
        case .off: Image(systemName: "pause.circle.fill").foregroundStyle(.darvisSecondary).accessibilityLabel("꺼짐")
        case .missing: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(DarvisTheme.attention(for: colorScheme)).accessibilityLabel("연결 안 됨")
        }
    }
}

struct DarvisCharacterSwatch: View {
    var hex: String
    var body: some View {
        GeometryReader { geometry in
            DarvisCharacter(state: .idle, diameter: min(geometry.size.width, geometry.size.height) * 0.62, color: DarvisCharacterColor.body(hex))
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }
}

private struct NotchHowTo: View {
    var body: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            step("올리면", width: 54, height: 12, dots: false)
            step("조작부", width: 86, height: 22, dots: true)
            step("누르면 대화", width: 112, height: 46, dots: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("노치: 올리면 조작부, 누르면 대화")
    }

    private func step(_ title: String, width: CGFloat, height: CGFloat, dots: Bool) -> some View {
        VStack(spacing: DarvisSpace.compact.value) {
            UnevenRoundedRectangle(bottomLeadingRadius: min(height / 2, 12), bottomTrailingRadius: min(height / 2, 12), style: .continuous)
                .fill(DarvisTheme.notchCanvas)
                .overlay(alignment: .bottom) {
                    if dots {
                        HStack(spacing: DarvisSpace.tight.value) { ForEach(0..<3, id: \.self) { _ in Circle().fill(DarvisNotchStyle.tertiaryText).frame(width: 4, height: 4) } }
                            .darvisPadding(.bottom, .compact)
                    }
                }
                .frame(width: width, height: height)
                .frame(height: 46, alignment: .top)
            Text(title).font(.caption).foregroundStyle(.darvisSecondary)
        }
        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .regular)
        .frame(maxWidth: .infinity)
        .background(DarvisTheme.fieldFill, in: RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius, style: .continuous))
    }
}

private struct OnboardingBulletStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.regular.value) {
            configuration.icon.frame(width: DarvisTheme.iconColumn)
            configuration.title
        }
    }
}
