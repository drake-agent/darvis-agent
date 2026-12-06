import Foundation
import DarvisCore
import DarvisHost

@MainActor
private final class ChunkVoice: HostVoiceGenerating {
    var chunks = 5
    var fails = false
    var cancelled = 0
    var started: [String] = []
    private var task: Task<Void, Never>?
    func generate(_ text: String, onChunk: @escaping (Data) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        started.append(text)
        let count = chunks, fails = fails
        task = Task { @MainActor in
            for index in 0..<count {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
                onChunk(Data(repeating: UInt8(index), count: 4096))
            }
            completion(fails ? .failure(CheckError.failed("voice")) : .success(()))
        }
    }
    func cancel() { cancelled += 1; task?.cancel() }
}

extension SelfTest {
    static func phoneVoiceCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-voice-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/false"), allowedProjects: [], approvalDirectory: root)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Darvis voice check") { try await HostRPC.handle($0, client: host) }
        defer { Task { await listener.stop() } }
        let remote = RemoteClient(endpoint: endpoint)
        let voice = await ChunkVoice()
        await MainActor.run {
            HostSpeech.shared.currentGenerator = { nil }
        }

        let off = UUID()
        do { try await remote.speechStart("안녕하세요.", requestID: off); throw CheckError.failed("disabled voice accepted") }
        catch DarvisError.transport { print("PASS: a Mac whose Korean voice is not the generated voice refuses the phone") }

        await MainActor.run { HostSpeech.shared.currentGenerator = { voice } }
        let id = UUID()
        try await remote.speechStart("오늘은 맑아요.", requestID: id)
        var pcm = Data(); var reads = 0; var done = false
        while !done {
            let part = try await remote.speechRead(id, offset: pcm.count)
            pcm += part.pcm; done = part.done; reads += 1
            guard reads < 40 else { throw CheckError.failed("reading never finished") }
        }
        var expected = Data()
        for index in 0..<5 { expected += Data(repeating: UInt8(index), count: 4096) }
        try require(pcm == expected, "the phone receives every PCM byte in order over real TLS")
        try require(await MainActor.run { voice.started } == ["오늘은 맑아요."], "the Mac voice got exactly the sentence")
        let again = try await remote.speechRead(id, offset: 0)
        try require(again.pcm == expected && again.done, "a finished sentence can be read again until the next one starts")

        let cancelled = UUID()
        await MainActor.run { voice.chunks = 50 }
        try await remote.speechStart("길게 말하는 문장이에요.", requestID: cancelled)
        do { _ = try await remote.speechRead(id, offset: 0); throw CheckError.failed("finished sentence still readable") }
        catch DarvisError.transport { print("PASS: a finished sentence is released when the next one starts") }
        _ = try await remote.speechRead(cancelled, offset: 0)
        try await remote.speechCancel(cancelled)
        try require(await MainActor.run { voice.cancelled } >= 1, "cancel from the phone stops the Mac voice")

        let broken = UUID()
        await MainActor.run { voice.chunks = 0; voice.fails = true }
        try await remote.speechStart("실패하는 문장.", requestID: broken)
        do { _ = try await remote.speechRead(broken, offset: 0); throw CheckError.failed("failed voice reported success") }
        catch DarvisError.transport { print("PASS: a voice failure before audio reaches the phone as an error") }

        let partial = UUID()
        await MainActor.run { voice.chunks = 2; voice.fails = true }
        try await remote.speechStart("반쯤 실패하는 문장.", requestID: partial)
        var partialPCM = Data(); var partialDone = false; var partialFailed = false
        for _ in 0..<40 where !partialDone && !partialFailed {
            do {
                let part = try await remote.speechRead(partial, offset: partialPCM.count)
                partialPCM += part.pcm; partialDone = part.done
            } catch DarvisError.transport { partialFailed = true }
        }
        try require(partialPCM.count == 2 * 4096 && partialFailed && !partialDone,
                    "a voice that fails part way hands over its audio and then the failure (not done)")

        let tooLong = String(repeating: "가", count: 2001)
        do { try await remote.speechStart(tooLong, requestID: UUID()); throw CheckError.failed("oversize text accepted") }
        catch DarvisError.transport { print("PASS: oversize sentences are refused") }
        var header = Data("RIFF".utf8) + Data(count: 4) + Data("WAVE".utf8)
        header += Data("FLLR".utf8) + Data([3, 0, 0, 0]) + Data(count: 4)
        header += Data("data".utf8) + Data(count: 4) + Data([1, 2])
        try require(SystemVoiceGenerator.dataStart(header) == 32, "the system voice reader skips padding chunks to the PCM")
        try await deadReaderCheck()
        print("PHONE VOICE CHECK PASS")
    }

    static func deadReaderCheck() async throws {
        let record = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-dead-reader-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: record) }
        let result: Result<Void, Error> = await MainActor.run {
            var results: [Result<Void, Error>] = []
            let generator = SystemVoiceGenerator(executable: URL(fileURLWithPath: "/bin/sh"),
                                                 leadingArguments: ["-c", "touch \"$2\" && printf '%s' \"$2\" > \"$0\"", record.path])
            generator.generate(String(repeating: "가", count: 200_000), onChunk: { _ in }) { results.append($0) }
            guard results.count == 1 else { return .success(()) }
            return results[0]
        }
        guard case .failure = result else { throw CheckError.failed("a dead system voice reader did not fail the sentence once") }
        guard let wave = try? String(contentsOf: record, encoding: .utf8), !wave.isEmpty else {
            throw CheckError.failed("the dead system voice reader never made its temp WAVE file")
        }
        try require(!FileManager.default.fileExists(atPath: wave), "a failed system voice sentence leaves no temp WAVE file")
        print("PASS: a system voice that dies before reading the text fails that sentence; the app keeps running")
    }
}
