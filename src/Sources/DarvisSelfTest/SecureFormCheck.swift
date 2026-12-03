import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static let secureFormCanaries = ["vault-demo-DVLT7f3a9", "DVLT-canary-7f3a9-pw"]
    static let secureFormSinks = ["store", "support", "traces", "memory"]

    static func secureFormCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-secure-form-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--secure-form-child", root.path]
        process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stdoutHits = canaryHits(data)
        if stdoutHits == 0 { print(String(decoding: data, as: UTF8.self), terminator: "") }
        else { print("secure form child output withheld: it carried a canary value") }
        var sinkHits: [String: Int] = [:], sinkFiles: [String: Int] = [:]
        for sink in secureFormSinks {
            let folder = root.appendingPathComponent(sink, isDirectory: true)
            var hits = 0, files = 0
            for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) ?? .init() {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      let contents = try? Data(contentsOf: file) else { continue }
                files += 1; hits += canaryHits(contents)
            }
            sinkHits[sink] = hits; sinkFiles[sink] = files
        }
        print("secure form canary hits: stdout \(stdoutHits), " + secureFormSinks.map { "\($0) \(sinkHits[$0]!) in \(sinkFiles[$0]!) files" }.joined(separator: ", "))
        fflush(stdout)
        try require(process.terminationStatus == 0 && String(decoding: data, as: UTF8.self).contains("DARVIS_SECURE_FORM_CHILD_OK"),
                    "secure form scenarios pass in the child process")
        try require(stdoutHits == 0, "canary values appear 0 times in the selftest's own stdout and stderr")
        try require(sinkFiles["store"]! > 0 && sinkFiles["traces"]! > 0, "the TaskStore and traces the child wrote were scanned")
        try require(secureFormSinks.allSatisfy { sinkHits[$0] == 0 }, "canary values appear 0 times in the TaskStore, logs, traces and memory folders")
        print("DARVIS_SECURE_FORM_OK")
    }

    static func canaryHits(_ data: Data) -> Int {
        secureFormCanaries.reduce(0) { total, canary in
            let needle = Data(canary.utf8)
            var count = 0, start = data.startIndex
            while let found = data.range(of: needle, in: start..<data.endIndex) { count += 1; start = found.upperBound }
            return total + count
        }
    }

    static func secureFormChild(root: URL) async throws {
        setbuf(stdout, nil)
        let memory = root.appendingPathComponent("memory", isDirectory: true), traces = root.appendingPathComponent("traces", isDirectory: true)
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        setenv("DARVIS_MEMORY_DIRECTORY", memory.path, 1)
        TraceRecorder.isolateForTesting(in: traces)
        TraceRecorder.shared.configure(directory: traces, enabled: true)
        defer { TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let port = "app.darvis.test." + UUID().uuidString
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], chromePortName: port,
                              approvalDirectory: root.appendingPathComponent("support", isDirectory: true))
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--chrome-native-fixture", port]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        defer { try? input.fileHandleForWriting.close(); if process.isRunning { process.terminate() }; process.waitUntilExit() }
        _ = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading)
        let page = FakeLoginPage()
        let responder = Task.detached {
            while let frame = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading) {
                let reply = await page.handle(frame)
                try ChromeNativeBridge.writeFrame(JSONSerialization.data(withJSONObject: reply), to: input.fileHandleForWriting)
            }
        }
        let presenter = await MainActor.run { () -> FakeSecureFormPresenter in
            let fake = FakeSecureFormPresenter(); SecureForm.presenter = fake; return fake
        }
        let username = secureFormCanaries[0], password = secureFormCanaries[1]
        let prompt = "크롬에서 ‘로그인’ 클릭해 줘"
        let action = try BrowserCommand.parse(prompt)!

        func broker(installed: Bool = true) -> OnePasswordBroker {
            OnePasswordBroker(isInstalled: { installed }, bringChromeForward: {}, pollInterval: .milliseconds(20), timeout: .milliseconds(600))
        }
        func scenario(_ name: String, mode: FakeLoginPage.Mode = .normal, installed: Bool = true,
                      beforeAnswer: () async throws -> Void = {}, stillWaiting: Bool = false,
                      answer: (SecureFormPrompt) -> SecureFormAction?, hostCancels: Bool = false) async throws -> (TaskRecord, SecureFormPrompt) {
            await page.reset(mode)
            SecureForm.broker = broker(installed: installed)
            let shownBefore = await MainActor.run { presenter.shown.count }
            let task = try await host.submit(.init(kind: .browser, prompt: prompt, target: "Chrome", browserAction: action))
            var shown: SecureFormPrompt?
            for _ in 0..<500 {
                shown = await MainActor.run { presenter.shown.count > shownBefore ? presenter.shown.last : nil }
                if shown != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard let form = shown else { fflush(stdout); throw CheckError.failed("\(name): the Secure Form window opened") }
            let waiting = await store.get(task.id)!
            try require(!waiting.status.isTerminal && waiting.pendingApproval == nil && waiting.pendingInput == nil
                        && waiting.progress.contains("login.example.com") && !waiting.progress.contains("이메일")
                        && !waiting.progress.contains("Example 로그인"),
                        "\(name): the task waits on the Mac with the host only, no approval or input the phone could answer")
            try await beforeAnswer()
            if stillWaiting {
                let status = await store.get(task.id)!.status
                fflush(stdout)
                try require(!status.isTerminal, "\(name): the task still waits on the Mac")
            }
            if hostCancels { _ = try await host.cancel(task.id) }
            else if let reply = answer(form) { await MainActor.run { presenter.act?(reply) } }
            for _ in 0..<500 {
                if let record = await store.get(task.id), record.status.isTerminal {
                    let closed = await MainActor.run { presenter.closed.contains(form.id) }
                    try require(closed, "\(name): the window closed when the task ended")
                    return (record, form)
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            fflush(stdout); throw CheckError.failed("\(name): the task settled")
        }
        func entries(_ pairs: [(Int, String)]) -> SecureFormAction { .fill(pairs.map { SecureFormEntry(id: $0.0, value: $0.1) }) }

        var (record, form) = try await scenario("fill", answer: { _ in entries([(0, username), (1, password)]) })
        try require(form.host == "login.example.com" && form.title == "Example 로그인"
                    && form.fields.map(\.role) == [.username, .password, .payment] && form.offersOnePassword,
                    "fill: the window shows the host, the title, every listed field and the 1Password button")
        try require(record.status == .completed && record.result == SecureForm.filledMessage, "fill: the task ends completed with the fill message")
        var values = await page.values
        var tally = await page.tally()
        try require(values == [0: username, 1: password], "fill: the fixture login page got both values through the bridge")
        try require(tally.fills == 1, "fill: exactly one fill message was sent")

        let refusals: [(String, FakeLoginPage.Mode, [(Int, String)])] = [
            ("payment field", .normal, [(0, username), (2, "4111111111111111")]),
            ("id not from the listing", .normal, [(0, username), (7, password)]),
            ("origin mismatch", .originMoves, [(0, username), (1, password)])]
        for (name, mode, pairs) in refusals {
            (record, _) = try await scenario(name, mode: mode, answer: { _ in entries(pairs) })
            values = await page.values
            tally = await page.tally()
            try require(record.status == .failed && values.isEmpty && tally.fills == 0, "\(name): fill refused, nothing written, task failed")
        }
        try require(record.error == SecureForm.pageChangedMessage, "origin mismatch: the task says the page changed")

        (record, _) = try await scenario("stale token", mode: .tokenGoesStale, answer: { _ in entries([(0, username), (1, password)]) })
        values = await page.values
        try require(record.status == .failed && record.error == SecureForm.pageChangedMessage && values.isEmpty,
                    "stale token: fill refused, nothing written, task failed with the page-changed message")

        (record, _) = try await scenario("partial", mode: .partial, answer: { _ in entries([(0, username), (1, password)]) })
        try require(record.status == .failed && record.error == SecureForm.partialMessage(filled: 1, of: 2), "partial: the task says 일부만 채웠어요 (1/2)")

        (record, _) = try await scenario("1Password", mode: .onePasswordFills, answer: { _ in .onePassword })
        let phases = await MainActor.run { presenter.phases }
        tally = await page.tally()
        try require(record.status == .completed && record.result == SecureForm.filledMessage && phases.contains(.onePassword),
                    "1Password: the window shows the 1Password step and the task completes once the password field changed")
        try require(tally.fills == 0 && tally.focuses == 1 && tally.valueFrames == 0,
                    "1Password: no frame from Darvis carried a value (focus and status only)")

        (record, _) = try await scenario("1Password timeout", mode: .normal, answer: { _ in .onePassword })
        tally = await page.tally()
        try require(record.status == .failed && record.error == SecureForm.onePasswordTimeoutMessage && tally.fills == 0 && tally.valueFrames == 0,
                    "1Password timeout: the task fails with 1Password 입력을 확인하지 못했어요")

        (record, form) = try await scenario("cancel", installed: false, answer: { _ in .cancel })
        tally = await page.tally()
        try require(record.status == .cancelled && !form.offersOnePassword && tally.fills == 0,
                    "cancel: the task is cancelled, nothing sent; no 1Password button without the app")

        (record, _) = try await scenario("host cancel", answer: { _ in nil }, hostCancels: true)
        tally = await page.tally()
        try require(record.status == .cancelled && tally.fills == 0, "host cancel: the window closes and nothing is sent")

        let clock = ContinuousClock()
        var closedAt = clock.now
        (record, _) = try await scenario("tab closed while waiting", beforeAnswer: {
            try await Task.sleep(for: .milliseconds(300))
            await page.setTab(.closed); closedAt = clock.now
        }, answer: { _ in nil })
        let noticed = clock.now - closedAt
        tally = await page.tally()
        let framesAtEnd = await page.frames
        try await Task.sleep(for: .milliseconds(2500))
        let framesLater = await page.frames
        print("tab closed while waiting: ended after \(noticed)")
        fflush(stdout)
        try require(record.status == .failed && record.error == SecureForm.pageChangedMessage && noticed < .seconds(3),
                    "tab closed while waiting: within 3 seconds the task fails with the page-changed message and the window closes")
        try require(tally.fills == 0 && tally.valueFrames == 0 && framesLater == framesAtEnd,
                    "tab closed while waiting: no fill or value-carrying frame, nothing sent after the task ended")

        (record, _) = try await scenario("tab switched while waiting", beforeAnswer: {
            await page.setTab(.otherActive)
            for _ in 0..<60 {
                if await page.wrongTabReplies >= 2 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let seen = await page.wrongTabReplies
            fflush(stdout)
            try require(seen >= 2, "tab switched while waiting: Darvis checked the tab while another tab was active")
            await page.setTab(.open)
        }, stillWaiting: true, answer: { _ in entries([(0, username), (1, password)]) })
        values = await page.values
        tally = await page.tally()
        try require(record.status == .completed && record.result == SecureForm.filledMessage && values == [0: username, 1: password] && tally.fills == 1,
                    "tab switched while waiting: the task kept waiting and 채우기 after switching back completed")

        await MainActor.run { SecureForm.presenter = nil }
        try input.fileHandleForWriting.close(); process.waitUntilExit()
        _ = try? await responder.value
        TraceRecorder.shared.flush()
        print("DARVIS_SECURE_FORM_CHILD_OK")
    }
}

@MainActor private final class FakeSecureFormPresenter: SecureFormPresenting {
    var shown: [SecureFormPrompt] = []
    var phases: [SecureFormPhase] = []
    var closed: [UUID] = []
    var act: ((SecureFormAction) -> Void)?
    func show(_ prompt: SecureFormPrompt, onAction: @escaping @MainActor (SecureFormAction) -> Void) { shown.append(prompt); act = onAction }
    func setPhase(_ phase: SecureFormPhase, for id: UUID) { phases.append(phase) }
    func close(_ id: UUID) { closed.append(id); act = nil }
}

private actor FakeLoginPage {
    enum Mode { case normal, originMoves, tokenGoesStale, partial, onePasswordFills }
    enum Tab { case open, closed, otherActive }
    static let origin = "https://login.example.com"
    private(set) var values: [Int: String] = [:]
    private(set) var valueCarryingFrames = 0
    private var operations: [String] = []
    private var mode = Mode.normal
    private var token = ""
    private var focused = false
    private var polls = 0
    private var tab = Tab.open
    private(set) var wrongTabReplies = 0
    var frames: Int { operations.count }
    private let roles = ["username", "password", "payment"], labels = ["이메일", "비밀번호", "카드 번호"]

    func reset(_ next: Mode) {
        mode = next; values = [:]; valueCarryingFrames = 0; operations = []; token = ""; focused = false; polls = 0
        tab = .open; wrongTabReplies = 0
    }
    func setTab(_ next: Tab) { tab = next; if next == .closed { token = "" } }
    func tally() -> (fills: Int, focuses: Int, valueFrames: Int) {
        (operations.filter { $0 == "formFill" }.count, operations.filter { $0 == "formFocus" }.count, valueCarryingFrames)
    }

    func handle(_ frame: Data) -> [String: Any] {
        guard let request = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
              let id = request["id"], let operation = request["operation"] as? String else { return [:] }
        operations.append(operation)
        if operation != "formFill", request["value"] != nil || request["fields"] != nil { valueCarryingFrames += 1 }
        var reply: [String: Any] = ["id": id]
        switch tab {
        case .closed: reply["error"] = "not_connected"; return reply
        case .otherActive: wrongTabReplies += 1; reply["error"] = "wrong_tab"; return reply
        case .open: break
        }
        switch operation {
        case "snapshot": reply["error"] = "sensitive"
        case "formList":
            token = UUID().uuidString
            reply.merge(["token": token, "origin": Self.origin, "url": Self.origin + "/signin", "title": "Example 로그인",
                         "capturedAt": Date().timeIntervalSince1970 * 1000,
                         "fields": (0..<3).map { ["id": $0, "role": roles[$0], "label": labels[$0]] }]) { _, new in new }
        case "formFocus":
            guard request["token"] as? String == token else { reply["error"] = "changed"; break }
            focused = true; reply["focused"] = true
        case "formStatus":
            guard request["token"] as? String == token else { reply["error"] = "changed"; break }
            polls += 1
            if mode == .onePasswordFills, focused, polls >= 2 { values[1] = "chosen-in-1password" }
            reply["origin"] = mode == .originMoves ? "https://login.example.co" : Self.origin
            reply["fields"] = (0..<3).map { ["id": $0, "filled": values[$0] != nil, "changed": focused && values[$0] != nil] }
        case "formFill":
            guard mode != .tokenGoesStale, request["token"] as? String == token else { reply["error"] = "changed"; break }
            guard request["origin"] as? String == Self.origin else { reply["error"] = "origin"; break }
            let fields = (request["fields"] as? [[String: Any]]) ?? []
            let pairs = fields.compactMap { field -> (Int, String)? in
                guard let id = field["id"] as? Int, let value = field["value"] as? String else { return nil }
                return (id, value)
            }
            guard pairs.count == fields.count, !pairs.isEmpty, Set(pairs.map(\.0)).count == pairs.count,
                  pairs.allSatisfy({ (0..<3).contains($0.0) && roles[$0.0] != "payment" }) else { reply["error"] = "restricted"; break }
            token = ""
            for (index, pair) in pairs.enumerated() {
                if mode == .partial, index == 1 { reply.merge(["error": "partial", "filled": index, "total": pairs.count]) { _, new in new }; return reply }
                values[pair.0] = pair.1
            }
            reply["filled"] = pairs.map(\.0)
        default: reply["error"] = "restricted"
        }
        return reply
    }
}
