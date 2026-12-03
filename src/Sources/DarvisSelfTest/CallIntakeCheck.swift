import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callIntakeCheck() async throws {
    var cleanup: [URL] = []
    defer { for url in cleanup { try? FileManager.default.removeItem(at: url) } }
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-intake-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        cleanup.append(url)
        return url
    }

    do {
        let dir = try folder()
        let client = IntakeClient()
        let model = intakeModel(client)
        let store = try SwarmStore(directory: dir)
        if !store.migrationComplete { try store.migrate([]) }
        let log = IntakeLog()
        store.beforeWrite = { log.points.append($0) }
        try model.callJobs.attach(store)
        let send = try intakeSend(model, "서울 날씨 알아봐")
        let before = log.points.count
        var heard: [(line: String, points: [SwarmStore.WritePoint], error: String?)] = []
        let intake = model.admitCallNewJob(send, countdown: true, heardAt: Date()) { line in
            heard.append((line, Array(log.points.dropFirst(before)), model.callJobs.persistenceError))
        }
        let id = try unwrapOrFail(intake.jobID, "the held job is saved")
        try intakeRequire(heard.count == 1, "the line is said once (\(heard.count))")
        let points = heard[0].points
        let manifest = points.firstIndex(of: .manifest)
        let synced = points.lastIndex(of: .directorySync)
        try intakeRequire(manifest != nil && synced != nil && manifest! < synced!,
                    "when the line is said, this add already reached the manifest and its directory sync (\(points))")
        try intakeRequire(heard[0].error == nil, "the save was clean when the line was said")
        try intakeRequire(intake.state == .queued, "a countdown job waits held (\(String(describing: intake.state)))")
        try intakeRequire(intake.line == "\(id)번 받았어요 · 2초 뒤 시작해요" && heard[0].line == intake.line,
                    "the line names the saved id (\(intake.line))")
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0, "a held job is not sent during the countdown (\(client.submits))")
        model.callJobs.closePersistence()
        let reopened = try SwarmStore(directory: dir)
        try intakeRequire(try reopened.recover().contains { $0.id == id }, "the job is on disk")
        reopened.release()
        print("PASS: hold saves before the line")
    }

    do {
        let dir = try folder()
        let client = IntakeClient()
        let model = intakeModel(client)
        let store = try SwarmStore(directory: dir)
        if !store.migrationComplete { try store.migrate([]) }
        store.beforeWrite = { if $0 == .directorySync { throw IntakeFault() } }
        try model.callJobs.attach(store)
        var lines: [String] = []
        let intake = model.admitCallNewJob(try intakeSend(model, "부산 날씨 알아봐"), countdown: true, heardAt: Date()) { lines.append($0) }
        let id = try unwrapOrFail(intake.jobID, "the degraded add still has an id")
        try intakeRequire(lines.count == 1 && !lines[0].contains("받았어요"), "an unproven save never says 받았어요 (\(lines))")
        try await Task.sleep(for: .milliseconds(300))
        model.startHeldCallIntake(id)
        model.releaseNextJob()
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0, "a degraded save starts nothing (\(client.submits))")
        model.callJobs.closePersistence()
        let next = intakeModel(client)
        try next.callJobs.configurePersistence(directory: dir)
        next.resumeCallJobs()
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0 && next.callJobs.job(id)?.state == .cancelled,
                    "after a restart the held job is cancelled, not run (\(String(describing: next.callJobs.job(id)?.state)))")
        next.callJobs.closePersistence()
        print("PASS: degraded save says nothing taken and never starts")
    }

    do {
        let dir = try folder()
        let client = IntakeClient()
        let model = intakeModel(client)
        let store = try SwarmStore(directory: dir)
        if !store.migrationComplete { try store.migrate([]) }
        let fault = IntakeLog()
        store.beforeWrite = { point in
            guard fault.armed, point == .directorySync else { return }
            fault.armed = false
            throw IntakeFault()
        }
        try model.callJobs.attach(store)
        let id = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("목포 날씨 알아봐"), heardAt: Date()).jobID, "held")
        fault.armed = true
        try intakeRequire(!model.startHeldCallIntake(id), "an unproven release starts nothing")
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0, "nothing sent after an unproven release (\(client.submits))")
        model.callJobs.closePersistence()
        let next = intakeModel(client)
        try next.callJobs.configurePersistence(directory: dir)
        next.resumeCallJobs()
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0 && next.callJobs.job(id)?.state == .cancelled,
                          "after a restart the job is cancelled, not run (\(String(describing: next.callJobs.job(id)?.state)))")
        next.callJobs.closePersistence()
        print("PASS: unproven release never runs after a restart")
    }

    do {
        let dir = try folder()
        let client = IntakeClient()
        let model = intakeModel(client)
        let store = try SwarmStore(directory: dir)
        if !store.migrationComplete { try store.migrate([]) }
        let fault = IntakeLog()
        store.beforeWrite = { point in
            guard fault.armed, point == .directorySync else { return }
            fault.armed = false
            throw IntakeFault()
        }
        try model.callJobs.attach(store)
        fault.armed = true
        let intake = model.launchCallIntake(draft: try model.prepareCallJob("부산 날씨 알아봐"), heardAt: Date())
        let id = try unwrapOrFail(intake.jobID, "an immediate job whose save is unproven keeps its id (\(intake.line))")
        try intakeRequire(intake.line.contains("멈췄어요"), "the line says it stopped (\(intake.line))")
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0, "nothing sent after an unproven immediate save (\(client.submits))")
        model.callJobs.closePersistence()
        let next = intakeModel(client)
        try next.callJobs.configurePersistence(directory: dir)
        next.resumeCallJobs()
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0 && next.callJobs.job(id)?.state == .cancelled,
                          "after a restart the job it said stopped is cancelled, not run (\(String(describing: next.callJobs.job(id)?.state)), submits \(client.submits))")
        next.callJobs.closePersistence()
        print("PASS: an immediate job said to have stopped never runs after a restart")
    }

    do {
        let dir = try folder()
        let client = IntakeClient()
        let model = intakeModel(client)
        let store = try SwarmStore(directory: dir)
        if !store.migrationComplete { try store.migrate([]) }
        let fault = IntakeLog()
        store.beforeWrite = { point in
            guard fault.armed else { return }
            if point == .directorySync { fault.syncFailed = true; throw IntakeFault() }
            if point == .manifest, fault.syncFailed { fault.armed = false; throw IntakeFault() }
        }
        try model.callJobs.attach(store)
        fault.armed = true
        let intake = model.launchCallIntake(draft: try model.prepareCallJob("광주 날씨 알아봐"), heardAt: Date())
        try intakeRequire(intake.jobID != nil && !intake.line.contains("멈췄어요") && intake.line.contains("다시 열면 시작될 수 있어요"),
                          "a hold that could not be saved is not called stopped (\(intake.line))")
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0, "nothing sent in this run (\(client.submits))")
        model.callJobs.closePersistence()
        print("PASS: an unsaved hold says the job may start after a restart")
    }

    do {
        let dir = try folder()
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: dir)
        let id = try unwrapOrFail(model.admitCallNewJob(try intakeSend(model, "대구 날씨 알아봐"), countdown: true, heardAt: Date()) { _ in }.jobID,
                                  "held")
        model.callJobs.closePersistence()
        let next = intakeModel(client)
        try next.callJobs.configurePersistence(directory: dir)
        next.resumeCallJobs()
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(next.callJobs.job(id)?.state == .cancelled && client.submits == 0,
                    "a held job is cancelled at restart (\(String(describing: next.callJobs.job(id)?.state)), \(client.submits) submits)")
        next.callJobs.closePersistence()
        print("PASS: restart cancels held work")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let id = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("광주 날씨 알아봐"), heardAt: Date()).jobID, "held")
        model.startHeldCallIntake(id)
        try await intakeSettle("started") { client.submits == 1 }
        model.startHeldCallIntake(id)
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 1, "a second start is a no-op (\(client.submits))")
        model.callJobs.closePersistence()
        print("PASS: start sends once")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let id = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("인천 날씨 알아봐"), heardAt: Date()).jobID, "held")
        try intakeRequire(model.takeHeldCallIntake() == id, "take hands back the held id")
        model.dropHeldCallIntake()
        try intakeRequire(model.callJobs.job(id)?.state == .queued, "a taken job is not cancelled by a later drop")
        model.callJobs.closePersistence()
        print("PASS: take then drop keeps the job")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let id = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("울산 날씨 알아봐"), heardAt: Date()).jobID, "held")
        model.dropHeldCallIntake()
        try intakeRequire(model.callJobs.job(id)?.state == .cancelled && client.submits == 0, "undo cancels the held job")
        model.releaseNextJob()
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 0, "a cancelled held job never starts (\(client.submits))")
        model.callJobs.closePersistence()
        print("PASS: undo cancels")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let first = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("제주 날씨 알아봐"), heardAt: Date()).jobID, "first")
        let second = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("수원 날씨 알아봐"), heardAt: Date()).jobID, "second")
        try intakeRequire(model.callJobs.job(first)?.state == .cancelled, "the second hold cancels the first")
        model.startHeldCallIntake(first)
        model.startHeldCallIntake(second)
        try await intakeSettle("second started") { client.submits == 1 }
        try await Task.sleep(for: .milliseconds(300))
        try intakeRequire(client.submits == 1 && client.prompts.allSatisfy { $0.contains("수원") }, "only the second starts (\(client.prompts))")
        model.callJobs.closePersistence()
        print("PASS: a second hold replaces the first")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        _ = try unwrapOrFail(model.holdCallIntake(draft: try model.prepareCallJob("세종 날씨 알아봐"), heardAt: Date()).jobID, "held")
        let now = model.launchCallIntake(draft: try model.prepareCallJob("청주 날씨 알아봐"), heardAt: Date())
        try intakeRequire(now.state == .running && now.line.hasSuffix("· 시작해요"), "a held job leaves the lane free (\(now.line))")
        try await intakeSettle("immediate sent") { client.submits == 1 }
        model.callJobs.closePersistence()
        print("PASS: held does not block an immediate job")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let send = try intakeSend(model, "전주 날씨 알아봐")
        model.callJobs.closePersistence()
        let count = model.callJobs.jobs.count
        var lines: [String] = []
        let intake = model.admitCallNewJob(send, countdown: true, heardAt: Date()) { lines.append($0) }
        try intakeRequire(intake.jobID == nil && intake.state == nil, "nothing saved, no id")
        try intakeRequire(lines.count == 1 && !lines[0].contains("받았어요"), "said once, never 받았어요 (\(lines))")
        try intakeRequire(model.callJobs.jobs.count == count, "no new job in memory")
        print("PASS: closed store refuses")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        let intake = model.admitCallNewJob(try intakeSend(model, "포항 날씨 알아봐"), countdown: true, heardAt: Date()) { _ in }
        let id = try unwrapOrFail(intake.jobID, "held in memory")
        try intakeRequire(!intake.line.contains("받았어요") && intake.line.contains("\(id)번"), "no store: never 받았어요 (\(intake.line))")
        model.startHeldCallIntake(id)
        try await intakeSettle("no-store start") { client.submits == 1 }
        print("PASS: no store holds without saying 받았어요")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let key = "sk-" + "proj-" + String(repeating: "A1b2C3d4", count: 5)
        let text = "이 키로 날씨 알아봐 \(key)"
        try intakeRequire(SecretText.scrub(text) != text, "the sample holds a key")
        let intake = model.admitCallNewJob(try intakeSend(model, text), countdown: true, heardAt: Date()) { _ in }
        let id = try unwrapOrFail(intake.jobID, "the refused job has an id")
        try intakeRequire(intake.state == .failed && intake.line == model.callJobs.job(id)?.summary, "secret: its summary (\(intake.line))")
        model.callJobs.closePersistence()
        print("PASS: secret text fails with its summary")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        let free = model.admitCallNewJob(try intakeSend(model, "강릉 날씨 알아봐"), countdown: false, heardAt: Date()) { _ in }
        try intakeRequire(free.state == .running && free.line == "\(free.jobID ?? "?")번 받았어요 · 시작해요", "free lane (\(free.line))")
        for index in 1..<CallJobPool.cap(.research) {
            _ = model.launchCallIntake(draft: try model.prepareCallJob("날씨 \(index) 알아봐"), heardAt: Date())
        }
        let full = model.admitCallNewJob(try intakeSend(model, "속초 날씨 알아봐"), countdown: false, heardAt: Date()) { _ in }
        try intakeRequire(full.state == .queued && full.line == "\(full.jobID ?? "?")번 받았어요 · 앞 일이 끝나면 시작해요", "full lane (\(full.line))")
        model.callJobs.closePersistence()
        print("PASS: immediate lines")
    }

    do {
        let client = IntakeClient()
        let model = intakeModel(client)
        try model.callJobs.configurePersistence(directory: try folder())
        var rounds: [Int] = []
        while rounds.count < 3, rounds.last.map({ $0 > 1200 }) ?? true {
            var samples: [Double] = []
            for index in 0..<50 {
                let send = try intakeSend(model, "\(rounds.count)-\(index)번째 날씨 알아봐")
                let heardAt = Date()
                let intake = model.admitCallNewJob(send, countdown: true, heardAt: heardAt) { _ in }
                samples.append(Date().timeIntervalSince(heardAt) * 1000)
                _ = try unwrapOrFail(intake.jobID, "hold \(index)")
                model.dropHeldCallIntake()
            }
            rounds.append(Int(samples.sorted()[47].rounded()))
            print("intake p95 \(rounds.last!) ms")
        }
        try intakeRequire(rounds.last! <= 1200, "intake p95 \(rounds.map { "\($0) ms" }.joined(separator: ", ")) is within 1200 ms")
        model.callJobs.closePersistence()
        print("PASS: intake p95")
    }
    print("CALL_INTAKE_OK")
}

@MainActor
private func intakeModel(_ client: IntakeClient) -> DarvisViewModel {
    let model = DarvisViewModel(client: client)
    model.isDemo = false
    model.isConnected = true
    return model
}

@MainActor
private func intakeSend(_ model: DarvisViewModel, _ text: String) throws -> CallVisibleSend {
    let draft = try model.prepareCallJob(text)
    var send = CallVisible.makeSend(kind: .newJob(text), jobs: [], nextID: model.callJobs.nextSpokenID, say: "알아볼게요", draft: draft)
    send.kind = .newJob(text)
    return send
}

@MainActor
private func intakeSettle(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("call intake did not settle: \(label)")
}

private struct IntakeFault: Error {}

private func intakeRequire(_ value: Bool, _ label: String) throws {
    guard value else { throw CheckError.failed(label) }
}

private final class IntakeLog: @unchecked Sendable {
    var points: [SwarmStore.WritePoint] = []
    var armed = false
    var syncFailed = false
}

@MainActor
private final class IntakeClient: DarvisClient {
    var submits = 0
    var prompts: [String] = []

    func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        submits += 1
        prompts.append(request.prompt)
        return TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                          target: "Darvis", status: .running)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        submits += 1
        prompts.append(text)
        return TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
    }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        TaskRecord(id: id, kind: .conversation, title: "cancelled", prompt: "", target: "Darvis", status: .cancelled)
    }
}
