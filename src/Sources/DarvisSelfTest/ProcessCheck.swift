import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func processCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-process-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let broken = NSError(domain: NSPOSIXErrorDomain, code: Int(EPIPE))
        try require(ChildPipe.isBrokenPipe(broken), "EPIPE is a broken pipe")
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: broken])
        try require(ChildPipe.isBrokenPipe(wrapped), "a wrapped EPIPE is a broken pipe")
        try require(!ChildPipe.isBrokenPipe(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))), "EIO is not a broken pipe")

        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        do {
            try ChildPipe.write(pipe.fileHandleForWriting, Data("x".utf8))
            throw CheckError.failed("a write to a closed pipe must throw")
        } catch let error as DarvisError {
            guard case .transport = error else { throw CheckError.failed("a closed pipe is a transport error (\(error))") }
        }
        print("PASS: a closed child pipe returns EPIPE instead of killing this process")

        try require(CodexConversationServer.eventMatches(resultPending: true, threadID: "t", turnID: "a", eventThread: "t", eventTurn: "a"),
                    "a server event matches only its own known turn")
        try require(!CodexConversationServer.eventMatches(resultPending: true, threadID: "t", turnID: nil, eventThread: "t", eventTurn: nil),
                    "an event does not match while the turn id is still unknown")
        try require(!CodexConversationServer.eventMatches(resultPending: false, threadID: "t", turnID: "a", eventThread: "t", eventTurn: "a"),
                    "an event does not match a finished turn")
        try require(!CodexConversationServer.eventMatches(resultPending: true, threadID: "t", turnID: "a", eventThread: "t", eventTurn: "b"),
                    "an event from another turn does not match")
        let token = UUID()
        try require(CodexConversationServer.toolReplyAllowed(pending: true, token: token, currentToken: token, thread: "t", currentThread: "t", turn: "a", currentTurn: "a"),
                    "a tool may answer the turn that started it")
        try require(!CodexConversationServer.toolReplyAllowed(pending: true, token: token, currentToken: UUID(), thread: "t", currentThread: "t", turn: "a", currentTurn: "a"),
                    "a tool may not answer once the turn token has moved on")
        try require(!CodexConversationServer.toolReplyAllowed(pending: false, token: token, currentToken: token, thread: "t", currentThread: "t", turn: "a", currentTurn: "a"),
                    "a tool may not answer after the turn slot is free")
        try require(!CodexConversationServer.toolReplyAllowed(pending: true, token: token, currentToken: token, thread: "t", currentThread: "t", turn: "a", currentTurn: "b"),
                    "a tool may not answer a different turn id")

        let judge = AddresseeLuna(executable: URL(fileURLWithPath: "/usr/bin/false"), logDirectory: root)
        try require(judge.retainsThreadOnCancel, "the call judge keeps its Codex thread when a line is cancelled")
        let conversation = CodexConversationServer(executable: URL(fileURLWithPath: "/usr/bin/false"), logDirectory: root)
        try require(!conversation.keepsThread, "a conversation server does not keep its thread across cancel")

        let claude = ClaudeConversation(executable: URL(fileURLWithPath: "/usr/bin/false"), tools: ConversationTools())
        try await claude.acquireTurn()
        let waiter = Task { try await claude.acquireTurn() }
        for _ in 0..<50 {
            if await claude.queuedTurnCount >= 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(await claude.queuedTurnCount == 1, "a second Claude turn waits")
        waiter.cancel()
        for _ in 0..<50 {
            if await claude.queuedTurnCount == 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(await claude.queuedTurnCount == 0, "cancelling the waiting Claude turn takes it off the queue")
        do {
            try await waiter.value
            throw CheckError.failed("the cancelled Claude waiter must throw")
        } catch is CancellationError {}
        await claude.releaseTurn()
        try await claude.acquireTurn()
        await claude.releaseTurn()
        print("PASS: a cancelled Claude waiter is not resumed as the next turn")

        try await claude.acquireTurn()
        let first = Task { try await claude.acquireTurn() }
        let second = Task { try await claude.acquireTurn() }
        for _ in 0..<50 {
            if await claude.queuedTurnCount >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(await claude.queuedTurnCount == 2, "two Claude turns can wait")
        first.cancel()
        for _ in 0..<50 {
            if await claude.queuedTurnCount <= 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(await claude.queuedTurnCount == 1, "cancelling the first waiter leaves the second")
        await claude.releaseTurn()
        try await second.value
        try require(await claude.queuedTurnCount == 0, "the second waiter enters when the holder finishes")
        do {
            try await first.value
            throw CheckError.failed("the first waiter must stay cancelled")
        } catch is CancellationError {}
        await claude.releaseTurn()

        let log = ProcessLog(directory: root, name: "claude-cancel")
        let started = Date()
        let stream = ClaudeConversation.lines(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], input: "",
                                              directory: root, timeout: 60, log: log, environment: [:])
        let consumer = Task {
            for try await _ in stream {}
        }
        try await Task.sleep(for: .milliseconds(200))
        consumer.cancel()
        do {
            try await consumer.value
            throw CheckError.failed("a cancelled Claude stream must throw")
        } catch is CancellationError {}
        try require(Date().timeIntervalSince(started) < 5, "cancelling the Claude stream stops the child before the timeout")

        let echo = await ChildProcess.executeEstate(.init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "cat"],
                                                            environment: [:], input: Data("결제\n".utf8)), timeout: 5)
        try require(echo.status == 0 && echo.output == "결제\n", "spawn returns the child's stdout (\(echo.status) \(echo.output.debugDescription))")
        let missing = await ChildProcess.executeEstate(.init(executable: root.appendingPathComponent("missing"), arguments: [],
                                                               environment: [:], input: Data()), timeout: 2)
        try require(missing.status == -1, "a missing executable fails closed (\(missing.status))")
        let slowStart = Date()
        let job = Task {
            await ChildProcess.executeEstate(.init(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                     environment: [:], input: Data()), timeout: 60)
        }
        try await Task.sleep(for: .milliseconds(200))
        job.cancel()
        let cancelled = await job.value
        try require(cancelled.status == -1 && cancelled.output == "cancelled" && Date().timeIntervalSince(slowStart) < 5,
                    "cancelling spawn stops the child (\(cancelled.status) \(cancelled.output) \(Date().timeIntervalSince(slowStart))s)")
        print("PROCESS_OK")
    }

    static func processGroupCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-process-group-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("child.pid")
        let server = CodexConversationServer(executable: URL(fileURLWithPath: "/bin/sh"), logDirectory: root)
        do {
            let leader = try await server.installSpawnedForTesting(childMarker: marker)
            let leaderGroup = getpgid(leader)
            try require(leader > 1 && leaderGroup == leader, "the spawned leader is its own process group (\(leader) \(leaderGroup))")
            var child: pid_t = 0
            for _ in 0..<40 {
                if let text = try? String(contentsOf: marker, encoding: .utf8), text.hasSuffix("\n"),
                   let value = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), value > 1 {
                    child = value
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try require(child > 1 && child != leader, "the leader wrote its child's pid (\(child))")
            let childGroup = getpgid(child)
            try require(childGroup == leader, "the sleep child shares the leader's process group (\(childGroup) \(leader))")
            await ResidentProcess.stopAll()
            var leaderGone = !ProcessGroup.alive(leader)
            var childGone = !ProcessGroup.alive(child)
            for _ in 0..<40 {
                if leaderGone && childGone { break }
                try await Task.sleep(for: .milliseconds(50))
                leaderGone = !ProcessGroup.alive(leader)
                childGone = !ProcessGroup.alive(child)
            }
            try require(leaderGone, "stopping the group reaps the leader")
            try require(childGone, "stopping the group kills the grandchild, not only the leader")
            print("PROCESS_GROUP_OK")
        } catch {
            await ResidentProcess.stopAll()
            throw error
        }
    }

    static func lunaStopOverlapCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-stop-overlap-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = CodexConversationServer(executable: URL(fileURLWithPath: "/bin/sh"), logDirectory: root)
        do {
            let old = try await server.installSpawnedForTesting(childMarker: root.appendingPathComponent("old.pid"), ignoresTerm: true)
            let oldDirectory = await server.serverForTesting().directory
            try await waitUntil("the old server ignores SIGTERM", timeout: 5) {
                FileManager.default.fileExists(atPath: root.appendingPathComponent("old.pid").path)
            }
            let first = Task { await server.stop() }
            try await Task.sleep(for: .milliseconds(400))
            try require(ProcessGroup.alive(old), "the first stop is still waiting for the old server")
            await server.stop()
            let fresh = try await server.installSpawnedForTesting(childMarker: root.appendingPathComponent("new.pid"))
            let started = await server.serverForTesting()
            await first.value
            let after = await server.serverForTesting()
            try require(!ProcessGroup.alive(old), "the first stop still ends the old server")
            try require(oldDirectory.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false, "the first stop removes the old folder")
            try require(after.pid == fresh && ProcessGroup.alive(fresh), "the newer server keeps its process")
            try require(after.directory != nil && after.directory == started.directory
                        && FileManager.default.fileExists(atPath: after.directory!.path), "the newer server keeps its folder")
            try require(!after.stopping, "the late stop does not leave the newer server marked as stopping")
            await server.stop()
            try require(!ProcessGroup.alive(fresh), "a later stop ends the newer server")
            print("LUNA_STOP_OVERLAP_OK")
        } catch {
            await server.stop()
            throw error
        }
    }
}
