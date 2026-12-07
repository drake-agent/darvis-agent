import SwiftUI
import UIKit
import DarvisCore
import DarvisUI
import WidgetKit
import UserNotifications
import BackgroundTasks
import ActivityKit

final class PhonePushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var onToken: ((Data) -> Void)? { didSet { if let token = pendingToken, let onToken { pendingToken = nil; onToken(token) } } }
    private var pendingToken: Data?
    var onOpenMac: ((String) -> Void)? { didSet { if let mac = pendingMac, let onOpenMac { pendingMac = nil; onOpenMac(mac) } } }
    private var pendingMac: String?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let center = UNUserNotificationCenter.current()
        var categories: Set<UNNotificationCategory> = [PhoneAskDeny.category()]
        if !DarvisProfile.isGuest {
            categories.formUnion(DecisionPingCategories.notificationCategories(choiceOptions: [.foreground]))
        }
        center.setNotificationCategories(categories)
        center.delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if let onToken { onToken(deviceToken) } else { pendingToken = deviceToken }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let decision = DecisionPingPush.key(userInfo: notification.request.content.userInfo) != nil
        completionHandler(decision ? [.banner, .list, .sound] : [])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        guard action != UNNotificationDismissActionIdentifier else { completionHandler(); return }
        if let key = DecisionPingPush.key(userInfo: userInfo) {
            let decision = action == UNNotificationDefaultActionIdentifier ? DecisionPingCenter.defaultAction : action
            let board = DecisionPingPush.board(userInfo: userInfo)
            Task { @MainActor in
                await PhoneDecisionPing.shared.respond(action: decision, key: key, board: board)
                completionHandler()
            }
            return
        }
        guard action == AgentInbox.PushAsk.denyAction else {
            if let push = AgentInbox.PushAsk(userInfo: userInfo) { openMac(push.mac) }
            else if let mac = CourierPhone.pushMac(userInfo: userInfo) { openMac(mac) }
            completionHandler()
            return
        }
        Task { @MainActor in
            _ = await PhoneAskDeny.run(userInfo: userInfo, deny: { await PhoneAskDeny.deny($0) },
                                       post: { try? await UNUserNotificationCenter.current().add(PhoneAskDeny.notice($0)) })
            completionHandler()
        }
    }

    private func openMac(_ mac: String) {
        if let onOpenMac { onOpenMac(mac) } else { pendingMac = mac }
    }
}

private struct PushSync: Equatable {
    let active: Bool
    let macs: [UUID]
    let selected: UUID?
}

@main
struct DarvisPhoneApp: App {
    static let cachedPushEnvironment: String = PhoneAgentPush.environment(
        profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
    )
    @UIApplicationDelegateAdaptor(PhonePushDelegate.self) private var pushDelegate
    @State private var pairing = PhonePairing()
    @State private var lastWidgetSnapshot: WidgetSnapshot?
    @State private var usage: PlanUsageSnapshot?
    @State private var agentInbox = AgentInboxModel()
    @State private var courier = PhoneCourierModel()
    @State private var today = PhoneTodayModel()
    @State private var chatCards = PhoneChatCards()
    @State private var showTaskList = false
    @State private var decisionPing = PhoneDecisionPing.shared
    @State private var showDecision = false
    @State private var previewInbox = false
    @State private var deskDismissed = false
    @State private var activeCall = false
    @State private var jumpToTaskRequest: ConversationScrollRequest?
    @State private var pendingSettingsTool: PhonePairingView.ToolDestination?
    @State private var callWork = CallWorkKeeper()
    @State private var callPush = CallPush()
    @State private var notificationAsk = NotificationPermissionAsk()
    @State private var activityRunner = TaskActivityRunner()
    @State private var fold: PhoneFold = .flat
    @State private var focusedTask: UUID?
    @AppStorage(PhonePrefs.deskFaceKey) private var deskFace = PhonePrefs.deskFaceDefault
    @Environment(\.scenePhase) private var scenePhase

    init() {
        MachineMigration.run(usedBefore: true)
        PhoneHaptics.sink = SystemPhoneHaptics()
        DarvisCharacterAssets.prewarm()
        CallRefresh.shared.register()
    }

    var body: some Scene {
        WindowGroup {
            PhoneWidthReader { regularSplit in GeometryReader { geometry in
                let landscape = fold == .flat && !regularSplit && deskFace && geometry.size.width > geometry.size.height
                let layout = fold == .flat
                    ? PhoneLayout.decide(regularWidth: regularSplit, regularHeight: regularSplit, width: geometry.size.width,
                                         height: geometry.size.height, deskFacePref: deskFace, deskDismissed: deskDismissed)
                    : .single
                ZStack {
                    if layout != .deskFace {
                        foldScreen(size: geometry.size, split: layout == .split)
                    }
                    if layout == .deskFace {
                        DarvisDeskMode(model: pairing.model, onExit: { deskDismissed = true },
                                       onCall: pairing.computers.isEmpty ? nil : { activeCall = true })
                            .environment(\.colorScheme, .dark)
                            .transition(.opacity)
                    }
                }
                .darvisPhoneCall(model: pairing.model, isPresented: $activeCall)
                .animation(.easeInOut(duration: 0.25), value: layout == .deskFace)
                .onChange(of: landscape) { _, now in if !now { deskDismissed = false } }
                .readsHinge($fold)
                .onChange(of: fold) { _, now in
                    deskDismissed = false
                    if now != .open { focusedTask = nil }
                }
                #if targetEnvironment(simulator)
                .task {
                    guard ProcessInfo.processInfo.environment["DARVIS_LANDSCAPE"] == "1" else { return }
                    try? await Task.sleep(for: .seconds(1))
                    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { error in
                            NSLog("DARVIS_LANDSCAPE_ERROR %@", String(describing: error))
                        }
                    }
                }
                #endif
            } }
                .id(pairing.selectedID)
                .phoneTheme()
                .disabled(pairing.isBusy)
                .sheet(isPresented: $pairing.showSettings, onDismiss: {
                    if let destination = pendingSettingsTool {
                        pendingSettingsTool = nil
                        switch destination {
                        case .thoughts: pairing.showThoughts = true
                        case .pages: pairing.showPages = true
                        case .browser: pairing.showBrowser = true
                        case .guide: pairing.showGuide = true
                        }
                    }
                    pairing.flushPendingPresentation()
                }) {
                    PhonePairingView(pairing: pairing, onOpenTool: { pendingSettingsTool = $0 }).phoneTheme()
                }
                .sheet(isPresented: $showTaskList) {
                    PhoneTaskListSheet(model: pairing.model, inbox: agentInbox, onClose: { showTaskList = false },
                                       onJumpToTask: { id in
                                           jumpToTaskRequest = ConversationScrollRequest(taskID: id, serial: (jumpToTaskRequest?.serial ?? 0) + 1)
                                       },
                                       onOpenBrowser: {
                                           showTaskList = false
                                           pairing.showBrowser = true
                                       }).phoneTheme()
                }
                .fullScreenCover(isPresented: $pairing.showThoughts) {
                    PhoneThoughtsView(thoughts: pairing.thoughts, onClose: { pairing.showThoughts = false }).phoneTheme()
                }
                .fullScreenCover(isPresented: $pairing.showPages) {
                    PhonePagesView(pages: pairing.pages, onClose: { pairing.showPages = false }).phoneTheme()
                }
                .fullScreenCover(isPresented: $pairing.showBrowser) {
                    PhoneLiveBrowserView(browser: pairing.browser, onClose: { pairing.showBrowser = false }).phoneTheme()
                }
                .fullScreenCover(isPresented: $pairing.showGuide, onDismiss: { pairing.flushPendingPresentation() }) {
                    PhoneUsageGuideView(onClose: {
                        UserDefaults.standard.set(true, forKey: PhoneUsageGuide.seenKey)
                        pairing.showGuide = false
                    }, pairAction: pairing.computers.isEmpty ? {
                        UserDefaults.standard.set(true, forKey: PhoneUsageGuide.seenKey)
                        pairing.pendingPresentation = { pairing.showSettings = true }
                        pairing.showGuide = false
                    } : nil)
                }
                .task {
                    pairing.restore(); publishWidgetSnapshot()
                    #if targetEnvironment(simulator)
                    simulatorPreview()
                    if ProcessInfo.processInfo.environment["DARVIS_PHONE_SCRIPT"] == "thoughts" { Task { await runThoughtsScript() } }
                    let previewing = ProcessInfo.processInfo.environment["DARVIS_PHONE_PREVIEW"] != nil
                        || ProcessInfo.processInfo.environment["DARVIS_PHONE_SCRIPT"] == "thoughts"
                    #else
                    let previewing = false
                    #endif
                    if !previewing, !UserDefaults.standard.bool(forKey: PhoneUsageGuide.seenKey) { pairing.showGuide = true }
                }
                .task(id: PushSync(active: scenePhase == .active, macs: pairing.macs.map(\.id), selected: pairing.selectedID)) {
                    connectAgentPush()
                    guard scenePhase == .active else { return }
                    await pairing.agentPush.sync(pairing.pushMacs)
                    await pairing.agentPush.keepSynced { pairing.pushMacs }
                }
                .task { activityRunner.connect(pairing.taskActivity, pairing: pairing) }
                .onChange(of: pairing.model.lastSuccessfulRefreshAt) { _, read in
                    guard read != nil, !pairing.model.isDemo, let mac = pairing.selectedID,
                          let target = pairing.activityTarget(mac) else { return }
                    let records = pairing.model.tasks
                    let waiting = taskAttentionCount > 0 ? min(taskAttentionCount, 99) : nil
                    Task { await pairing.taskActivity.seen(records, mac: mac, target: target, waitingCount: waiting) }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await pairing.taskActivity.resync() } }
                }
                .onChange(of: widgetSnapshot) { _, _ in publishWidgetSnapshot() }
                .onOpenURL { openWidget($0) }
                .onAppear { pushDelegate.onOpenMac = { pairing.openPushed(mac: $0) }; connectDecisionPings() }
                .sheet(isPresented: $showDecision, onDismiss: { decisionPing.openKey = nil }) {
                    PhoneDecisionSheet(ping: decisionPing).phoneTheme()
                }
                .onChange(of: decisionPing.openKey, initial: true) { _, key in
                    guard key != nil else { showDecision = false; return }
                    let covered = pairing.showSettings || showTaskList
                    pairing.showSettings = false; showTaskList = false
                    Task {
                        if covered { try? await Task.sleep(for: .milliseconds(450)) }
                        showDecision = decisionPing.openKey != nil
                    }
                }
                .onChange(of: pairing.model.showSettings) { _, show in
                    if show { pairing.model.showSettings = false; pairing.showSettings = true }
                }
                .onChange(of: ObjectIdentifier(pairing.model), initial: true) { _, _ in
                    connectCallPush(pairing.model); connectChatCards(pairing.model)
                }
                .onChange(of: pairing.model.phoneCallOpen) { _, open in
                    guard !open else { return }
                    callWork.keep(pairing.model)
                    notificationAsk.askIfNeeded(workRunning: CallWorkKeeper.running(pairing.model), push: callPush)
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        pairing.model.refresh()
                    }
                }
                .onChange(of: pairing.selectedID) { _, _ in
                    usage = nil; agentInbox.updatePhone(nil); showTaskList = false; jumpToTaskRequest = nil
                    if !isSimulatorPreview { today.dropEvents() }
                }
                .task(id: UsageAsk(active: scenePhase == .active, computer: pairing.selectedID)) {
                    guard scenePhase == .active, !isSimulatorPreview else { return }
                    let computer = pairing.selectedID
                    let model = pairing.model
                    var cameToFront = true
                    while !Task.isCancelled {
                        today.now = Date()
                        if today.needsEvents(for: computer, again: cameToFront) {
                            await today.fetchEvents(model: model, computer: computer) {
                                UIApplication.shared.applicationState == .active && pairing.selectedID == computer
                            }
                        }
                        cameToFront = false
                        let wait = PhoneToday.nextMinute(after: Date(), calendar: today.calendar).timeIntervalSinceNow
                        do { try await Task.sleep(for: .seconds(max(1, wait))) } catch { return }
                    }
                }
                .task(id: UsageAsk(active: scenePhase == .active, computer: pairing.selectedID)) {
                    guard scenePhase == .active, !isSimulatorPreview else { return }
                    let thoughts = pairing.thoughts
                    while !Task.isCancelled {
                        if !thoughts.supports { await thoughts.checkSupport() }
                        if thoughts.supports, !Task.isCancelled { await thoughts.refresh() }
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    }
                }
                .task(id: UsageAsk(active: scenePhase == .active, computer: pairing.selectedID)) {
                    guard scenePhase == .active else { return }
                    let computer = pairing.selectedID
                    let model = pairing.model
                    agentInbox.decide = { ask, decision in await model.decidePairedPermission(ask, decision) }
                    agentInbox.answerQuestion = { ask, decision, answer in await model.answerPairedAgentAsk(ask, decision, answer) }
                    courier.select(computer)
                    courier.send = { id, answer in try await model.answerPairedCourier(id, answer) }
                    var inboxServed = false
                    while !Task.isCancelled {
                        let view: AgentInbox.PhoneView?
                        let courierAsks: [CourierPhone.Item]?
                        if inboxServed {
                            async let nextView = model.pairedAgentInbox()
                            async let nextCourier = model.pairedCourierAsks()
                            let pair = await (nextView, nextCourier)
                            view = pair.0
                            courierAsks = pair.0 != nil ? pair.1 : nil
                        } else {
                            view = await model.pairedAgentInbox()
                            courierAsks = view != nil ? await model.pairedCourierAsks() : nil
                        }
                        inboxServed = view != nil
                        guard !Task.isCancelled, pairing.selectedID == computer else { return }
                        if !previewInbox { agentInbox.updatePhone(view) }
                        courier.update(courierAsks)
                        if let computer { await pairing.agentPush.inboxPolled(computer, served: inboxServed, macs: pairing.pushMacs) }
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    }
                }
                .task(id: UsageAsk(active: scenePhase == .active, computer: pairing.selectedID)) {
                    guard scenePhase == .active else { return }
                    let computer = pairing.selectedID
                    while !Task.isCancelled {
                        let read = await pairing.model.pairedUsage()
                        guard !Task.isCancelled, pairing.selectedID == computer else { return }
                        usage = read
                        if !DarvisProfile.isGuest, !isSimulatorPreview {
                            await DasksTurnsModel.shared.refresh()
                            await DasksLiveModel.shared.refresh()
                        }
                        do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        pairing.model.stopListening(); pairing.cancelPairing()
                        publishWidgetSnapshot(force: true)
                    }
                    else { pairing.model.refresh() }
                    if phase == .active { CallRefresh.shared.appCameToFront() }
                    if phase == .background { CallRefresh.shared.keep([pairing.model]) }
                }
        }
    }

    private var taskAttentionCount: Int {
        DecisionTray.snapshot(.init(
            tasks: pairing.model.tasks,
            asks: agentInbox.asks,
            sessions: agentInbox.summary.waiting,
            dasks: DarvisProfile.isGuest ? [] : DasksTurnsModel.shared.turns
        )).count
    }

    private var taskBadgeCount: Int {
        let attention = taskAttentionCount
        if attention > 0 { return attention }
        return pairing.model.tasks.filter { $0.kind != .conversation && !$0.status.isTerminal }.count
    }

    private var startCallAction: (() -> Void)? {
        pairing.computers.isEmpty ? nil : { activeCall = true }
    }

    private var conversation: some View {
        DarvisConversationView(model: pairing.model, computerAddress: pairing.selectedComputer?.address,
                               onSelectComputer: { pairing.showSettings = true }, today: today,
                               scrollRequest: jumpToTaskRequest, chatCards: chatCards, onOpenMemo: openMemo,
                               onCall: startCallAction, onTasks: { showTaskList = true },
                               taskBadgeCount: taskBadgeCount, taskBadgeUrgent: taskAttentionCount > 0,
                               inbox: agentInbox, courier: courier)
    }

    @ViewBuilder private func foldScreen(size: CGSize, split: Bool) -> some View {
        switch fold {
        case .flat:
            PhoneDuoSplit(model: pairing.model, inbox: agentInbox, showsList: split, scrollRequest: $jumpToTaskRequest) { request in
                DarvisConversationView(model: pairing.model, computerAddress: pairing.selectedComputer?.address,
                                       onSelectComputer: { pairing.showSettings = true }, today: today,
                                       scrollRequest: request, chatCards: chatCards, onOpenMemo: openMemo,
                                       onCall: startCallAction, onTasks: split ? nil : { showTaskList = true },
                                       taskBadgeCount: taskBadgeCount, taskBadgeUrgent: taskAttentionCount > 0,
                                       inbox: agentInbox, courier: courier)
            }
        case .closed:
            HStack(spacing: 0) {
                conversation
                rail(tasks: true)
            }
        case .open:
            HStack(spacing: 0) {
                PhoneTaskListSheet(model: pairing.model, inbox: agentInbox, onClose: {}, showsClose: false,
                                   onOpenTask: { focusedTask = $0 })
                    .frame(width: min(360, size.width * 0.3))  // design-ok:
                Divider()
                openMiddle
                rail(tasks: false)
            }
        case .halfOpen:
            if deskDismissed {
                conversation
            } else if size.width > size.height {
                HStack(spacing: 0) {
                    halfFace.frame(width: size.width / 2)
                    conversation
                }
            } else {
                VStack(spacing: 0) {
                    halfFace.frame(height: size.height / 2)
                    conversation
                }
            }
        }
    }

    private var halfFace: some View {
        DarvisDeskMode(model: pairing.model, onExit: { deskDismissed = true },
                       onCall: startCallAction)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var openMiddle: some View {
        if let id = focusedTask, let task = pairing.model.task(id: id) {
            NavigationStack {
                DarvisConversationView(model: pairing.model, showsHeader: false, presentsPrompts: true, focusedTaskID: id,
                                       chatCards: chatCards, onOpenMemo: openMemo)
                    .navigationTitle(Text(verbatim: task.title))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("전체 대화", systemImage: "chevron.left") { focusedTask = nil }
                        }
                    }
            }
        } else {
            conversation
        }
    }

    private func rail(tasks: Bool) -> some View {
        PhoneDuoRail(model: pairing.model, waiting: agentInbox.summary.waiting.count,
                     onCall: startCallAction,
                     onTasks: tasks ? { showTaskList = true } : nil,
                     onThoughts: pairing.thoughts.supports ? { pairing.showThoughts = true } : nil,
                     onPages: pairing.pages.supports ? { pairing.showPages = true } : nil,
                     onSettings: { pairing.showSettings = true })
    }

    private func connectChatCards(_ model: DarvisViewModel) {
        let cards = chatCards, pairing = pairing
        model.onLineTaken = { [weak model] text, record in
            guard let model else { return }
            Task {
                await cards.answer(text, sentAt: max(Date(), record.createdAt),
                                   read: { await model.pairedTodayEvents(from: $0, to: $1) },
                                   stillCurrent: { [weak model] in model != nil && pairing.model === model })
            }
        }
        let thoughts = pairing.thoughts
        thoughts.onListed = { [weak thoughts] list, fresh in
            cards.listed(list, fresh: fresh) { summary in await thoughts?.cardRecord(summary) }
        }
    }

    private func openMemo(_ id: UUID) {
        pairing.thoughts.path = pairing.thoughts.summary(id) != nil ? [id] : []
        pairing.showThoughts = true
    }

    private func connectAgentPush() {
        let push = pairing.agentPush
        push.readPermission = {
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral: return .allowed
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        }
        push.askPermission = {
            guard UIApplication.shared.applicationState == .active else { return .notDetermined }
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            return granted ? .allowed : .denied
        }
        push.isInFront = { UIApplication.shared.applicationState == .active }
        push.registerRemote = { UIApplication.shared.registerForRemoteNotifications() }
        push.selected = { [pairing] in pairing.selectedID }
        push.environment = Self.cachedPushEnvironment
        let pairing = pairing
        pushDelegate.onToken = { token in Task { @MainActor in await push.tokenChanged(token, macs: pairing.pushMacs) } }
    }

    private func connectDecisionPings() {
        guard !DarvisProfile.isGuest, decisionPing === PhoneDecisionPing.shared else { return }
        decisionPing.delivered = {
            await UNUserNotificationCenter.current().deliveredNotifications().compactMap { note in
                DecisionPingPush.key(userInfo: note.request.content.userInfo).map { (id: note.request.identifier, key: $0) }
            }
        }
        decisionPing.removeDelivered = { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0) }
        decisionPing.start()
    }

    private func connectCallPush(_ model: DarvisViewModel) {
        let callPush = callPush
        CallRefresh.shared.push = callPush
        model.pushCallUpdate = { [weak model] text, _ in
            guard let model else { return }
            let appActive = UIApplication.shared.applicationState == .active
            callPush.send(text, appActive: appActive, callOpen: model.phoneCallOpen)
        }
    }

    #if targetEnvironment(simulator)
    private func simulatorPreview() {
        let environment = ProcessInfo.processInfo.environment
        guard let stage = environment["DARVIS_PHONE_PREVIEW"], pairing.computers.isEmpty else { return }
        pairing.model.loadPreview(stage)
        if environment["DARVIS_PHONE_TODAY"] == "1" { today.loadPreview() }
        if environment["DARVIS_PHONE_CHAT_CARDS"] == "1" { chatCards.loadPreview() }
        pairing.error = nil
        if isGuide {
            pairing.model.guideLook = true
            pairing.model.connectionLabel = "MacBook"
            for index in pairing.model.tasks.indices { pairing.model.tasks[index].result = guideText(pairing.model.tasks[index].result) }
        }
        switch environment["DARVIS_PHONE_OPEN"] {
        case "settings"?: pairing.showSettings = true
        case "decision"?: decisionPing = .preview(); decisionPing.openKey = decisionPing.model.turns.first?.answerKey
        case "guide"?: pairing.showGuide = true
        case "models"?:
            resignKeyboardSoon()
            ConversationModelPick.setModel("gpt-6.2-sol", for: .gpt); ConversationModelPick.setEffort("high", for: .gpt)
            pairing.model.opensModelMenuPreview = true
        case "mission-window"?:
            resignKeyboardSoon()
            if let task = pairing.model.tasks.first(where: { $0.kind == .mission }) { pairing.model.openMissionWindow(task) }
        case "thoughts"?: resignKeyboardSoon(); pairing.thoughts.showPreview(); pairing.showThoughts = true
        case "thought"?:
            resignKeyboardSoon(); pairing.thoughts.showPreview(); pairing.showThoughts = true
            if let first = pairing.thoughts.summaries.first { pairing.thoughts.path = [first.id] }
        default: break
        }
        if environment["DARVIS_PHONE_ACTIVITY"] == "1" { Task { await startPreviewActivity() } }
        if let kind = environment["DARVIS_PHONE_COURIER"].flatMap(CourierPhone.Kind.init(rawValue:)) {
            resignKeyboardSoon()
            courier = PhoneCourierModel(preview: kind)
        }
        if !isGuide { previewInboxSample() }
        if let open = environment["DARVIS_PHONE_OPEN"], ["task-detail", "task-merge"].contains(open),
           let task = pairing.model.tasks.last(where: { pairing.model.opensTaskDetail($0) }) {
            pairing.model.previewTaskDetail = (task.id, open == "task-merge")
        }
        if let pr = environment["DARVIS_PHONE_PR"], ["green", "red"].contains(pr) {
            resignKeyboardSoon()
            let now = Date()
            let task = TaskRecord(kind: .codex, title: "검색 화면 정리", prompt: "검색 화면을 정리하고 PR 올려 줘", target: "Codex", // copy:fixture
                                  projectPath: "/Projects/Darvis", status: .completed, result: "PR #128을 올렸어요.", // copy:fixture
                                  createdAt: now.addingTimeInterval(-120), updatedAt: now.addingTimeInterval(-30))
            pairing.model.tasks.append(task)
            pairing.model.previewPRCard = (task.id, pr == "red")
        }
        if let chat = environment["DARVIS_PHONE_CHAT"], ["dasks", "mac"].contains(chat) {
            resignKeyboardSoon()
            let now = Date()
            let question = chat == "dasks" ? "지금 Darvis 카드 어디까지 왔어?" : "맥 상태 어때?" // copy:fixture
            let answer = chat == "dasks"
                ? "darvis.t-search-tidy는 리뷰 중이고, darvis.t-chat-cards는 빌드 중이에요." // copy:fixture
                : "짝지은 Mac 두 대를 봤어요. Studio는 연결됨, MacBook은 끊김이에요." // copy:fixture
            pairing.model.messages.append(ConversationMessage(role: .user, text: question, createdAt: now.addingTimeInterval(-40)))
            pairing.model.tasks.append(TaskRecord(kind: .conversation, title: question, prompt: question, target: "Darvis",
                                                  status: .completed, result: answer,
                                                  createdAt: now.addingTimeInterval(-39), updatedAt: now.addingTimeInterval(-30)))
            if chat == "dasks" {
                DasksLiveModel.shared.setBoardCardsForPreview([
                    DasksCard(id: "darvis.t-search-tidy", title: "Search tidy", titleKo: "검색 화면 정리", status: "review", // copy:fixture
                              pr: "https://github.com/example-org/darvis/pull/128", claimedBy: "wake-runner@studio"),
                    DasksCard(id: "darvis.t-chat-cards", title: "Chat cards", titleKo: "대화 안 카드 두 종", status: "doing", // copy:fixture
                              claimedBy: "human-claude@studio"),
                ])
            } else {
                let studio = PreviewMac(status: MacStatus(cpuPercent: 37, ramUsedBytes: 12_300_000_000, ramTotalBytes: 64_000_000_000))
                pairing.model.macStatusMacs = {
                    [MacStatusMac(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000a")!, name: "Studio", source: studio),
                     MacStatusMac(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000b")!, name: "MacBook", source: PreviewMac(status: nil))]
                }
            }
        }
        if let script = environment["DARVIS_PHONE_SCRIPT"] { Task { await runScript(script) } }
    }

    private func startPreviewActivity() async {
        activityRunner.connect(pairing.taskActivity, pairing: pairing)
        var sample = TaskRecord(kind: .codex, title: "화면 예시", prompt: "화면 예시", target: "Codex", status: .running) // copy:fixture
        sample.agentPlan = (0..<5).map { AgentPlanItem(text: "단계 \($0 + 1)", status: $0 < 3 ? .completed : .pending) } // copy:fixture
        await pairing.taskActivity.seen([sample], mac: UUID(), target: PreviewActivityTarget())
    }

    private func previewInboxSample() {
        let now = Date()
        let request = AgentInbox.AskRequest(agent: .claude, sessionID: "preview-ask", cwd: "/Projects/Darvis", tool: "Bash", detail: "swift test")
        let ask = AgentInbox.Ask(id: "preview-ask", request: request, createdAt: now.addingTimeInterval(-20), expiresAt: now.addingTimeInterval(3_600))
        let session = AgentInbox.Session(agent: .codex, sessionID: "preview-wait", cwd: "/Projects/Notes", state: .waiting,
                                         message: nil, lastSeen: now.addingTimeInterval(-120), stateSince: now.addingTimeInterval(-120))
        previewInbox = true
        agentInbox.updatePhone(AgentInbox.PhoneView(total: 3, waiting: [session], asks: [ask]))
        pairing.model.tasks.append(TaskRecord(kind: .codex, title: "검색 화면 개선", prompt: "검색 화면을 정리해 줘", target: "Codex", // copy:fixture
                                              projectPath: "/Projects/Darvis", status: .running, progress: "실제 실행이 없는 화면 예시예요", // copy:fixture
                                              createdAt: now.addingTimeInterval(-300), updatedAt: now.addingTimeInterval(-60)))
    }

    private func runThoughtsScript() async {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("thought-run", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines: [String] = []
        func log(_ row: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
            lines.append(String(decoding: data, as: UTF8.self))
            try? (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("play.jsonl"), atomically: true, encoding: .utf8)
        }
        func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition() {
                guard Date() < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return true
        }
        func fail(_ reason: String) { log(["event": "failed", "reason": reason]) }
        guard let code = ProcessInfo.processInfo.environment["DARVIS_PHONE_PAIR"] else { return fail("no DARVIS_PHONE_PAIR") }
        try? await Task.sleep(for: .milliseconds(800))
        pairing.showGuide = false
        if pairing.selectedComputer == nil { pairing.pair(code: code) }
        guard await wait(20, { pairing.selectedComputer != nil }) else { return fail("pairing: \(pairing.error ?? "timed out")") }
        log(["event": "paired", "computer": pairing.selectedComputer?.name ?? ""])
        resignKeyboard()
        await pairing.thoughts.checkSupport()
        guard pairing.thoughts.supports else { return fail("the Mac does not say it serves memos") }
        pairing.showThoughts = true
        await pairing.thoughts.refresh()
        guard let summary = pairing.thoughts.summaries.first(where: \.playable) else { return fail("no playable memo in the list") }
        log(["event": "listed", "count": pairing.thoughts.summaries.count, "id": summary.id.uuidString])
        try? await Task.sleep(for: .milliseconds(600))
        pairing.thoughts.path = [summary.id]
        guard let memo = pairing.thoughts.memo(summary.id) else { return fail("no memo state") }
        guard await wait(30, { memo.phase == .ready }) else { return fail("download: \(memo.phase)") }
        guard let player = memo.player, let timeline = memo.timeline, !timeline.words.isEmpty else { return fail("no player or no timed words") }
        log(["event": "ready", "words": timeline.words.count, "total": player.total])
        try? await Task.sleep(for: .milliseconds(500))
        memo.togglePlay()
        guard player.isPlaying else { return fail("playback did not start: \(player.problem ?? "-")") }
        for step in 0...50 {
            let time = player.time
            let index = memo.currentIndex
            var row: [String: Any] = ["event": "sample", "step": step, "t": (time * 1000).rounded() / 1000, "playing": player.isPlaying]
            row["index"] = index ?? NSNull()
            row["expected"] = timeline.index(at: time) ?? NSNull()
            row["word"] = index.map { timeline.words[$0].text } ?? NSNull()
            log(row)
            if step == 25 { log(["event": "shot"]) }
            if step < 50 { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let now = player.time
        guard let target = timeline.words.indices.first(where: { timeline.words[$0].start > now + 1 }) ?? timeline.words.indices.last else {
            return fail("no later word")
        }
        memo.tapWord(target)
        let after = player.time
        try? await Task.sleep(for: .milliseconds(300))
        log(["event": "tap", "index": target, "word": timeline.words[target].text, "start": timeline.start(of: target),
             "before": (now * 1000).rounded() / 1000, "after": (after * 1000).rounded() / 1000,
             "after300ms": (player.time * 1000).rounded() / 1000, "playing": player.isPlaying,
             "highlighted": memo.currentIndex ?? NSNull()])
        try? await Task.sleep(for: .seconds(2))
        memo.stop()
        log(["event": "done"])
    }

    private func resignKeyboardSoon() {
        Task { try? await Task.sleep(for: .seconds(1.5)); resignKeyboard() }
    }

    private func resignKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var isGuide: Bool { ProcessInfo.processInfo.environment["DARVIS_PHONE_GUIDE"] == "1" }

    private func guideText(_ text: String?) -> String? {
        guard isGuide, let text, text.hasPrefix("화면 예시예요.") else { return text }
        return String(text.dropFirst("화면 예시예요.".count)).trimmingCharacters(in: .whitespaces) // copy:prompt
    }

    private func runScript(_ script: String) async {
        let model = pairing.model
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func update(_ task: TaskRecord) {
            if let index = model.tasks.firstIndex(where: { $0.id == task.id }) { model.tasks[index] = task } else { model.tasks.append(task) }
        }
        await pause(0.6)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        switch script {
        case "chat":
            let earlier = Date().addingTimeInterval(-120)
            let first = ConversationMessage(role: .user, text: "오늘 서울 날씨 어때?", createdAt: earlier)
            model.messages = [first]
            model.tasks = [TaskRecord(kind: .conversation, title: "서울 날씨", prompt: first.text, target: "Darvis", status: .completed,
                                      messages: [first], result: guideText("화면 예시예요. 오늘 서울은 맑고 낮 최고 22도예요."), createdAt: earlier)]  // copy:voice
            await pause(1.5)
            model.focusComposer()
            await pause(0.8)
            let text = "내일 우산 챙겨야 돼?"
            for character in text { model.draft.append(character); await pause(0.09) }
            await pause(0.7)
            model.draft = ""
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            let now = Date()
            let message = ConversationMessage(role: .user, text: text, createdAt: now)
            var task = TaskRecord(kind: .conversation, title: "내일 비", prompt: text, target: "Darvis", status: .running,
                                  messages: [message], createdAt: now)
            model.messages.append(message); update(task)
            await pause(2.4)
            let answer = guideText("화면 예시예요. 내일은 오후 3시쯤부터 비가 와요. 우산 챙기세요. 저녁엔 그치고 조금 쌀쌀해요.") ?? ""  // copy:voice
            var shown = ""
            for word in answer.split(separator: " ") {
                shown += (shown.isEmpty ? "" : " ") + word
                task.result = shown; task.updatedAt = Date(); update(task)
                await pause(0.16)
            }
            task.status = .completed; task.updatedAt = Date(); update(task)
            await pause(1.6)
            let ask = ConversationMessage(role: .user, text: "프로젝트 검사 돌려 줘", createdAt: Date())
            var check = TaskRecord(kind: .codex, title: "프로젝트 검사", prompt: ask.text, target: "Codex", status: .running,
                                   messages: [ask], createdAt: ask.createdAt)
            model.messages.append(ask); update(check)
            await pause(1.6)
            check.status = .awaitingApproval; check.updatedAt = Date()
            check.pendingApproval = .init(kind: .command, command: "swift test", cwd: "/Projects/Darvis", reason: "변경한 코드의 검사를 실행하려고 해요.") // copy:fixture
            update(check)
        default: break
        }
    }
    #endif

    private var isSimulatorPreview: Bool {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        return env["DARVIS_PHONE_PREVIEW"] != nil || env["DARVIS_PHONE_SCRIPT"] == "thoughts"
        #else
        return false
        #endif
    }

    private var widgetSnapshot: WidgetSnapshot {
        let model = pairing.model
        let latest = model.tasks.max { $0.updatedAt < $1.updatedAt }
        let alert = usage.flatMap { UsageGauge.alert($0, now: Date()) }
        let allowDasks = !DarvisProfile.isGuest && !isSimulatorPreview
        let dasksTurnsReadAt = allowDasks ? DasksTurnsModel.shared.lastReadAt : nil
        let dasksDoingReadAt = allowDasks ? DasksLiveModel.shared.lastDoingReadAt : nil
        let dasksQuotaReadAt = allowDasks ? DasksLiveModel.shared.lastQuotaReadAt : nil
        let dasksTurns = dasksTurnsReadAt != nil ? DasksTurnsModel.shared.turns.count : nil
        let dasksDoing = dasksDoingReadAt != nil ? DasksLiveModel.shared.doing.count : nil
        let dasksQuota = dasksQuotaReadAt != nil ? DasksLiveModel.shared.quota?.compactLine : nil
        return WidgetSnapshot(
            computerID: pairing.selectedID,
            computerName: pairing.selectedComputer.map { String($0.name.prefix(60)) },
            taskTitle: latest.map { String($0.title.prefix(80)) },
            taskStatus: latest?.status.rawValue,
            lastSyncedAt: model.lastSuccessfulRefreshAt,
            connectionAvailable: model.isConnected,
            usageAgent: alert?.agent.title,
            usagePercent: alert.map { Int(min(max($0.window.usedPercent, 0), 1_000).rounded()) },
            usageResetsAt: alert?.window.resetsAt,
            usageReadAt: alert.flatMap { alert in usage?.reading(alert.agent)?.readAt },
            dasksTurnCount: dasksTurns,
            dasksTurnsReadAt: dasksTurnsReadAt,
            dasksDoingCount: dasksDoing,
            dasksDoingReadAt: dasksDoingReadAt,
            dasksQuotaLine: dasksQuota,
            dasksQuotaReadAt: dasksQuotaReadAt
        )
    }

    private func publishWidgetSnapshot(force: Bool = false) {
        guard pairing.mayPublishWidget else { return }
        let next = widgetSnapshot
        if let previous = lastWidgetSnapshot, next == previous { return }
        if !force, let previous = lastWidgetSnapshot, next.hasSameContent(as: previous),
           let before = previous.lastSyncedAt, let after = next.lastSyncedAt,
           after.timeIntervalSince(before) < 60 { return }
        if WidgetSnapshotStore.write(next) {
            lastWidgetSnapshot = next
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        }
    }

    private func openWidget(_ url: URL) {
        guard let route = WidgetRoute(url: url) else { return }
        pairing.restore()
        guard pairing.canChangeComputer else {
            pairing.model.errorMessage = "입력·확인 진행 중 · 끝낸 뒤 위젯 다시 열기"
            return
        }
        if let id = route.computerID {
            guard pairing.computers.contains(where: { $0.id == id }) else {
                pairing.error = "이 위젯의 Mac 연결 없음 · 쓸 Mac 고르기"
                pairing.showSettings = true
                return
            }
            if id != pairing.selectedID, !pairing.select(id) {
                pairing.showSettings = true
                return
            }
        }
        guard pairing.selectedComputer != nil else { pairing.showSettings = true; return }
        pairing.showSettings = false
        if route.destination == .compose { pairing.model.focusComposer() }
    }
}

@MainActor
final class CallPush {
    private var wait = PhoneCallPermissionWait()
    private var tail: Task<Void, Never>?

    func send(_ text: String, appActive: Bool, callOpen: Bool) {
        let line = PhoneCallPermissionWait.Line(text: text, appActive: appActive, callOpen: callOpen)
        let waitAtReceipt = wait.waiting
        enqueue { [weak self] in await self?.post(line, waitAtReceipt: waitAtReceipt, replayed: false) }
    }

    func permissionWaitBegan() { _ = wait.begin() }

    func permissionAnswered() {
        enqueue { [weak self] in
            guard let self else { return }
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            for line in self.wait.answered(status: status) { await self.post(line, waitAtReceipt: nil, replayed: true) }
        }
    }

    func settled() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    private func enqueue(_ body: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await body()
        }
    }

    private func post(_ line: PhoneCallPermissionWait.Line, waitAtReceipt: Int?, replayed: Bool) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        if !replayed, wait.keep(line, waitAtReceipt: waitAtReceipt, status: status) { return }
        guard let request = PhoneCallPush.request(line.text, appActive: line.appActive, callOpen: line.callOpen,
                                                  status: status) else { return }
        try? await center.add(request)
    }
}

@MainActor
final class CallWorkKeeper {
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private var loop: Task<Void, Never>?
    private var models: [DarvisViewModel] = []

    func keep(_ model: DarvisViewModel) {
        guard CallWorkKeeper.running(model) else { return }
        if !models.contains(where: { $0 === model }) { models.append(model) }
        guard taskID == .invalid else { return }
        taskID = UIApplication.shared.beginBackgroundTask(withName: "darvis.callWork") { [weak self] in
            MainActor.assumeIsolated { self?.expire() }
        }
        guard taskID != .invalid else {
            let left = models
            models = []
            CallRefresh.shared.keep(left)
            return
        }
        loop = Task { [weak self] in
            while !Task.isCancelled, let self {
                self.models.removeAll { !CallWorkKeeper.running($0) }
                if self.models.isEmpty { break }
                for model in self.models { model.refresh() }
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
            self?.finish()
        }
    }

    private func expire() {
        let left = models
        finish()
        CallRefresh.shared.keep(left)
    }

    private func finish() {
        loop?.cancel(); loop = nil
        models = []
        guard taskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskID)
        taskID = .invalid
    }

    static func running(_ model: DarvisViewModel) -> Bool { PhoneCallRefresh.active(model) }
}

@MainActor
final class CallRefresh {
    static let shared = CallRefresh()
    var push: CallPush?
    private var models: [DarvisViewModel] = []
    private var run: PhoneCallRefreshRun?

    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: PhoneCallRefresh.identifier, using: .main) { task in
            MainActor.assumeIsolated { CallRefresh.shared.handle(task) }
        }
    }

    func keep(_ kept: [DarvisViewModel]) {
        for model in kept where PhoneCallRefresh.active(model) && !models.contains(where: { $0 === model }) {
            models.append(model)
        }
        submitNext()
    }

    func appCameToFront() { cancel() }

    private func submitNext() {
        models.removeAll { !PhoneCallRefresh.active($0) }
        guard UIApplication.shared.applicationState != .active,
              let earliest = PhoneCallRefresh.request(at: Date(), active: !models.isEmpty) else { return cancel() }
        let request = BGAppRefreshTaskRequest(identifier: PhoneCallRefresh.identifier)
        request.earliestBeginDate = earliest
        do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("DARVIS_CALL_REFRESH_SUBMIT %@", String(describing: error)) }
    }

    private func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: PhoneCallRefresh.identifier)
    }

    private func handle(_ task: BGTask) {
        let targets = models.filter(PhoneCallRefresh.active)
        let push = push
        let run = PhoneCallRefreshRun { [weak self] success in
            self?.run = nil
            self?.submitNext()
            task.setTaskCompleted(success: success)
        }
        self.run = run
        task.expirationHandler = { Task { @MainActor in run.expire() } }
        run.start(refresh: {
            await withTaskGroup(of: Bool.self) { group in
                for model in targets { group.addTask { @MainActor in await model.refreshed() } }
                return await group.reduce(true) { $0 && $1 }
            }
        }, notify: { await push?.settled() })
    }
}

@MainActor
final class NotificationPermissionAsk {
    private var inFlight: Task<Void, Never>?

    func askIfNeeded(workRunning: Bool, push: CallPush) {
        let appActive = UIApplication.shared.applicationState == .active
        guard workRunning, appActive, inFlight == nil else { return }
        push.permissionWaitBegan()
        inFlight = Task { [weak self] in
            defer { self?.inFlight = nil; push.permissionAnswered() }
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            let stillActive = UIApplication.shared.applicationState == .active
            guard PhoneCallPush.shouldAskPermission(status: status, workRunning: workRunning, appActive: stillActive) else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }
}

#if targetEnvironment(simulator)
private struct PreviewActivityTarget: TaskActivityTarget {
    func taskActivitySupport() async throws -> Bool { false }
    func taskActivityRegister(_ token: Data, activity: String, taskID: UUID, environment: String, shown: TaskActivity.State) async throws {}
}
#endif

@MainActor
final class TaskActivityRunner {
    static let savedKey = "darvis.taskActivity.current"
    private var activities: [String: Activity<DarvisTaskActivityAttributes>] = [:]
    private var tokenWatches: [String: Task<Void, Never>] = [:]
    private var connected = false

    func connect(_ controller: PhoneTaskActivity, pairing: PhonePairing) {
        guard !connected else { return }
        connected = true
        controller.environment = DarvisPhoneApp.cachedPushEnvironment
        controller.isEnabled = { ActivityAuthorizationInfo().areActivitiesEnabled }
        controller.save = { current in
            if let current, let data = try? JSONEncoder().encode(current) { UserDefaults.standard.set(data, forKey: Self.savedKey) }
            else { UserDefaults.standard.removeObject(forKey: Self.savedKey) }
        }
        controller.start = { [weak self, weak controller] state in
            guard let self, let controller else { return nil }
            let content = ActivityContent(state: Self.content(state), staleDate: nil)
            guard let activity = (try? Activity.request(attributes: DarvisTaskActivityAttributes(), content: content, pushType: .token))
                ?? (try? Activity.request(attributes: DarvisTaskActivityAttributes(), content: content, pushType: nil)) else { return nil }
            self.track(activity, controller)
            return activity.id
        }
        controller.update = { [weak self] id, state in
            guard let activity = self?.activities[id] else { return }
            Task { await activity.update(ActivityContent(state: Self.content(state), staleDate: nil)) }
        }
        controller.end = { [weak self] id, state in
            self?.tokenWatches.removeValue(forKey: id)?.cancel()
            guard let activity = self?.activities.removeValue(forKey: id) else { return }
            Task {
                await activity.end(ActivityContent(state: Self.content(state), staleDate: nil),
                                   dismissalPolicy: .after(Date().addingTimeInterval(TaskActivity.dismissAfter)))
            }
        }
        let saved = UserDefaults.standard.data(forKey: Self.savedKey)
            .flatMap { try? JSONDecoder().decode(PhoneTaskActivity.Current.self, from: $0) }
        var adopted = false
        for activity in Activity<DarvisTaskActivityAttributes>.activities {
            if let saved, !adopted, activity.id == saved.activity, activity.activityState == .active {
                track(activity, controller)
                controller.adopt(saved, target: pairing.activityTarget(saved.mac))
                adopted = true
            } else {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            }
        }
        if !adopted { UserDefaults.standard.removeObject(forKey: Self.savedKey) }
    }

    private func track(_ activity: Activity<DarvisTaskActivityAttributes>, _ controller: PhoneTaskActivity) {
        activities[activity.id] = activity
        let id = activity.id
        tokenWatches[id] = Task { [weak controller] in
            for await token in activity.pushTokenUpdates {
                await controller?.tokenChanged(token, activity: id)
            }
        }
    }

    static func content(_ state: TaskActivity.State) -> DarvisTaskActivityAttributes.ContentState {
        .init(label: state.label, word: state.word, done: state.done, total: state.total,
              light: DarvisTaskActivityAttributes.Light(rawValue: state.light.rawValue) ?? .working,
              waitingCount: state.waitingCount)
    }
}

private struct UsageAsk: Equatable {
    var active: Bool
    var computer: UUID?
}

private struct PreviewMac: MacStatusSource {
    let status: MacStatus?
    func macStatus() async throws -> MacStatus? {
        guard let status else { throw DarvisError.transport("preview") }
        try await Task.sleep(for: .milliseconds(300))
        return status
    }
}
