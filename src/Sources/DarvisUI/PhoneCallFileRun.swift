import Foundation
import DarvisCore

package actor PhoneCallFakeMac: DarvisClient {
    package private(set) var records: [TaskRecord] = []
    package private(set) var judged: [String] = []
    private let answerDelay: Duration
    private let judgeDelay: Duration
    package init(answerDelay: Duration = .milliseconds(1_200), judgeDelay: Duration = .milliseconds(600)) {
        self.answerDelay = answerDelay; self.judgeDelay = judgeDelay
    }

    package func listTasks() async throws -> [TaskRecord] { records }
    package func hostInfo() async throws -> HostInfo? {
        HostInfo(name: "테스트 Mac", projectPath: nil, supportsConversation: true, supportsAddressee: true)
    }
    package func submit(_ request: TaskRequest) async throws -> TaskRecord {
        let record = TaskRecord(requestID: request.requestID, kind: request.kind, title: String(request.prompt.prefix(30)), prompt: request.prompt,
                                target: request.target, status: .running)
        records.append(record)
        let id = record.id, delay = answerDelay
        Task { try? await Task.sleep(for: delay); self.complete(id) }
        return record
    }
    package func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        try await submit(TaskRequest(requestID: requestID, kind: .conversation, prompt: text, target: "Darvis", projectPath: ""))
    }
    package func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }

    private func complete(_ id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].status = .completed
        records[index].result = "네, 알겠어요. 테스트 답이에요."
        records[index].messages.append(.init(role: .assistant, text: records[index].result ?? ""))
        records[index].updatedAt = Date()
    }

    package nonisolated func judgeHost() -> PhoneCallJudgeHost {
        PhoneCallJudgeHost(supportsAddressee: { true }, judge: { [self] line, _ in await self.judge(line) })
    }

    private func judge(_ line: String) async -> AddresseeVerdict {
        try? await Task.sleep(for: judgeDelay)
        judged.append(line)
        let lower = line.lowercased()
        return ["tv", "뉴스", "광고"].contains(where: { lower.contains($0) }) ? .notForDarvis(AddresseeReason.otherVoice) : .toDarvis
    }
}

#if os(iOS)
@MainActor
package enum PhoneCallFileRun {
    package static func start(path: String, model: DarvisViewModel, transcripts: String?, present: (PhoneCallController) -> Void) async {
        let started = Date()
        var events: [[String: Any]] = []
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-check.json")
        func record(_ event: String, _ detail: String?) {
            let at = Date().timeIntervalSince(started)
            events.append(["t": (at * 1000).rounded() / 1000, "event": event, "detail": detail ?? ""])
            NSLog("DARVIS_CALL_TRACE %.3f %@ %@", at, event, detail ?? "")
            do { try JSONSerialization.data(withJSONObject: ["file": path, "events": events], options: [.prettyPrinted]).write(to: output) }
            catch { NSLog("DARVIS_CALL_CHECK_FAILED: timeline not written: %@", error.localizedDescription); exit(1) }
        }
        let source: HandsFreeFileSource
        do { source = try HandsFreeFileSource(url: URL(fileURLWithPath: path)) }
        catch { record("file failed", error.localizedDescription); return }
        record("file", String(format: "%.2f s", source.duration))
        let fake = PhoneCallFakeMac()
        model.configure(client: fake, label: "테스트 Mac")
        model.refresh()
        let call = PhoneCallController(model: model, host: fake.judgeHost())
        call.onTrace = record
        present(call)
        call.run()
        await call.start()
        let transcriber: PhoneSegmentTranscribing = transcripts.map { ScriptedSegmentTranscriber(lines: $0.components(separatedBy: "|")) }
            ?? PhoneSegmentTranscriber()
        record("recognizer", transcripts == nil ? "on-device" : "scripted")
        await call.listen(transcriber: transcriber, fileSource: source)
        if let span = source.fileSpan {
            let offset = Date().timeIntervalSince(started) - HandsFreeClock.now()
            record("file audio", String(format: "%.3f…%.3f", span.start + offset, span.end + offset))
        }
        model.spokenSentences.listen("call-file-run") { sentence in record("speak", sentence) }
    }
}
#endif
