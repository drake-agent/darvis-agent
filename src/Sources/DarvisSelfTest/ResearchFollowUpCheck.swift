import Foundation
import os
import DarvisCore
import DarvisHost

extension SelfTest {
    static func researchFollowUpLiveCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-followup-live-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let unwritten = OSAllocatedUnfairLock(initialState: [String]())
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], research: .init(diagnostics: { stage, output in
            do { try Data(output.utf8).write(to: root.appendingPathComponent("\(UUID().uuidString)-\(stage).json"), options: .withoutOverwriting) }
            catch { unwritten.withLock { $0.append("\(stage): \(error.localizedDescription)") } }
        }), approvalDirectory: root)
        print("EVIDENCE_STORE \(root.path)")
        let parent = try await host.submit(.init(kind: .research, prompt: "로지텍 MX Keys Mini와 키크론 K3 검색해서 비교해 줘", target: "공개 웹"))
        let completed = try await liveResearchResult(store, host: host, id: parent.id)
        let follow = try await host.followUp(parent.id, text: "두 번째 제품의 연결 방식을 더 알아봐", requestID: UUID())
        let answer = try await liveResearchResult(store, host: host, id: follow.id)
        try require(answer.research?.isFollowUp == true && answer.research?.candidates.count == 1 &&
                    answer.research?.candidates.first?.name == completed.research?.candidates[1].name, "real follow-up answers the displayed second product")
        try require(await store.get(parent.id) == completed, "real parent remains unchanged")
        let failedWrites = unwritten.withLock { $0 }
        try require(failedWrites.isEmpty, "every diagnostics file was written (\(failedWrites))")
        print("DARVIS_RESEARCH_FOLLOWUP_LIVE_OK")
    }

    private static func liveResearchResult(_ store: TaskStore, host: HostClient, id: UUID) async throws -> TaskRecord {
        var progress = ""
        for _ in 0..<1800 {
            guard let task = await store.get(id) else { throw CheckError.failed("lost task") }
            if task.progress != progress { print("PROGRESS \(task.progress)"); progress = task.progress }
            if task.status.isTerminal {
                if let error = task.error { print("ERROR \(error)") }
                try require(task.status == .completed && task.research?.isComplete == true, "real grounded research completed")
                print("ELAPSED_SECONDS \(task.updatedAt.timeIntervalSince(task.createdAt))")
                print("SUMMARY \(task.research?.summary ?? "missing")")
                for source in task.research!.candidates { print("SOURCE \(source.name) \(source.sourceURL)") }
                return task
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        _ = try await host.cancel(id)
        throw CheckError.failed("live follow-up timeout")
    }

    static func researchFollowUpCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-followup-check-\(UUID().uuidString)")
        let draft = try ResearchDraft.decode(researchJSON)
        let report = try await ResearchVerifier.verify(draft) { .init(title: "Synthetic source", sourceURL: $0, text: "Quiet keys. Bluetooth connection.") }
        let plan = try LocalResearch.followUpPlan(#"{"indices":[1],"topic":"connectivity"}"#, candidates: report.candidates)
        try require(plan.names == [report.candidates[1].name], "candidate index binds to the displayed second item")
        for invalid in [#"{"indices":[99],"topic":"x"}"#, #"{"indices":[true],"topic":"x"}"#, #"{"indices":[0,0],"topic":"x"}"#, #"{"indices":[],"topic":""}"#] {
            do { _ = try LocalResearch.followUpPlan(invalid, candidates: report.candidates); throw CheckError.failed("invalid selection accepted") }
            catch is DarvisError { }
        }
        for mode in ["full", "grounding-repair", "grounding-reject", "grounding-invalid", "ambiguous", "outside", "cancel-follow-plan", "cancel-grounding"] {
            let directory = root.appendingPathComponent(mode)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let executable = directory.appendingPathComponent("model.py")
            try Data(localModelFixture.replacingOccurrences(of: "__REPORT__", with: researchJSON).utf8).write(to: executable)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [executable.path, directory.path, mode]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run()
            defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
            let portFile = directory.appendingPathComponent("port")
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: portFile.path) { try await Task.sleep(for: .milliseconds(20)) }
            let port = Int(try String(contentsOf: portFile, encoding: .utf8))!
            let probe = FollowUpSearches()
            let research = LocalResearch(model: .init(port: port), search: { query in
                await probe.append(query)
                return [.init(title: "Beta", url: URL(string: "https://example.com/b")!)]
            }, read: { .init(title: "Beta", sourceURL: $0, text: "Quiet keys. Bluetooth connection.") })
            let store = try TaskStore(directory: directory.appendingPathComponent("store"))
            let seed = try await store.submit(.init(kind: .research, prompt: "research Alpha Beta", target: "공개 웹"))
            let parent = try await store.update(seed.id, generation: 0, status: .completed, research: report)
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], research: research, approvalDirectory: directory.appendingPathComponent("store"))
            let listener = PairedListener()
            let endpoint = try await startOnFreePort(listener, name: "Follow-up check") { try await HostRPC.handle($0, client: host) }
            do {
                let remote = RemoteClient(endpoint: endpoint)
                let id = UUID(), question = "두 번째 제품의 연결 방식을 더 알아봐"
                let task = try await remote.followUp(parent.id, text: question, requestID: id)
                try require(try await remote.followUp(parent.id, text: question, requestID: id).id == task.id, "\(mode): repeated follow-up stays one task")
                do { _ = try await host.followUp(parent.id, text: "changed", requestID: id); throw CheckError.failed("changed replay accepted") }
                catch DarvisError.replayConflict { }
                do { _ = try await host.followUp(task.id, text: "premature", requestID: UUID()); throw CheckError.failed("unfinished follow-up accepted") }
                catch is DarvisError { }
                if mode.hasPrefix("cancel-") {
                    let marker = directory.appendingPathComponent(mode == "cancel-grounding" ? "grounding-count" : "follow-planning")
                    for _ in 0..<300 where !FileManager.default.fileExists(atPath: marker.path) { try await Task.sleep(for: .milliseconds(10)) }
                    try require(FileManager.default.fileExists(atPath: marker.path), "cancellation reached requested phase")
                    if mode == "cancel-grounding" {
                        let busy = try await host.followUp(parent.id, text: "두 제품 연결 비교", requestID: UUID())
                        let blocked = try await inputRecord(store, id: busy.id) { $0.status.isTerminal }
                        try require(blocked.status == .failed, "busy follow-up rejects concurrent model use")
                    }
                    _ = try await remote.cancel(task.id)
                    try await Task.sleep(for: .milliseconds(1100))
                }
                let final = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
                try require(await store.get(parent.id) == parent, "\(mode): parent report stays immutable")
                if ["full", "grounding-repair"].contains(mode) {
                    try require(final.status == .completed && final.canFollowUp && final.research?.candidates.count == 1 && final.research?.isFollowUp == true,
                                "\(mode): one-candidate answer completes without Codex")
                    try require(final.research?.candidates.first?.name == report.candidates[1].name && final.parentTaskID == parent.id, "answer preserves selected product and parent")
                    try require(final.research?.caveats.count == 1 && final.research?.caveats.first?.contains("검증하지 않았어요") == true, "model commerce assurance cannot replace fixed caveat")
                    try require(try await remote.listTasks().first(where: { $0.id == task.id })?.research == final.research, "follow-up result crosses encrypted phone transport")
                    if mode == "grounding-repair" {
                        try require(try String(contentsOf: directory.appendingPathComponent("grounding-count"), encoding: .utf8) == "2", "unsupported draft gets exactly one rewrite")
                        try require(await probe.values.count == 1, "rewrite does not repeat web searches")
                    } else {
                        let restored = try TaskStore(directory: directory.appendingPathComponent("store"))
                        let reloaded = HostClient(store: restored, codexExecutable: nil, allowedProjects: [], research: research, approvalDirectory: directory.appendingPathComponent("store"))
                        let next = try await reloaded.followUp(final.id, text: "그 제품 연결 방식도 설명해 줘", requestID: UUID())
                        let end = try await inputRecord(restored, id: next.id) { $0.status.isTerminal }
                        try require(end.status == .completed && end.parentTaskID == final.id, "follow-up after restart stays in the same chain")
                    }
                } else {
                    try require(final.status == (mode.hasPrefix("cancel-") ? .cancelled : .failed) && final.research == nil, "\(mode): no unsupported or late answer")
                }
                if ["ambiguous", "outside"].contains(mode) { try require(await probe.values.isEmpty, "invalid selection stops before browsing") }
                try require(await probe.values.allSatisfy { $0.hasPrefix(report.candidates[1].name) }, "only the selected product is searched")
                await listener.stop()
            } catch {
                for active in await store.all() where !active.status.isTerminal { _ = try? await host.cancel(active.id) }
                await listener.stop(); throw error
            }
        }
        print("DARVIS_RESEARCH_FOLLOWUP_OK")
    }
}

private actor FollowUpSearches {
    var values: [String] = []
    func append(_ value: String) { values.append(value) }
}
