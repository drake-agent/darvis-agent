import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func phoneAddresseeCheck() async throws {
        setbuf(stdout, nil)
        do {
            let slowHost = PhoneCallJudgeHost(
                supportsAddressee: { true },
                judge: { _, _ in
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                            continuation.resume(returning: AddresseeVerdict.toDarvis)
                        }
                    }
                }
            )

            let clock = ContinuousClock()
            let started = clock.now
            let verdict = await slowHost.verdict(
                "deadline fixture",
                context: .init(),
                limit: .milliseconds(30)
            )
            let elapsed = started.duration(to: clock.now)

            try require(
                verdict == .unsure(AddresseeReason.failed),
                "a timed-out judge must not admit the late verdict"
            )
            try require(
                elapsed < .milliseconds(500),
                "the phone deadline must not wait for a non-cancellable judge"
            )

            let fastHost = PhoneCallJudgeHost(
                supportsAddressee: { true },
                judge: { _, _ in .toDarvis }
            )
            try require(
                await fastHost.verdict(
                    "fast fixture", context: .init(), limit: .seconds(1)
                ) == .toDarvis,
                "a verdict before the deadline is delivered"
            )
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-addressee-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/false"), allowedProjects: [], approvalDirectory: root)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Darvis phone addressee check") { try await HostRPC.handle($0, client: host) }
        defer { PhoneAddressee.bound = nil; Task { await listener.stop() } }
        let remote = RemoteClient(endpoint: endpoint)
        let phone = PhoneCallJudgeHost.remote(remote)

        PhoneAddressee.bound = nil
        try require(try await remote.info().supportsAddressee == nil, "old host: info has no supportsAddressee")
        try require(await phone.supportsAddressee() == false, "old host: the phone's gate stays off")
        do { _ = try await remote.addresseeJudge("근처 파스타집 찾아줘", context: .init()); throw CheckError.failed("old host judged") }
        catch DarvisError.transport { print("PASS: old host refuses addresseeJudge") }

        let seen = LockedState<[String]>([])
        let warmed = LockedState(0)
        let writer: OneShotWriter = { _, input in
            seen.withLock { $0.append(input) }
            if input.contains("느린 줄") { try await Task.sleep(for: .seconds(10)) }
            if input.contains("옆 사람 줄") { return #"{"to":"other","why":"옆 사람에게 한 말"}"# }
            if input.contains("애매한 줄") { return #"{"to":"unsure","why":"혼잣말 같아요"}"# }
            if input.contains("이상한 줄") { return "모르겠어요" }
            return #"{"to":"darvis","why":""}"#
        }
        PhoneAddressee.bound = PhoneAddressee(judge: { line, context in await AddresseeJudge.judge(line, context: context, writer: writer) },
                                              warm: { warmed.withLock { $0 += 1 } })
        try require(try await remote.info().supportsAddressee == true, "bound: info says supportsAddressee")
        try require(await phone.supportsAddressee(), "bound: the phone's gate turns on")

        let context = AddresseeContext(lines: [.init(speaker: .darvis, text: "걸어서 8분이에요.", verdict: nil),
                                               .init(speaker: .heard, text: "고마워", verdict: "보냄")], frontApp: nil, secondsSinceDarvis: 3)
        try require(try await remote.addresseeJudge("근처 파스타집 찾아줘", context: context) == .toDarvis, "darvis over TLS")
        try require(seen.withLock { $0.last ?? "" }.contains("Darvis: 걸어서 8분이에요.") && seen.withLock { $0.last ?? "" }.contains("Darvis가 말을 마친 지: 3초"),
                    "the context reaches the Mac's judge intact")
        try require(try await remote.addresseeJudge("옆 사람 줄", context: .init()) == .notForDarvis(AddresseeReason.person), "other over TLS")
        try require(try await remote.addresseeJudge("애매한 줄", context: .init()) == .unsure(AddresseeReason.selfTalk), "unsure over TLS")
        try require(try await remote.addresseeJudge("이상한 줄", context: .init()) == .unsure(AddresseeReason.failed), "garbage → unsure")
        let started = Date()
        let slow = try await remote.addresseeJudge("느린 줄", context: .init())
        let took = Date().timeIntervalSince(started)
        try require(slow == .unsure(AddresseeReason.failed) && took < 4.5, String(format: "timeout → unsure in %.2f s (Mac limit 3.5 s)", took))
        try require(await phone.verdict("느린 줄", context: .init(), limit: .milliseconds(300)) == .unsure(AddresseeReason.failed),
                    "the phone's own limit → unsure")
        try require(await phone.verdict("근처 파스타집 찾아줘", context: .init()) == .toDarvis, "the phone host's verdict over TLS")
        do { _ = try await remote.addresseeJudge(String(repeating: "가", count: 2_001), context: .init()); throw CheckError.failed("oversize line judged") }
        catch DarvisError.transport { print("PASS: an oversize line is refused") }
        try await remote.addresseeWarm()
        for _ in 0..<20 where warmed.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        try require(warmed.withLock { $0 } == 1, "addresseeWarm starts the Mac's judge")

        let stopped = LockedState(0)
        let idle = PhoneAddressee(judge: { _, _ in .toDarvis }, stop: { stopped.withLock { $0 += 1 } }, idleLimit: 0.3)
        _ = await idle.judge("a", context: .init())
        try await Task.sleep(for: .milliseconds(150))
        _ = await idle.judge("b", context: .init())
        try await Task.sleep(for: .milliseconds(200))
        try require(stopped.withLock { $0 } == 0, "a use pushes the idle stop back")
        try await Task.sleep(for: .milliseconds(400))
        try require(stopped.withLock { $0 } == 1, "idle → the judge stops once")

        try await phoneCallControllerCheck(remote: remote)
        print("PASS: phone addressee")
    }

    @MainActor
    static func phoneCallControllerCheck(remote: RemoteClient) async throws {
        let model = DarvisViewModel()
        let call = PhoneCallController(model: model, host: .remote(remote), startedAt: Date().addingTimeInterval(-252))
        var sent: [String] = []
        call.send = { text, _ in sent.append(text) }
        await call.start()
        try require(call.gateOn, "controller: gate on with a supporting Mac")
        func hear(_ text: String) { call.heard(HandsFreeUtterance(text: text, approvalID: nil, startedAt: Date(), voiced: 1.2)) }
        func settle(_ condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        }
        hear("근처 파스타집 찾아줘")
        try await settle { sent.count == 1 }
        try require(sent == ["근처 파스타집 찾아줘"] && call.lastSaid == "근처 파스타집 찾아줘", "controller: a line for Darvis is sent")
        hear("옆 사람 줄")
        try await settle { call.ignored != nil }
        try require(call.ignored?.text == "옆 사람 줄" && sent.count == 1 && call.aside, "controller: an other line becomes the pill, not sent")
        hear("민수야 이거 봐")
        try await settle { call.ignored?.text == "민수야 이거 봐" }
        try require(call.ignored?.text == "민수야 이거 봐", "controller: only the latest ignored line is shown")
        call.sendIgnored()
        try require(sent.last == "민수야 이거 봐" && call.ignored == nil, "controller: 보내기 sends exactly that line")
        let summary = call.end(at: call.startedAt.addingTimeInterval(252))
        try require(summary.line == "통화 4분 12초 · 안 보낸 말 1개", "summary line: \(summary.line)")
        hear("끝난 뒤의 말")
        try require(sent.count == 2, "controller: nothing is sent after the call ended")

        let old = PhoneCallController(model: model, host: PhoneCallJudgeHost(supportsAddressee: { false }, judge: { _, _ in .notForDarvis("x") }))
        var oldSent: [String] = []
        old.send = { text, _ in oldSent.append(text) }
        await old.start()
        old.heard(HandsFreeUtterance(text: "민수야 이거 봐", approvalID: nil, startedAt: Date(), voiced: 1))
        try require(!old.gateOn && oldSent == ["민수야 이거 봐"] && old.ignored == nil, "old host: every line is sent, nothing about the gate shows")
        old.end()

        var approval = TaskRecord(kind: .conversation, title: "보내기", prompt: "엄마한테 보내줘", target: "Darvis", status: .awaitingApproval)
        approval.pendingApproval = CodexApprovalRequest(kind: .browser, command: "보내기", cwd: CallApproval.screenTarget, reason: "‘엄마’에게 보낼까요?")
        var input = TaskRecord(kind: .codex, title: "질문", prompt: "고쳐줘", target: "Codex", status: .awaitingInput)
        input.pendingInput = CodexInputRequest(questions: [.init(id: "q", header: "", question: "어느 기기?", options: [.init(label: "Mac", description: ""), .init(label: "iPhone", description: "")], allowsFreeText: false)], isBlocking: true)
        let candidates = PhoneCallWaiting.candidates(tasks: [approval, input], machine: "맥북")
        try require(candidates.count == 2, "waiting: two candidates")
        try require(candidates[0].who == "Darvis · 맥북" && candidates[0].speakable && candidates[0].options.map(\.number) == [1, 3],
                    "waiting: a conversation send approval offers 1 and 3 and takes 응 해줘")
        try require(candidates[1].who == "Codex · 맥북" && candidates[1].options.map(\.label) == ["Mac", "iPhone"] && !candidates[1].speakable,
                    "waiting: a Codex question shows its options, buttons only")
        print("PASS: phone call controller")
    }
}
