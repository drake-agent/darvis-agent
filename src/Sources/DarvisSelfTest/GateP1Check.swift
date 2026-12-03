import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func gateP1Check() async throws {
        setbuf(stdout, nil)
        let rows = GateP1Rows()
        func guarded(_ item: String, _ body: () async throws -> Void) async {
            do { try await body() } catch { rows.check(item, false, "threw \(error)") }
        }
        await guarded("V3") { try await gateP1PhoneQuestion(rows) }
        await guarded("V4") { try await gateP1SpaceKey(rows) }
        await guarded("V6a") { try await gateP1WorkApproval(rows) }
        await guarded("V6b") { try await gateP1NonButtonClick(rows) }
        await guarded("V6c") { try await gateP1GitConverters(rows) }
        await guarded("V7") { try await gateP1TypeFocus(rows) }
        let failed = rows.failures
        guard failed.isEmpty else {
            print("Gate P1 checks failed: \(failed.count)")
            fflush(stdout)
            throw CheckError.failed(failed.joined(separator: "\n"))
        }
        print("Gate P1 checks passed")
    }

    private static func gateP1PhoneQuestion(_ rows: GateP1Rows) async throws {
        let tail = " && rm -rf ~/x"
        let command = "swift test " + String(repeating: "x", count: 300 - 11 - tail.count) + tail
        rows.check("V3", command.count == 300 && command.hasSuffix("rm -rf ~/x"), "fixture command is 300 characters ending in rm -rf ~/x")
        var codex = TaskRecord(kind: .codex, title: "테스트", prompt: "테스트 돌려줘", target: "Codex", status: .awaitingApproval)
        codex.pendingApproval = CodexApprovalRequest(kind: .command, command: command, cwd: "/tmp/gate-p1", reason: "테스트 실행")
        let question = PhoneCallWaiting.candidates(tasks: [codex], machine: "맥북").first?.question ?? ""
        rows.check("V3", question.contains(command), "a Codex approval's phone question contains the whole 300-character command")
        rows.check("V3", question.contains("테스트 실행"), "the Codex approval's question also carries its reason")

        let paths = ["src/A.swift", "src/B.swift", "docs/C.md"]
        var files = TaskRecord(kind: .claude, title: "파일", prompt: "고쳐줘", target: "Claude Code", status: .awaitingApproval)
        files.pendingApproval = CodexApprovalRequest(kind: .fileChange, cwd: "/tmp/gate-p1",
                                                     files: paths.map { CodexFileChange(path: $0, operation: "update", diff: "") })
        let listed = PhoneCallWaiting.candidates(tasks: [files], machine: "맥북").first?.question ?? ""
        rows.check("V3", paths.allSatisfy(listed.contains) && !listed.contains("외 "), "a 3-file approval lists all 3 paths, never \"외 N개\"")

        var moves = files
        moves.pendingApproval = CodexApprovalRequest(kind: .fileChange, cwd: "/tmp/gate-p1", files: [
            CodexFileChange(path: "src/a.swift", operation: "move", diff: "", movePath: "docs/b.swift"),
            CodexFileChange(path: "src/c.swift", operation: "delete", diff: "")])
        let moved = PhoneCallWaiting.candidates(tasks: [moves], machine: "맥북").first?.question ?? ""
        rows.check("V3", moved.contains("이동 src/a.swift → docs/b.swift") && moved.contains("삭제 src/c.swift"),
                   "a move shows its destination docs/b.swift and a delete is named 삭제")

        var conversation = TaskRecord(kind: .conversation, title: "보내기", prompt: "엄마한테 보내줘", target: "Darvis", status: .awaitingApproval)
        conversation.pendingApproval = CodexApprovalRequest(kind: .browser, command: "보내기", cwd: CallApproval.screenTarget, reason: "‘엄마’에게 보낼까요?")
        let spoken = PhoneCallWaiting.candidates(tasks: [conversation], machine: "맥북").first?.question
        rows.check("V3", spoken == "‘엄마’에게 보낼까요?", "control: a conversation approval still shows ‘엄마’에게 보낼까요?")
    }

    private static func gateP1SpaceKey(_ rows: GateP1Rows) async throws {
        let driver = FakeComputerDriver()
        let control = ComputerControl(driver: driver, typingPause: .zero)
        func run(_ key: ComputerKey, _ answer: ConversationConfirmation?) async throws -> (ComputerControl.Outcome, [String], Int) {
            await driver.clear()
            let log = ConfirmLog()
            let confirm: ComputerControl.Confirm? = answer.map { answer in { request in await log.add(request); return answer } }
            let outcome = try await control.perform(.key(key), prompt: "메모에 써 줘", confirm: confirm)
            return (outcome, await driver.events, await log.requests.count)
        }
        var (outcome, events, asked) = try await run(.space, nil)
        rows.check("V4", !outcome.success && !events.contains("key space") && asked == 0, "space with no confirmation path is refused")
        (outcome, events, asked) = try await run(.space, .declined)
        rows.check("V4", !outcome.success && !events.contains("key space") && asked == 0, "space is refused with no card; declined never asked")
        (outcome, events, asked) = try await run(.space, .accepted)
        rows.check("V4", outcome.text == ComputerControl.outboundRefused && events.isEmpty && asked == 0,
                   "space with an accepting confirmer is still refused with no card and never pressed")
        (outcome, events, asked) = try await run(.tab, nil)
        rows.check("V4", outcome.success && events == ["key tab"] && asked == 0, "control: tab with no confirmation path is pressed")
    }

    private static func gateP1WorkApproval(_ rows: GateP1Rows) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-gate-p1-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let artifacts = WorkArtifacts(directory: directory.appendingPathComponent("artifacts"))
        let read = WorkStep(id: 1, title: "창 읽기", kind: .readWindow, instruction: "Safari 창")
        func isStop(_ error: Error?) -> Bool { error.map { String(describing: type(of: $0)) == "WorkApprovalStop" } ?? false }

        var stop: Error?
        do {
            _ = try await WorkStepExecutor(artifacts: artifacts, confirm: { _ in .declined }).perform(read, dependencies: [], goal: "창 읽기")
        } catch { stop = error }
        rows.check("V6a", isStop(stop), "declined readWindow throws WorkApprovalStop (got \(stop.map { String(describing: type(of: $0)) } ?? "no error"))")
        var broken: Error?
        do {
            _ = try await WorkStepExecutor(artifacts: artifacts, confirm: { _ in throw DarvisError.transport("approval sheet broke") })
                .perform(read, dependencies: [], goal: "창 읽기")
        } catch { broken = error }
        rows.check("V6a", isStop(broken), "a readWindow approval that throws becomes WorkApprovalStop (got \(broken.map { String(describing: type(of: $0)) } ?? "no error"))")
        rows.check("V6a", !FileManager.default.fileExists(atPath: artifacts.directory.path), "no window was read or saved after a declined or failed approval")

        let plan = WorkPlan(goal: "창 두 개 읽기", steps: [.init(id: 1, title: "창 1", kind: .readWindow, instruction: "Safari 창"),
                                                     .init(id: 2, title: "창 2", kind: .readWindow, instruction: "메모 창")])
        func runPlan(firstThrows error: Error) async throws -> (WorkPlanState, Int) {
            let calls = GateP1Counter()
            let state = try await WorkPlanRunner { step, _ in
                await calls.add()
                if step.id == 1 { throw error }
                return WorkStepOutput("두 번째 창의 글자")
            }.run(plan) { _ in }
            return (state, await calls.value)
        }
        var (state, calls) = try await runPlan(firstThrows: stop ?? DarvisError.unsupported("no stop error"))
        rows.check("V6a", state.results[0].status == .failed, "the step whose approval was declined is failed")
        rows.check("V6a", state.results[1].status == .blocked && state.results[1].error == "앞 단계 승인이 거절되거나 실패해 멈췄어요.",
                   "an independent queued step is blocked after a declined approval (got \(state.results[1].status))")
        rows.check("V6a", calls == 1, "perform runs exactly once after a declined approval (got \(calls))")
        (state, calls) = try await runPlan(firstThrows: DarvisError.unsupported("synthetic plain failure"))
        rows.check("V6a", state.results[0].status == .failed && state.results[1].status == .completed && calls == 2,
                   "control: a plain failure leaves the independent step running to completion")
    }

    private static func gateP1NonButtonClick(_ rows: GateP1Rows) async throws {
        let driver = FakeComputerDriver()
        let control = ComputerControl(driver: driver, typingPause: .zero)
        _ = try await control.perform(.look, prompt: "", confirm: nil)
        let gated: [(String, String)] = [("AXCell", "삭제"), ("AXCheckBox", "Send"), ("AXRadioButton", "결제")]
        for (role, word) in gated {
            await driver.set(chain: [ComputerElement(role: role, texts: [word])])
            await driver.clear()
            let outcome = try await control.perform(.click(x: 300, y: 200), prompt: "", confirm: nil)
            let events = await driver.events
            rows.check("V6b", !outcome.success && !events.contains { $0.hasPrefix("click") }, "click on \(role) \"\(word)\" with no confirmation path is refused")
        }
        await driver.set(chain: [ComputerElement(role: "AXCell", texts: ["메모"])])
        await driver.clear()
        let log = ConfirmLog()
        let outcome = try await control.perform(.click(x: 300, y: 200), prompt: "", confirm: { request in await log.add(request); return .declined })
        let events = await driver.events, asked = await log.requests.count
        rows.check("V6b", outcome.success && events.contains("click 300,200") && asked == 0, "control: a click on AXCell \"메모\" acts with no question")
        rows.check("V6b", !ComputerControl.isSendControl([ComputerElement(role: "AXButton", texts: ["지우개"])]), "control: 지우개 is still not a delete word")
    }

    private static func gateP1GitConverters(_ rows: GateP1Rows) async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        func starts(_ command: String, _ prefix: String) -> Bool {
            let rule = ApprovalRule(id: UUID(), kind: .command, command: prefix, cwd: folder, project: nil, createdAt: Date(),
                                    matchPrefix: true, includeSubfolders: true)
            return ApprovalRules.rule(rule, matches: .init(kind: .command, command: command, cwd: folder, reason: ""), project: folder)
        }
        rows.check("V6c", !starts("git show --textconv HEAD:f", "git show"), "rule \"git show\" refuses git show --textconv HEAD:f")
        rows.check("V6c", !starts("git cat-file --filters HEAD:f", "git cat-file"), "rule \"git cat-file\" refuses git cat-file --filters HEAD:f")
        rows.check("V6c", starts("git show --no-textconv HEAD:f", "git show"), "control: rule \"git show\" still allows git show --no-textconv HEAD:f")

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-gate-p1-git-\(UUID())")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let project = scratch.appendingPathComponent("App")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        func safe(_ text: String) -> Bool { BubbleBar.isSafe(.init(kind: .command, command: text, cwd: project.path), project: project.path) }
        rows.check("V6c", !safe("git diff --stat"), "허용: git diff --stat without --no-ext-diff --no-textconv is not safe")
        rows.check("V6c", safe("git diff --stat --no-ext-diff --no-textconv"), "허용: git diff --stat --no-ext-diff --no-textconv is safe")
        rows.check("V6c", !safe("git show --textconv --no-ext-diff --no-textconv"), "허용: an explicit --textconv is never safe")
        rows.check("V6c", safe("git status"), "control: 허용: git status stays safe")

        let marker = scratch.appendingPathComponent("textconv-ran")
        let driver = scratch.appendingPathComponent("conv.sh")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\ncat \"$1\"\n".utf8).write(to: driver)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: driver.path)
        try Data("hello\n".utf8).write(to: project.appendingPathComponent("f"))
        try Data("f diff=mark\n".utf8).write(to: project.appendingPathComponent(".gitattributes"))
        for args in [["init", "-q"], ["config", "diff.mark.textconv", driver.path], ["add", "f", ".gitattributes"],
                     ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "x"]] {
            guard gateP1Git(args, in: project, home: scratch) == 0 else { throw CheckError.failed("git \(args.joined(separator: " ")) failed") }
        }
        _ = gateP1Git(["show", "--textconv", "HEAD:f"], in: project, home: scratch)
        rows.check("V6c", FileManager.default.fileExists(atPath: marker.path), "real git: git show --textconv HEAD:f runs the repo's converter (the danger)")
        try? FileManager.default.removeItem(at: marker)
        _ = gateP1Git(["show", "--no-textconv", "HEAD:f"], in: project, home: scratch)
        rows.check("V6c", !FileManager.default.fileExists(atPath: marker.path), "control: real git: git show --no-textconv HEAD:f runs nothing")
    }

    private static func gateP1TypeFocus(_ rows: GateP1Rows) async throws {
        let send = ComputerElement(role: "AXButton", texts: ["Send"])
        func run(_ focus: ComputerElement?, _ text: String, _ answer: ConversationConfirmation?,
                 prepare: (@Sendable (FakeComputerDriver) async -> Void)? = nil,
                 before: (@Sendable (FakeComputerDriver) async -> Void)? = nil)
            async throws -> (ComputerControl.Outcome, [String], [CodexApprovalRequest]) {
            let driver = FakeComputerDriver()
            let control = ComputerControl(driver: driver, typingPause: .zero)
            await driver.set(focused: focus)
            await prepare?(driver)
            let log = ConfirmLog()
            let confirm: ComputerControl.Confirm? = answer.map { answer in
                { request in await log.add(request); await before?(driver); return answer }
            }
            let outcome = try await control.perform(.type(text), prompt: "메모에 써 줘", confirm: confirm)
            return (outcome, await driver.events.filter { $0.hasPrefix("type ") }, await log.requests)
        }
        func joined(_ events: [String]) -> String { events.map { String($0.dropFirst(5)) }.joined() }

        var (outcome, typed, asked) = try await run(send, "hi there", nil)
        rows.check("V7", !outcome.success && typed.isEmpty, "(a) type_text onto a focused AXButton with no confirmation path types nothing")
        (outcome, typed, asked) = try await run(send, "hi there", .declined)
        rows.check("V7", outcome.text == ComputerControl.outboundRefused && typed.isEmpty && asked.isEmpty,
                   "(b) refused: nothing typed, no request (got \(asked.count))")
        (outcome, typed, asked) = try await run(send, "hi there", .accepted)
        rows.check("V7", outcome.text == ComputerControl.outboundRefused && typed.isEmpty && asked.isEmpty,
                   "(c) refused even with an accepting confirmer: nothing typed, no request (got \(asked.count))")
        (outcome, typed, asked) = try await run(send, "hi there", .accepted,
                                                before: { await $0.set(focused: ComputerElement(role: "AXButton", texts: ["Delete"])) })
        rows.check("V7", !outcome.success && typed.isEmpty, "(d) focus moved to Delete during the approval: nothing typed")

        let driver = FakeComputerDriver()
        let control = ComputerControl(driver: driver, typingPause: .zero)
        let tab = try await control.perform(.key(.tab), prompt: "메모에 써 줘", confirm: nil)
        await driver.set(focused: ComputerElement(role: "AXButton", texts: ["Pay"]))
        outcome = try await control.perform(.type(" "), prompt: "메모에 써 줘", confirm: nil)
        let spaced = await driver.events.filter { $0.hasPrefix("type ") }
        rows.check("V7", tab.success && !outcome.success && spaced.isEmpty, "(e) tab onto Pay then type_text \" \" with no confirmation path types nothing")

        for field in [ComputerElement(role: "AXTextField", subrole: "AXSearchField"), ComputerElement(role: "AXTextArea"),
                      ComputerElement(role: "AXComboBox")] {
            (outcome, typed, asked) = try await run(field, "hi there", .declined)
            rows.check("V7", outcome.success && joined(typed) == "hi there" && asked.isEmpty,
                       "(f) control: \(field.role) \(field.subrole) types with no question (got \(asked.count))")
        }
        (outcome, typed, asked) = try await run(ComputerElement(role: "AXTextField", subrole: "AXSecureTextField"), "hi there", .accepted)
        rows.check("V7", !outcome.success && typed.isEmpty && asked.isEmpty, "(g) control: a secure text field is still refused with no question")
        let text = String(repeating: "abcdefghij", count: 4)
        (outcome, typed, asked) = try await run(ComputerElement(role: "AXTextArea"), text, nil,
                                                prepare: { await $0.set(focusAfterType: 1, to: send) })
        rows.check("V7", ComputerControl.chunks(text).count == 3 && !outcome.success && typed.count == 1,
                   "(h) focus moved to Send after the 1st of 3 chunks: exactly 1 chunk typed (got \(typed.count))")
        for button in [send, ComputerElement(role: "AXButton", texts: ["Delete"]), ComputerElement(role: "AXButton", texts: ["Pay"]), ComputerElement(role: "AXButton")] {
            (outcome, typed, asked) = try await run(button, "hi there", .accepted)
            rows.check("V7", outcome.text == ComputerControl.outboundRefused && typed.isEmpty && asked.isEmpty,
                       "(i) type_text onto \(button.role) \(button.texts) is refused with no card (got \(asked.count))")
        }
    }

    private static func gateP1Git(_ args: [String], in folder: URL, home: URL) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = folder
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_PAGER": "cat"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

final class GateP1Rows: @unchecked Sendable {
    private let lock = NSLock()
    private var failed: [String] = []
    var failures: [String] { lock.withLock { failed } }
    func check(_ item: String, _ ok: Bool, _ label: String) {
        let line = "gate-p1: \(item) \(label)"
        if ok { print("PASS: \(line)") } else { print("FAIL: \(line)"); lock.withLock { failed.append(line) } }
    }
}

private actor GateP1Counter {
    var value = 0
    func add() { value += 1 }
}
