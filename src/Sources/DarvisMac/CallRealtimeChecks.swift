import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func checkCallRealtime() async throws {
    func expect(_ value: Bool, _ note: String) throws {
        guard value else { throw CallRealtimeCheckFailure(note: note) }
        print("PASS: \(note)")
    }
    UserDefaults.standard.register(defaults: [CallMode.enabledKey: true, AgentWork.enabledKey: false])
    try expect(CallMode.isEnabled(), "통화 창 is on for this run (registration default)")
    let model = DarvisViewModel()
    model.loadPreview("conversation-context")
    let notch = NotchPanelController()
    notch.configure(model: model, forceReduceMotion: true)
    notch.show(activate: false)
    let controller = CallWindowController.shared
    controller.configure(model: model, notch: notch)
    defer {
        controller.liveCheckRealtimeKey = nil
        controller.liveCheckRealtimeConnect = nil
        notch.hide()
    }
    func waitClosed() async throws {
        for _ in 0..<40 where controller.isOpen || notch.coveredByCall { try await Task.sleep(for: .milliseconds(100)) }
    }

    controller.liveCheckRealtimeKey = { "test-key-not-real" }
    controller.liveCheckRealtimeConnect = { _ in
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<any XAIRealtimeSocket, Error>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { done.resume(throwing: XAIRealtimeFailure.http(403)) }
        }
    }
    controller.open()
    try await Task.sleep(for: .milliseconds(300))
    let old = controller.realtime
    try expect(controller.isOpen && controller.state.realtime == .connecting, "first call connecting (refusal delayed 1.5 s)")
    controller.close()
    try await waitClosed()
    try expect(!controller.isOpen && controller.state.realtime == .off && old?.state == .off, "closed during the handshake: old session off")
    controller.liveCheckRealtimeKey = { nil }
    controller.liveCheckRealtimeConnect = nil
    controller.open()
    try await Task.sleep(for: .milliseconds(1_800))
    try expect(old?.state == .off, "late HTTP 403 after close leaves the old session off (was \(String(describing: old?.state)))")
    try expect(controller.isOpen && controller.state.realtime == .needsKey,
               "reopened call keeps its own state needsKey (was \(controller.state.realtime))")

    UserDefaults.standard.register(defaults: [AddresseeSettings.enabledKey: true])
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
    try expect(!controller.state.showsHeard,
               "a setting change during the realtime call keeps the 들은 말 column off (addressee \(AddresseeSettings.isEnabled()), showsHeard \(controller.state.showsHeard))")

    try expect(notch.coveredByCall, "the open call covers the notch")
    guard let open = controller.state.onOpenVoiceSettings else { throw CallRealtimeCheckFailure(note: "no 설정 열기 action") }
    open()
    try await waitClosed()
    try await Task.sleep(for: .milliseconds(400))
    try expect(!controller.isOpen, "설정 열기 ends the call")
    try expect(!notch.coveredByCall && notch.isVisible && notch.isExpanded,
               "notch uncovered, visible and expanded (covered=\(notch.coveredByCall), visible=\(notch.isVisible), expanded=\(notch.isExpanded))")
    try expect(model.showSettings && model.requestedSettingsPage == "음성",
               "Settings open on 음성 (showSettings=\(model.showSettings), page=\(model.requestedSettingsPage ?? "nil"))")
    try expect(model.callResultToRealtime == nil, "a call that never went live leaves job results with Darvis's own voice")

    let names = RealtimeCallTools.definitions.compactMap { $0["name"] as? String }
    try expect(names == ["darvis_task", "darvis_jobs", "darvis_steer", "darvis_cancel"]
               && RealtimeCallTools.definitions.allSatisfy { ($0["parameters"] as? [String: Any])?["type"] as? String == "object" },
               "four realtime tool definitions with object parameters")
    let tools = RealtimeCallTools(model: model)
    let empty = await tools.run("darvis_task", #"{"request":"  "}"#)
    let badJSON = await tools.run("darvis_task", "not json")
    let noJob = await tools.run("darvis_cancel", #"{"job":"99"}"#)
    let noSteer = await tools.run("darvis_steer", #"{"job":"99","text":"x"}"#)
    let unknown = await tools.run("rm_rf", "{}")
    try expect(empty.contains("비어") && badJSON.contains("비어") && noJob.contains("99번") && noSteer.contains("99번") && unknown.contains("모르는"),
               "empty or broken requests, unknown jobs and unknown tools come back as plain sentences")
    let leaked = RealtimeCallTools.output(id: "2", state: .done, text: "결과 Authorization: Bearer sk-abcdefghijklmnopqrstuvwxyz0123 끝")
    try expect(leaked.hasPrefix("2번 결과: ") && !leaked.contains("sk-abcdefghijklmnopqrstuvwxyz0123")
               && RealtimeCallTools.output(id: "3", state: .needsApproval, text: "").contains("화면")
               && RealtimeCallTools.output(id: "4", state: .done, text: String(repeating: "가", count: 5_000)).count < 1_600,
               "tool output: secrets scrubbed, approvals point to Darvis's screen, long results cut")
    print("DARVIS_CALL_REALTIME_CHECK_OK")
}

struct CallRealtimeCheckFailure: Error, CustomStringConvertible {
    let note: String
    var description: String { "call realtime check: " + note }
}

@MainActor
func checkCallSteer() async throws {
    func expect(_ value: Bool, _ note: String) throws {
        guard value else { throw CallRealtimeCheckFailure(note: note) }
        print("PASS: \(note)")
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-steer-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = DarvisViewModel(speech: ScriptedSpeechInput())
    try model.callJobs.attach(try SwarmStore(directory: root))
    let tools = RealtimeCallTools(model: model)
    func steer(_ id: String, _ text: String, tools: RealtimeCallTools) async -> String {
        let args = (try? JSONSerialization.data(withJSONObject: ["job": id, "text": text])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return await tools.run("darvis_steer", args)
    }
    func steer(_ id: String, _ text: String) async -> String { await steer(id, text, tools: tools) }
    let job = model.callJobs.add(text: "서울 날씨 알려 줘", destination: .research)
    model.callJobs.bind(id: job.id, taskID: UUID(), requestID: UUID())
    try expect(job.id == "1" && model.callJobs.job("1")?.state == .running, "fixture: call job 1 is running")

    var drained = ""
    _ = try await model.callJobs.withMigrationDrain { _ in
        drained = await steer("1", "서울 대신 부산으로 바꿔 줘")
        return true
    }
    try expect(model.callJobs.job("1")?.steerText == nil, "drain: no steer saved for job 1")
    try expect(!drained.isEmpty && !drained.contains("전했어요"), "drain: the answer says it was not passed on (\(drained))")

    let secret = "sk-" + String(repeating: "x", count: 24)
    let refused = await steer("1", "이 키로 해 줘 \(secret)")
    try expect(model.callJobs.job("1")?.steerText == nil, "secret: no steer saved for job 1")
    try expect(!refused.isEmpty && !refused.contains("전했어요") && !refused.contains(secret),
               "secret: the answer says it was not passed on and holds no key (\(refused))")

    let busy = model.callJobs.add(text: "부산 맛집 찾아 줘", steerable: false, destination: .research)
    model.callJobs.bind(id: busy.id, taskID: UUID(), requestID: UUID())
    let waited = await steer(busy.id, "해운대 근처로 좁혀 줘")
    try expect(model.callJobs.job(busy.id)?.steerText == nil, "must wait: no steer saved for job \(busy.id)")
    try expect(!waited.isEmpty && !waited.contains("전했어요"), "must wait: the answer says it was not passed on (\(waited))")

    let taken = await steer("1", "서울 대신 부산으로 바꿔 줘")
    try expect(model.callJobs.job("1")?.steerText == "서울 대신 부산으로 바꿔 줘" && taken == "1번에 전했어요.",
               "accepted: steer saved and the answer is 1번에 전했어요. (\(taken))")

    func failingFixture(at point: SwarmStore.WritePoint) throws -> (DarvisViewModel, RealtimeCallTools, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-steer-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            let model = DarvisViewModel(speech: ScriptedSpeechInput())
            let store = try SwarmStore(directory: root)
            try model.callJobs.attach(store)
            let job = model.callJobs.add(text: "서울 날씨 알려 줘", destination: .research)
            model.callJobs.bind(id: job.id, taskID: UUID(), requestID: UUID())
            guard job.id == "1", model.callJobs.job("1")?.state == .running else {
                throw CallRealtimeCheckFailure(note: "fixture \(point): call job 1 is running")
            }
            store.beforeWrite = { if $0 == point { throw SwarmStore.Failure.write } }
            return (model, RealtimeCallTools(model: model), root)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    let degradedNotice = "변경은 저장됐지만 저장소 점검이 필요해요. 실행을 멈췄어요." // copy:fixture

    let (cleanupModel, cleanupTools, cleanupRoot) = try failingFixture(at: .cleanup)
    defer { try? FileManager.default.removeItem(at: cleanupRoot) }
    let cleanup = await steer("1", "서울 대신 부산으로 바꿔 줘", tools: cleanupTools)
    try expect(cleanup.contains("저장됐지만") && cleanup.contains("점검") && cleanup.contains("전하지 못했어요")
               && !cleanup.contains("전했어요") && !cleanup.contains("저장하지 못해"),
               "degraded (.cleanup): the answer says it was saved but not passed on (\(cleanup))")
    try expect(cleanupModel.callJobs.job("1")?.steerText == "서울 대신 부산으로 바꿔 줘"
               && cleanupModel.callJobs.persistenceError == degradedNotice,
               "degraded (.cleanup): steer kept for job 1 and the store asks for a check")

    let (syncModel, syncTools, syncRoot) = try failingFixture(at: .directorySync)
    defer { try? FileManager.default.removeItem(at: syncRoot) }
    let synced = await steer("1", "서울 대신 부산으로 바꿔 줘", tools: syncTools)
    try expect(synced.contains("저장됐지만") && synced.contains("점검") && synced.contains("전하지 못했어요")
               && !synced.contains("전했어요") && !synced.contains("저장하지 못해"),
               "degraded (.directorySync): the answer says it was saved but not passed on (\(synced))")
    try expect(syncModel.callJobs.job("1")?.steerText == "서울 대신 부산으로 바꿔 줘"
               && syncModel.callJobs.persistenceError == degradedNotice,
               "degraded (.directorySync): steer kept for job 1 and the store asks for a check")

    let (manifestModel, manifestTools, manifestRoot) = try failingFixture(at: .manifest)
    defer { try? FileManager.default.removeItem(at: manifestRoot) }
    let unsaved = await steer("1", "서울 대신 부산으로 바꿔 줘", tools: manifestTools)
    try expect(unsaved.contains("저장하지 못해") && unsaved.contains("전하지 못했어요")
               && !unsaved.contains("저장됐지만") && !unsaved.contains("전했어요"),
               "not saved (.manifest): the answer says it was not saved (\(unsaved))")
    try expect(manifestModel.callJobs.job("1")?.steerText == nil, "not saved (.manifest): no steer kept for job 1")

    let again = await steer("1", "부산 대신 대구로 바꿔 줘", tools: cleanupTools)
    try expect(again.contains("저장하지 못해") && !again.contains("저장됐지만"),
               "already degraded: the answer says it was not saved (\(again))")
    try expect(cleanupModel.callJobs.job("1")?.steerText == "서울 대신 부산으로 바꿔 줘",
               "already degraded: job 1 keeps the earlier steer")
    print("DARVIS_CALL_STEER_CHECK_OK")
}
