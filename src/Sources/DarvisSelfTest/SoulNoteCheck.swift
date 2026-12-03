import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func soulNoteCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-soul-note-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); DarvisSoul.setFolderForTesting(nil) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        DarvisSoul.setFolderForTesting(support)
        let soulFile = support.appendingPathComponent("soul.md")
        try "# soul\n처음 성격\n".write(to: soulFile, atomically: true, encoding: .utf8)
        let block = DarvisSoul.filesBlock()
        try require(DarvisSoul.changedFiles(sent: nil, current: block) == nil && DarvisSoul.changedFiles(sent: block, current: block) == nil,
                    "no field without a receipt or without a change")

        let bin = root.appendingPathComponent("fake-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("claude")
        try fakeClaude.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let conversation = ClaudeConversation(executable: script, tools: ConversationTools(memory: ConversationMemory(directory: root)),
                                              workingDirectory: root.appendingPathComponent("work", isDirectory: true), timeout: .seconds(20),
                                              logDirectory: root.appendingPathComponent("logs", isDirectory: true))
        func stdin(_ n: Int) throws -> String { try String(contentsOf: bin.appendingPathComponent("stdin-\(n)"), encoding: .utf8) }
        let chain = UUID()
        _ = try await conversation.turn(chain: chain, prompt: "하나", history: [], onDelta: { _ in })
        let canary = "api_key=demo_canary_" + "12345abcdef"
        try "# soul\n바뀐 성격\n\(canary)\n".write(to: soulFile, atomically: true, encoding: .utf8)
        _ = try await conversation.turn(chain: chain, prompt: "둘", history: [], onDelta: { _ in })
        _ = try await conversation.turn(chain: chain, prompt: "셋", history: [], onDelta: { _ in })
        _ = try await conversation.turn(chain: UUID(), prompt: "새 대화", history: [], onDelta: { _ in })
        try require(!(try stdin(0)).contains("성격"), "Claude: the first turn has the files in the system prompt only")
        try require((try stdin(1)).contains("바뀐 성격") && (try stdin(1)).contains(#""soul":"#), "Claude: the turn after an edit carries the new text")
        try require(!(try stdin(1)).contains("demo_canary_12345abcdef"), "Claude: a key in the file is cut before it is sent")
        try require(!(try stdin(2)).contains("성격") && !(try stdin(3)).contains("성격"),
                    "Claude: once only, and a new conversation reads the files fresh")
        try require(ClaudeConversation.developerInstructions.contains(DarvisSoul.turnGlossary), "Claude: the instructions say what soul means")

        try "# soul\n처음 성격\n".write(to: soulFile, atomically: true, encoding: .utf8)
        let lunaRoot = root.appendingPathComponent("luna", isDirectory: true)
        try FileManager.default.createDirectory(at: lunaRoot, withIntermediateDirectories: true)
        let log = lunaRoot.appendingPathComponent("turns.log")
        let server = CodexConversationServer(executable: try fakeMemoryLuna(root: lunaRoot, log: log),
                                             tools: ConversationTools(memory: ConversationMemory(directory: lunaRoot)))
        let lunaChain = UUID()
        do {
            _ = try await server.turn(chain: lunaChain, prompt: "하나", history: [], effort: "low", onDelta: { _ in })
            try "# soul\n바뀐 성격\n".write(to: soulFile, atomically: true, encoding: .utf8)
            _ = try await server.turn(chain: lunaChain, prompt: "둘", history: [], effort: "low", onDelta: { _ in })
            _ = try await server.turn(chain: lunaChain, prompt: "셋", history: [], effort: "low", onDelta: { _ in })
        } catch { await server.stop(); throw error }
        await server.stop()
        let entries = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let turns = entries.filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
        let threads = entries.filter { $0["kind"] as? String == "thread" }.compactMap { $0["value"] as? [String: Any] }
        try require(turns.count == 3 && turns[0]["soul"] == nil && (turns[1]["soul"] as? String)?.contains("바뀐 성격") == true
                    && turns[2]["soul"] == nil, "ChatGPT: the turn after an edit carries the new text, once")
        try require(threads.allSatisfy { (($0["developerInstructions"] as? String) ?? "").contains(DarvisSoul.turnGlossary) },
                    "ChatGPT: the thread instructions say what soul means")
        print("SOUL_NOTE_OK")
    }
}
