import Foundation
import DarvisCore

@MainActor
public protocol HostVoiceGenerating: AnyObject {
    func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                  completion: @escaping (Result<Void, Error>) -> Void)
    func cancel()
}

@MainActor
public final class HostSpeech {
    public static let shared = HostSpeech()
    public var currentGenerator: () -> (any HostVoiceGenerating)? = { nil }

    private struct Job {
        let id: UUID
        var pcm = Data()
        var done = false
        var failed = false
        var touched = ContinuousClock.now
    }

    private var generator: (any HostVoiceGenerating)?
    private var job: Job?
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var watchdog: Task<Void, Never>?
    private static let maxBytes = 5_760_000
    private static let maxPart = 1_000_000

    init() {}

    public func start(_ text: String, requestID: UUID) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 2000 else { throw DarvisError.invalidRequest }
        if job?.id == requestID { return }
        stopJob()
        guard let generator = currentGenerator() else { throw DarvisError.unsupported("이 Mac 목소리 공유 꺼짐") }
        self.generator = generator
        job = Job(id: requestID)
        generator.generate(text, onChunk: { [weak self] pcm in
            guard let self, self.job?.id == requestID else { return }
            guard self.job!.pcm.count + pcm.count <= Self.maxBytes else { self.finish(requestID, failed: true); return }
            self.job!.pcm.append(pcm)
            self.wake()
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .failure = result { self.finish(requestID, failed: true) } else { self.finish(requestID, failed: false) }
        })
        watch()
    }

    public func read(_ requestID: UUID, offset: Int) async throws -> (pcm: Data, done: Bool) {
        let deadline = Deadline(seconds: 2)
        while true {
            guard var current = job, current.id == requestID, offset >= 0, offset <= current.pcm.count, offset % 2 == 0
            else { throw DarvisError.invalidRequest }
            current.touched = ContinuousClock.now; job = current
            if current.failed && offset == current.pcm.count { throw DarvisError.unsupported("목소리 만들기 실패") }
            let available = current.pcm.count - offset
            if available > 0 || current.done {
                let size = min(available, Self.maxPart)
                let part = current.pcm.subdata(in: offset..<(offset + size))
                let done = (current.done || current.failed) && offset + size == current.pcm.count
                if done && !current.failed { job = nil }
                return (part, done)
            }
            let remaining = deadline.remainingSeconds
            if remaining <= 0 { return (Data(), false) }
            let token = UUID()
            await withCheckedContinuation { continuation in
                waiters[token] = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(remaining))
                    self?.waiters.removeValue(forKey: token)?.resume()
                }
            }
        }
    }

    public func cancel(_ requestID: UUID) {
        guard job?.id == requestID else { return }
        stopJob()
    }

    private func finish(_ requestID: UUID, failed: Bool) {
        guard job?.id == requestID else { return }
        if failed { job!.failed = true } else { job!.done = true }
        wake()
    }

    private func stopJob() {
        if let current = job, !current.done && !current.failed { generator?.cancel() }
        job = nil
        wake()
    }

    private func wake() {
        let pending = waiters
        waiters.removeAll()
        pending.values.forEach { $0.resume() }
    }

    private func watch() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, let current = self.job else { return }
                if ContinuousClock.now - current.touched > .seconds(20) { self.stopJob(); return }
            }
        }
    }
}
