import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callCodingPromptCheck() async throws {
    for preference in ["codex", "claude"] {
        let expected: TaskKind = preference == "claude" ? .claude : .codex
        for viaSpecialist in [false, true] {
            let rig = try CallCodingRig(preference: preference)
            defer { rig.close() }
            let id: String?
            if viaSpecialist {
                let source = rig.model.callJobs.add(text: "서울 날씨 알려줘")
                let record = TaskRecord(kind: .conversation, title: "날씨", prompt: source.text, target: "Darvis",
                                        status: .completed, result: "맑음")
                rig.model.callJobs.bind(id: source.id, taskID: record.id, requestID: record.requestID)
                _ = rig.model.callJobs.apply(record)
                id = rig.model.requestSpecialist(from: source.id, opening: source.openingID, to: .coding,
                                                 text: "로그인 모듈 테스트 추가해 줘", requestID: UUID())
            } else {
                id = rig.model.launchCallJob("로그인 모듈 테스트 추가해 줘")
            }
            let label = "\(preference) \(viaSpecialist ? "코딩 맡기기" : "call line")"
            guard let id, let job = rig.model.callJobs.job(id) else { throw CheckError.failed("\(label): no coding job") }
            try require(job.lane == .coding, "\(label): the job is on the coding lane")
            try await waitFor("\(label): prompt", rig.model) { rig.model.codexDraft != nil }
            try require(rig.model.showCodexPrompt && rig.model.promptAgentKind == expected
                        && rig.model.codexDraftProject == CallCodingRig.folder && rig.client.submitted.isEmpty
                        && rig.model.callJobs.job(id)?.state == .running,
                        "\(label): the coding prompt opens for \(expected.agentTitle) in the 설정 → 연결 folder, nothing sent yet")

            let typed = try CallCodingRig(preference: preference)
            defer { typed.close() }
            typed.model.draft = job.text
            typed.model.send()
            try await waitFor("\(label): typed prompt", typed.model) { typed.model.codexDraft != nil }
            try require(typed.model.promptAgentKind == rig.model.promptAgentKind
                        && typed.model.codexDraftProject == rig.model.codexDraftProject
                        && typed.model.codexDraft?.original == rig.model.codexDraft?.original,
                        "\(label): send() of the same text opens the same agent, folder and request")

            rig.model.sendPreparedCodex()
            try await waitFor("\(label): sent", rig.model) { rig.model.callJobs.job(id)?.taskID != nil && !rig.model.showCodexPrompt }
            let sent = rig.client.submitted
            try require(sent.count == 1 && sent[0].kind == expected && sent[0].projectPath == CallCodingRig.folder
                        && rig.model.callJobs.job(id)?.taskID == rig.client.records.first?.id
                        && rig.model.callJobs.job(id)?.requestID == sent[0].requestID
                        && rig.model.callJobs.job(id)?.state == .running,
                        "\(label): sending submits exactly once and the job row follows that host task")
            rig.client.records[0].status = .completed
            rig.client.records[0].result = "테스트 추가 끝"
            rig.model.refresh()
            try await waitFor("\(label): done", rig.model) { rig.model.callJobs.job(id)?.state == .done }
            try require(rig.model.callJobs.job(id)?.summary == "테스트 추가 끝" && rig.client.submitted.count == 1,
                        "\(label): the job row shows the task's finished state and result")
        }
    }

    do {
        let rig = try CallCodingRig(preference: "codex")
        defer { rig.close() }
        rig.model.projectPath = ""
        let id = rig.model.launchCallJob("로그인 모듈 테스트 추가해 줘")!
        try await waitFor("no folder", rig.model) { rig.model.callJobs.job(id)?.state.isTerminal == true }
        let summary = rig.model.callJobs.job(id)?.summary ?? ""
        try require(rig.model.callJobs.job(id)?.state == .failed && summary.contains("설정 → 연결")
                    && !rig.model.showCodexPrompt && rig.client.submitted.isEmpty,
                    "an empty project folder ends the job naming 설정 → 연결, with nothing submitted")
    }

    do {
        let rig = try CallCodingRig(preference: "claude")
        defer { rig.close() }
        let first = rig.model.launchCallJob("로그인 모듈 테스트 추가해 줘")!
        try await waitFor("busy: first prompt", rig.model) { rig.model.codexDraft != nil }
        let second = rig.model.launchCallJob("결제 모듈 테스트 추가해 줘")!
        try await waitFor("busy: second ends", rig.model) { rig.model.callJobs.job(second)?.state.isTerminal == true }
        try require(rig.model.callJobs.job(second)?.state == .failed
                    && rig.model.callJobs.job(second)?.summary?.contains("코딩 확인 창") == true
                    && rig.model.codexDraft?.original == "로그인 모듈 테스트 추가해 줘"
                    && rig.model.callJobs.job(first)?.state == .running,
                    "a busy prompt ends the next coding job with a plain reason and keeps the open prompt")
        rig.model.cancelCodexDraft()
        try await waitFor("closed prompt", rig.model) { rig.model.callJobs.job(first)?.state.isTerminal == true }
        try require(rig.model.callJobs.job(first)?.state == .failed
                    && rig.model.callJobs.job(first)?.summary?.contains("닫혀") == true && rig.client.submitted.isEmpty,
                    "closing the prompt ends its job with a plain reason, nothing submitted")
    }

    let retired = ["코딩은 Dasks " + "카드로", "Coding itself goes " + "through Dasks"]
    for path in try sourceFiles() {
        let text = try String(contentsOf: path, encoding: .utf8)
        try require(!retired.contains(where: text.contains), "\(path.lastPathComponent) still carries the retired Dasks coding line")
    }
}

private func sourceFiles() throws -> [URL] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    return walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
}

@MainActor
private func waitFor(_ what: String, _ model: DarvisViewModel, _ done: () -> Bool) async throws {
    for _ in 0..<300 {
        if done() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    let jobs = model.callJobs.jobs.map { "\($0.id):\($0.lane):\($0.state):\($0.summary ?? "-")" }.joined(separator: " | ")
    try require(done(), "timed out waiting for \(what) (busy \(model.busy), prompt \(model.showCodexPrompt), error \(model.errorMessage ?? "-"), "
                + "notice \(model.callNotice ?? "-"), jobs \(jobs))")
}

@MainActor
struct CallCodingRig {
    static let folder = "/tmp/darvis-call-coding"
    let client = CallCodingClient()
    let model: DarvisViewModel
    let suite = "darvis.selftest.call-coding.\(UUID().uuidString)"

    init(preference: String) throws {
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("suite defaults") }
        defaults.set(preference, forKey: ModelPreferences.codingKey)
        defaults.set(false, forKey: "darvis.voice.repliesEnabled")
        model = DarvisViewModel(client: client, speech: CallCodingSpeechInput(), voiceDefaults: defaults)
        model.isConnected = true
        model.projectPath = Self.folder
    }

    func close() { UserDefaults.standard.removePersistentDomain(forName: suite) }
}

@MainActor
final class CallCodingSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

final class CallCodingClient: DarvisClient, @unchecked Sendable {
    var submitted: [TaskRequest] = []
    var records: [TaskRecord] = []
    func listTasks() async throws -> [TaskRecord] { records }
    func prepareCodexPrompt(_ text: String, projectPath: String, parentTaskID: UUID?, requestID: UUID) async throws -> CodexPromptDraft? {
        CodexPromptDraft(original: text, text: text)
    }
    func submit(_ request: TaskRequest) async throws -> TaskRecord { start(request) }
    func submitCodex(_ request: TaskRequest) async throws -> TaskRecord { start(request) }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported("follow-up not expected")
    }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        let index = records.firstIndex { $0.id == id }!
        records[index].status = .cancelled
        return records[index]
    }
    private func start(_ request: TaskRequest) -> TaskRecord {
        submitted.append(request)
        let record = TaskRecord(requestID: request.requestID, kind: request.kind, title: request.prompt, prompt: request.prompt,
                                target: request.target, status: .running)
        records.append(record)
        return record
    }
}
