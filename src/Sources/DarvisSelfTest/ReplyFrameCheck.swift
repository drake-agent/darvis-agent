import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func replyFrameCheck() async throws {
        let chunk = String(repeating: "x", count: 4_000_000)
        var fat = TaskRecord(kind: .conversation, title: "fat", prompt: "fat-prompt", target: "Darvis")
        fat.result = chunk
        fat.messages = [.init(role: .assistant, text: chunk)]
        let small = TaskRecord(kind: .conversation, title: "small", prompt: "small-prompt", target: "Darvis")
        let page = try await TaskListSnapshots().start([small, fat])
        let snapshot = try JSONEncoder().encode(HostReply.taskSnapshot(page))
        try require(snapshot.count <= PairedTransport.maxReplyBytes, "snapshot page fits the reply frame (\(snapshot.count))")
        try require(page.records.contains { $0.prompt == "small-prompt" }, "a small task is still listed beside an oversized one")
        try require(!String(decoding: snapshot, as: UTF8.self).contains(chunk), "the oversized body is not in the snapshot")
        let taskWire = try ReplyFrame.data(.task(fat))
        try require(taskWire.count <= PairedTransport.maxReplyBytes && !String(decoding: taskWire, as: UTF8.self).contains(chunk),
                    "a single-record reply is shrunk under the frame (\(taskWire.count))")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-reply-frame-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [root], approvalDirectory: root)
        _ = try await store.submit(.init(kind: .conversation, prompt: "small-prompt", target: "Darvis"))
        var stored = try await store.submit(.init(kind: .conversation, prompt: "fat-prompt", target: "Darvis"))
        let piece = String(repeating: "y", count: 900_000)
        for _ in 0..<5 {
            stored = try await store.update(stored.id, generation: stored.generation, status: .running, message: .init(role: .assistant, text: piece))
        }
        let listed = try await HostRPC.handle(try JSONEncoder().encode(HostCall.listIncludingConversations(offset: 0)), client: host)
        try require(listed.count <= PairedTransport.maxReplyBytes, "the list reply fits (\(listed.count))")
        let text = String(decoding: listed, as: UTF8.self)
        try require(text.contains("small-prompt") && !text.contains(piece), "the list keeps the small task and drops the oversized body")
        guard case .tasks = try JSONDecoder().decode(HostReply.self, from: listed) else { throw CheckError.failed("list reply decoded") }
        print("REPLY_FRAME_OK")
    }
}
