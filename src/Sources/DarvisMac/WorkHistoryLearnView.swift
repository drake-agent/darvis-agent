import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor @Observable final class GuestProfileDraft {
    var name: String
    var taste = GuestTaste()
    var workingStyle: String?
    var learned: [String] = []

    init(name: String = GuestProfileDraft.suggestedName) { self.name = name }

    nonisolated static var suggestedName: String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }

    var document: String {
        GuestProfileDocument.compose(name: name, taste: taste, workingStyle: workingStyle, learned: learned)
    }

    func addLearned(_ text: String) -> Bool {
        guard !learned.contains(text), !SecretLabelRule.refuses(text) else { return false }
        learned.append(text)
        return true
    }
}

@MainActor final class WorkHistoryLearnCenter {
    static let shared = WorkHistoryLearnCenter()

    typealias MakeWriters = (_ codex: URL?, _ claude: URL?) -> (codex: WorkHistorySummarizer.Writer?, claude: WorkHistorySummarizer.Writer?)

    private var codex: WorkHistorySummarizer.Writer?
    private var claude: WorkHistorySummarizer.Writer?
    private var make: MakeWriters?
    private(set) var store: GuestProfileStore?

    func configure(store: GuestProfileStore, codex: URL?, claude: URL?, make: @escaping MakeWriters) {
        guard WorkHistoryLearnSession.isAvailable else { return }
        self.store = store; self.make = make
        (self.codex, self.claude) = make(codex, claude)
    }

    func relocate(codex: URL? = ConnectionChecks.executable("codex"), claude: URL? = ConnectionChecks.executable("claude")) {
        guard let make, self.codex == nil || self.claude == nil else { return }
        let found = make(self.codex == nil ? codex : nil, self.claude == nil ? claude : nil)
        if self.codex == nil { self.codex = found.codex }
        if self.claude == nil { self.claude = found.claude }
    }

    private var engine: (name: String, writer: WorkHistorySummarizer.Writer)? {
        let availability = AgentAvailability.current
        let claudeEngine = claude.flatMap { availability.claudeLoggedIn == false ? nil : ("Anthropic Claude", $0) }
        let codexEngine = codex.flatMap { availability.codexLoggedIn == false ? nil : ("OpenAI Codex", $0) }
        return ModelPreferences.current.conversation == .claude ? claudeEngine ?? codexEngine : codexEngine ?? claudeEngine
    }

    func makeSession(into draft: GuestProfileDraft) -> WorkHistoryLearnSession {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let engine = self.engine
        let collect: WorkHistoryLearnSession.Collect = { progress in
            let cancelled = CancelFlag()
            return try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) {
                    try WorkHistoryCollector.collect(home: home, progress: progress, isCancelled: { cancelled.isSet })
                }.value
            } onCancel: { cancelled.set() }
        }
        let session = WorkHistoryLearnSession(engineName: engine?.name, collect: collect, writer: engine?.writer, remember: { text in
            let added = await MainActor.run { draft.addLearned(text) }
            let fact = ConversationMemory.Fact(id: UUID(), text: text, createdAt: Date())
            return added ? .stored(fact) : .existing(fact)
        })
        session.ownName = draft.name
        return session
    }

    func makeInstructionsSession(ownName: String?) -> GuestInstructionsSession {
        let engine = self.engine
        let session = GuestInstructionsSession(found: GuestInstructions.find(home: FileManager.default.homeDirectoryForCurrentUser),
                                               engineName: engine?.name, writer: engine?.writer)
        session.ownName = ownName
        return session
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

struct WorkHistoryLearnView: View {
    @State private var session: WorkHistoryLearnSession
    @Environment(\.colorScheme) private var colorScheme
    var onDone: () -> Void
    private let makeSession: () -> WorkHistoryLearnSession

    init(draft: GuestProfileDraft, session: WorkHistoryLearnSession? = nil, onDone: @escaping () -> Void) {
        let make = { WorkHistoryLearnCenter.shared.makeSession(into: draft) }
        _session = State(initialValue: session ?? make())
        makeSession = make
        self.onDone = onDone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            switch session.phase {
            case .consent, .skipped, .cancelled: consent
            case .collecting(let count): working(title: "작업 기록을 읽는 중…", detail: count > 0 ? "메시지 \(count)개 읽음" : "폴더 찾는 중", progress: nil)
            case .summarizing(let done, let total):
                working(title: "\(session.engineName ?? "모델")로 요약하는 중…",
                        detail: total > 0 ? "메시지 \(session.messageCount)개 · \(total)부분 중 \(done)부분 끝" : "메시지 \(session.messageCount)개 준비하는 중",
                        progress: total > 0 ? Double(done) / Double(total) : nil)
            case .review, .saving: review
            case .saved(let report): saved(report)
            case .failed(let message): failed(message)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { session.cancel() }
    }

    @ViewBuilder private var consent: some View {
        Text("Claude Code·Codex 작업 기록으로 나를 알아갈까요?").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            point("folder", "읽는 곳", "~/.claude/projects와 ~/.codex/sessions의 최근 90일 기록")
            point("text.cursor", "쓰는 것", "직접 입력한 메시지만 · 코드·도구 결과·붙여 넣은 긴 글·비밀번호·이메일·전화번호 든 메시지 제외")
            if let engine = session.engineName {
                point("paperplane", "보내는 곳", "\(engine)에 한 번만 · 다른 곳엔 안 보냄")
            }
            point("checkmark.square", "저장", "고른 항목만 · 마지막 확인 화면에서 저장")
        }
        Text("Claude·Codex 자체 기록 설정은 그대로 적용")
            .font(.caption).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
        if session.engineName == nil {
            Label("요약할 모델 없음 · ChatGPT·Claude 로그인 필요",
                  systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("건너뛰기") { session.skip(); onDone() }
            Button("시작") { session.start() }
                .buttonStyle(.borderedProminent)
                .disabled(!session.canStart)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.darvisSecondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func working(title: String, detail: String, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            if let progress { ProgressView(value: progress) } else { ProgressView().controlSize(.small) }
            Text(detail).font(.callout).foregroundStyle(.darvisSecondary)
            HStack {
                Spacer()
                Button("취소") { session.cancel(); session = makeSession() }
            }
        }
    }

    @ViewBuilder private var review: some View {
        Text("정리 결과").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            ForEach(LearnedCategory.allCases, id: \.self) { category in
                let facts = session.facts.filter { $0.category == category }
                if !facts.isEmpty {
                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                        Text(category.title).font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
                        ForEach(facts) { fact in
                            Toggle(isOn: Binding(get: { session.selected.contains(fact.id) }, set: { _ in session.toggle(fact.id) })) {
                                Text(fact.text).fixedSize(horizontal: false, vertical: true)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
            if let style = session.style {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text("나와 일하는 법").font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
                    Toggle(isOn: $session.styleSelected) {
                        Text(style).fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        HStack {
            Button("모두 선택") { session.selectAll() }.disabled(session.allSelected || session.phase == .saving)
            Spacer()
            Button("취소") { session.cancel(); onDone() }
            Button("넣기 (\(session.chosenTexts.count))") { Task { await session.save() } }
                .buttonStyle(.borderedProminent)
                .disabled(session.chosenTexts.isEmpty || session.phase == .saving)
        }
    }

    @ViewBuilder private func saved(_ report: WorkHistorySaver.Report) -> some View {
        Text(report.stored > 0 ? "\(report.stored)개 추가됨 · 아직 저장 안 됨" : "새로 넣은 것 없음").font(.title3.weight(.medium))
            .accessibilityAddTraits(.isHeader)
        if report.existing > 0 { Text("기존 \(report.existing)개 유지").foregroundStyle(.darvisSecondary) }
        if report.skipped > 0 { Text("\(report.skipped)개 넣기 실패 · 마지막 화면에서 직접 추가").foregroundStyle(DarvisTheme.attention(for: colorScheme)) }
        HStack { Spacer(); Button("다음") { onDone() }.buttonStyle(.borderedProminent) }
    }

    @ViewBuilder private func failed(_ message: String) -> some View {
        Text("정리 실패").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
        Text(message).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("건너뛰기") { onDone() }
            Button("다시 하기") { session = makeSession() }.buttonStyle(.borderedProminent)
        }
    }
}
