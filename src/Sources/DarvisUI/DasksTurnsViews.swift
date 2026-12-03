import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#endif

public enum DasksVoiceFill: Equatable, Sendable { case filled, kept, skipped }

@MainActor @Observable
public final class DasksTurnsModel {
    public static let shared = DasksTurnsModel()

    public internal(set) var turns: [DasksTurn] = []
    public private(set) var loaded = false
    public private(set) var lastReadAt: Date?
    public private(set) var loadError: String?
    public var focusedID: String?
    public var filter: DasksTurnKind?
    public var drafts: [String: String] = [:]
    public private(set) var busyID: String?
    public private(set) var notice: (id: String, text: String, ok: Bool)?
    public var needsLogin = false
    public internal(set) var answered: [String] = []
    @ObservationIgnored var answeredKeys: Set<String> = []
    @ObservationIgnored var saving: Set<String> = []
    public var listOpen = false
    public internal(set) var questions: [DasksQuestion] = []
    public internal(set) var questionsError: String?
    public internal(set) var chainCards: Set<String> = []
    public internal(set) var pendingChain: DasksChainConfirm?
    public internal(set) var chainResult: DasksChainResult?
    public var openQuestions: Set<String> = []
    public var answeringQuestion: String?
    public var answerFieldOnScreen: String?
    @ObservationIgnored var questionReads = 0
    @ObservationIgnored var newestQuestions = 0
    @ObservationIgnored public var onRead: (([DasksTurn]) -> Void)?

    @ObservationIgnored private(set) var client: DasksBoardClient
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var idle: Task<Void, Never>?

    public static let defaultPollInterval: Duration = .seconds(60)
    public static let defaultIdleRefreshInterval: Duration = .seconds(300)
    public let pollInterval: Duration
    @ObservationIgnored public private(set) var watchers = 0
    public var isPolling: Bool { poll != nil }
    @ObservationIgnored public private(set) var pollPasses = 0
    @ObservationIgnored public private(set) var idlePasses = 0
    @ObservationIgnored public private(set) var refreshesDone = 0
    @ObservationIgnored private var readsStarted = 0
    @ObservationIgnored private var newestApplied = 0
    public var idleRefreshing: Bool { idle != nil }
    @ObservationIgnored public private(set) var idleRefreshInterval: Duration?
    public let isPreview: Bool

    public init(client: DasksBoardClient = DasksBoardClient(), pollInterval: Duration = DasksTurnsModel.defaultPollInterval) {
        self.client = client
        self.pollInterval = pollInterval
        self.board = client.board
        self.isPreview = false
        self.answeredKeys = DasksAnswered(board: client.board).keys
    }

    public init(previewTurns: [DasksTurn], focusedID: String? = nil, answered: [String] = [], previewQuestions: [DasksQuestion] = []) {
        self.client = DasksBoardClient(passphrases: .memory("preview"), transport: { _ in throw DasksBoardError.offline("preview") })
        self.pollInterval = Self.defaultPollInterval
        self.board = client.board
        self.isPreview = true
        self.turns = previewTurns
        self.questions = previewQuestions
        self.loaded = true
        self.focusedID = focusedID
        self.answered = answered
    }

    public var enabled: Bool { !DarvisProfile.isGuest && (isPreview || board != DasksRequests.unsetBoard) }

    public var focused: DasksTurn? { enabled ? (turns.first { $0.id == focusedID } ?? turns.first) : nil }
    public var listNotice: String? {
        guard let notice, !notice.ok, !notice.id.isEmpty, !turns.contains(where: { $0.id == notice.id }) else { return nil }
        return notice.text
    }
    public var visible: [DasksTurn] { filter.map { kind in turns.filter { $0.kind == kind } } ?? turns }
    public func count(_ kind: DasksTurnKind) -> Int { turns.filter { $0.kind == kind }.count }

    public func start() {
        guard enabled else { return }
        watchers += 1
        guard poll == nil else { return }
        let interval = pollInterval
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let model = self else { return }
                model.pollPasses += 1
                await model.readUncancelled()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        guard watchers > 0 else { return }
        watchers -= 1
        guard watchers == 0 else { return }
        poll?.cancel()
        poll = nil
    }

    public func startIdleRefresh(every: Duration = DasksTurnsModel.defaultIdleRefreshInterval) {
        guard enabled, idle == nil else { return }
        idleRefreshInterval = every
        idle = Task { [weak self] in
            while !Task.isCancelled {
                guard let model = self else { return }
                if !model.isPolling {
                    model.idlePasses += 1
                    await model.readUncancelled()
                }
                try? await Task.sleep(for: every)
            }
        }
    }

    private func readUncancelled() async { await Task { await refresh() }.value }

    public func stopIdleRefresh() {
        idle?.cancel()
        idle = nil
        idleRefreshInterval = nil
    }

    @discardableResult
    public func refresh() async -> [DasksTurn]? {
        defer { refreshesDone += 1 }
        guard !isPreview else { return nil }
        let client = client
        readsStarted += 1
        let read = readsStarted
        do throws(DasksBoardError) {
            let fetched = try await client.turns(answered: answeredKeys)
            guard client === self.client else { return nil }
            let next = fetched.filter { !answeredKeys.contains($0.answerKey) }
            guard read > newestApplied else { return next }
            newestApplied = read
            turns = next
            loadError = nil
            loaded = true
            lastReadAt = Date()
            if let id = focusedID, !next.contains(where: { $0.id == id }) { focusedID = nil }
            onRead?(next)
            await refreshQuestions(client)
            await updateLogin(client, read)
            return client === self.client ? next : nil
        } catch {
            guard client === self.client, read > newestApplied else { return nil }
            newestApplied = read
            loadError = error.message
            loaded = true
            await refreshQuestions(client)
            await updateLogin(client, read)
            return nil
        }
    }

    private func updateLogin(_ client: DasksBoardClient, _ read: Int) async {
        let hasPassphrase = await client.hasPassphrase
        if client === self.client, read == newestApplied { needsLogin = !hasPassphrase }
    }

    public func focus(_ turn: DasksTurn) { focusedID = turn.id }

    public func openAll() {
        filter = nil
        listOpen = true
    }

    public func next(after id: String) -> DasksTurn? {
        guard let i = turns.firstIndex(where: { $0.id == id }), i + 1 < turns.count else { return nil }
        return turns[i + 1]
    }

    @discardableResult
    public func tap(_ tap: DasksTap, key: String) async -> Bool {
        let id = tap.card
        guard saving.insert(id).inserted else { return false }
        defer { saving.remove(id) }
        let client = client
        let sent = drafts[id] ?? ""
        busyID = id
        defer { busyID = nil }
        do throws(DasksBoardError) {
            let text = try await client.record(tap)
            guard client === self.client else { return false }
            notice = (id, text, true)
            answered.append(id)
            remember(key)
            let following = next(after: id)?.id
            turns.removeAll { $0.answerKey == key }
            dropAnsweredQuestions()
            if case .decide(_, _, nil) = tap {} else if (drafts[id] ?? "") == sent { drafts[id] = nil }
            focusedID = following
            await refresh()
            return true
        } catch .notLoggedIn {
            guard client === self.client else { return false }
            needsLogin = true
            notice = (id, DasksBoardError.notLoggedIn.message, false)
            return false
        } catch {
            guard client === self.client else { return false }
            notice = (id, error.message, false)
            if case .changed = error { await refresh() }
            return false
        }
    }

    public func commentLine(_ id: String) -> String {
        (drafts[id] ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public func commentTooLong(_ id: String) -> Bool { commentLine(id).count > 500 }
    func commentDraft(_ id: String) -> String? {
        if let raw = drafts[id], DasksRequests.holdsSecret(raw) { return raw }
        return commentLine(id).isEmpty || commentTooLong(id) ? nil : commentLine(id)
    }
    public func hasDraft(_ id: String) -> Bool { !(drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func showsAnswerField(_ turn: DasksTurn) -> Bool {
        guard !needsLogin, turn.boardAsk == nil else { return false }
        return turn.decision == nil || turn.card.status != "review"
    }

    public func voiceTarget(agentMode: Bool) -> DasksTurn? {
        guard enabled, agentMode else { return nil }
        guard listOpen else { return focused }
        guard let open = answeringQuestion, answerFieldOnScreen == open else { return nil }
        for item in questions where (!item.bundle && item.cards.count == 1) || openQuestions.contains(item.key) {
            for card in item.cards where card.id == open {
                if let turn = route(card).turn { return turn }
            }
        }
        return nil
    }

    public static let voiceKeptNotice = "적어 둔 답 그대로 · 들은 말 안 넣음"

    @discardableResult
    public func fillFromVoice(_ line: String, agentMode: Bool) -> DasksVoiceFill {
        guard let turn = voiceTarget(agentMode: agentMode), showsAnswerField(turn), !chainCards.contains(turn.id),
              !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .skipped }
        if hasDraft(turn.id) {
            if listNotice == nil { notice = (turn.id, Self.voiceKeptNotice, true) }
            return .kept
        }
        drafts[turn.id] = line
        if let notice, notice.id == turn.id, notice.text == Self.voiceKeptNotice { self.notice = nil }
        return .filled
    }

    public func decide(_ turn: DasksTurn, _ choice: DasksChoice) async {
        guard let decision = turn.decision else { return }
        await tap(.decide(decision, choice, comment: commentDraft(turn.id)), key: turn.answerKey)
    }

    func remember(_ key: String) {
        answeredKeys.insert(key)
        DasksAnswered(board: client.board).record(key)
    }

    public private(set) var board: URL

    public func useBoard(_ url: URL?, defaults: UserDefaults = .standard) async {
        if let url { defaults.set(url.absoluteString, forKey: DasksBoardClient.boardKey) }
        else { defaults.removeObject(forKey: DasksBoardClient.boardKey) }
        client = DasksBoardClient(board: DasksBoardClient.savedBoard(defaults))
        board = client.board
        turns = []; loaded = false; lastReadAt = nil; loadError = nil; notice = nil
        questions = []; questionsError = nil; pendingChain = nil; chainResult = nil
        drafts = [:]; answered = []; focusedID = nil; needsLogin = false
        answeredKeys = DasksAnswered(board: client.board, defaults: defaults).keys
        if board != DasksRequests.unsetBoard { await refresh() }
    }

    public func logout() async {
        if await client.forget() {
            needsLogin = true
            notice = nil
        } else {
            notice = ("", "키체인 비밀번호 지우기 실패 · 다시 누르기", false)
        }
    }

    public func login(passphrase: String) async -> Bool {
        let client = client
        do throws(DasksBoardError) {
            try await client.login(passphrase: passphrase)
            guard client === self.client else { return false }
            needsLogin = false
            notice = nil
            return true
        } catch {
            guard client === self.client else { return false }
            notice = ("", error.message, false)
            return false
        }
    }

    public func askPrompt(_ turn: DasksTurn) -> String {
        let how = turn.decision.map { "선택지는 \($0.choices.map(\.label).joined(separator: ", "))예요." } ?? "답은 짧게 받아 적을게요." // copy:prompt
        return "Dasks 내 차례 카드야. 쉬운 말로 한두 문장으로 물어봐 줘. 기록은 내가 버튼으로 할 거야. 카드: \(turn.card.displayTitle) (\(turn.id)). 질문: \(turn.askFull) \(how)" // copy:prompt
    }
}

@MainActor public final class DasksPollWatch {
    public let model: DasksTurnsModel
    public private(set) var appeared = false
    public private(set) var windowShown = true
    public private(set) var contentShown: Bool
    private var holding = false

    public init(model: DasksTurnsModel, contentShown: Bool = true) { self.model = model; self.contentShown = contentShown }

    public func appeared(_ value: Bool) { appeared = value; sync() }
    public func windowShown(_ value: Bool) { windowShown = value; sync() }
    public func contentShown(_ value: Bool) { contentShown = value; sync() }

    private func sync() {
        let want = appeared && windowShown && contentShown
        guard want != holding else { return }
        holding = want
        if want { model.start() } else { model.stop() }
    }
}

#if os(macOS)
@MainActor public final class DasksWindowWatch {
    private let onChange: (Bool) -> Void
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []

    public init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }

    public func attach(_ window: NSWindow?) {
        guard let window else { return }
        if window !== self.window {
            removeObservers()
            self.window = window
            let center = NotificationCenter.default
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange(false) }
            })
        }
        report()
    }

    public func detach() {
        removeObservers()
        window = nil
    }

    private func report() {
        guard let window else { return }
        onChange(window.isVisible && window.occlusionState.contains(.visible))
    }

    private func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }
}

private final class DasksWindowProbe: NSView {
    var onWindow: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}

private struct DasksWindowReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    final class Coordinator { var watch: DasksWindowWatch? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DasksWindowProbe {
        let watch = DasksWindowWatch(onChange: onChange)
        context.coordinator.watch = watch
        let probe = DasksWindowProbe()
        probe.onWindow = { watch.attach($0) }
        return probe
    }

    func updateNSView(_ nsView: DasksWindowProbe, context: Context) {}

    static func dismantleNSView(_ nsView: DasksWindowProbe, coordinator: Coordinator) {
        nsView.onWindow = nil
        coordinator.watch?.detach()
    }
}
#endif

private struct DasksPolling: ViewModifier {
    let shown: Bool
    let readsWindow: Bool
    @State private var watch: DasksPollWatch

    init(model: DasksTurnsModel, shown: Bool, readsWindow: Bool) {
        self.shown = shown
        self.readsWindow = readsWindow
        _watch = State(initialValue: DasksPollWatch(model: model, contentShown: shown))
    }

    func body(content: Content) -> some View {
        let watch = watch
        content
            .background { windowReader(watch) }
            .onAppear { watch.contentShown(shown); watch.appeared(true) }
            .onDisappear { watch.appeared(false) }
            .onChange(of: shown) { _, now in watch.contentShown(now) }
    }

    @ViewBuilder private func windowReader(_ watch: DasksPollWatch) -> some View {
        #if os(macOS)
        if readsWindow { DasksWindowReader { shown in watch.windowShown(shown) } }
        #endif
    }
}

public extension View {
    func dasksPolling(_ model: DasksTurnsModel, shown: Bool = true) -> some View {
        modifier(DasksPolling(model: model, shown: shown, readsWindow: true))
    }

    @_spi(SelfTest) func dasksPolling(_ model: DasksTurnsModel, shown: Bool, readsWindow: Bool) -> some View {
        modifier(DasksPolling(model: model, shown: shown, readsWindow: readsWindow))
    }
}

struct DasksGlass: ViewModifier {
    var radius: CGFloat = 20
    var floating = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .background(floating ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.ultraThinMaterial), in: shape)
            .background(DarvisNotchStyle.surface.opacity(floating ? 0.86 : DarvisOpacity.disabled.value), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(floating ? 0.2 : 0.15), lineWidth: 1))
            .environment(\.colorScheme, .dark)
    }
}

extension View {
    func dasksGlass(radius: CGFloat = 20, floating: Bool = false) -> some View { modifier(DasksGlass(radius: radius, floating: floating)) }

    func dasksCovered(_ covered: Bool) -> some View {
        self.opacity(covered ? 0.35 : 1)
            .disabled(covered)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .animation(.easeOut(duration: 0.2), value: covered)
    }
}

struct DasksBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(DasksStyle.caption, weight: .medium))
            .foregroundStyle(DasksStyle.corona)
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
            .background(Capsule().fill(.black.opacity(DarvisOpacity.secondary.value)))
            .overlay(Capsule().strokeBorder(DasksStyle.corona.opacity(DarvisOpacity.half.value), lineWidth: 1))
    }
}

enum DasksStyle {
    static let corona = DarvisTheme.attention(for: .dark)
    static let error = DarvisTheme.error(for: .dark)
    static let dim = Color.white.opacity(0.64)
    static let ink = DarvisTheme.onAccent(for: .dark)

    #if os(macOS)
    static let small: Font.TextStyle = .callout
    static let caption: Font.TextStyle = .callout
    static let body: Font.TextStyle = .body
    static let title: Font.TextStyle = .title3
    #else
    static let small: Font.TextStyle = .caption2
    static let caption: Font.TextStyle = .caption
    static let body: Font.TextStyle = .caption
    static let title: Font.TextStyle = .callout
    #endif
}

private struct DasksDot: View {
    let kind: DasksTurnKind
    var body: some View {
        switch kind {
        case .decide: Circle().fill(DasksStyle.corona).frame(width: 8, height: 8)
        case .approve: Circle().strokeBorder(DasksStyle.corona, lineWidth: 1.5).frame(width: 8, height: 8)
        case .run: Circle().fill(.white.opacity(0.4)).frame(width: 8, height: 8)
        }
    }
}

public struct DasksTurnPanel: View {
    @Bindable var model: DasksTurnsModel
    let compact: Bool
    let onBack: (() -> Void)?
    let onAskAll: (() -> Void)?
    let reportsVoiceView: Bool
    let onSelect: ((DasksTurn) -> Void)?

    public init(model: DasksTurnsModel, compact: Bool = false, onBack: (() -> Void)? = nil, onAskAll: (() -> Void)? = nil,
                reportsVoiceView: Bool = false, onSelect: ((DasksTurn) -> Void)? = nil) {
        self.model = model; self.compact = compact; self.onBack = onBack; self.onAskAll = onAskAll
        self.reportsVoiceView = reportsVoiceView; self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DarvisSpace.compact.value) {
                if let onBack {
                    Button(action: onBack) { Text("‹ 대화").font(.system(DasksStyle.body)) }
                        .buttonStyle(DasksPillButton(primary: false))
                }
                Text("Dasks에서 정할 것").font(.system(compact ? DasksStyle.body : DasksStyle.title, weight: .medium))
                if compact { DasksBadge(text: "\(model.turns.count)") }
                Spacer(minLength: 4)
                Link("보드 ↗", destination: model.client.board).font(.system(DasksStyle.caption)).foregroundStyle(.white.opacity(0.78))
            }
            .darvisPadding(.horizontal, .regular).darvisPadding(.top, .regular).darvisPadding(.bottom, .compact)

            if model.needsLogin {
                DasksLoginBar(model: model).darvisPadding(.horizontal, .regular).darvisPadding(.bottom, .regular)
            }

            if !model.isPreview {
                DasksLiveSection(live: DasksLiveModel.shared, turns: model, compact: compact)
            }

            if !compact {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        filterChip(nil, "전체 \(model.turns.count)")
                        ForEach(DasksTurnKind.allCases, id: \.self) { kind in filterChip(kind, "\(kind.label) \(model.count(kind))") }
                    }
                    .darvisPadding(.horizontal, .regular)
                }
                .darvisPadding(.bottom, .compact)
                Divider().overlay(.white.opacity(DarvisOpacity.edge.value))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    if let error = model.loadError {
                        Text("\(model.turns.isEmpty ? error : "새로 읽기 실패: \(error)") · 1분 뒤 다시 읽기").font(.system(DasksStyle.caption))
                            .foregroundStyle(DasksStyle.error).darvisPadding(.regular)
                    }
                    if let notice = model.listNotice {
                        Text(notice).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.error).darvisPadding(.regular)
                    }
                    DasksQuestionsSection(model: model, reportsVoiceView: reportsVoiceView)
                    if model.loadError == nil, model.loaded && model.turns.isEmpty {
                        Text("정할 카드 없음").font(.system(DasksStyle.body)).foregroundStyle(DasksStyle.dim).darvisPadding(.regular)
                    }
                    ForEach(DasksTurnKind.allCases, id: \.self) { kind in
                        let rows = model.visible.filter { $0.kind == kind }
                        if !rows.isEmpty {
                            Text("\(kind.label) · \(rows.count)").font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim)
                                .darvisPadding(.horizontal, .regular).darvisPadding(.top, .regular).darvisPadding(.bottom, .hairline)
                            ForEach(rows) { turn in row(turn) }
                        }
                    }
                }
                .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
            }

            if let onAskAll, !model.turns.isEmpty {
                Divider().overlay(.white.opacity(DarvisOpacity.edge.value))
                HStack {
                    if !model.answered.isEmpty {
                        Text("\(Image(systemName: "checkmark")) 오늘 답함 \(model.answered.count)").font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim)
                    }
                    Spacer()
                    Button("하나씩 묻기", action: onAskAll).buttonStyle(DasksPillButton(primary: true))
                }
                .darvisPadding(.regular)
            }
        }
        .foregroundStyle(.white)
        .dasksPolling(model)
    }

    private func filterChip(_ kind: DasksTurnKind?, _ title: String) -> some View {
        Button { model.filter = kind } label: { Text(title).font(.system(DasksStyle.caption, weight: model.filter == kind ? .medium : .regular)) }
            .buttonStyle(DasksPillButton(primary: false, small: true, selected: model.filter == kind))
    }

    private func row(_ turn: DasksTurn) -> some View {
        let isFocused = model.focused?.id == turn.id
        return Button { if let onSelect { onSelect(turn) } else { model.focus(turn) } } label: {
            HStack(alignment: .center, spacing: DarvisSpace.regular.value) {
                DasksDot(kind: turn.kind)
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(turn.ask).font(.system(DasksStyle.body)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(turn.decision == nil ? turn.card.app : "\(turn.card.app) · PR 승인")
                        .font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim)
                }
                Spacer(minLength: 4)
                Text("›").foregroundStyle(.white.opacity(DarvisOpacity.half.value))
            }
            .darvisPadding(.regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(.white.opacity(isFocused ? 0.11 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(turn.kind.label): \(turn.ask)")
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }
}

public struct DasksDecisionCard: View {
    @State private var scopeHeight: CGFloat = 0
    @Bindable var model: DasksTurnsModel
    let turn: DasksTurn
    let compact: Bool
    let flat: Bool
    let onAnswerFieldShown: ((Bool) -> Void)?

    public init(model: DasksTurnsModel, turn: DasksTurn, compact: Bool = false, flat: Bool = false,
                onAnswerFieldShown: ((Bool) -> Void)? = nil) {
        self.model = model; self.turn = turn; self.compact = compact; self.flat = flat
        self.onAnswerFieldShown = onAnswerFieldShown
    }

    @ViewBuilder public var body: some View {
        if flat {
            card.darvisPadding(.vertical, .regular)
        } else {
            card.padding(compact ? DarvisSpace.regular.value : DarvisSpace.roomy.value).dasksGlass(radius: DarvisRadius.panel.value)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                DasksBadge(text: turn.decision == nil ? turn.kind.label : "승인 \(position)")
                Text("\(turn.card.app) · \(turn.card.displayTitle)").font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(turn.askFull).font(.system(compact ? DasksStyle.body : DasksStyle.title, weight: .medium)).lineLimit(compact ? 3 : 6)
                .fixedSize(horizontal: false, vertical: true)

            if let ask = turn.boardAsk, let rec = ask.rec, let why = rec.why, !why.isEmpty {
                DisclosureGroup {
                    Text(why).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text("추천: \(rec.key)").font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim)
                }
                .tint(DasksStyle.dim)
            }
            if let scope = turn.boardAsk?.request.scope ?? turn.decision?.scope {
                signed(scope)
            }
            if model.needsLogin {
                DasksLoginBar(model: model)
            } else if let ask = turn.boardAsk {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    ForEach(ask.buttons, id: \.key) { button in
                        Button { Task { await model.tap(.answerAsk(ask.request, choice: button.key, comment: nil), key: turn.answerKey) } } label: {
                            Text(button.label).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(DasksPillButton(primary: ask.rec?.key == button.key))
                    }
                    later
                }
            } else if let decision = turn.decision {
                if model.showsAnswerField(turn) {
                    answerField(placeholder: "답")
                }
                let tooLong = model.commentTooLong(turn.id)
                if tooLong {
                    Text("답 \(model.commentLine(turn.id).count)자 · 500자 이하로 줄이기")
                        .font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.error)
                }
                let action = { (choice: DasksChoice) in
                    DecisionAction(choice.label, isEnabled: !tooLong) { Task { await model.decide(turn, choice) } }
                }
                DecisionButtons(links: [laterAction],
                                secondary: decision.choices.filter { $0 != .approve }.map(action),
                                primary: decision.choices.contains(.approve) ? action(.approve) : nil)
            } else {
                HStack(spacing: DarvisSpace.compact.value) {
                    TextField("답", text: Binding(get: { model.drafts[turn.id] ?? "" }, set: { model.drafts[turn.id] = $0 }))
                        .textFieldStyle(.plain).font(.system(DasksStyle.body))
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                        .background(Capsule().fill(.white.opacity(DarvisOpacity.edge.value)))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                    Button("기록") { Task { await model.tap(.answer(card: turn.id, version: turn.card.version, text: model.drafts[turn.id] ?? ""), key: turn.answerKey) } }
                        .buttonStyle(DasksPillButton(primary: true))
                        .disabled((model.drafts[turn.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    later
                }
            }
            if let notice = model.notice, notice.id == turn.id || notice.id.isEmpty {
                (notice.ok ? Text("\(Image(systemName: "checkmark")) \(notice.text)") : Text(notice.text)).font(.system(DasksStyle.caption))
                    .foregroundStyle(notice.ok ? DasksStyle.dim : DasksStyle.error)
            }
        }
        .foregroundStyle(.white)
        .disabled(model.chainCards.contains(turn.id))
        .opacity(model.busyID == turn.id || model.chainCards.contains(turn.id) ? DarvisOpacity.secondary.value : 1)
    }

    private var position: String {
        guard let i = model.turns.firstIndex(where: { $0.id == turn.id }) else { return "" }
        return "\(i + 1) / \(model.turns.count)"
    }

    private func signed(_ scope: String) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text("기록 범위").font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim)
            ScrollView {
                Text(scope).font(.system(DasksStyle.caption)).foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scopeHeight = $0 }
            }
            .frame(height: min(max(scopeHeight, 1), compact ? 110 : 150)) // design-ok:
            .id("\(turn.id)\n\(scope)")
            .darvisPadding(.leading, .regular)
            .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.2)).frame(width: 1) }
        }
    }

    private func answerField(placeholder: String) -> some View {
        TextField(placeholder, text: Binding(get: { model.drafts[turn.id] ?? "" }, set: { model.drafts[turn.id] = $0 }))
            .textFieldStyle(.plain).font(.system(DasksStyle.body))
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
            .background(Capsule().fill(.white.opacity(DarvisOpacity.edge.value)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .disabled(model.chainCards.contains(turn.id))
            .onScrollVisibilityChange { shown in onAnswerFieldShown?(shown) }
            .onDisappear { onAnswerFieldShown?(false) }
    }

    private var laterAction: DecisionAction {
        DecisionAction("나중에") { model.focusedID = model.next(after: turn.id)?.id }
    }

    private var later: some View {
        Button(laterAction.title, action: laterAction.action).buttonStyle(DecisionLinkStyle())
    }

}

struct DasksLoginBar: View {
    @Bindable var model: DasksTurnsModel
    @State private var passphrase = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                SecureField("", text: $passphrase)
                    .textFieldStyle(.plain).font(.system(DasksStyle.body))
                    .overlay(alignment: .leading) {
                        if passphrase.isEmpty {
                            Text("Dasks 보드 비밀번호").font(.system(DasksStyle.body)).foregroundStyle(.white.opacity(0.7))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Dasks 보드 비밀번호")
                    .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                    .background(Capsule().fill(.white.opacity(DarvisOpacity.edge.value)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                    .onSubmit(login)
                Button("로그인", action: login)
                    .buttonStyle(DasksPillButton(primary: true))
                    .disabled(passphrase.isEmpty || busy)
            }
            if let notice = model.notice, notice.id.isEmpty, !notice.ok {
                Text(notice.text).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.error)
            } else {
                Text("탭할 때만 기록 · 비밀번호는 키체인에만").font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim)
            }
        }
    }

    private func login() {
        let p = passphrase
        guard !p.isEmpty, !busy else { return }
        busy = true
        Task {
            if await model.login(passphrase: p) { passphrase = "" }
            busy = false
            await model.refresh()
        }
    }
}

struct DasksPillButton: ButtonStyle {
    var primary: Bool
    var small = false
    var selected = false
    var tall = false
    func makeBody(configuration: Configuration) -> some View {
        DasksPill(configuration: configuration, primary: primary, small: small, selected: selected, tall: tall)
    }
}

private struct DasksPill: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    let small: Bool
    let selected: Bool
    let tall: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let ink = scheme == .dark ? Color.white : Color.primary
        configuration.label
            .font(.system(small ? DasksStyle.caption : DasksStyle.body, weight: primary ? .medium : .regular))
            .foregroundStyle(primary ? DarvisTheme.onAccent(for: scheme) : ink)
            .padding(.horizontal, small ? DarvisSpace.regular.value : DarvisSpace.regular.value).padding(.vertical, small ? DarvisSpace.tight.value : DarvisSpace.compact.value)
            .background(Capsule().fill(primary ? DarvisTheme.accent(for: scheme).opacity(configuration.isPressed ? 0.8 : 1)
                                       : ink.opacity(configuration.isPressed ? 0.16 : selected ? 0.2 : 0.08)))
            .overlay(Capsule().strokeBorder(ink.opacity(primary ? 0 : selected ? 0.35 : 0.2), lineWidth: 1))
            .frame(minHeight: tall ? DarvisTarget.minimum : nil)
            .contentShape(tall ? AnyShape(Rectangle()) : AnyShape(Capsule()))
            .opacity(isEnabled ? 1 : DarvisOpacity.disabled.value)
    }
}

public struct DasksTurnsChip: View {
    @Bindable var model: DasksTurnsModel
    let action: () -> Void
    public init(model: DasksTurnsModel, action: @escaping () -> Void) { self.model = model; self.action = action }
    public var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Text("Dasks에서 정할 것 \(model.turns.count)").lineLimit(1).fixedSize()
                Text("정할 것 \(model.turns.count)").lineLimit(1).fixedSize()
            }
                .font(.system(DasksStyle.caption, weight: .medium))
                .foregroundStyle(DasksStyle.corona)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                .background(Capsule().fill(.black.opacity(0.88)))
                .overlay(Capsule().strokeBorder(DasksStyle.corona.opacity(DarvisOpacity.half.value), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dasks에서 정할 것 \(model.turns.count)")
        .dasksPolling(model)
    }
}
