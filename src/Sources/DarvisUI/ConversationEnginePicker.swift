import SwiftUI
import DarvisCore

enum ConversationEngineText {
    static let billing = "API 요금"
    static let billingEnglish = "Billed to your API key"
    static let needsConnection = "연결 필요"
    static let menuTitle = "이 대화의 모델"
    static let openAgentConnect = "에이전트 연결 열기"
    static let openAgentConnectEnglish = "Open Agent Connect"
    static let connectMore = "모델 더 연결하기"
    static let autoDetail = "Darvis가 고름"
    static let cortexAutoTitle = "자동"
    static let cortexAutoDetail = "Cortex · 본체"
    static let defaultModelDetail = "Darvis 기본"
    static let noDepth = "깊이 조절 없음"
    static let depthTitle = "생각 깊이"
    static let fast = "빠르게"
    static let deep = "깊게"
    static func depth(_ deep: Bool) -> String { deep ? Self.deep : fast }
}

extension DarvisViewModel {
    public var conversationEngineRoot: UUID? {
        guard let context = composerContextTask, context.kind == .conversation, context.agentConversation != true else { return nil }
        var root = context
        var seen: Set<UUID> = [root.id]
        while let parentID = root.parentTaskID, seen.insert(parentID).inserted,
              let parent = tasks.first(where: { $0.id == parentID }), parent.kind == .conversation {
            root = parent
        }
        return root.id
    }

    public var showsConversationEnginePicker: Bool {
        guard offersConversationEngines else { return false }
        guard let context = composerContextTask else { return true }
        return context.kind == .conversation && context.agentConversation != true
    }

    public var currentConversationEngine: ConversationEngine {
        _ = conversationEngineRevision
        return conversationEngines.shown(chain: conversationEngineRoot, settings: ModelPreferences.current.conversation)
    }

    public var conversationEngineChoices: [ConversationEngine] { ConversationEngine.pickerChoices() }

    public func isConversationEngineReady(_ engine: ConversationEngine) -> Bool {
        if let provider = engine.agentProvider { return keyEngineConnected?(provider) ?? false }
        guard DarvisProfile.isGuest else { return true }
        let availability = AgentAvailability.current
        switch engine {
        case .gpt: return availability.codexReady
        case .claude: return availability.claudeReady
        default: return true
        }
    }

    public func chooseConversationEngine(_ engine: ConversationEngine) {
        guard isConversationEngineReady(engine) else { openAgentConnect(); return }
        if let root = conversationEngineRoot { conversationEngines.choose(engine, for: root) }
        else { conversationEngines.choosePending(engine) }
        conversationEngineRevision += 1
    }

    public func isConversationAutoRouted(defaults: UserDefaults = .standard) -> Bool {
        _ = conversationEngineRevision
        guard CortexConfig.autoRouteAvailableOnDevice(defaults) else { return false }
        let settingsChoice = ModelPreferences(defaults: defaults).conversation
        if settingsChoice == .local || settingsChoice == .antigravity { return false }
        return !conversationEngines.isManuallyPicked(chain: conversationEngineRoot)
    }

    public func chooseConversationAuto() {
        conversationEngines.clearPick(for: conversationEngineRoot)
        conversationEngineRevision += 1
    }

    public func openAgentConnect() { openSettings(page: .models) }
}

struct BillingBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.darvisNotch) private var notch

    var body: some View {
        let tint = DarvisTheme.attention(for: notch ? .dark : colorScheme)
        Text(verbatim: ConversationEngineText.billing)
            .font(.captionFloor.weight(.medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize()
            .darvisPadding(.horizontal, .compact).frame(height: 18)
            .background(Capsule().fill(tint.opacity(notch || colorScheme == .dark ? 0.14 : 0.08)))
            .help(ConversationEngineText.billingEnglish)
            .accessibilityLabel("\(ConversationEngineText.billing), \(ConversationEngineText.billingEnglish)")
    }
}

struct ConversationEngineChip: View {
    @Bindable var model: DarvisViewModel
    @Environment(\.darvisNotch) private var notch
    @State private var showsMenu = false
    @State private var pickRevision = 0
    #if os(macOS)
    @State private var hovering = false
    #endif

    static func hasDepth(_ engine: ConversationEngine) -> Bool { ConversationModelPick.hasPicks(engine) }
    @AppStorage(ModelPreferences.conversationKey) private var settingsConversation = ""

    var body: some View {
        let _ = settingsConversation
        let _ = pickRevision
        let engine = model.currentConversationEngine
        let autoRouted = model.isConversationAutoRouted()
        let foreground = notch ? DarvisNotchStyle.accent : Color.primary
        Button { showsMenu.toggle() } label: {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: autoRouted ? "sparkles" : (engine.billsAPIKey ? "key.fill" : "cpu"))
                    .font(.caption2.weight(.semibold))
                Text(verbatim: autoRouted ? ConversationEngineText.cortexAutoTitle : Self.chipTitle(engine))
                    .font(.captionFloor.weight(.medium))
                    .lineLimit(1)
                    .contentTransition(.identity)
                if !autoRouted, engine.billsAPIKey { BillingBadge() }
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(foreground.opacity(0.55))
            }
            .foregroundStyle(foreground)
            .darvisPadding(.horizontal, .compact).frame(minHeight: DarvisTarget.compactMac)
            .background(Capsule().fill(chipFill(foreground: foreground)))
            .contentShape(Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(autoRouted ? "\(ConversationEngineText.menuTitle): \(ConversationEngineText.cortexAutoTitle) (\(ConversationEngineText.cortexAutoDetail))" : Self.accessibilityLabel(engine))
        }
        .buttonStyle(.darvisPress)
        #if os(macOS)
        .animation(DarvisButtonMotion.hover, value: hovering)
        .onHover { hovering = $0 }
        #endif
        .fixedSize()
        .disabled(!model.canChangeFollowUpTarget && !model.isDemo)
        .accessibilityLabel(autoRouted ? "\(ConversationEngineText.menuTitle): \(ConversationEngineText.cortexAutoTitle) (\(ConversationEngineText.cortexAutoDetail))" : Self.accessibilityLabel(engine))
        .accessibilityHint(Self.hasDepth(engine) ? "이 대화의 답 모델, 생각 깊이 바꾸기" : "이 대화의 답 모델 바꾸기")
        .popover(isPresented: $showsMenu, arrowEdge: Self.menuEdge) {
            ConversationModelMenu(model: model) { showsMenu = false }
                .presentationCompactAdaptation(.popover)
        }
        .onReceive(NotificationCenter.default.publisher(for: ConversationModelChoice.changed).receive(on: RunLoop.main)) { _ in
            model.conversationEngineRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: ConversationModelPick.changed).receive(on: RunLoop.main)) { _ in
            pickRevision += 1
        }
        .task {
            guard model.opensModelMenuPreview else { return }
            try? await Task.sleep(for: .seconds(1))
            showsMenu = true
        }
    }

    #if os(iOS)
    static let menuEdge: Edge = .bottom
    private func chipFill(foreground: Color) -> Color {
        notch ? Color.clear : foreground.opacity(DarvisOpacity.edge.value)
    }
    #else
    static let menuEdge: Edge = .top
    private func chipFill(foreground: Color) -> Color {
        if hovering { return foreground.opacity(notch ? DarvisOpacity.line.value : DarvisOpacity.hover.value) }
        return notch ? Color.clear : foreground.opacity(DarvisOpacity.edge.value)
    }
    #endif

    static func rowTitle(_ choice: ConversationEngine, ready: Bool = true) -> String {
        let note = choice.billsAPIKey ? ConversationEngineText.billing : choice.caption
        let title = note.isEmpty ? choice.title : "\(choice.title) · \(note)"
        return ready ? title : "\(title) — \(ConversationEngineText.needsConnection)"
    }

    static func chipTitle(_ engine: ConversationEngine) -> String { ConversationModelPick.chipTitle(engine) }

    private static func accessibilityLabel(_ engine: ConversationEngine) -> String {
        let billing = engine.billsAPIKey ? ", \(ConversationEngineText.billing) (\(ConversationEngineText.billingEnglish))" : ""
        return "\(ConversationEngineText.menuTitle): \(chipTitle(engine))\(billing)"
    }
}

package struct ConversationModelMenu: View {
    @Bindable var model: DarvisViewModel
    var onDone: () -> Void = {}
    var defaults: UserDefaults = .standard
    @State private var revision = 0

    package init(model: DarvisViewModel, defaults: UserDefaults = .standard, onDone: @escaping () -> Void = {}) {
        self.model = model; self.defaults = defaults; self.onDone = onDone
    }

    package var body: some View {
        let _ = revision
        let engine = model.currentConversationEngine
        let cortexAutoAvailable = CortexConfig.autoRouteAvailableOnDevice(defaults)
        let autoActive = model.isConversationAutoRouted(defaults: defaults)
        let choices = model.conversationEngineChoices.filter(model.isConversationEngineReady)
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                ConversationMenuHeader(text: ConversationEngineText.menuTitle)
                if cortexAutoAvailable {
                    ConversationMenuRow(
                        title: ConversationEngineText.cortexAutoTitle,
                        detail: Self.showsModelID ? ConversationEngineText.cortexAutoDetail : nil,
                        selected: autoActive,
                        systemImage: "sparkles"
                    ) {
                        model.chooseConversationAuto()
                        revision += 1
                        onDone()
                    }
                    .accessibilityHint("Cortex 자동 라우팅과 영속 본체 사용")
                    Divider().darvisPadding(.vertical, .tight)
                }
                ForEach(choices) { choice in
                    if ConversationModelPick.hasPicks(choice) {
                        ConversationMenuHeader(text: ConversationEngineChip.rowTitle(choice))
                        if !cortexAutoAvailable {
                            modelRow(choice, id: nil, current: engine, autoActive: autoActive)
                        }
                        ForEach(ConversationModelPick.models(for: choice)) { option in
                            modelRow(choice, id: option.id, current: engine, autoActive: autoActive)
                        }
                    } else {
                        ConversationMenuRow(title: ConversationEngineChip.rowTitle(choice), detail: nil, selected: !autoActive && choice == engine) {
                            model.chooseConversationEngine(choice)
                            onDone()
                        }
                    }
                }
                #if !os(iOS)
                Divider().darvisPadding(.vertical, .tight)
                ConversationMenuRow(title: ConversationEngineText.connectMore, detail: nil, selected: false, systemImage: "key") {
                    onDone()
                    model.openAgentConnect()
                }
                .help(ConversationEngineText.openAgentConnectEnglish)
                .accessibilityHint("설정 → 모델 → 에이전트 연결 열기")
                #endif
            }
            .frame(minWidth: Self.modelColumn, alignment: .leading)
            .darvisPadding(.compact)
            Divider()
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                ConversationMenuHeader(text: "\(ConversationEngineText.depthTitle) · \(engine.title)")
                if ConversationModelPick.hasPicks(engine) {
                    let picked = ConversationModelPick.effort(for: engine, defaults: defaults)
                    ForEach([String?.none] + ConversationModelPick.efforts(for: engine).map(Optional.some), id: \.self) { effort in
                        ConversationMenuRow(title: ConversationModelPick.effortTitle(effort), detail: effort ?? ConversationEngineText.autoDetail,
                                            selected: effort == picked) {
                            ConversationModelPick.setEffort(effort, for: engine, defaults: defaults)
                            revision += 1
                        }
                        .accessibilityLabel("\(ConversationEngineText.depthTitle) \(ConversationModelPick.effortTitle(effort))")
                    }
                } else {
                    Text(verbatim: ConversationEngineText.noDepth)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .darvisPadding(.regular)
                }
            }
            .frame(minWidth: Self.depthColumn, alignment: .leading)
            .darvisPadding(.compact)
        }
        .fixedSize()
        .onReceive(NotificationCenter.default.publisher(for: ConversationModelChoice.changed).receive(on: RunLoop.main)) { _ in revision += 1 }
    }

    #if os(iOS)
    static let modelColumn: CGFloat = 150 // design-ok:
    static let depthColumn: CGFloat = 150 // design-ok:
    static let showsModelID = false
    #else
    static let modelColumn: CGFloat = 230 // design-ok:
    static let depthColumn: CGFloat = 190 // design-ok:
    static let showsModelID = true
    #endif

    private func modelRow(_ choice: ConversationEngine, id: String?, current: ConversationEngine, autoActive: Bool) -> some View {
        let selected = !autoActive && choice == current && ConversationModelPick.model(for: choice, defaults: defaults) == id
        return ConversationMenuRow(title: ConversationModelPick.modelTitle(id, engine: choice),
                                   detail: Self.showsModelID ? (id ?? ConversationEngineText.defaultModelDetail) : nil,
                                   selected: selected) {
            ConversationModelPick.setModel(id, for: choice, defaults: defaults)
            model.chooseConversationEngine(choice)
            revision += 1
        }
        .accessibilityHint("이 대화의 다음 답에 이 모델 사용")
    }
}

private struct ConversationMenuHeader: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.top, .compact)
    }
}

private struct ConversationMenuRow: View {
    #if os(iOS)
    static let rowHeight: CGFloat = DarvisTarget.minimum
    #else
    static let rowHeight: CGFloat = 26 // design-ok:
    #endif
    let title: String
    let detail: String?
    let selected: Bool
    var systemImage: String? = nil
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: systemImage ?? "checkmark")
                    .font(.caption.weight(.semibold))
                    .opacity(systemImage != nil || selected ? 1 : 0)
                    .frame(width: DarvisSpace.roomy.value)
                Text(verbatim: title).font(.body).lineLimit(1)
                Spacer(minLength: DarvisSpace.regular.value)
                if let detail {
                    Text(verbatim: detail).font(.caption).lineLimit(1)
                        .foregroundStyle(selected ? AnyShapeStyle(DarvisTheme.onAccent(for: colorScheme).opacity(DarvisOpacity.secondary.value)) : AnyShapeStyle(.tertiary))
                }
            }
            .foregroundStyle(selected ? DarvisTheme.onAccent(for: colorScheme) : Color.primary)
            .darvisPadding(.horizontal, .compact)
            .frame(minHeight: Self.rowHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value)
                .fill(selected ? DarvisTheme.accent(for: colorScheme) : Color.primary.opacity(hovered ? DarvisOpacity.edge.value : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct KeyFailureAction: View {
    @Bindable var model: DarvisViewModel
    let provider: AgentProvider
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.darvisNotch) private var notch

    var body: some View {
        let scheme: ColorScheme = notch ? .dark : colorScheme
        Button { model.openAgentConnect() } label: {
            Label(ConversationEngineText.openAgentConnect, systemImage: "key")
                .font(.callout.weight(.medium))
                .foregroundStyle(DarvisTheme.accent(for: scheme))
                .frame(minHeight: 32)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(DarvisTheme.accent(for: scheme))
        .help(ConversationEngineText.openAgentConnectEnglish)
        .accessibilityLabel("\(provider.title) \(ConversationEngineText.openAgentConnect)")
        .accessibilityHint("설정 → 모델 → 에이전트 연결 열기")
    }
}
