import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func lunaToolsRanCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-luna-tools-ran-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = ConversationTools(memory: ConversationMemory(directory: root))

        let ranServer = CodexConversationServer(executable: try lunaToolsRanFake(root, mode: "tool"), tools: tools, logDirectory: root)
        let replays = LunaToolsRanFallbacks()
        do {
            _ = try await ConversationFallback.primaryFirst(onDelta: { _ in }, primary: { onDelta in
                try await ranServer.turn(chain: UUID(), prompt: "12 곱하기 3 계산해 줘", history: [], effort: "low", onDelta: onDelta)
            }, fallback: { _ in await replays.add(); return "다른 엔진 답" })
            await ranServer.stop()
            throw CheckError.failed("luna tools ran: a failed turn after a tool ended without an error")
        } catch let error as ConversationToolsRan {
            await ranServer.stop()
            let replaysAfterTool = await replays.count
            try require(replaysAfterTool == 0, "luna tools ran: the fallback engine does not replay a turn whose tool ran (\(error.underlying))")
        } catch let error as CheckError {
            throw error
        } catch {
            await ranServer.stop()
            throw CheckError.failed("luna tools ran: a failed turn after a tool is ConversationToolsRan, got \(error)")
        }

        let plainServer = CodexConversationServer(executable: try lunaToolsRanFake(root, mode: "plain"), tools: tools, logDirectory: root)
        let answer = try await ConversationFallback.primaryFirst(onDelta: { _ in }, primary: { onDelta in
            try await plainServer.turn(chain: UUID(), prompt: "안녕", history: [], effort: "low", onDelta: onDelta)
        }, fallback: { _ in await replays.add(); return "다른 엔진 답" })
        await plainServer.stop()
        let replayCount = await replays.count
        try require(answer == "다른 엔진 답" && replayCount == 1, "luna tools ran: a failure before any tool still falls back")
        print("PASS luna tools ran: a ChatGPT failure after a tool is not replayed; before any tool it falls back")
    }

    private static func lunaToolsRanFake(_ root: URL, mode: String) throws -> URL {
        let script = root.appendingPathComponent("fake-luna-\(mode)")
        let source = #"""
        #!/usr/bin/python3
        import json, sys
        MODE = "MODEVALUE"
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        thread, turns, waiting = "fake-thread", 0, {}
        def failed(turn): out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": turn, "status": "failed"}}})
        while True:
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            value = json.loads(line)
            method = value.get("method")
            if method == "initialized": continue
            if "id" in value and "method" not in value:
                turn = waiting.pop(value["id"], None)
                if turn: failed(turn)
                continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}, {"reasoningEffort": "max"}]}]}
            elif method == "thread/start": result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": thread}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start":
                turns += 1
                result = {"turn": {"id": "fake-turn-%d" % turns}}
            else:
                out({"id": value["id"], "result": {}})
                continue
            out({"id": value["id"], "result": result})
            if method == "turn/start":
                turn = "fake-turn-%d" % turns
                if MODE == "tool":
                    waiting[901] = turn
                    out({"id": 901, "method": "item/tool/call", "params": {"threadId": thread, "turnId": turn, "callId": "call-901",
                         "namespace": None, "tool": "calculate", "arguments": {"expression": "12*3"}}})
                else:
                    failed(turn)
        """#.replacingOccurrences(of: "MODEVALUE", with: mode)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }
}

private actor LunaToolsRanFallbacks {
    private(set) var count = 0
    func add() { count += 1 }
}
