import Foundation
import Observation
import DarvisCore

public enum WorkHistorySaver {
    public static let stylePrefix = "나와 일하는 법: "

    public struct Report: Sendable, Equatable {
        public var stored = 0
        public var existing = 0
        public var skipped = 0
        public init() {}
    }
}

@MainActor @Observable public final class WorkHistoryLearnSession {
    public enum Phase: Equatable, Sendable {
        case consent, collecting(Int), summarizing(Int, Int), review, saving, saved(WorkHistorySaver.Report), failed(String), skipped, cancelled
    }

    public typealias Collect = @Sendable (_ progress: @escaping @Sendable (Int) -> Void) async throws -> WorkHistorySample
    public typealias Remember = @Sendable (String) async throws -> ConversationMemory.RememberResult

    public private(set) var phase: Phase
    public let engineName: String?
    public private(set) var facts: [LearnedFact] = []
    public private(set) var style: String?
    public var selected: Set<UUID> = []
    public var styleSelected = false
    public var ownName: String?
    public private(set) var messageCount = 0
    public private(set) var partialReport: WorkHistorySaver.Report?
    private var saveCancelled = false

    private let collect: Collect
    private let writer: WorkHistorySummarizer.Writer?
    private let remember: Remember
    private var task: Task<Void, Never>?

    public init(engineName: String?, collect: @escaping Collect, writer: WorkHistorySummarizer.Writer?, remember: @escaping Remember) {
        self.engineName = engineName; self.collect = collect; self.writer = writer; self.remember = remember
        phase = .consent
    }

    public static func preview(phase: Phase, engineName: String? = "Anthropic Claude", facts: [LearnedFact] = [], style: String? = nil,
                               messages: Int = 0) -> WorkHistoryLearnSession {
        let session = WorkHistoryLearnSession(engineName: engineName, collect: { _ in throw WorkHistoryCollector.Cancelled() },
                                              writer: engineName == nil ? nil : { _, _ in throw DarvisError.invalidRequest },
                                              remember: { _ in throw DarvisError.invalidRequest })
        session.phase = phase
        session.facts = facts
        session.style = style
        session.messageCount = messages
        return session
    }

    public nonisolated static var isAvailable: Bool { DarvisProfile.newUser }

    public var canStart: Bool { WorkHistoryLearnSession.isAvailable && phase == .consent && writer != nil && engineName != nil }

    public func start() {
        guard canStart, let writer else { return }
        phase = .collecting(0)
        task = Task { [weak self] in
            guard let self else { return }
            let collect = self.collect
            let sample: WorkHistorySample
            do {
                sample = try await collect { count in Task { @MainActor [weak self] in self?.updateCollecting(count) } }
            } catch {
                if !Task.isCancelled { self.fail("작업 기록 읽기 실패") }
                return
            }
            guard !Task.isCancelled, case .collecting = self.phase else { return }
            self.messageCount = sample.messages.count
            guard !sample.messages.isEmpty else { self.fail("최근 90일 직접 입력한 메시지 없음"); return }
            self.phase = .summarizing(0, 0)
            let result = await LearnedFactGuard.$ownName.withValue(self.ownName) {
                await WorkHistorySummarizer.summarize(sample, writer: writer) { done, total in
                    Task { @MainActor [weak self] in self?.updateSummarizing(done, total) }
                }
            }
            guard !Task.isCancelled, case .summarizing = self.phase else { return }
            switch result {
            case .success(let profile):
                self.facts = profile.facts
                self.style = profile.style
                self.selected = []
                self.styleSelected = false
                self.phase = .review
            case .failure(let failure):
                self.fail(failure.message)
            }
        }
    }

    private func updateCollecting(_ count: Int) {
        if case .collecting = phase { phase = .collecting(count) }
    }

    private func updateSummarizing(_ done: Int, _ total: Int) {
        if case .summarizing = phase { phase = .summarizing(done, total) }
    }

    private func fail(_ message: String) {
        clear()
        phase = .failed(message)
    }

    private func clear() {
        facts = []
        style = nil
        selected = []
        styleSelected = false
    }

    public func skip() {
        guard phase == .consent else { return }
        phase = .skipped
    }

    public func cancel() {
        task?.cancel()
        task = nil
        if phase == .saving { saveCancelled = true }
        clear()
        if phase != .skipped, !isSaved { phase = .cancelled }
    }

    private var isSaved: Bool { if case .saved = phase { return true } else { return false } }

    public func toggle(_ id: UUID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    public var allSelected: Bool { selected.count == facts.count && (style == nil || styleSelected) }

    public func selectAll() {
        selected = Set(facts.map(\.id))
        if style != nil { styleSelected = true }
    }

    public var chosenTexts: [String] {
        var texts = facts.filter { selected.contains($0.id) }.map(\.text)
        if styleSelected, let style { texts.append(WorkHistorySaver.stylePrefix + style) }
        return texts
    }

    public func save() async {
        guard phase == .review else { return }
        let texts = chosenTexts
        phase = .saving
        saveCancelled = false
        var report = WorkHistorySaver.Report()
        for text in texts {
            if saveCancelled { break }
            do {
                switch try await remember(text) {
                case .stored: report.stored += 1
                case .existing: report.existing += 1
                }
            } catch {
                report.skipped += 1
            }
        }
        if saveCancelled {
            partialReport = report
            return
        }
        guard phase == .saving else { return }
        clear()
        phase = .saved(report)
    }
}
