import Foundation
import DarvisCore
import DarvisUI

@MainActor
func swarmSubmissionCheck() async throws {
    for durable in [false, true] {
      for outcome in ["success", "error", "cancel"] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swarm-submission-\(UUID())")
        if durable { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { if durable { try? FileManager.default.removeItem(at: directory) } }
        let client = SwarmDelayedClient()
        defer { client.resolveOld(.failure(CancellationError())) }
        let model = DarvisViewModel(client: client)
        if durable { try model.callJobs.configurePersistence(directory: directory) }
        model.isConnected = true
        let seed = model.callJobs.add(text: "previous research")
        let previous = TaskRecord(kind: .conversation, title: "previous", prompt: "previous", target: "Darvis", status: .completed)
        model.callJobs.bind(id: seed.id, taskID: previous.id, requestID: previous.requestID)
        _ = model.callJobs.apply(previous)
        let id = model.launchCallJob("부산 날씨 알려줘")
        try await swarmWait { client.pending != nil }
        let oldOpening = model.callJobs.job("2")?.openingID
        model.noteCallSteer("2", "instead check Seoul")
        try await swarmWait { client.current?.id == model.callJobs.job("2")?.taskID && client.current != nil }
        guard let current = client.current, let old = client.old else { throw CheckError.failed("missing fake submissions") }
        try require(id == "2" && model.callJobs.job("2")?.openingID != oldOpening,
                    "\(outcome): correcting an unresolved submission creates a new opening")
        switch outcome {
        case "success": client.resolveOld(.success(old))
        case "error": client.resolveOld(.failure(DarvisError.transport("old failure")))
        default: client.resolveOld(.failure(CancellationError()))
        }
        try await swarmWait { client.oldReturned }
        if outcome == "success" {
            try await swarmWait { client.cancelled == [old.id] }
        }
        for _ in 0..<10 { await Task.yield() }
        try require(model.callJobs.job("2")?.state == .running && model.callJobs.job("2")?.taskID == current.id
                    && model.callJobs.researchFollowUpID == previous.id,
                    "\(outcome): a superseded return cannot bind, fail, cancel or advance the reopened job")
        client.completeCurrent()
        model.refresh()
        try await swarmWait { model.callJobs.job("2")?.state == .done }
        try require(model.callJobs.researchFollowUpID == current.id && model.callJobs.job("2")?.result == "new result",
                    "\(outcome): only the corrected turn becomes retained specialist context")
      }
    }
    try await callSteerInFlightViewModelCheck()
}

@MainActor
private func callSteerInFlightViewModelCheck() async throws {
    var failures: [String] = []
    func row(_ label: String, _ body: () async throws -> Void) async {
        do {
            try await body()
        } catch {
            print("FAIL: call-steer-in-flight: \(label): \(error)")
            failures.append(label)
        }
        fflush(stdout)
    }
    await row("V1") {
        let client = SwarmDelayedClient()
        defer { client.resolveOld(.failure(CancellationError())) }
        let model = DarvisViewModel(client: client)
        model.isConnected = true
        var steers: [(String, UUID)] = []
        model.steerLiveTurn = { text, record in steers.append((text, record)); return true }
        let seed = model.callJobs.add(text: "previous research")
        let previous = TaskRecord(kind: .conversation, title: "previous", prompt: "previous", target: "Darvis", status: .completed)
        model.callJobs.bind(id: seed.id, taskID: previous.id, requestID: previous.requestID)
        _ = model.callJobs.apply(previous)
        _ = model.launchCallJob("부산 뉴스 알려줘")
        try await swarmWait { client.pending != nil }
        let oldOpening = model.callJobs.job("2")?.openingID
        model.noteCallSteer("2", "instead check Seoul")
        try await swarmWait { client.current != nil && client.current?.id == model.callJobs.job("2")?.taskID }
        guard let current = client.current, let old = client.old else { throw CheckError.failed("missing fake submissions") }
        try require(steers.isEmpty && model.callJobs.job("2")?.openingID != oldOpening && client.texts.last == "instead check Seoul",
                    "call-steer-in-flight: V1 a correction for a job whose submit is in flight does not steer another task's turn")
        client.resolveOld(.success(old))
        try await swarmWait { client.oldReturned && client.cancelled == [old.id] }
        for _ in 0..<10 { await Task.yield() }
        try require(model.callJobs.job("2")?.taskID == current.id && steers.isEmpty,
                    "call-steer-in-flight: V1 the superseded submission is cancelled and job 2 stays on the corrected one")
    }
    await row("V1b") {
        let client = SwarmDelayedClient()
        defer { client.resolveOld(.failure(CancellationError())) }
        let model = DarvisViewModel(client: client)
        model.isConnected = true
        var steers: [(String, UUID)] = []
        model.steerLiveTurn = { text, record in steers.append((text, record)); return true }
        _ = model.launchCallJob("서울 날씨 알려줘")
        try await swarmWait { client.pending != nil }
        let oldOpening = model.callJobs.job("1")?.openingID
        model.noteCallSteer("1", "부산 날씨로")
        try await swarmWait { client.current != nil && client.current?.id == model.callJobs.job("1")?.taskID }
        guard let current = client.current, let old = client.old else { throw CheckError.failed("missing fake submissions") }
        client.resolveOld(.success(old))
        try await swarmWait { client.oldReturned && client.cancelled == [old.id] }
        for _ in 0..<10 { await Task.yield() }
        try require(steers.isEmpty && model.callJobs.job("1")?.openingID != oldOpening
                    && client.texts == ["서울 날씨 알려줘", DarvisViewModel.amendedRequest("서울 날씨 알려줘", "부산 날씨로")]
                    && model.callJobs.job("1")?.taskID == current.id,
                    "call-steer-in-flight: V1b a correction for the first job while its submit is in flight is sent fresh with the original request, not dropped")
    }
    await row("V2") {
        let client = SwarmDelayedClient()
        let model = DarvisViewModel(client: client)
        model.isConnected = true
        var steers: [(String, UUID)] = []
        model.steerLiveTurn = { text, record in steers.append((text, record)); return false }
        let seed = model.callJobs.add(text: "previous research")
        let previous = TaskRecord(kind: .conversation, title: "previous", prompt: "previous", target: "Darvis", status: .completed)
        model.callJobs.bind(id: seed.id, taskID: previous.id, requestID: previous.requestID)
        _ = model.callJobs.apply(previous)
        let job = model.callJobs.add(text: "부산 뉴스 알려줘")
        let own = UUID()
        model.callJobs.bind(id: job.id, taskID: own, requestID: UUID())
        try require(job.id == "2" && model.callJobs.job("2")?.state == .running && model.callJobs.steerPlan(for: "2") == .turnSteer,
                    "call-steer-in-flight: V2 setup: job 2 is bound to its own task and running")
        model.noteCallSteer("2", "서울 뉴스로")
        try await swarmWait { model.callNotice == DarvisViewModel.correctionWaitLine("2") }
        try require(steers.count == 1 && steers.first?.0 == "서울 뉴스로" && steers.first?.1 == own
                    && client.texts.isEmpty && client.old == nil && model.callJobs.job("2")?.taskID == own,
                    "call-steer-in-flight: V2 a correction for a bound job steers only its own task and waits when that turn is not live")
    }
    if !failures.isEmpty { throw CheckError.failed("call-steer-in-flight: \(failures.joined(separator: ", ")) failed") }
}

@MainActor
private func swarmWait(_ ready: () -> Bool) async throws {
    for _ in 0..<500 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("swarm submission did not reach the expected state")
}

@MainActor
private final class SwarmDelayedClient: DarvisClient {
    var pending: CheckedContinuation<TaskRecord, Error>?
    var old: TaskRecord?
    var current: TaskRecord?
    var oldReturned = false
    var cancelled: [UUID] = []
    var texts: [String] = []

    func listTasks() async throws -> [TaskRecord] { current.map { [$0] } ?? [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        texts.append(request.prompt)
        return try await start(request.requestID)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        texts.append(text)
        return try await start(requestID)
    }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        cancelled.append(id)
        return TaskRecord(id: id, kind: .conversation, title: "cancelled", prompt: "", target: "Darvis", status: .cancelled)
    }

    func resolveOld(_ result: Result<TaskRecord, Error>) {
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    func completeCurrent() { current?.status = .completed }

    private func start(_ requestID: UUID) async throws -> TaskRecord {
        if old == nil {
            old = TaskRecord(requestID: requestID, kind: .conversation, title: "old", prompt: "old", target: "Darvis",
                             status: .completed, result: "old result")
            defer { oldReturned = true }
            return try await withCheckedThrowingContinuation { pending = $0 }
        }
        let record = TaskRecord(requestID: requestID, kind: .conversation, title: "new", prompt: "new", target: "Darvis",
                                status: .running, result: "new result")
        current = record
        return record
    }
}
