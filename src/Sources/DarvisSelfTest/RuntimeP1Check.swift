import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func runtimeP1Check() async throws {
    setbuf(stdout, nil)
    var failures: [String] = []
    let rows: [(String, @MainActor () async throws -> Void)] = [("R1", runtimeP1R1), ("R2", runtimeP1R2), ("R4", runtimeP1R4), ("R10", runtimeP1R10)]
    for (item, row) in rows {
        do { try await row() } catch {
            let line = "runtime-p1: \(item) FAIL: \(String(describing: error))"
            print(line)
            failures.append(line)
        }
    }
    fflush(stdout)
    guard failures.isEmpty else { throw CheckError.failed("runtime-p1: \(failures.count) row(s) failed") }
    print("Runtime P1 checks passed")
}

@MainActor
private func runtimeP1R1() async throws {
    for durable in [false, true] {
        for creates in [true, false] {
            let label = "\(durable ? "durable" : "memory"), submit \(creates ? "creates then throws" : "throws without a record")"
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-p1-r1-\(UUID())")
            if durable { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
            defer { if durable { try? FileManager.default.removeItem(at: directory) } }
            let client = RuntimeP1LostReplyClient(createsRecord: creates)
            let model = DarvisViewModel(client: client)
            if durable { try model.callJobs.configurePersistence(directory: directory) }
            model.isConnected = true
            model.callSubmitDelayScale = 0.01
            let seed = model.callJobs.add(text: "previous research")
            let previous = TaskRecord(kind: .conversation, title: "previous", prompt: "previous", target: "Darvis", status: .completed)
            model.callJobs.bind(id: seed.id, taskID: previous.id, requestID: previous.requestID)
            _ = model.callJobs.apply(previous)
            guard let id = model.launchCallJob("부산 날씨 알려줘") else { throw CheckError.failed("runtime-p1: R1 \(label): job did not start") }
            try await runtimeP1Wait("R1 \(label): submit returned") { client.submits >= 1 && client.returned }
            for _ in 0..<20 { await Task.yield() }
            try await Task.sleep(for: .milliseconds(50))
            let job = model.callJobs.job(id)
            guard creates else {
                try await runtimeP1Wait("R1 \(label): failed after the retries") { model.callJobs.job(id)?.state == .failed }
                guard client.submits == CallSubmitRetry.delays.count + 1 else {
                    throw CheckError.failed("runtime-p1: R1 \(label): every try goes before the job fails (\(client.submits))")
                }
                print("PASS: runtime-p1 R1 \(label): the job fails after \(client.submits) tries, as before")
                continue
            }
            guard let record = client.records.first, job?.taskID == record.id, job?.state != .failed else {
                throw CheckError.failed("runtime-p1: R1 \(label): the job is bound to the task the host created (taskID \(String(describing: job?.taskID)), state \(String(describing: job?.state)))")
            }
            model.noteCallSteer(id, "instead check Seoul")
            try await runtimeP1Wait("R1 \(label): the correction waits") {
                model.callNotice == DarvisViewModel.correctionWaitLine(id) || client.submits > 1
            }
            try await Task.sleep(for: .milliseconds(50))
            guard client.submits == 1, model.callNotice == DarvisViewModel.correctionWaitLine(id) else {
                throw CheckError.failed("runtime-p1: R1 \(label): a correction submits nothing more and shows the wait line (submits \(client.submits), notice \(String(describing: model.callNotice)))")
            }
            print("PASS: runtime-p1 R1 \(label): bound to the created task, the correction waits")
        }
    }
}

@MainActor
private func runtimeP1R2() async throws {
    for ending in [TaskStatus.failed, .completed] {
        let client = RuntimeP1StreamClient()
        let output = RuntimeP1SpeechOutput()
        let model = DarvisViewModel(client: client, speech: RuntimeP1SpeechInput(), speechOutput: output)
        model.isConnected = true
        model.sendRoutedCallLine("오늘 기분 어때?")
        try await runtimeP1Wait("R2 \(ending): first sentence spoken") { output.spoken.contains("첫 문장입니다.") }
        client.finish(ending)
        model.refresh()
        let expected: String
        if ending == .failed {
            guard let failed = client.record, let line = SpokenReply.text(for: failed) else { throw CheckError.failed("runtime-p1: R2 no failure line") }
            expected = line
        } else {
            expected = "둘째 문장입니다."
        }
        do {
            try await runtimeP1Wait("R2 \(ending): the ending is spoken") { output.spoken.contains(expected) }
        } catch {
            throw CheckError.failed("runtime-p1: R2 a spoken answer that ended \(ending) after its first sentence says \"\(expected)\" (spoken \(output.spoken))")
        }
        print("PASS: runtime-p1 R2 \(ending) after a spoken sentence says \"\(expected)\"")
    }

    for ending in [TaskStatus.failed, .completed] {
        let model = DarvisViewModel()
        let call = PhoneCallController(model: model, host: PhoneCallJudgeHost(supportsAddressee: { true }, judge: { _, _ in .toDarvis }))
        var replies: [String] = []
        call.onTrace = { kind, text in if kind == "reply" { replies.append(text ?? "") } }
        await call.start()
        guard call.gateOn else { throw CheckError.failed("runtime-p1: R2 phone gate did not turn on") }
        model.tasks.append(TaskRecord(kind: .conversation, title: "x", prompt: "x", target: "Darvis", status: ending,
                                      result: "부분 답변", error: ending == .failed ? "연결이 끊겼어요" : nil))
        call.tick()
        call.end()
        let wanted = ending == .completed ? ["부분 답변"] : []
        guard replies == wanted else {
            throw CheckError.failed("runtime-p1: R2 phone tick with a \(ending) conversation adds \(wanted) as Darvis's reply (got \(replies))")
        }
        print("PASS: runtime-p1 R2 phone tick: a \(ending) conversation adds \(wanted)")
    }
}

private func runtimeP1R4() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-p1-r4-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    var first: TaskStore? = try TaskStore(directory: directory, exclusive: true)
    let submitted = try await first!.submit(TaskRequest(kind: .conversation, prompt: "keep running", target: "Darvis"))
    let running = try await first!.update(submitted.id, generation: submitted.generation, status: .running)
    func onDisk() throws -> TaskRecord? {
        let data = try Data(contentsOf: directory.appendingPathComponent("tasks.json"))
        return try JSONDecoder().decode([TaskRecord].self, from: data).first { $0.id == running.id }
    }
    do {
        _ = try TaskStore(directory: directory, exclusive: true)
        throw CheckError.failed("runtime-p1: R4 a second exclusive open went through")
    } catch is TaskStore.Locked {
        print("PASS: runtime-p1 R4 a second exclusive open throws TaskStore.Locked")
    } catch let error as CheckError {
        let disk = try onDisk()
        throw CheckError.failed("\(error) (on disk: \(String(describing: disk?.status)), generation \(String(describing: disk?.generation)) was \(running.generation))")
    }
    let disk = try onDisk()
    guard disk?.status == .running, disk?.generation == running.generation else {
        throw CheckError.failed("runtime-p1: R4 the first instance's running task is unchanged on disk (\(String(describing: disk?.status)))")
    }
    print("PASS: runtime-p1 R4 tasks.json still shows the first instance's task running")
    first = nil
    _ = first
    let reopened = try TaskStore(directory: directory, exclusive: true)
    try require(await reopened.get(running.id)?.status == .unknown, "runtime-p1 R4 after the first is closed, an exclusive open works")
    let shared = try TaskStore(directory: directory)
    try require(await shared.get(running.id) != nil, "runtime-p1 R4 a non-exclusive open works as before")
}

private func runtimeP1R10() async throws {
    for writable in [false, true] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-p1-r10-\(UUID())")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let submitted = try await store.submit(TaskRequest(kind: .conversation, prompt: "클릭해 줘", target: "Darvis"))
        let running = try await store.update(submitted.id, generation: submitted.generation, status: .running)
        if !writable { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) }
        let approval = CodexApprovalRequest(kind: .browser, command: "클릭", cwd: CallApproval.screenTarget, reason: "누를까요?")
        await host.handleChromeForTesting(.needsApproval(approval), record: running)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let gates = await host.approvalGateCountForTesting()
        if writable {
            guard gates == 1 else { throw CheckError.failed("runtime-p1: R10 with a writable store the gate stays open until decided (\(gates))") }
            print("PASS: runtime-p1 R10 a stored approval keeps its gate")
            continue
        }
        let visible = try await host.listTasks().first { $0.id == running.id }
        guard gates == 0 else {
            throw CheckError.failed("runtime-p1: R10 a failed approval write leaves no gate behind (\(gates) open)")
        }
        guard visible?.status == .unknown, visible?.progress == "상태 저장 실패로 실행 결과를 확인해야 해요" else {
            throw CheckError.failed("runtime-p1: R10 the failed write shows as unknown (\(String(describing: visible?.status)), \(String(describing: visible?.progress)))")
        }
        print("PASS: runtime-p1 R10 a failed approval write: no gate, the task shows unknown")
    }
}

@MainActor
private func runtimeP1Wait(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<300 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("runtime-p1: \(label) did not happen")
}

@MainActor
private final class RuntimeP1LostReplyClient: DarvisClient {
    let createsRecord: Bool
    var records: [TaskRecord] = []
    var submits = 0
    var returned = false
    init(createsRecord: Bool) { self.createsRecord = createsRecord }

    func listTasks() async throws -> [TaskRecord] { records }
    func submit(_ request: TaskRequest) async throws -> TaskRecord { try start(request.requestID, prompt: request.prompt) }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { try start(requestID, prompt: text) }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        records[index].status = .cancelled
        return records[index]
    }

    private func start(_ requestID: UUID, prompt: String) throws -> TaskRecord {
        submits += 1
        defer { returned = true }
        if createsRecord {
            records.append(TaskRecord(requestID: requestID, kind: .conversation, title: prompt, prompt: prompt, target: "Darvis", status: .running))
        }
        throw DarvisError.transport("요청 시간이 지났어요")
    }
}

@MainActor
private final class RuntimeP1StreamClient: DarvisClient {
    var record: TaskRecord?

    func listTasks() async throws -> [TaskRecord] { record.map { [$0] } ?? [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        let started = TaskRecord(requestID: request.requestID, kind: request.kind, title: request.prompt, prompt: request.prompt,
                                 target: request.target, status: .running, result: "첫 문장입니다. ")
        record = started
        return started
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { throw DarvisError.invalidRequest }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.invalidRequest }

    func finish(_ status: TaskStatus) {
        guard var next = record else { return }
        next.status = status
        if status == .failed { next.error = "연결이 끊겼어요" } else { next.result = "첫 문장입니다. 둘째 문장입니다." }
        next.updatedAt = Date().addingTimeInterval(1)
        record = next
    }
}

@MainActor private final class RuntimeP1SpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

@MainActor private final class RuntimeP1SpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var spoken: [String] = []
    func speak(_ text: String) -> Bool { spoken.append(text); return true }
    func enqueue(_ text: String) -> Bool { spoken.append(text); return true }
    func stop() { onSpeakingChange?(false) }
}
