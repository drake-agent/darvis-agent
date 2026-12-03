import Foundation
import DarvisCore
import DarvisUI

private let noFolder = "아직 안 보냄 · Codex 작업 폴더 필요 · 설정 → 연결"

@MainActor
func swarmCorrectionAdmissionCheck() async throws {
    for interrupted in [false, true] {
        for coding in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swarm-correction-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let parent = try seedCorrectionStore(directory, interrupted: interrupted)
            let client = CorrectionAdmissionClient()
            let model = DarvisViewModel(client: client)
            try model.callJobs.configurePersistence(directory: directory)
            model.isConnected = true
            let codingCalls: [String] = []
            if !interrupted { _ = addScreenOwner(model.callJobs) }
            let owner = model.callJobs.job("2")!
            let prompt = coding ? "크롬 화면의 로그인 버튼 고쳐 줘" : "크롬 열어서 날씨 봐줘"
            let correction = coding ? "크롬 화면의 로그인 버튼을 파란색으로 고쳐 줘" : "크롬에서 서울 날씨 봐줘"
            let id = model.launchCallJob(prompt)!
            let queued = model.callJobs.job(id)!
            try require(queued.state == .queued && queued.usesScreen && queued.lane == (coding ? .coding : .research)
                        && owner.interrupted == interrupted && model.callJobs.researchFollowUpID == parent,
                        "screen correction fixture retains research context and the other owner's reservation")
            for text in ["first correction", correction] { model.noteCallSteer(id, text) }
            await drainCorrections()
            let saved = try correctionManifest(directory)
            let entry = saved.jobs.first { $0.job.id == id }!
            let steering = entry.steering!
            let storedText = try String(contentsOf: directory.appendingPathComponent("swarm-v2/artifacts/\(steering.id.uuidString)"), encoding: .utf8)
            try require(client.calls.isEmpty && codingCalls.isEmpty && model.callJobs.job(id)?.state == .queued
                        && model.callJobs.job(id)?.openingID == queued.openingID
                        && model.callJobs.job(id)?.durableID == queued.durableID
                        && entry.receipt == .accepted && storedText == correction && saved.history.isEmpty,
                        "queued research/coding corrections persist text without effects, new openings or accepted history")
            try require(model.callJobs.reopen(id) == nil,
                        "direct reopen cannot bypass queued admission")
            model.resumeCallJobs()
            await drainCorrections()
            try require(client.calls.isEmpty && codingCalls.isEmpty,
                        "resume still respects the screen reservation after queued steering")

            model.noteCallSteer(owner.id, "크롬에서 현재 작업 수정해 줘")
            let ownerCalls = interrupted ? 1 : 0
            if interrupted {
                try await waitForCorrection { client.calls.count == 1 && model.callJobs.job(owner.id)?.taskID == client.records.last?.id }
                try require(client.calls[0].parent == owner.taskID && model.callJobs.job(owner.id)?.state == .running
                            && model.callJobs.job(owner.id)?.interrupted == false && model.callJobs.job(id)?.state == .queued,
                            "same-owner correction is admitted for interrupted screen work")
            } else {
                await drainCorrections()
                try require(client.calls.isEmpty && model.callJobs.job(owner.id)?.taskID == owner.taskID
                            && model.callJobs.job(owner.id)?.openingID == owner.openingID
                            && model.callJobs.job(owner.id)?.state == .running && model.callJobs.job(id)?.state == .queued
                            && model.callNotice == DarvisViewModel.correctionWaitLine(owner.id),
                            "a correction to live bound screen work waits and keeps its host task")
            }
            model.cancelCallJob(owner.id)
            try await waitForCorrection {
                coding ? model.callJobs.job(id)?.state == .failed : model.callJobs.job(id)?.taskID == client.records.last?.id
                    && client.calls.count == ownerCalls + 1
            }
            try require(model.callJobs.job(id)?.openingID == queued.openingID
                        && model.callJobs.job(id)?.durableID == queued.durableID
                        && (coding ? model.callJobs.job(id)?.summary == noFolder && codingCalls.isEmpty
                                   : client.calls.last?.text == correction && client.calls.last?.parent == parent),
                        "owner cancellation releases the original queued opening with its latest persisted correction")
            model.cancelCallJob(owner.id)
            model.resumeCallJobs()
            model.resumeCallJobs()
            await drainCorrections()
            try require(client.calls.count == (coding ? ownerCalls : ownerCalls + 1) && codingCalls.isEmpty
                        && !(try correctionManifest(directory)).history.contains { $0.receipt == .accepted },
                        "repeat cancellation/resume never repeats effects or archives an undispatched accepted opening")
        }
    }

    for coding in [false, true] {
        let client = CorrectionAdmissionClient()
        let model = DarvisViewModel(client: client)
        model.isConnected = true
        let codingCalls: [String] = []
        let text = coding ? "로그인 버튼 고쳐 줘" : "weather research"
        let old = model.callJobs.add(text: text)
        if coding { _ = model.callJobs.finishCoding(old.id, summary: "old result") }
        else {
            let record = TaskRecord(kind: .conversation, title: "old", prompt: text, target: "Darvis", status: .completed)
            model.callJobs.bind(id: old.id, taskID: record.id, requestID: record.requestID)
            _ = model.callJobs.apply(record)
        }
        let owners = (0..<CallJobPool.cap(old.lane)).map { _ in model.callJobs.add(text: text) }
        model.noteCallSteer(old.id, "corrected work")
        await drainCorrections()
        try require(client.calls.isEmpty && codingCalls.isEmpty && model.callJobs.job(old.id)?.state == .done
                    && model.callJobs.job(old.id)?.openingID == old.openingID,
                    "terminal correction cannot bypass another job's lane capacity")
        model.cancelCallJob(owners[0].id)
        model.noteCallSteer(old.id, "corrected work")
        try await waitForCorrection { coding ? model.callJobs.job(old.id)?.state == .failed : client.calls.count == 1 }
        await drainCorrections()
        try require(model.callJobs.job(old.id)?.openingID != old.openingID
                    && (coding ? model.callJobs.job(old.id)?.summary == noFolder && codingCalls.isEmpty
                               : client.calls[0].text == "corrected work"),
                    "explicit correction proceeds once a lane slot is released (coding: ends for want of a folder)")
    }

    do {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swarm-reopen-screen-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let jobs = CallJobRegistry()
            try jobs.configurePersistence(directory: directory)
            let old = jobs.add(text: "크롬 화면의 로그인 버튼 고쳐 줘")
            _ = jobs.finishCoding(old.id, summary: "old coding result")
            _ = addScreenOwner(jobs)
        }
        let model = DarvisViewModel(client: CorrectionAdmissionClient())
        try model.callJobs.configurePersistence(directory: directory)
        model.isConnected = true
        let opening = model.callJobs.job("1")!.openingID
        model.noteCallSteer("1", "버튼 색상 고쳐 줘")
        await drainCorrections()
        try require(model.callJobs.job("1")?.openingID == opening
                    && model.callJobs.job("1")?.state == .done && model.callJobs.job("2")?.interrupted == true,
                    "terminal screen correction respects an interrupted owner even when its own lane is empty")
        model.cancelCallJob("2")
        model.noteCallSteer("1", "버튼 색상 고쳐 줘")
        try await waitForCorrection { model.callJobs.job("1")?.openingID != opening && model.callJobs.job("1")?.state == .failed }
        try require(model.callJobs.job("1")?.summary == noFolder,
                    "explicit screen correction is admitted once after owner cancellation and ends for want of a folder")
    }

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swarm-accepted-correction-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try SwarmStore(directory: directory)
    let jobs = CallJobRegistry()
    try jobs.attach(store)
    let accepted = jobs.add(text: "로그인 버튼 고쳐 줘")
    let oldInput = store.entries[0].input
    jobs.noteSteer(accepted.id, "버튼 색상 고쳐 줘")
    try require(jobs.reopen(accepted.id) != nil && (try correctionManifest(directory)).history.isEmpty
                && !FileManager.default.fileExists(atPath: directory.appendingPathComponent("swarm-v2/artifacts/\(oldInput.id.uuidString)").path),
                "superseding admitted but undispatched work reclaims its input without accepted history")
}

@MainActor
private func seedCorrectionStore(_ directory: URL, interrupted: Bool) throws -> UUID {
    let jobs = CallJobRegistry()
    try jobs.configurePersistence(directory: directory)
    let seed = jobs.add(text: "previous research")
    let record = TaskRecord(kind: .conversation, title: "previous", prompt: "previous", target: "Darvis", status: .completed)
    jobs.bind(id: seed.id, taskID: record.id, requestID: record.requestID)
    _ = jobs.apply(record)
    if interrupted { _ = addScreenOwner(jobs) }
    return record.id
}

@MainActor
private func addScreenOwner(_ jobs: CallJobRegistry) -> String {
    let owner = jobs.add(text: "크롬 열어줘")
    _ = jobs.handoff(for: owner.id)
    jobs.bind(id: owner.id, taskID: UUID(), requestID: UUID())
    return owner.id
}

private struct CorrectionManifest: Decodable {
    let jobs: [SwarmStore.Entry]
    let history: [SwarmStore.Entry]
}

private func correctionManifest(_ directory: URL) throws -> CorrectionManifest {
    struct Envelope: Decodable { let payload: Data }
    let bytes = try Data(contentsOf: directory.appendingPathComponent("swarm-v2/manifest.json"))
    return try JSONDecoder().decode(CorrectionManifest.self, from: JSONDecoder().decode(Envelope.self, from: bytes).payload)
}

@MainActor
private func drainCorrections() async {
    for _ in 0..<20 { await Task.yield() }
}

@MainActor
private func waitForCorrection(_ ready: () -> Bool) async throws {
    for _ in 0..<500 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("correction admission did not reach expected state")
}

@MainActor
private final class CorrectionAdmissionClient: DarvisClient {
    var calls: [(parent: UUID?, text: String)] = []
    var records: [TaskRecord] = []
    func listTasks() async throws -> [TaskRecord] { records }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        start(parent: nil, text: request.prompt, requestID: request.requestID)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        start(parent: id, text: text, requestID: requestID)
    }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        let index = records.firstIndex { $0.id == id }!
        records[index].status = .cancelled
        return records[index]
    }
    private func start(parent: UUID?, text: String, requestID: UUID) -> TaskRecord {
        calls.append((parent, text))
        let record = TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
        records.append(record)
        return record
    }
}

@MainActor
func swarmReopenFailureChild(_ mode: String, directory: URL) async throws -> Bool {
    guard mode.hasPrefix("failure-reopen-") else { return false }
    let store = try SwarmStore(directory: directory)
    try store.migrate([])
    let client = CorrectionAdmissionClient()
    let model = DarvisViewModel(client: client)
    try model.callJobs.attach(store)
    let completed = mode.hasSuffix("completed")
    let metadata = directory.appendingPathComponent("binding.json")
    if mode.contains("-verify-") {
        let saved = try JSONDecoder().decode([String].self, from: Data(contentsOf: metadata))
        guard let job = model.callJobs.job("1") else { throw CheckError.failed("saved opening missing") }
        try require(job.taskID?.uuidString == saved[0] && job.requestID?.uuidString == saved[1]
                    && job.openingID.uuidString == saved[2], "refused reopen preserves the original binding across fresh processes")
        try require(completed ? job.state == .done && job.result == "preserved result" : job.state == .failed && job.interrupted,
                    "refused reopen recovers the saved completion or the interrupted bound task")
        model.isConnected = true
        model.resumeCallJobs()
        await drainCorrections()
        try require(client.calls.isEmpty, "refused reopen never submits a replacement on restart")
        return true
    }
    let job = model.callJobs.add(text: "weather")
    _ = model.callJobs.handoff(for: job.id)
    let record = TaskRecord(kind: .conversation, title: "weather", prompt: "weather", target: "Darvis",
                            status: completed ? .completed : .running, result: completed ? "preserved result" : nil)
    model.callJobs.bind(id: job.id, taskID: record.id, requestID: record.requestID)
    if completed { _ = model.callJobs.apply(record) }
    client.records = [record]
    model.refresh()
    try await waitForCorrection { model.tasks.contains { $0.id == record.id } }
    let original = model.callJobs.job(job.id)!
    try JSONEncoder().encode([record.id.uuidString, record.requestID.uuidString, original.openingID.uuidString]).write(to: metadata)
    store.beforeWrite = { if $0 == .manifest { throw CocoaError(.fileWriteOutOfSpace) } }
    try require(model.callJobs.reopen(job.id) == nil, "injected pre-commit failure refuses the replacement opening")
    let refused = model.callJobs.job(job.id)!
    try require(refused.taskID == record.id && refused.requestID == record.requestID && refused.openingID == original.openingID
                && refused.state == original.state && refused.result == original.result && refused.detailArtifact == original.detailArtifact,
                "refused reopen keeps the host binding, opening, state and saved result")
    if !completed {
        model.cancelCallJob(job.id)
        try await waitForCorrection { client.records.first?.status == .cancelled }
        try require(model.callJobs.job(job.id)?.state == .cancelled && client.records[0].id == record.id,
                    "cancellation after a refused reopen reaches the original host task")
    }
    try "verified".write(to: directory.appendingPathComponent("observed.txt"), atomically: true, encoding: .utf8)
    return true
}
