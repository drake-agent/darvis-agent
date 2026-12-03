import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func timingCheck() async throws {
        let timingID = UUID()
        let span = CommandTiming.shared.begin(.submission, requestID: timingID)
        try await Task.sleep(for: .milliseconds(20))
        span.finish(.cancelled)
        span.finish(.succeeded)
        let once = CommandTiming.shared.snapshot().filter { $0.requestID == timingID }
        try require(once.count == 1 && once[0].outcome == .cancelled && once[0].milliseconds >= 20,
                    "monotonic timing records cancellation once and ignores a late success")

        try voiceTurnTimingCheck()

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-timing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = HostClient(store: try TaskStore(directory: directory), codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Timing fixture") { try await HostRPC.handle($0, client: host) }
        do {
            let phone = RemoteClient(endpoint: endpoint)
            let request = TaskRequest(kind: .calculate, prompt: "12 + 3", target: "Darvis 계산")
            let roundTrip = CommandTiming.shared.begin(.submission, requestID: request.requestID)
            let task = try await phone.submit(request)
            roundTrip.finish(.succeeded)
            var completed: TaskRecord?
            for _ in 0..<100 {
                completed = try await phone.listTasks().first { $0.id == task.id && $0.status.isTerminal }
                if completed != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try require(completed?.status == .completed && completed?.result?.contains("= 15") == true,
                        "real authenticated local transport returns the calculation")
            _ = try await phone.submit(request)
            let events = CommandTiming.shared.snapshot().filter { $0.requestID == request.requestID }
            try require(events.filter { $0.stage == .hostAcceptance && $0.outcome == .succeeded }.count == 1
                        && events.filter { $0.stage == .hostAcceptance && $0.outcome == .reused }.count == 1
                        && events.filter { $0.stage == .calculation && $0.outcome == .succeeded }.count == 1,
                        "retry is marked reused without measuring another execution")
            let invalid = TaskRequest(kind: .calculate, prompt: "1 / 0", target: "Darvis 계산")
            do { _ = try await phone.submit(invalid); throw CheckError.failed("invalid calculation accepted") }
            catch is CheckError { throw CheckError.failed("invalid calculation accepted") }
            catch {}
            let failed = CommandTiming.shared.snapshot().filter { $0.requestID == invalid.requestID }
            try require(failed.count == 1 && failed[0].stage == .hostAcceptance && failed[0].outcome == .failed,
                        "rejected request records failure without an execution metric")
            let encoded = try JSONEncoder().encode(events)
            let objects = try JSONSerialization.jsonObject(with: encoded) as! [[String: Any]]
            try require(objects.allSatisfy { Set($0.keys) == ["requestID", "stage", "outcome", "milliseconds"] },
                        "diagnostics contain only IDs, fixed labels and durations")
            print("LOCAL_TLS_SAMPLE " + String(decoding: encoded, as: UTF8.self))
            await listener.stop()
        } catch { await listener.stop(); throw error }
        for _ in 0..<260 {
            CommandTiming.shared.begin(.interpretation, requestID: UUID()).finish(.succeeded)
        }
        try require(CommandTiming.shared.snapshot().count == 256, "in-memory timing history is bounded")
        print("DARVIS_TIMING_HOST_OK")
    }

    static func voiceTurnTimingCheck() throws {
        let timing = VoiceTurnTiming()
        func events(_ id: UUID) -> [CommandTimingEvent] { CommandTiming.shared.snapshot().filter { $0.requestID == id } }
        let spoken = UUID()
        timing.begin(spoken, since: .now - .milliseconds(300))
        timing.noteText(spoken)
        timing.noteText(spoken)
        timing.noteSound(spoken, answer: false)
        timing.noteSound(spoken, answer: true)
        timing.noteSound(spoken, answer: true)
        let heard = events(spoken)
        try require(heard.map(\.stage) == [.firstToken, .firstSound, .answerSound]
                    && heard.allSatisfy { $0.outcome == .succeeded && $0.milliseconds >= 300 } && !timing.contains(spoken),
                    "a spoken turn records text, first sound and answer sound once each, from the release")

        let quiet = UUID()
        timing.begin(quiet, since: .now)
        timing.noteFinished(quiet, .failed)
        try require(events(quiet).map(\.stage) == [.firstToken] && events(quiet)[0].outcome == .failed && timing.contains(quiet),
                    "a request that ends without text closes only its text; its sound may still come")
        timing.end(quiet, .cancelled)
        try require(events(quiet).filter { $0.outcome == .cancelled }.map(\.stage) == [.firstSound, .answerSound]
                    && !timing.contains(quiet), "a stopped request closes what never came as cancelled")

        let first = UUID()
        timing.begin(first, since: .now)
        for _ in 0..<64 { timing.begin(UUID(), since: .now) }
        try require(!timing.contains(first) && events(first).allSatisfy { $0.outcome == .abandoned } && events(first).count == 3,
                    "past 64 open turns the oldest is closed as abandoned")
        timing.endAll(.abandoned)
    }
}
