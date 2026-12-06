#if os(macOS)
import Foundation

package enum XAIReconnectPolicy {
    package static let baseWaits: [Duration] = [.zero, .milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
    package static let bufferBytes = XAIRealtimeAPI.sampleRate * 2 * 10
    package static let replayTurns = 8
    package static let replayCharacters = 500
    package static let speechPadBytes = XAIRealtimeAPI.sampleRate * 2 * 3 / 10

    package static func jittered(_ waits: [Duration], unit: () -> Double) -> [Duration] {
        waits.map { wait in
            guard wait > .zero else { return wait }
            let factor = 0.8 + 0.4 * min(max(unit(), 0), 1)
            return .milliseconds(Int((wait.inMilliseconds * factor).rounded()))
        }
    }

    package static func replay(_ turns: [XAIRealtimeTurn], resendingAudio: Bool) -> [[String: Any]] {
        var kept = turns
        if resendingAudio { while kept.last?.kind == .heard { kept.removeLast() } }
        return kept.suffix(replayTurns).compactMap { turn in
            let text = XAIRealtimeAPI.bounded(turn.text, limit: replayCharacters)
            guard !text.isEmpty else { return nil }
            let role = turn.kind == .said ? "assistant" : "user"
            let content = turn.kind == .said ? "output_text" : "input_text"
            return ["type": "conversation.item.create",
                    "item": ["type": "message", "role": role, "content": [["type": content, "text": text]]] as [String: Any]]
        }
    }
}

package struct XAIRealtimeTurn: Equatable, Sendable {
    package enum Kind: Equatable, Sendable { case heard, said, note }
    package let kind: Kind
    package let text: String
    package init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text }
}

package struct XAIReconnectBuffer: Equatable, Sendable {
    package struct Chunk: Equatable, Sendable { package let pcm: Data; package let epoch: Int }
    package let capacity: Int
    package private(set) var chunks: [Chunk] = []
    package private(set) var bytes = 0
    package private(set) var dropped = 0

    package init(capacity: Int = XAIReconnectPolicy.bufferBytes) { self.capacity = capacity }

    package var isEmpty: Bool { chunks.isEmpty }

    package mutating func append(_ pcm: Data, epoch: Int) {
        chunks.append(Chunk(pcm: pcm, epoch: epoch))
        bytes += pcm.count
        while bytes > capacity, chunks.count > 1 { bytes -= chunks.removeFirst().pcm.count; dropped += 1 }
    }

    package mutating func next(epoch: Int) -> Data? {
        while !chunks.isEmpty {
            let chunk = chunks.removeFirst()
            bytes -= chunk.pcm.count
            if chunk.epoch == epoch { return chunk.pcm }
        }
        return nil
    }

    package mutating func prepend(_ pcms: [Data], epoch: Int) {
        let waiting = chunks
        removeAll()
        for pcm in pcms { append(pcm, epoch: epoch) }
        for chunk in waiting { append(chunk.pcm, epoch: chunk.epoch) }
    }

    package mutating func putBack(_ pcm: Data, epoch: Int) {
        chunks.insert(Chunk(pcm: pcm, epoch: epoch), at: 0)
        bytes += pcm.count
    }

    package mutating func removeAll() { chunks.removeAll(); bytes = 0 }
}

package struct XAIUtteranceTracker: Equatable, Sendable {
    private struct Sent: Equatable, Sendable { let start: Int; let pcm: Data }
    private var recent: [Sent] = []
    private var recentBytes = 0
    package private(set) var sessionBytes = 0
    private var answeredAt = 0
    private var speechAt: Int?
    private let capacity: Int

    package init(capacity: Int = XAIReconnectPolicy.bufferBytes) { self.capacity = capacity }

    private var openFrom: Int { min(answeredAt, speechAt ?? Int.max) }

    package mutating func uploaded(_ pcm: Data) {
        recent.append(Sent(start: sessionBytes, pcm: pcm))
        sessionBytes += pcm.count
        recentBytes += pcm.count
        while recentBytes > capacity, recent.count > 1 { recentBytes -= recent.removeFirst().pcm.count }
    }

    package mutating func speechStarted(audioStartMs: Int?) {
        guard let audioStartMs else { return }
        let bytesPerMs = XAIRealtimeAPI.sampleRate * 2 / 1000
        let start = max(0, audioStartMs * bytesPerMs - XAIReconnectPolicy.speechPadBytes)
        speechAt = min(speechAt ?? Int.max, start)
    }

    package mutating func answered() { answeredAt = sessionBytes; speechAt = nil }

    package var openUtterance: [Data] {
        let from = openFrom
        return recent.filter { $0.start + $0.pcm.count > from }.map(\.pcm)
    }

    package mutating func newSession() { self = XAIUtteranceTracker(capacity: capacity) }
}

private extension Duration {
    var inMilliseconds: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}
#endif
