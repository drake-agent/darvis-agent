import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func canvasBrowserCheck() async throws {
    try checkCanvasBrowserURLs()
    try checkCanvasBrowserLayout()
    try checkCanvasBrowserToolParsing()
    try checkCanvasBrowserWorkspace()
    try await checkCanvasBrowserAgentLoop()
    print("DARVIS_CANVAS_BROWSER_OK")
}

private func checkCanvasBrowserURLs() throws {
    try require(CanvasBrowserURL.resolve("x.com")?.absoluteString == "https://x.com", "bare domain resolves to https")
    try require(CanvasBrowserURL.resolve("github.com/example-org")?.absoluteString == "https://github.com/example-org", "domain with path resolves to https")
    try require(CanvasBrowserURL.resolve("localhost:3000")?.absoluteString == "http://localhost:3000", "localhost resolves to http")
    try require(CanvasBrowserURL.resolve("https://example.com/a?b=1")?.absoluteString == "https://example.com/a?b=1", "explicit https kept")

    let search = CanvasBrowserURL.resolve("lily open source browser")
    try require(search != nil, "plain text resolves to search")
    try require(search?.host == "www.google.com" && search?.path == "/search", "search uses google search")
    try require(CanvasBrowserURL.resolveAgentURL("lily open source browser") == nil, "agent URL rejects plain search text")

    for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,<h1>x</h1>", "chrome://settings", ""] {
        try require(CanvasBrowserURL.resolve(bad, searchWhenPlainText: false) == nil, "unsafe/empty rejected: \(bad)")
    }
    try require(CanvasBrowserURL.resolve("javascript:alert(1)", searchWhenPlainText: true) == nil, "javascript scheme never searched")
    try require(CanvasBrowserURL.displayHost(of: URL(string: "https://www.x.com/home")!) == "x.com", "www prefix stripped")
}

private func checkCanvasBrowserLayout() throws {
    let note = CanvasBrowserNote(prompt: "go to my X profile and quote post", origin: CanvasBrowserLayout.nextNoteOrigin(existingNotes: [], existingTiles: []))
    try require(note.origin == CanvasBrowserLayout.defaultOrigin, "first note lands at default origin")

    let url1 = URL(string: "https://x.com")!
    let url2 = URL(string: "https://x.com/search?q=lily")!
    let url3 = URL(string: "https://x.com/heydarylll")!

    var tiles: [CanvasBrowserTile] = []
    let t1 = CanvasBrowserTile(url: url1, origin: CanvasBrowserLayout.nextTileOrigin(forNote: note, existingTiles: tiles), parentNoteID: note.id)
    tiles.append(t1)
    let t2 = CanvasBrowserTile(url: url2, origin: CanvasBrowserLayout.nextTileOrigin(forNote: note, existingTiles: tiles), parentNoteID: note.id)
    tiles.append(t2)
    let t3 = CanvasBrowserTile(url: url3, origin: CanvasBrowserLayout.nextTileOrigin(forNote: note, existingTiles: tiles), parentTileID: t1.id)
    tiles.append(t3)

    try require(t1.origin.x > note.frame.maxX, "tile 1 placed right of note")
    try require(t2.origin.x == t1.origin.x && t2.origin.y > t1.frame.maxY, "tile 2 placed below tile 1")
    try require(t3.origin.x > t1.frame.maxX && t3.origin.y == t1.origin.y, "tile 3 placed in column 2")
    for i in 0..<tiles.count {
        for j in (i + 1)..<tiles.count {
            try require(!tiles[i].frame.intersects(tiles[j].frame), "tiles \(i) and \(j) must not overlap")
        }
    }

    let edges = CanvasBrowserLayout.edges(notes: [note], tiles: tiles)
    try require(edges.count == 3, "3 connector edges produced")
    try require(edges.contains(CanvasBrowserEdge(from: note.nodeID, to: t1.nodeID)), "note -> t1 edge")
    try require(edges.contains(CanvasBrowserEdge(from: note.nodeID, to: t2.nodeID)), "note -> t2 edge")
    try require(edges.contains(CanvasBrowserEdge(from: t1.nodeID, to: t3.nodeID)), "t1 -> t3 edge")
}

private func checkCanvasBrowserToolParsing() throws {
    let openCall = try CanvasBrowserAgent.parse("open_page", arguments: ["url": "x.com", "reason": "Open X"])
    try require(openCall == .openPage(url: "x.com", reason: "Open X"), "open_page parsed")

    let tileID = UUID()
    let clickCall = try CanvasBrowserAgent.parse("click", arguments: ["tile_id": tileID.uuidString, "ref": "e4", "reason": "Press Quote"])
    try require(clickCall == .click(tileID: tileID, ref: "e4", reason: "Press Quote"), "click parsed")

    let typeCall = try CanvasBrowserAgent.parse("type_text", arguments: ["ref": "e9", "text": "hello lily", "submit": true])
    try require(typeCall == .typeText(tileID: nil, ref: "e9", text: "hello lily", submit: true, reason: ""), "type_text parsed")

    let scrollCall = try CanvasBrowserAgent.parse("scroll_page", arguments: ["direction": "down", "amount": 9000])
    try require(scrollCall == .scrollPage(tileID: nil, direction: "down", amount: 2400), "scroll amount clamped")

    var failed = false
    do { _ = try CanvasBrowserAgent.parse("press_key", arguments: ["key": "CmdQ"]) } catch { failed = true }
    try require(failed, "unsupported key rejected")

    failed = false
    do { _ = try CanvasBrowserAgent.parse("unknown_tool", arguments: [:]) } catch { failed = true }
    try require(failed, "unknown tool rejected")
}

@MainActor
private func checkCanvasBrowserWorkspace() throws {
    let ws = CanvasBrowserWorkspace()
    try require(!ws.hasContent, "workspace starts empty")
    let note = ws.addNote(prompt: "open x.com")
    let tile = ws.addTile(url: URL(string: "https://x.com")!, title: "Home / X", parentNoteID: note.id, isActiveByAgent: true)
    try require(ws.hasContent && ws.tiles.count == 1 && ws.notes.count == 1, "note and tile added")
    try require(ws.followTarget?.tileID == tile.id, "auto-follow targets newly added tile")

    ws.resizeTile(tile.id, to: CGSize(width: 100, height: 100))
    try require(ws.tile(id: tile.id)?.size == CanvasBrowserTile.minSize, "resize clamps to minSize")

    ws.moveTile(tile.id, delta: CGSize(width: 40, height: -20))
    try require(ws.tile(id: tile.id)?.origin.x == tile.origin.x + 40, "moveTile applies delta")

    let stepID = ws.beginStep(icon: "globe", title: "x.com 열기", tileID: tile.id)
    ws.finishStep(stepID, title: "x.com 열림", detail: "동작 2 · 링크 10", failed: false)
    if case .step(_, _, let title, let detail, let status, _, _) = ws.activity.last {
        try require(title == "x.com 열림" && detail == "동작 2 · 링크 10" && status == .done, "step updated to done")
    } else {
        try require(false, "expected step entry")
    }

    ws.resetAll()
    try require(!ws.hasContent && ws.tiles.isEmpty && ws.notes.isEmpty, "resetAll clears workspace")
}

private actor FakeCanvasBrowserDriver: CanvasBrowserDriver {
    var narrations: [String] = []
    var steps: [String] = []
    var clickedRefs: [String] = []
    var typedTexts: [String] = []
    var loginWaits = 0
    var tiles: [(id: UUID, title: String, url: String)] = []
    private var activeTileID = UUID()

    func openPage(url: URL, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let id = UUID()
        activeTileID = id
        tiles.append((id, "Home / X", url.absoluteString))
        let isLogin = url.absoluteString.contains("login")
        return CanvasBrowserPageSnapshot(
            tileID: id, url: url.absoluteString, title: isLogin ? "Log in to X" : "Home / X",
            text: isLogin ? "Sign in to X" : "Daryl Patigas @heydarylll — open-sourcing lily",
            elements: [
                CanvasBrowserElement(ref: "e1", tag: "button", role: "button", label: "202 reposts. Repost"),
                CanvasBrowserElement(ref: "e2", tag: "div", role: "textbox", label: "Add a comment", isEditable: true),
                CanvasBrowserElement(ref: "e3", tag: "button", role: "button", label: "Post")
            ],
            linkCount: 12, actionCount: 3, hasSensitiveField: isLogin
        )
    }

    func readPage(tileID: UUID?) async throws -> CanvasBrowserPageSnapshot {
        CanvasBrowserPageSnapshot(tileID: tileID ?? activeTileID, url: "https://x.com/heydarylll", title: "Daryl / X", text: "Profile")
    }

    func click(tileID: UUID?, ref: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        clickedRefs.append(ref)
        return CanvasBrowserPageSnapshot(
            tileID: tileID ?? activeTileID, url: "https://x.com/compose/post", title: "Compose / X",
            text: "Quote composer open",
            elements: [
                CanvasBrowserElement(ref: "e2", tag: "div", role: "textbox", label: "Add a comment", isEditable: true),
                CanvasBrowserElement(ref: "e3", tag: "button", role: "button", label: "Post")
            ],
            linkCount: 4, actionCount: 2
        )
    }

    func typeText(tileID: UUID?, ref: String, text: String, submit: Bool, reason: String) async throws -> CanvasBrowserPageSnapshot {
        typedTexts.append(text)
        return CanvasBrowserPageSnapshot(tileID: tileID ?? activeTileID, url: "https://x.com/compose/post", title: "Compose / X", text: text)
    }

    func pressKey(tileID: UUID?, key: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        CanvasBrowserPageSnapshot(tileID: tileID ?? activeTileID, url: "https://x.com", title: "Home / X", text: "")
    }

    func scrollPage(tileID: UUID?, direction: String, amount: Int) async throws -> CanvasBrowserPageSnapshot {
        CanvasBrowserPageSnapshot(tileID: tileID ?? activeTileID, url: "https://x.com", title: "Home / X", text: "")
    }

    func switchPage(tileID: UUID) async throws -> CanvasBrowserPageSnapshot {
        activeTileID = tileID
        return CanvasBrowserPageSnapshot(tileID: tileID, url: "https://x.com", title: "Home / X", text: "")
    }

    func closePage(tileID: UUID) async throws {
        tiles.removeAll { $0.id == tileID }
    }

    func listPages() async -> [(id: UUID, title: String, url: String)] { tiles }
    func recordNarration(_ text: String) async { narrations.append(text) }
    func setHeadline(_ text: String) async {}
    func beginStep(icon: String, title: String, detail: String?, tileID: UUID?) async -> UUID {
        steps.append(title); return UUID()
    }
    func finishStep(_ id: UUID, title: String?, detail: String?, failed: Bool) async {
        if let title { steps.append(title) }
    }
    func waitForLogin(tileID: UUID, host: String) async throws -> CanvasBrowserPageSnapshot {
        loginWaits += 1
        return CanvasBrowserPageSnapshot(tileID: tileID, url: "https://x.com/home", title: "Home / X", text: "Signed in", hasSensitiveField: false)
    }
}

private func checkCanvasBrowserAgentLoop() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-browser-test-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let scriptURL = dir.appendingPathComponent("fake-codex")
    let pythonScript = #"""
#!/usr/bin/env python3
import json, sys

thread_id = "th-canvas-1"
turn_id = "tu-canvas-1"
tool_calls = [
    ("narrate", {"text": "I'll open X and find your post about open-sourcing lily."}),
    ("open_page", {"url": "https://x.com/login", "reason": "Open X home"}),
    ("click", {"ref": "e1", "reason": "Press Quote"}),
    ("type_text", {"ref": "e2", "text": "sk-" + "proj-" + "0123456789abcdef" * 3, "reason": "Should be blocked"}),
    ("type_text", {"ref": "e2", "text": "this is reposted by lily", "reason": "Type quote text"}),
    ("click", {"ref": "e3", "reason": "Press Post"}),
]
step = 0

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def next_tool():
    global step
    if step < len(tool_calls):
        name, args = tool_calls[step]
        step += 1
        send({"jsonrpc": "2.0", "id": f"tc-{step}", "method": "item/tool/call",
              "params": {"threadId": thread_id, "turnId": turn_id, "tool": name, "arguments": args}})
    else:
        send({"jsonrpc": "2.0", "method": "item/completed",
              "params": {"threadId": thread_id, "turnId": turn_id, "item": {"type": "agentMessage", "text": "Posted the quote post"}}})
        send({"jsonrpc": "2.0", "method": "turn/completed",
              "params": {"threadId": thread_id, "turnId": turn_id, "turn": {"id": turn_id, "status": "completed"}}})

for line in sys.stdin:
    msg = json.loads(line)
    if "method" in msg and "id" in msg:
        m = msg["method"]
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {}})
        elif m == "model/list":
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {"data": [
                {"id": "gpt-6-luna", "isDefault": True, "defaultReasoningEffort": "medium", "supportedReasoningEfforts": [{"reasoningEffort": "medium"}]}
            ]}})
        elif m == "config/read":
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {"config": {"mcp_servers": {}}}})
        elif m == "thread/start":
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {"thread": {"id": thread_id}}})
        elif m == "turn/start":
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {"turn": {"id": turn_id}}})
            next_tool()
    elif "id" in msg and str(msg["id"]).startswith("tc-"):
        # Verify credential typing (step 4) was refused by CanvasBrowserAgent!
        if msg["id"] == "tc-4":
            assert msg["result"]["success"] is False, f"expected credential block: {msg}"
        next_tool()
"""#
    try Data(pythonScript.utf8).write(to: scriptURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

    let driver = FakeCanvasBrowserDriver()
    let agent = CanvasBrowserAgent(
        executable: scriptURL,
        goal: "repost my lily post as a quote",
        driver: driver,
        budgets: CanvasBrowserBudgets(toolCalls: 20, wallClock: 30, inactivity: 15),
        logDirectory: dir,
        temporaryRoot: dir
    )
    let outcome = await agent.run()
    try require(outcome == .completed(summary: "Posted the quote post"), "agent completed with summary: \(outcome)")
    let narrations = await driver.narrations
    let clicked = await driver.clickedRefs
    let typed = await driver.typedTexts
    let loginWaits = await driver.loginWaits
    try require(narrations.count == 1 && narrations[0].contains("lily"), "narration recorded")
    try require(loginWaits == 1, "sensitive page paused for login and resumed")
    try require(clicked == ["e1", "e3"], "expected clicks e1 then e3, got \(clicked)")
    try require(typed == ["this is reposted by lily"], "credential text blocked, only safe text typed: \(typed)")
}
