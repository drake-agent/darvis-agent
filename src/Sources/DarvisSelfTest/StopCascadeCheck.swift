import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func stopCascadeCheck() async throws {
    setbuf(stdout, nil)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-stop-cascade-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let ran = GateLog()
    let tools = ConversationTools(confirmationWindow: 60, memory: ConversationMemory(directory: root.appendingPathComponent("memory"))) { call in ran.add("\(call)"); return "실행함" }
    let conversation = LocalConversation(responder: { _, _, _, _ in
        try await tools.performConfirmed(.write("중요한 메모"), confirm: ConversationTools.confirmation)
    }, weather: { _ in throw DarvisError.invalidRequest })
    let run = try MissionRun(root: root, name: "stop", scenario: [["grandchild": true], ["hang": true]], browser: FakeMissionBrowser(),
                             mode: "public", conversation: conversation)
    let model = DarvisViewModel(client: run.host)
    model.isConnected = true

    let mission = try await run.host.submit(TaskRequest(kind: .mission, prompt: "임무: 경쟁사 가격 찾아 줘", target: "Chrome"))
    try await SelfTest.waitUntil("the mission child started its grandchild", timeout: 20) {
        ((try? run.logLines()) ?? []).contains { $0["kind"] as? String == "group" }
    }
    let group = try stopUnwrap(try run.logLines().first { $0["kind"] as? String == "group" }?["value"] as? [String: Any], "group line")
    let leader = pid_t(try stopUnwrap(group["leader"] as? Int, "leader pid"))
    let pgid = pid_t(try stopUnwrap(group["pgid"] as? Int, "pgid"))
    let grandchild = pid_t(try stopUnwrap(group["grandchild"] as? Int, "grandchild pid"))
    let before = processTable()
    print("stop-cascade: ps before stop (group \(pgid))\n" + before.filter { $0.pgid == pgid }.map(\.line).joined(separator: "\n"))
    try require(pgid == leader && pgid != getpgrp(), "the mission's codex child leads its own process group (pgid \(pgid), leader \(leader))")
    try require(before.contains { $0.pid == grandchild && $0.pgid == pgid }, "the grandchild is in the child's group before Stop")

    let turn = try await run.host.submit(.init(kind: .conversation, prompt: "메모장에 이거 써 줘", target: "Darvis"))
    let waiting = try await run.wait(turn.id) { $0.status == .awaitingApproval }
    let card = try stopUnwrap(waiting.pendingApproval, "the memo card")
    model.refresh()
    try await SelfTest.waitUntil("the panel sees the mission and the turn") {
        model.tasks.contains { $0.id == mission.id && !$0.status.isTerminal } && model.tasks.contains { $0.id == turn.id && $0.status == .awaitingApproval }
    }
    let recordsBefore = await run.store.all().map(\.id)

    let stoppedAt = Date()
    model.stopShortcut()
    try await SelfTest.waitUntil("the mission's process group is gone", timeout: 6) { processTable().allSatisfy { $0.pgid != pgid } }
    let gone = Date().timeIntervalSince(stoppedAt)
    let after = processTable()
    print("stop-cascade: ps after stop (\(String(format: "%.1f", gone)) s)\n" + after.filter { $0.pid == leader || $0.pid == grandchild || $0.pgid == pgid }
        .map(\.line).joined(separator: "\n") + "(no process of group \(pgid))")
    try require(!after.contains { $0.pid == leader || $0.pid == grandchild }, "neither the child nor its grandchild is left in ps")

    let missionRecord = try await run.waitTerminal(mission.id)
    let turnRecord = try await run.waitTerminal(turn.id)
    try require(missionRecord.status == .cancelled && turnRecord.status == .cancelled,
                "Stop ends the mission and the turn (\(missionRecord.status), \(turnRecord.status))")
    _ = try? await run.host.decideApproval(turn.id, submission: .init(approval: card, decision: .accept))
    let log = (try? String(contentsOf: run.support.appendingPathComponent(IrreversibleGate.fileName), encoding: .utf8)) ?? ""
    try require(log.contains("\"stopped\""), "the pending card is logged as stopped")

    try await Task.sleep(for: .seconds(10))
    let records = await run.store.all()
    let fresh = records.filter { !recordsBefore.contains($0.id) }
    try require(fresh.isEmpty && ran.all.isEmpty, "no new turn and no action within 10 s after Stop (\(fresh.map(\.prompt)), ran \(ran.all))")
    try require(records.filter { recordsBefore.contains($0.id) }.allSatisfy { $0.status.isTerminal }, "every record stays ended")
    for pid in [leader, grandchild] where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    print("DARVIS_STOP_CASCADE_OK")
}

struct ProcessRow { let pid: pid_t; let pgid: pid_t; let line: String }

func processTable() -> [ProcessRow] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-axo", "pid=,pgid=,command="]
    let pipe = Pipe()
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { raw in
        let parts = raw.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let pid = pid_t(parts[0]), let pgid = pid_t(parts[1]) else { return nil }
        return ProcessRow(pid: pid, pgid: pgid, line: String(raw))
    }
}

private func stopUnwrap<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}
