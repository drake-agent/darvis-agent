import Foundation
import FoundationModels
import DarvisCore

public final class ConversationAnswer: @unchecked Sendable {
    @TaskLocal public static var current: ConversationAnswer?
    private let lock = NSLock()
    private var model: String?
    private var requested: String?
    public init() {}

    public static func requested(_ model: String) {
        guard let box = current else { return }
        box.lock.withLock { box.requested = model }
    }
    public static func answered(_ model: String) {
        guard let box = current else { return }
        box.lock.withLock { box.model = model; box.handled = false }
    }
    public static func handled() {
        guard let box = current else { return }
        box.lock.withLock { box.model = "darvis"; box.requested = nil; box.handled = true }
    }
    private var handled = false
    public var source: AnswerSource? {
        lock.withLock { model.map { AnswerSource(model: $0, requested: requested, handled: handled ? true : nil) } }
    }
}

public enum ConversationTurn {
    @TaskLocal public static var spoken = false
    @TaskLocal public static var attachments: [PointingAttachment] = []
    @TaskLocal public static var decisionPending = false
    @TaskLocal public static var id: UUID?
    @TaskLocal public static var chain: UUID?
    @TaskLocal public static var interactive = false
    @TaskLocal public static var submittedAt: ContinuousClock.Instant?
    @TaskLocal public static var moment: MomentSnapshot?
    @TaskLocal public static var momentAllowed: @Sendable () -> Bool = { MomentContext.isEnabled() }
    @TaskLocal public static var startEngine: ConversationEngine?
    @TaskLocal public static var turnEngine: ConversationEngine?
    @TaskLocal public static var pick: ConversationTurnPick?
    @TaskLocal public static var botContext: String?
}

public struct FastIntentRunner: Sendable {
    public typealias Execute = @Sendable (FastIntent, Bool) async -> FastIntentOutcome
    let execute: Execute
    let log: (@Sendable (String) -> Void)?
    public init(execute: @escaping Execute, log: (@Sendable (String) -> Void)? = nil) { self.execute = execute; self.log = log }

    public static func system(log: ProcessLog?, stopWatch: @escaping @Sendable () -> (@Sendable () -> Bool),
                              lease: ScreenInputLease? = nil) -> FastIntentRunner {
        #if os(macOS)
        let executor = FastIntentExecutor(driver: SystemFastIntentDriver(), stopWatch: stopWatch, lease: lease)
        return .init(execute: { intent, english in await executor.run(intent, english: english) },
                     log: log.map { log in { line in log.append(line) } })
        #else
        return .init(execute: { intent, _ in
            if case .ideaCapture(let text) = intent { return .done(await IdeaCapture.reply(text)) }
            return .failed("이 기기에서는 앱을 조작할 수 없어요.")
        }, log: nil)
        #endif
    }

    public static func handOff(_ prompt: String, note: String, english: Bool) -> String {
        english ? "\(prompt)\n\n[Darvis already tried this quickly without a model: \(note) Continue from here; do not redo what already worked.]"
                : "\(prompt)\n\n[Darvis가 모델 없이 먼저 해 본 것: \(note) 이미 된 부분은 다시 하지 말고 여기서 이어서 처리해 주세요.]"
    }
}

public struct LocalConversation: Sendable {
    public typealias Responder = @Sendable (String, [ConversationMessage], UUID, @escaping @Sendable (String) async -> Void) async throws -> String
    private let responder: Responder
    private let weather: Weather.Lookup?
    private let fastIntents: FastIntentRunner?
    private let begin: (@Sendable (UUID) -> Void)?
    public static let maximumPromptBytes = 3_000
    public static let maximumResultBytes = 12_000
    public static let maximumContextBytes = 96_000
    public static let maximumContextTurns = 64
    private static let maximumResponseTokens = 512
    private static let instructions = "당신은 Darvis 대화 도우미입니다. 사용자가 지정한 언어와 출력 형식을 우선하세요. 이전 대화의 사용자 원문과 번역된 답변을 구별하세요. 원문의 단어를 묻거나 인용을 요청하면 해당 원문에서 정확히 골라 원문 언어와 철자 그대로 답하고 번역하지 마세요. 별도 언어 지정이 없으면 한국어로 간결하게 답하세요. 앱, 파일, 명령, 인터넷에 접근할 수 없으며 실행하거나 확인했다고 주장하지 마세요. 제공된 대화에 없는 내용을 기억한다고 주장하지 마세요. 모르는 사실은 모른다고 말하세요."

    public init(responder: @escaping Responder = { prompt, context, _, _ in try await LocalConversation.respondLocally(prompt, context: context) },
                weather: Weather.Lookup? = nil, fastIntents: FastIntentRunner? = nil, begin: (@Sendable (UUID) -> Void)? = nil) {
        self.responder = responder
        self.weather = weather
        self.fastIntents = fastIntents
        self.begin = begin
    }

    public static func validate(_ prompt: String) throws { try validate(prompt, limit: maximumPromptBytes) }

    public static func validateTurn(_ prompt: String) throws {
        let room = ConversationTurn.botContext.map { $0.utf8.count + botContextSeparator.utf8.count } ?? 0
        try validate(prompt, limit: maximumPromptBytes + room)
    }

    private static func validate(_ prompt: String, limit: Int) throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= limit else {
            throw DarvisError.unsupported("말은 1–1,000자 · 나누어 보내기")
        }
    }

    public func reply(to prompt: String, context: [ConversationMessage], chain: UUID = UUID(),
                      progress: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> String {
        try Self.validate(prompt)
        let botContext = ConversationTurn.botContext
        guard botContext.map(BotAssignment.acceptsContext) ?? true else { throw DarvisError.invalidRequest }
        guard context.count <= Self.maximumContextTurns * 2, context.count.isMultiple(of: 2),
              context.enumerated().allSatisfy({ $0.element.role == ($0.offset.isMultiple(of: 2) ? .user : .assistant) }),
              context.reduce(0, { $0 + $1.text.utf8.count }) <= Self.maximumContextBytes else {
            throw DarvisError.invalidRequest
        }
        try Task.checkCancellation()
        begin?(chain)
        let response: String
        let pointed = !ConversationTurn.attachments.isEmpty
        let idea = fastIntents != nil && IdeaCapture.parse(prompt) != nil
        if ConversationTurn.turnEngine != nil {
            try Task.checkCancellation()
            response = try await responder(Self.withBotContext(prompt), context, chain, progress)
        } else if !pointed, !idea, let reference = ConversationTextReference.reply(to: prompt, context: context) {
            response = reference
            ConversationAnswer.answered("darvis")
        } else if !pointed, !idea, let answer = await weatherAnswer(prompt) {
            response = answer
            ConversationAnswer.answered("darvis")
        } else if let fastIntents {
            response = try await fastIntent(prompt, runner: fastIntents, pointed: pointed, context: context, chain: chain, progress: progress)
        } else {
            try Task.checkCancellation()
            response = try await responder(Self.withBotContext(prompt), context, chain, progress)
        }
        let result = response.trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !result.isEmpty, result.utf8.count <= Self.maximumResultBytes else {
            throw DarvisError.unsupported("대화 답 만들기 실패 · 짧게 나누어 다시 보내기")
        }
        return result
    }

    private func fastIntent(_ prompt: String, runner: FastIntentRunner, pointed: Bool, context: [ConversationMessage], chain: UUID,
                            progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        let started = Date()
        func elapsed() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        let decision = FastIntent.decide(prompt, context: .init(pointed: pointed, decisionPending: ConversationTurn.decisionPending))
        guard case .match(let intent) = decision else {
            if case .abstain(let reason) = decision { runner.log?("abstain \(reason) \(elapsed())ms") }
            try Task.checkCancellation()
            return try await responder(Self.withBotContext(prompt), context, chain, progress)
        }
        let english = ReplyLanguage.isEnglish(prompt)
        let outcome = await runner.execute(intent, english)
        switch outcome {
        case .done(let line):
            runner.log?("done \(intent.logName) \(elapsed())ms")
            ConversationAnswer.handled()
            return line
        case .stopped:
            runner.log?("stopped \(intent.logName) \(elapsed())ms")
            throw DarvisError.unsupported(ComputerControl.stopped)
        case .failed(let note):
            runner.log?("hand-off \(intent.logName) \(elapsed())ms: \(note)")
            try Task.checkCancellation()
            return try await responder(FastIntentRunner.handOff(Self.withBotContext(prompt), note: note, english: english), context, chain, progress)
        }
    }

    private static func withBotContext(_ prompt: String) -> String {
        guard let context = ConversationTurn.botContext else { return prompt }
        return context + botContextSeparator + prompt
    }
    private static let botContextSeparator = "\n\n사용자 요청:\n" // copy:prompt

    public func answersDirectly(_ prompt: String, context: [ConversationMessage], pointed: Bool, decisionPending: Bool) -> Bool {
        Self.answersDirectly(prompt, context: context, pointed: pointed)
            || (fastIntents != nil && FastIntent.match(prompt, context: .init(pointed: pointed, decisionPending: decisionPending)) != nil)
    }

    public static func answersDirectly(_ prompt: String, context: [ConversationMessage], pointed: Bool) -> Bool {
        !pointed && (ConversationTextReference.reply(to: prompt, context: context) != nil || Weather.question(prompt) != nil)
    }

    private func weatherAnswer(_ prompt: String) async -> String? {
        guard let question = Weather.question(prompt) else { return nil }
        do {
            let report: WeatherReport
            if let weather { report = try await weather(question.location) } else { report = try await Weather.report(for: question.location) }
            return Weather.sentence(report, tomorrow: question.tomorrow)
        } catch { return nil }
    }

    public static func respondLocally(_ prompt: String, context: [ConversationMessage]) async throws -> String {
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable(.appleIntelligenceNotEnabled):
            throw DarvisError.unsupported("Apple Intelligence 꺼짐 · 시스템 설정에서 켜기")
        case .unavailable(.deviceNotEligible):
            throw DarvisError.unsupported("이 Mac에 Apple Intelligence 대화 모델 없음")
        case .unavailable(.modelNotReady):
            throw DarvisError.unsupported("Mac 대화 모델 준비 중 · Apple Intelligence 다운로드 뒤 다시")
        case .unavailable:
            throw DarvisError.unsupported("Mac 대화 모델 쓰기 실패 · Apple Intelligence 상태 확인")
        }
        do {
            let context = try await preparedContext(for: prompt, context: context)
            let session = LanguageModelSession(tools: [], transcript: Transcript(entries: try transcriptEntries(context)))
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0, maximumResponseTokens: maximumResponseTokens))
            return response.content
        } catch is CancellationError { throw CancellationError() }
        catch let error as DarvisError { throw error }
        catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize:
                throw DarvisError.unsupported("대화 길이 한도 초과 · 새 대화에서 나누어 보내기")
            case .guardrailViolation, .refusal:
                throw DarvisError.unsupported("Mac 대화 모델 답 실패 · 다른 표현으로 다시 보내기")
            case .unsupportedLanguageOrLocale:
                throw DarvisError.unsupported("Mac 대화 모델 미지원 언어")
            default:
                throw DarvisError.unsupported("Mac 대화 모델 답 실패 · 잠시 뒤 다시 보내기")
            }
        } catch {
            throw DarvisError.unsupported("Mac 대화 모델 답 실패 · Apple Intelligence 상태 확인")
        }
    }

    package static func preparedContext(for prompt: String, context: [ConversationMessage]) async throws -> [ConversationMessage] {
        let model = SystemLanguageModel.default
        let budget = model.contextSize - maximumResponseTokens - 128
        func fits(_ messages: [ConversationMessage]) async throws -> Bool {
            try Task.checkCancellation()
            var entries = try transcriptEntries(messages)
            entries.append(.prompt(.init(segments: [.text(.init(content: prompt))])))
            if #available(macOS 26.4, *) {
                return try await model.tokenCount(for: entries) <= budget
            }
            return instructions.utf8.count + prompt.utf8.count + messages.reduce(0, { $0 + $1.text.utf8.count + 32 }) <= budget
        }
        guard try await fits([]) else { throw DarvisError.unsupported("말 길이 한도 초과 · 나누어 보내기") }
        if try await fits(context) { return context }
        var low = 0, high = context.count / 2
        while low < high {
            let turns = (low + high + 1) / 2
            if try await fits(Array(context.suffix(turns * 2))) { low = turns }
            else { high = turns - 1 }
        }
        guard low > 0 || context.isEmpty else {
            throw DarvisError.unsupported("이전 대화 길이 한도 초과 · 짧게 줄이거나 새 대화")
        }
        return Array(context.suffix(low * 2))
    }

    private static func transcriptEntries(_ context: [ConversationMessage]) throws -> [Transcript.Entry] {
        var entries: [Transcript.Entry] = [.instructions(.init(segments: [.text(.init(content: instructions))], toolDefinitions: []))]
        for message in context {
            let segments: [Transcript.Segment] = [.text(.init(content: message.text))]
            switch message.role {
            case .user: entries.append(.prompt(.init(segments: segments)))
            case .assistant: entries.append(.response(.init(assetIDs: [], segments: segments)))
            case .system: throw DarvisError.invalidRequest
            }
        }
        return entries
    }
}
