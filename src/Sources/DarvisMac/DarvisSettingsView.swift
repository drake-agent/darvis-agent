import Combine
import SwiftUI
import AppKit
import EventKit
import DarvisCore
import DarvisHost
import DarvisUI

struct DarvisSettingsView: View {
    @AppStorage private var glassIntensity: Double
    @AppStorage private var minimizeIdle: Bool
    @AppStorage private var satellites: Bool
    @AppStorage private var answerStrip: Bool
    @AppStorage private var bubbleBar: Bool
    @AppStorage private var resultCard: Bool
    @AppStorage private var resultCardMode: String
    @AppStorage private var agentLive: String
    @AppStorage private var workerChips: Bool
    @AppStorage var characterColor: String
    @AppStorage private var deepReasoning: Bool
    @AppStorage private var darvisSelf: Bool
    @AppStorage private var agentDetail: Bool
    @AppStorage private var hideInFullscreen: Bool
    @AppStorage private var externalNotch: String
    @AppStorage private var keepAwake: Bool
    @AppStorage private var homeOnWake: Bool
    @AppStorage var agentWork: Bool
    @AppStorage private var signalWatch: Bool
    @AppStorage private var teamRun: Bool
    @AppStorage private var momentContext: Bool
    @AppStorage var callEnabled: Bool
    @AppStorage private var callShareScreen: Bool
    @AppStorage private var callStyle: String
    @AppStorage var callXAIRealtime: Bool
    @AppStorage var callRecall: Bool
    @AppStorage var callRecallMinutes: Int
    @AppStorage private var callAddressee: Bool
    @AppStorage private var callAddresseeUnsure: String
    @AppStorage private var callAddresseeShowIgnored: Bool
    @State private var calendarStatus = MacCalendar.statusText
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    @AppStorage private var hideFromCapture: Bool
    @State private var settingsPage: SettingsPage = {
        guard let index = CommandLine.arguments.firstIndex(of: "--design-preview"),
              CommandLine.arguments.count > index + 1 else { return .look }
        switch CommandLine.arguments[index + 1] {
        case "settings-native": return .connections
        case "settings-voice": return .voice
        case "settings-permissions": return .permissions
        default: return .look
        }
    }()
    @State private var search = ""
    @State var nativeAccess = NativeAppAccess.isTrusted
    @State var automaticRules: [ApprovalRule] = []
    @State var ruleToRemove: ApprovalRule?
    @AppStorage private var conversationModel: String
    @AppStorage private var codingModel: String
    @AppStorage var speechModel: String
    @AppStorage private var cortexEnabled: Bool
    @AppStorage private var cortexURL: String
    @AppStorage private var cortexAutoRoute: Bool
    @AppStorage private var cortexTTSVoice: String
    @State var availability: ModelAvailability?
    @State var connectionCheck = 0
    @State var connections: [ConnectionItem: ConnectionStatus] = [:]
    @State var speechLanguages: [String]
    @State var checkingConnections = false
    @State var permissions: [PermissionItem: Bool] = [:]
    @State var newRuleKind: CodexApprovalKind = .command
    @State var newRuleCommand = ""
    @State var newRuleFolder: URL?
    @State var newRuleError: String?
    @State private var showOnboarding: Bool
    @State private var showLearn = false
    @State private var learnDraft: GuestProfileDraft?
    @State private var learnedText: String?
    @State private var showProfile = false
    @Bindable var model: DarvisViewModel
    var sharing: HostSharing
    var host: HostClient?
    var shortcutAvailable: Bool
    var embedded = true
    var initialPage: String? = nil
    var forceSettings = false
    var initialSearch: String? = nil
    let defaults: UserDefaults
    let injected: ConnectionReport?
    let injectedHealth: HealthReport?

    init(model: DarvisViewModel, sharing: HostSharing, host: HostClient?, shortcutAvailable: Bool,
         embedded: Bool = true, initialPage: String? = nil, forceSettings: Bool = false,
         initialSearch: String? = nil, defaults: UserDefaults = .standard, injected: ConnectionReport? = nil,
         injectedHealth: HealthReport? = nil) {
        self.model = model; self.sharing = sharing; self.host = host
        self.shortcutAvailable = shortcutAvailable; self.embedded = embedded
        self.initialPage = initialPage; self.forceSettings = forceSettings; self.initialSearch = initialSearch
        self.defaults = defaults; self.injected = injected; self.injectedHealth = injectedHealth
        _speechLanguages = State(initialValue: SpeechLanguages.current(defaults))
        _showOnboarding = State(initialValue: !defaults.bool(forKey: DarvisOnboardingView.completedKey)
            && (!CommandLine.arguments.contains("--design-preview") || CommandLine.arguments.contains("onboarding")))
        _glassIntensity = AppStorage(DarvisNotchLook.glassIntensity, store: defaults)
        _minimizeIdle = AppStorage(NotchPanelController.minimizeIdle, store: defaults)
        _satellites = AppStorage(NotchSatellites.setting, store: defaults)
        _answerStrip = AppStorage(AnswerStrip.setting, store: defaults)
        _bubbleBar = AppStorage(BubbleBar.setting, store: defaults)
        _resultCard = AppStorage(ResultCard.setting, store: defaults)
        _resultCardMode = AppStorage(ResultCard.modeSetting, store: defaults)
        _agentLive = AppStorage(AgentLiveLine.setting, store: defaults)
        _workerChips = AppStorage(WorkerChips.setting, store: defaults)
        _characterColor = AppStorage(DarvisCharacterColor.setting, store: defaults)
        _deepReasoning = AppStorage(ModelPreferences.deepReasoning, store: defaults)
        _darvisSelf = AppStorage(DarvisSelfCore.enabledSetting, store: defaults)
        _agentDetail = AppStorage(AgentWorkCard.setting, store: defaults)
        _hideInFullscreen = AppStorage(NotchVisibility.hideInFullscreenSetting, store: defaults)
        _externalNotch = AppStorage(NotchVisibility.externalSetting, store: defaults)
        _keepAwake = AppStorage(KeepAwake.enabledSetting, store: defaults)
        _homeOnWake = AppStorage(HomeDeck.enabledSetting, store: defaults)
        _agentWork = AppStorage(AgentWork.enabledSetting, store: defaults)
        _signalWatch = AppStorage(SignalWatch.enabledSetting, store: defaults)
        _teamRun = AppStorage(TeamRun.setting, store: defaults)
        _momentContext = AppStorage(MomentContext.enabledSetting, store: defaults)
        _callEnabled = AppStorage(CallMode.enabledSetting, store: defaults)
        _callShareScreen = AppStorage(CallMode.shareScreenSetting, store: defaults)
        _callStyle = AppStorage(CallMode.styleSetting, store: defaults)
        _callXAIRealtime = AppStorage(CallMode.xaiRealtimeSetting, store: defaults)
        _callRecall = AppStorage(CallRecap.enabledSetting, store: defaults)
        _callRecallMinutes = AppStorage(CallRecap.minutesSetting, store: defaults)
        _callAddressee = AppStorage(AddresseeSettings.enabledSetting, store: defaults)
        _callAddresseeUnsure = AppStorage(AddresseeSettings.unsureSetting, store: defaults)
        _callAddresseeShowIgnored = AppStorage(AddresseeSettings.showIgnoredSetting, store: defaults)
        _hideFromCapture = AppStorage(NotchPanelController.hideFromCapture, store: defaults)
        _conversationModel = AppStorage(ModelPreferences.conversationSetting, store: defaults)
        _codingModel = AppStorage(ModelPreferences.codingSetting, store: defaults)
        _speechModel = AppStorage(ModelPreferences.speechSetting, store: defaults)
        _cortexEnabled = AppStorage(CortexConfig.enabledSetting, store: defaults)
        _cortexURL = AppStorage(wrappedValue: "", CortexConfig.urlKey, store: defaults)
        _cortexAutoRoute = AppStorage(CortexConfig.autoRouteSetting, store: defaults)
        _cortexTTSVoice = AppStorage(wrappedValue: CortexConfig.defaultTTSVoice, CortexConfig.ttsVoiceKey, store: defaults)
    }

    var body: some View {
        if showOnboarding && !forceSettings {
            DarvisOnboardingView(model: model, shortcutAvailable: shortcutAvailable, defaults: defaults, injected: injected) {
                showOnboarding = false
                model.showSettings = false
            }
            .background(embedded ? Color.clear : Color(nsColor: .windowBackgroundColor))
        } else if showProfile && WorkHistoryLearnSession.isAvailable {
            GuestProfileSettingsPage(initialText: learnedText) { showProfile = false; learnedText = nil }
                .darvisPadding(.loose)
                .background(embedded ? Color.clear : Color(nsColor: .windowBackgroundColor))
        } else if showLearn && WorkHistoryLearnSession.isAvailable, let learnDraft {
            ScrollView {
                WorkHistoryLearnView(draft: learnDraft) {
                    showLearn = false
                    if !learnDraft.learned.isEmpty {
                        let current = WorkHistoryLearnCenter.shared.store?.load()
                            ?? GuestProfileDocument.compose(name: GuestProfileDraft.suggestedName, taste: GuestTaste(), workingStyle: nil, learned: [])
                        learnedText = GuestProfileDocument.appendLearned(learnDraft.learned, to: current)
                        showProfile = true
                    }
                }
                .darvisPadding(.loose)
            }
            .background(embedded ? Color.clear : Color(nsColor: .windowBackgroundColor))
        } else { settingsBody }
    }

    var isCortexActive: Bool { _ = cortexEnabled; _ = cortexURL; return !DarvisProfile.isGuest && CortexConfig.isEnabled(defaults) }
    var cortexTTSVoiceTitle: String { _ = cortexTTSVoice; return CortexConfig.ttsVoiceTitle(defaults) }

    private var settingsBody: some View {
        HStack(spacing: 0) {
            SettingsSidebar(page: $settingsPage, search: $search, statuses: connections, phoneOn: sharing.isRunning, cortexOn: isCortexActive)
                .frame(width: 196) // design-ok:
            Divider().opacity(0.5)
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                HStack {
                    Text(settingsPage.rawValue).font(.system(size: DarvisTheme.macTitleSize, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { model.showSettings = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                            .foregroundStyle(.darvisSecondary)
                            .frame(width: 28, height: 28) // design-ok:
                            .background(Circle().fill(Color.primary.opacity(DarvisOpacity.wash.value)))
                            .overlay(Circle().strokeBorder(Color.primary.opacity(DarvisOpacity.edge.value)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("설정 닫기").help("설정 닫기")
                }
                .darvisPadding(.horizontal, .loose)
                Form { page(settingsPage) }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .id(settingsPage)
                    .animation(reduceMotion ? nil : .default, value: [callEnabled, callAddressee, agentWork, callXAIRealtime])
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.top, embedded ? DarvisSpace.regular.value : DarvisSpace.loose.value)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: embedded ? nil : 720, height: embedded ? nil : 640)
        .background(embedded ? Color.clear : Color(nsColor: .windowBackgroundColor))
        .tint(DarvisTheme.accent(for: colorScheme))
        .onAppear {
            if let initialPage, let page = SettingsPage(rawValue: initialPage) { settingsPage = page }
            if let initialSearch { search = initialSearch }
            if let page = model.requestedSettingsPage { settingsPage = SettingsPage(rawValue: page) ?? settingsPage; model.requestedSettingsPage = nil }
            nativeAccess = NativeAppAccess.isTrusted
            refreshPermissions()
            keepOneLanguageOnMac()
            Task { automaticRules = await host?.approvalRules() ?? [] }
            if connections.isEmpty { Task { await checkConnections() } }
        }
        .onChange(of: settingsPage) { _, page in
            if page == .connections && connections.isEmpty && !checkingConnections { Task { await checkConnections() } }
            if page == .permissions { refreshPermissions() }
        }
        .onChange(of: model.requestedSettingsPage) { _, page in
            if let page { settingsPage = SettingsPage(rawValue: page) ?? settingsPage; model.requestedSettingsPage = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            nativeAccess = NativeAppAccess.isTrusted
            refreshPermissions()
            if settingsPage == .connections && !checkingConnections { Task { await checkConnections() } }
        }
        .confirmationDialog("이 자동 허용을 해제할까요?", isPresented: Binding(
            get: { ruleToRemove != nil }, set: { if !$0 { ruleToRemove = nil } }), presenting: ruleToRemove) { rule in
            Button("해제", role: .destructive) {
                Task {
                    try? await host?.removeApprovalRule(rule.id)
                    automaticRules = await host?.approvalRules() ?? []
                }
            }
            Button("취소", role: .cancel) {}
        } message: { rule in
            Text(verbatim: "\(ruleText(rule))\n다음부터 다시 실행 확인")
        }
    }

    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .general: generalSettings
        case .call: callSettings
        case .agents: agentSettings
        case .routines where !DarvisProfile.isGuest:
            Section {
                Toggle(isOn: $homeOnWake) {
                    Text(SettingsRowTitle.homeOnWake)
                }
            } header: {
                Text("홈")
            }
            GoalSettingsView(heartbeat: GoalCenter.shared.heartbeat)
            RoutineSettingsView(scheduler: RoutineCenter.shared.scheduler)
        case .triggers where !DarvisProfile.isGuest: TriggerSettingsView(triggers: TriggerCenter.shared.triggers)
        case .voice: voiceSettings
        case .shortcuts: Group { shortcutSettings }.onDisappear {
            TextGrabShortcutCenter.shared.cancelRecording()
            ThoughtShortcutCenter.shared.cancelRecording()
            TalkShortcutCenter.shared.cancelRecording()
        }
        case .models: modelSettings
        case .connections: connectionSettings
        case .machines: machineSettings
        case .permissions: permissionSettings
        case .about: aboutSettings
        default: appearanceSettings
        }
    }

    @ViewBuilder private var generalSettings: some View {
        Section {
            Toggle(isOn: $minimizeIdle) {
                Text(SettingsRowTitle.minimizeIdle)
            }
            Toggle(isOn: $satellites) {
                Text(SettingsRowTitle.notchBubbles)
            }
            Toggle(isOn: $bubbleBar) {
                Text(SettingsRowTitle.bubbleBar)
            }
            Toggle(isOn: $answerStrip) {
                Text(SettingsRowTitle.answerStrip)
            }
            Toggle(isOn: $resultCard) {
                Text(SettingsRowTitle.resultCard)
            }
            Picker(selection: $resultCardMode) {
                ForEach(ResultCard.Mode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            } label: {
                Text(SettingsRowTitle.resultCardMode)
            }
            .disabled(!resultCard)
            Picker(selection: $agentLive) {
                ForEach(AgentLiveLine.Mode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            } label: {
                Text(SettingsRowTitle.agentLiveLine)
            }
            Toggle(isOn: $workerChips) {
                Text(SettingsRowTitle.workerChips)
            }
        } header: {
            Text("노치 동작")
        }
        Section {
            Toggle(isOn: $hideInFullscreen) {
                Text(SettingsRowTitle.hideInFullscreen)
            }
            Picker(selection: $externalNotch) {
                ForEach(NotchVisibility.External.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            } label: {
                Text(SettingsRowNames.externalMonitor.screen)
            }
        } header: {
            Text("노치 보이기")
        }
        Section {
            Toggle(isOn: $momentContext) {
                Text(SettingsRowTitle.contextShare)
            }
            LabeledContent {
                Button(MacCalendar.hasFullAccess ? "다시 확인" : "캘린더 연결") {
                    Task {
                        if !MacCalendar.hasFullAccess, EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                            _ = await MacCalendar.requestAccess()
                        } else if !MacCalendar.hasFullAccess {
                            MacCalendar.openSettings()
                        }
                        calendarStatus = MacCalendar.statusText
                    }
                }
            } label: {
                Text(SettingsRowTitle.calendar)
                Text(calendarStatus)
            }
        } header: {
            Text("지금 이 순간")
        }
        Section {
            LabeledContent {
                Button("열기") { UsageGuideWindowController.shared.show() }
            } label: {
                Text(SettingsRowTitle.usageGuide)
            }
            LabeledContent {
                Button("다시 보기") { showOnboarding = true }
            } label: {
                Text(SettingsRowTitle.onboarding)
            }
            if WorkHistoryLearnSession.isAvailable {
                LabeledContent {
                    Button("열기…") { learnedText = nil; showProfile = true }
                } label: {
                    Text(SettingsRowTitle.aboutMe)
                }
                LabeledContent {
                    Button("시작…") { learnDraft = GuestProfileDraft(); showLearn = true }
                } label: {
                    Text(SettingsRowTitle.learnFromWork)
                }
            }
        } header: {
            Text("안내")
        }
        GeneralAdvancedSection(defaults: defaults)
    }

    func autoLocked(_ reason: String) -> Text {
        Text("\(Image(systemName: "lock.fill")) 자동 잠금 · \(reason)")
    }

    @ViewBuilder private var callSettings: some View {
        Section {
            Toggle(isOn: $callEnabled) {
                HStack(spacing: DarvisSpace.compact.value) {
                    CallFaceIcon(diameter: 16)
                    Text(SettingsRowTitle.callWindow)
                }
            }
            .onChange(of: callEnabled) { _, _ in CallWindowController.shared.settingChanged() }
            if callEnabled {
                Picker(selection: $callStyle) {
                    ForEach(CallMode.Style.allCases, id: \.rawValue) { style in Text(style.title).tag(style.rawValue) }
                } label: {
                    Text(SettingsRowTitle.callStyle)
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $callShareScreen) {
                    Text(SettingsRowNames.callShareScreen.screen)
                }
                if !DarvisProfile.isGuest {
                    LabeledContent {
                        Button("음성에서 바꾸기") { settingsPage = .voice }
                    } label: {
                        Text(SettingsRowNames.callVoice.screen)
                        Text(callXAIRealtime ? "xAI 실시간 (Grok)" : (isCortexActive ? "Cortex · \(cortexTTSVoiceTitle)" : "Darvis 기본"))
                    }
                }
            }
        }
        if callEnabled {
            Section {
                Toggle(isOn: $callAddressee) {
                    Text(SettingsRowNames.callAddressee.screen)
                }
                if callAddressee {
                    Picker(selection: $callAddresseeUnsure) {
                        ForEach(AddresseeSettings.Unsure.allCases, id: \.self) { choice in
                            Text(choice.title).tag(choice.rawValue)
                        }
                    } label: {
                        Text(SettingsRowNames.callAddresseeUnsure.screen)
                    }
                    .pickerStyle(.segmented)
                    DisclosureGroup("더 보기") {
                        Toggle(isOn: $callAddresseeShowIgnored) {
                            Text(SettingsRowNames.callAddresseeShowIgnored.screen)
                        }
                    }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { callRecall }, set: { CallRecap.setEnabled($0, defaults: defaults) })) {
                    Text(SettingsRowTitle.callRecall)
                    Text("방금 끝난 통화를 다음 통화에 참고 · 끄면 삭제")
                }
                Picker("이어 듣는 시간", selection: Binding(get: { CallRecap.allowedMinutes.contains(callRecallMinutes) ? callRecallMinutes : CallRecap.defaultMinutes },
                                                      set: { callRecallMinutes = $0 })) {
                    Text("10분").tag(10)
                    Text("30분").tag(30)
                    Text("1시간").tag(60)
                    Text("2시간").tag(120)
                }
                .disabled(!callRecall)
            } header: {
                Text("지난 통화")
            }
        }
    }

    @ViewBuilder private var agentSettings: some View {
        Section {
            Toggle(isOn: $keepAwake) {
                Text(SettingsRowTitle.keepAwake)
            }
            Toggle(isOn: $agentWork) {
                Text(SettingsRowTitle.agentWorkMode)
            }
            Toggle(isOn: $agentDetail) {
                Text(SettingsRowTitle.agentDetail)
            }
            let boardSet = DasksBoardClient.isConfigured(defaults)
            Toggle(isOn: boardSet ? $signalWatch : .constant(false)) {
                Text(SettingsRowTitle.signalWatch)
                if !boardSet { Text("보드 연결 필요 · 설정 → 컴퓨터 → Dasks 보드") }
            }
            .disabled(!boardSet)
            Toggle(isOn: $teamRun) {
                Text(SettingsRowTitle.teamRun)
                Text("공격 · 만들기 · 리뷰 · 고치기 · 재리뷰")
            }
        }
        AgentUsageSection()
    }

    @ViewBuilder private var appearanceSettings: some View {
        Section {
            DarvisNotchLookTiles(glassIntensity: reduceTransparency ? 0 : glassIntensity)
                .defaultAppStorage(defaults)
                .listRowInsets(EdgeInsets())
            LabeledContent(SettingsRowTitle.glassIntensity) {
                Text(glassIntensity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            Slider(value: $glassIntensity, in: 0...1, step: 0.05) {
                Text(SettingsRowTitle.glassIntensity)
            } minimumValueLabel: {
                Text("진하게").font(.caption)
            } maximumValueLabel: {
                Text("투명하게").font(.caption)
            }
            .labelsHidden()
            .disabled(reduceTransparency)
        } header: {
            Text("유리 효과")
        } footer: {
            if reduceTransparency {
                Text("‘투명도 줄이기’ 켜짐 · 유리 효과 꺼짐 · 손쉬운 사용 → 디스플레이")
                    .foregroundStyle(.darvisSecondary)
            }
        }
        Section {
            LabeledContent(SettingsRowTitle.characterColor) {
                HStack(spacing: DarvisSpace.tight.value) {
                    ForEach(DarvisCharacterColor.presets.indices, id: \.self) { index in
                        characterSwatch(DarvisCharacterColor.presets[index])
                    }
                }
            }
            DisclosureGroup("사용자 색") {
                DarvisColorPad(hex: $characterColor).darvisPadding(.vertical, .tight)
            }
        } footer: {
            if let state = DarvisCharacterColor.clash(DarvisCharacterColor.body(characterColor)) {
                Text("\(clashLabel(state)) 표시와 비슷한 색")
                    .foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
        }
        Section {
            Toggle(SettingsRowTitle.hideFromCapture, isOn: $hideFromCapture)
        }
        Section {
            Button(SettingsRowTitle.restoreDefaults) {
                glassIntensity = DarvisNotchLook.glassIntensity.defaultValue
                characterColor = DarvisCharacterColor.night.hex
                hideFromCapture = NotchPanelController.hideFromCapture.defaultValue
                for display in DarvisNotchLookTiles.Display.allCases { defaults.removeObject(forKey: display.storageKey) }
            }
        }
    }

    @ViewBuilder private var aboutSettings: some View {
        let info = Bundle.main.infoDictionary
        Section {
            if let version = info?["CFBundleShortVersionString"] as? String {
                LabeledContent(SettingsRowTitle.version, value: version)
                if let build = info?["CFBundleVersion"] as? String { LabeledContent("빌드", value: build) }
            } else {
                LabeledContent(SettingsRowTitle.version, value: "개발 빌드")
            }
            LabeledContent("만든 사람", value: "Alex")
        }
        updateSettings
        Section {
            if let notes = ReleaseNotes.text {
                ReleaseNotesList(text: notes)
            } else {
                Text("바뀐 점 안내 없음").foregroundStyle(.darvisSecondary)
            }
        } header: {
            Text(SettingsRowTitle.releaseNotes)
        }
    }

    @ViewBuilder private var modelSettings: some View {
        let guest = DarvisProfile.isGuest
        let conversation = Binding(get: { guest ? (_ = conversationModel, ModelPreferences(defaults: defaults).conversation).1
                                               : ModelPreferences.Conversation(rawValue: conversationModel) ?? .gpt },
                                   set: { chosen in
                                       conversationModel = chosen.rawValue
                                       ConversationModelChoice(defaults: defaults).followSettingsChange(
                                           ConversationEngine(chosen), activeChain: model.conversationEngineRoot)
                                   })
        let coding = Binding(get: { guest ? (_ = codingModel, ModelPreferences(defaults: defaults).coding).1
                                          : ModelPreferences.Coding(rawValue: codingModel) ?? .codex }, set: { codingModel = $0.rawValue })
        let cortexOn = isCortexActive
        let cortexAuto = cortexOn && cortexAutoRoute
        Section {
            if cortexOn {
                CortexAutoRouteRow(defaults: defaults)
            }
            if !cortexAuto {
                Picker(selection: conversation) {
                    ForEach(ModelPreferences.conversationChoices) { option in
                        Text(choiceTitle(option.title, available: availability?.available(option))).tag(option)
                    }
                } label: {
                    Text(SettingsRowTitle.conversationModel)
                }
            }
            Picker(SettingsRowNames.deepReasoning.screen, selection: $deepReasoning) {
                Text("빠르게 답하기").tag(false)
                Text("깊게 답하기").tag(true)
            }
            .pickerStyle(.segmented)
            ComposerPickResetRow(defaults: defaults)
            if !guest {
                Toggle(isOn: $darvisSelf) {
                    Text(SettingsRowNames.darvisSelf.screen)
                    Text("모든 대화 · 한 Darvis · 모델 바뀌어도 기억 이어짐")
                }
                if darvisSelf {
                    DarvisSelfStatusGroup()
                }
            }
        } header: {
            Text("대화")
        }
        .onChange(of: conversationModel) { Task { await checkConnections() } }
        Section {
            Picker(selection: coding) {
                ForEach(ModelPreferences.Coding.allCases) { option in
                    Text(choiceTitle(option.title, available: availability?.available(option))).tag(option)
                }
            } label: {
                Text(SettingsRowTitle.codingTool)
            }
        } header: {
            Text("코딩")
        }
        if !guest {
            if !cortexOn {
                LocalModelSettings(defaults: defaults) { Task { await checkConnections() } }
            }
            ACPWorkerSettings(defaults: defaults)
        }
        AgentConnectSection(model: AgentConnectModel.shared)
    }

    var listensForOneLanguage: Bool {
        guard DarvisProfile.isGuest else { return speechModel == ModelPreferences.Speech.mac.rawValue }
        return ModelPreferences.hearsOneLanguage(guest: true, speech: storedSpeech, defaults: defaults)
    }

    var shownSpeech: ModelPreferences.Speech {
        if DarvisProfile.isGuest, storedSpeech == nil { return .mac }
        return ModelPreferences.Speech(rawValue: speechModel) ?? .remote
    }

    private var storedSpeech: String? {
        _ = speechModel
        return defaults.string(forKey: ModelPreferences.speechKey)
    }

    var languageChanges: Publishers.ReceiveOn<NotificationCenter.Publisher, RunLoop> {
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)
    }

    func refreshLanguages() {
        let stored = SpeechLanguages.current(defaults)
        if stored != speechLanguages { speechLanguages = stored }
    }

    func keepOneLanguageOnMac() {
        speechLanguages = SpeechLanguages.current(defaults)
        guard listensForOneLanguage, speechLanguages.count > 1 else { return }
        SpeechLanguages.save([speechLanguages[0]], to: defaults)
        speechLanguages = SpeechLanguages.current(defaults)
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "이 프로젝트 사용"
        guard panel.runModal() == .OK, let directory = panel.url, let host else { return }
        Task {
            await host.selectProject(directory)
            ProjectSelection.save(directory)
            model.configure(client: host, label: Host.current().localizedName ?? "이 Mac", projectPath: directory.path)
        }
    }

}

struct ReplyVoicePicker: View {
    let language: String
    var model: DarvisViewModel
    let defaults: UserDefaults
    @AppStorage private var selection: String
    @AppStorage private var providerRaw: String
    @AppStorage private var cortexEnabled: Bool
    @AppStorage private var cortexURL: String

    private var cloudProvider: CloudVoiceProvider? { _ = providerRaw; return CloudVoice.current(defaults) }
    private var usesCortexAuto: Bool { _ = cortexEnabled; _ = cortexURL; return !DarvisProfile.isGuest && CortexConfig.isEnabled(defaults) }

    init(language: String, model: DarvisViewModel, defaults: UserDefaults) {
        self.language = language
        self.model = model
        self.defaults = defaults
        _selection = AppStorage(wrappedValue: "", ReplyVoices.key(language), store: defaults)
        _providerRaw = AppStorage(wrappedValue: "", CloudVoice.providerKey, store: defaults)
        _cortexEnabled = AppStorage(CortexConfig.enabledSetting, store: defaults)
        _cortexURL = AppStorage(wrappedValue: "", CortexConfig.urlKey, store: defaults)
    }

    var body: some View {
        let voices = ReplyVoices.choices(for: language)
        HStack(spacing: DarvisSpace.compact.value) {
            Picker(language == "en-US" ? SettingsRowTitle.englishVoice : SettingsRowTitle.koreanVoice, selection: $selection) {
                Text(usesCortexAuto ? "자동 · Cortex (Drama-3)" : "자동 · \(voices.first.map(ReplyVoices.label) ?? "기본")").tag("")
                Text("Mac 시스템 음성 (Siri 포함)").tag(ReplyVoices.system)
                if language == "ko-KR" && !DarvisProfile.isGuest {
                    Text("맑고 부드러운 중고음 · Qwen").tag(QwenSpeechOutput.voiceID)
                }
                if let cloud = cloudProvider {
                    Text("외부 목소리 · \(cloud.title)").tag(CloudVoice.voiceID)
                } else if selection == CloudVoice.voiceID {
                    Text("외부 목소리 · 연결 안 됨").tag(CloudVoice.voiceID)
                }
                ForEach(voices, id: \.identifier) { voice in
                    Text(ReplyVoices.label(voice)).tag(voice.identifier)
                }
            }
            Button { model.previewVoiceReply(language: language) } label: {
                Image(systemName: "speaker.wave.2")
            }
            .buttonStyle(.borderless)
            .help(language == "en-US" ? "영어 목소리 들어보기" : "한국어 목소리 들어보기")
            .accessibilityLabel(language == "en-US" ? "영어 목소리 들어보기" : "한국어 목소리 들어보기")
        }
    }
}

struct NativeAccessStatus: View {
    let isTrusted: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Label(isTrusted ? "사용 가능" : "권한 필요", systemImage: isTrusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(isTrusted ? DarvisTheme.success(for: scheme) : DarvisTheme.attention(for: scheme))
    }
}

struct PermissionColumns: View {
    struct Item: Hashable {
        var title: String
        var detail: String
    }
    let rules: [Item]
    @Environment(\.colorScheme) private var scheme

    private var columns: [(title: String, locked: Bool, items: [Item])] {
        [("자동", false, [Item(title: "프로젝트 파일 읽기", detail: "읽기 전용")] + rules),
         ("먼저 확인", false, [Item(title: "명령 실행", detail: "10분 안에 답"),
                              Item(title: "파일 바꾸기", detail: "전체 변경 내용 표시"),
                              Item(title: "브라우저 에이전트", detail: "단계별 확인")]),
         ("늘 확인", true, [Item(title: "파일 삭제", detail: "되돌리기 불가"),
                            Item(title: "Dasks 카드 제어", detail: "지시·보류·우선순위 변경"),
                            Item(title: "메시지 보내기", detail: "규칙으로 변경 불가"),
                            Item(title: "결제", detail: "규칙으로 변경 불가"),
                            Item(title: "비밀번호 입력", detail: "규칙으로 변경 불가")])]
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: DarvisSpace.roomy.value) { ForEach(columns, id: \.title) { column($0) } }
            VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) { ForEach(columns, id: \.title) { column($0) } }
        }
    }

    private func column(_ column: (title: String, locked: Bool, items: [Item])) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Text(column.title).font(.callout.weight(.medium))
                Spacer(minLength: 4)
                if column.locked {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(DarvisTheme.attention(for: scheme))
                        .accessibilityLabel("규칙으로 변경 불가")
                } else {
                    Text(verbatim: "\(column.items.count)").font(.caption).foregroundStyle(.darvisSecondary).monospacedDigit()
                }
            }
            ForEach(Array(column.items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 1) {  // design-ok:
                    Text(verbatim: item.title).font(.callout).lineLimit(2).truncationMode(.middle)
                    Text(verbatim: item.detail).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .darvisPadding(.vertical, .tight)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(minWidth: 140, maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(column.title)
    }
}
