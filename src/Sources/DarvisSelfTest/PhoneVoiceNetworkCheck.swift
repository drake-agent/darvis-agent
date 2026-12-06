import Foundation
import DarvisCore
import DarvisUI

@MainActor func phoneVoiceNetworkCheck() async throws {
    func expect(_ ok: Bool, _ note: String) throws {
        guard ok else { throw DarvisError.transport("phone voice network: " + note) }
        print("PASS: \(note)")
    }
    let endpoint = try PairingEndpoint(host: "127.0.0.1", port: 8080, name: "Mac", identity: UUID(), secret: Data(repeating: 0x11, count: 32))

    do {
        let mac = FakeMacVoice(chunks: 5)
        mac.failReads = [2]
        let generator = RemoteQwenGenerator()
        generator.client = { RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await mac.answer(bytes) }) }
        var pcm = Data()
        var outcome: Result<Void, Error>?
        generator.generate("오늘은 맑아요.", onChunk: { pcm += $0 }, completion: { outcome = $0 })
        for _ in 0..<400 where outcome == nil { try await Task.sleep(for: .milliseconds(10)) }
        let succeeded: Bool = { if case .success = outcome { return true }; return false }()
        try expect(succeeded && pcm == mac.all && mac.readOffsets.filter { $0 == 4096 }.count == 2,
                   "one failed read is tried again at the same offset and all PCM arrives (\(pcm.count)/\(mac.all.count) bytes, reads \(mac.readOffsets))")
    }

    do {
        let mac = FakeMacVoice(chunks: 20, chunkBytes: 48_000)
        mac.failFrom = 15
        let generator = RemoteQwenGenerator()
        generator.client = { RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await mac.answer(bytes) }) }
        let native = NativeProbe(), player = PlayerProbe()
        let output = QwenSpeechOutput(native: native, generator: generator, player: player, joinsQueued: true) { _ in true }
        let sentences = ["첫 번째 문장은 날씨 이야기예요.", "두 번째 문장은 일정 이야기예요.", "세 번째 문장은 할 일 이야기예요."]
        _ = output.enqueue(line: SpokenLine(sentences.joined(separator: " ")))
        for _ in 0..<500 where player.finishes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        player.finishes.forEach { $0() }
        for _ in 0..<100 where native.texts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let said = native.texts.joined(separator: " ")
        try expect(player.bytes == 14 * 48_000 && said.hasSuffix(sentences[2]) && !said.contains(sentences[0]),
                   "a stream that breaks after audio ends with the unsaid sentences in the built-in voice (\(player.bytes) bytes played, native \(native.texts))")
        output.stop()
    }

    do {
        let mac = FakeMacVoice(chunks: 3)
        mac.firstChunkDelay = .seconds(5)
        let generator = RemoteQwenGenerator()
        generator.client = { RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await mac.answer(bytes) }) }
        let native = NativeProbe(), player = PlayerProbe()
        let output = QwenSpeechOutput(native: native, generator: generator, player: player, joinsQueued: true) { _ in true }
        let started = ContinuousClock.now
        let answer = UUID()
        _ = output.enqueue(line: SpokenLine("지금 바로 알려 드릴게요.", answer: answer))
        _ = output.enqueue(line: SpokenLine("내일은 비가 와요.", answer: answer))
        for _ in 0..<300 where native.firstAt == nil { try await Task.sleep(for: .milliseconds(10)) }
        let waited = native.firstAt.map { started.duration(to: $0) } ?? .seconds(99)
        try expect(waited < .milliseconds(1500) && native.texts.first?.contains("지금 바로 알려 드릴게요.") == true,
                   "a cold Mac voice: the built-in voice starts the answer within 1.5 s (\(waited))")
        try await Task.sleep(for: .milliseconds(300))
        try expect(mac.cancels == 0 && mac.starts == 1 && player.bytes == 0,
                   "the Mac job is left warming (no cancel) and none of its late audio plays over the built-in voice")
        output.stop()
    }
}

private final class FakeMacVoice: @unchecked Sendable {
    let lock = NSLock()
    let chunkBytes: Int
    let all: Data
    var failReads: Set<Int> = []
    var failFrom: Int?
    var firstChunkDelay: Duration = .zero
    private var reads = 0
    private var offsets: [Int] = []
    private var started = 0
    private var cancelled = 0
    init(chunks: Int, chunkBytes: Int = 4096) {
        self.chunkBytes = chunkBytes
        var data = Data()
        for index in 0..<chunks { data += Data(repeating: UInt8(index + 1), count: chunkBytes) }
        all = data
    }
    var readOffsets: [Int] { lock.withLock { offsets } }
    var starts: Int { lock.withLock { started } }
    var cancels: Int { lock.withLock { cancelled } }

    func answer(_ bytes: Data) async throws -> Data {
        let call = try JSONDecoder().decode(HostCall.self, from: bytes)
        let reply: HostReply
        switch call {
        case .speechStart:
            lock.withLock { started += 1 }
            reply = .acknowledged
        case .speechCancel:
            lock.withLock { cancelled += 1 }
            reply = .acknowledged
        case .speechRead(_, let offset):
            let number: Int = lock.withLock { reads += 1; offsets.append(offset); return reads }
            if failReads.contains(number) || failFrom.map({ number >= $0 }) == true {
                throw DarvisError.transport("Mac과의 연결을 확인하지 못했어요.") // copy:fixture
            }
            if offset == 0, firstChunkDelay > .zero { try await Task.sleep(for: firstChunkDelay) }
            let end = min(offset + chunkBytes, all.count)
            reply = .speech(pcm: all.subdata(in: offset..<end), done: end == all.count)
        default:
            reply = .failure("unexpected")
        }
        return try JSONEncoder().encode(reply)
    }
}

@MainActor private final class NativeProbe: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var texts: [String] = []
    var firstAt: ContinuousClock.Instant?
    func speak(_ text: String) -> Bool { enqueue(text) }
    func enqueue(_ text: String) -> Bool {
        if firstAt == nil { firstAt = .now }
        texts.append(text); onSpeakingChange?(true); return true
    }
    func stop() { onSpeakingChange?(false) }
}

@MainActor private final class PlayerProbe: VoiceAudioPlaying {
    var bytes = 0
    var finishes: [() -> Void] = []
    func enqueue(_ pcm: Data) throws { bytes += pcm.count }
    func finish(completion: @escaping () -> Void) { finishes.append(completion) }
    func stop() {}
}
