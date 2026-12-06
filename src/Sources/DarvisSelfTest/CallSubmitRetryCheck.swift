import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callSubmitRetryCheck() async throws {
    setbuf(stdout, nil)
    do {
        let client = RetryClient()
        client.failures = 2
        let model = DarvisViewModel(client: client)
        model.isDemo = false
        model.isConnected = true
        model.callSubmitDelayScale = 0.01
        var log: [String] = []
        model.callSubmitLog = { event, _ in log.append(event) }
        let id = try unwrapOrFail(model.launchCallJob(draft: try model.prepareCallJob("서울 날씨 알아봐")), "the job starts")
        try await retrySettle("submitted after retries") { client.prompts.count == 1 }
        try require(client.attempts.count == 3 && Set(client.attempts).count == 1, "three tries, one request id (\(client.attempts))")
        try require(log == ["retry", "retry"], "two retries (\(log))")
        try await retrySettle("bound") { model.callJobs.job(id)?.taskID != nil }
        try require(model.callJobs.job(id)?.state != .failed, "one blip no longer fails the spoken job")
    }
    do {
        let client = RetryClient()
        client.failures = 4
        let model = DarvisViewModel(client: client)
        model.isDemo = false
        model.isConnected = true
        model.callSubmitDelayScale = 0.01
        var log: [String] = []
        model.callSubmitLog = { event, _ in log.append(event) }
        client.onFailure = { model.isConnected = false }
        let id = try unwrapOrFail(model.launchCallJob(draft: try model.prepareCallJob("README 고쳐 줘")), "the job starts")
        try await retrySettle("parked") { log.contains("park") }
        try require(model.callJobs.job(id)?.state == .running && model.callNotice == DarvisViewModel.offlineNotice,
                    "offline: the job waits and the call says so (\(String(describing: model.callJobs.job(id)?.state)), \(model.callNotice ?? "-"))")
        model.isConnected = true
        try await retrySettle("sent once back online") { client.prompts.count == 1 }
        try require(Set(client.attempts).count == 1, "the parked job goes with the same request id")
        try await retrySettle("bound") { model.callJobs.job(id)?.taskID != nil }
    }
    do {
        let client = RetryClient()
        client.failures = 10
        let model = DarvisViewModel(client: client)
        model.isDemo = false
        model.isConnected = true
        model.callSubmitDelayScale = 0.01
        let id = try unwrapOrFail(model.launchCallJob(draft: try model.prepareCallJob("README 고쳐 줘")), "the job starts")
        try await retrySettle("failed after the last try") { model.callJobs.job(id)?.state == .failed }
        try require(client.attempts.count == CallSubmitRetry.delays.count + 1, "four tries in all (\(client.attempts.count))")
    }
    do {
        let model = DarvisViewModel()
        model.isDemo = false
        model.callSubmitDelayScale = 0.01
        let id = try unwrapOrFail(model.launchCallJob(draft: try model.prepareCallJob("서울 날씨 알아봐")), "the job starts")
        try await retrySettle("failed at once with no Mac") { model.callJobs.job(id)?.state == .failed }
        try require(model.callJobs.runningCount(.research) == 0, "no Mac: the research lane is free")
    }
    print("PASS: a network blip is retried with the same request id; offline the job waits")
    print("DARVIS_CALL_SUBMIT_RETRY_OK")
}

@MainActor
private func retrySettle(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("call submit retry did not settle: \(label)")
}

@MainActor
private final class RetryClient: DarvisClient {
    var failures = 0
    var attempts: [UUID] = []
    var prompts: [String] = []
    var onFailure: (() -> Void)?

    nonisolated func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        attempts.append(request.requestID)
        if failures > 0 {
            failures -= 1
            onFailure?()
            throw URLError(.networkConnectionLost)
        }
        prompts.append(request.prompt)
        return TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                          target: "Darvis", status: .running)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        attempts.append(requestID)
        prompts.append(text)
        return TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
    }
    nonisolated func cancel(_ id: UUID) async throws -> TaskRecord {
        TaskRecord(id: id, kind: .conversation, title: "cancelled", prompt: "", target: "Darvis", status: .cancelled)
    }
}
