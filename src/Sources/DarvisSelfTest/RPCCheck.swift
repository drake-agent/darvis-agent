import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func rpcCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-rpc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [directory], approvalDirectory: directory)
        let request = TaskRequest(kind: .launchApp, prompt: "메모 열어", target: "Notes")
        let original = try await store.submit(request)
        _ = try await store.update(original.id, generation: 0, status: .completed, result: "Synthetic result; nothing launched")
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Synthetic RPC") { try await HostRPC.handle($0, client: host) }
        do {
            let client = RemoteClient(endpoint: endpoint)
            try require(try await client.info().projectPath == directory.path, "authenticated info exposes Mac-selected project")
            let replay = try await client.submit(request)
            try require(replay.id == original.id && replay.status == .completed, "remote replay returns original task without execution")
            let listed = try await client.listTasks()
            try require(listed.count == 1 && listed[0].prompt == request.prompt && listed[0].result != nil, "remote history retains exact prompt and full result")
            let denied = TaskRequest(kind: .codex, prompt: "synthetic request", projectPath: "/unapproved")
            do { _ = try await client.submit(denied); throw CheckError.failed("unapproved project accepted") }
            catch is CheckError { throw CheckError.failed("unapproved project accepted") }
            catch {}
            let deniedApp = TaskRequest(kind: .launchApp, prompt: "synthetic", target: "Notes; command")
            do { _ = try await client.submit(deniedApp); throw CheckError.failed("unapproved app accepted") }
            catch is CheckError { throw CheckError.failed("unapproved app accepted") }
            catch {}
            try require(await store.all().count == 1, "unapproved project and app cause no task dispatch")
            let malformed = try await PairedTransport.request(Data("not-json".utf8), endpoint: endpoint)
            guard case .failure = try JSONDecoder().decode(HostReply.self, from: malformed) else { throw CheckError.failed("malformed RPC accepted") }
            print("PASS: malformed RPC fails closed")
            let parent = try await store.submit(.init(kind: .codex, prompt: "parent", target: "Codex", projectPath: directory.path))
            _ = try await store.update(parent.id, generation: 0, status: .completed, threadID: "synthetic-thread")
            let next = TaskRequest(kind: .codex, prompt: "follow-up", target: "Codex", projectPath: directory.path, parentTaskID: parent.id)
            let follow = try await store.submit(next)
            _ = try await store.update(follow.id, generation: 0, status: .completed, result: "Synthetic follow-up result")
            let repeated = try await client.followUp(parent.id, text: next.prompt, requestID: next.requestID)
            try require(repeated.id == follow.id, "follow-up retry uses durable request identity")
            let differentParent = try await store.submit(.init(kind: .codex, prompt: "other parent", target: "Codex", projectPath: directory.path))
            _ = try await store.update(differentParent.id, generation: 0, status: .completed, threadID: "other-thread")
            do { _ = try await client.followUp(differentParent.id, text: next.prompt, requestID: next.requestID); throw CheckError.failed("follow-up rebind accepted") }
            catch is CheckError { throw CheckError.failed("follow-up rebind accepted") }
            catch { print("PASS: follow-up request cannot be rebound to another parent") }
            await listener.stop()
        } catch { await listener.stop(); throw error }
        try await taskSnapshotCheck()
        print("DARVIS_RPC_OK")
    }
}
