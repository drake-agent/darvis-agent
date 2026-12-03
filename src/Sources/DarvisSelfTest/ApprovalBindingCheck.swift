import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func approvalBindingCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-approval-binding-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        func pending(_ approval: CodexApprovalRequest) async throws -> TaskRecord {
            let task = try await store.submit(.init(kind: .codex, prompt: "synthetic"))
            _ = try await store.update(task.id, generation: 0, status: .running)
            try await store.awaitApproval(task.id, generation: 0, approval: approval)
            guard let record = await store.get(task.id) else { throw CheckError.failed("task kept") }
            return record
        }
        func refusedUnstamped(_ message: String, _ claim: () async throws -> Bool) async throws {
            do {
                _ = try await claim()
                throw CheckError.failed(message)
            } catch DarvisError.unsupported(let line) where line == TaskStore.unstampedDecision { }
        }
        func isDigest(_ text: String?) -> Bool {
            guard let text else { return false }
            return text.count == 64 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
        }

        var asked = CodexApprovalRequest(kind: .command, command: "swift build", cwd: "/synthetic", reason: "빌드 확인")
        asked.standing = "run|com.example.app|빌드"
        asked.irreversible = "send_message"
        let record = try await pending(asked)
        guard let shown = record.pendingApproval else { throw CheckError.failed("the proposal is pending") }
        try require(isDigest(shown.proposalDigest), "the pending proposal carries a 64-hex store digest")
        try require(shown == asked && asked.proposalDigest == nil, "a stamped proposal equals the unstamped request")
        var full = shown
        full.files = [CodexFileChange(path: "a.swift", operation: "update", diff: "+a")]
        full.canvasBox = CanvasBoxPin(id: "counts", label: "진행 카드 수", call: UUID())
        let encodedKeys = Set(((try JSONSerialization.jsonObject(with: JSONEncoder().encode(full))) as? [String: Any] ?? [:]).keys)
        let variants: [String: (inout CodexApprovalRequest) -> Void] = [
            "id": { $0.id = UUID() }, "kind": { $0.kind = .browser }, "command": { $0.command = "swift test" },
            "cwd": { $0.cwd = "/another" }, "reason": { $0.reason = "다른 이유" }, "files": { $0.files = [] },
            "expiresAt": { $0.expiresAt.addTimeInterval(60) }, "standing": { $0.standing = "other" },
            "irreversible": { $0.irreversible = "delete_file" }, "proposalDigest": { $0.proposalDigest = nil },
            "canvasBox": { $0.canvasBox?.label = "막대 차트" },
        ]
        try require(encodedKeys == Set(variants.keys), "every encoded proposal field is listed in this check")
        for (key, change) in variants where key != "proposalDigest" {
            var other = full
            change(&other)
            try require(other != full, "== compares \(key)")
        }

        do {
            let task = try await pending(asked)
            for stamp in [nil, ""] as [String?] {
                var unstamped = CodexApprovalSubmission(approval: task.pendingApproval!, decision: .accept)
                unstamped.proposalSHA256 = stamp
                try await refusedUnstamped("a decision with no stamp was recorded") {
                    try await store.claimApproval(task.id, generation: 0, submission: unstamped)
                }
                let after = await store.get(task.id)
                try require(after?.pendingApproval == task.pendingApproval && after?.status == .awaitingApproval
                            && (after?.approvalHistory ?? []).isEmpty, "a decision with no stamp was recorded")
            }
        }

        let decision = CodexApprovalSubmission(approval: shown, decision: .accept)
        let wire = try JSONDecoder().decode(CodexApprovalSubmission.self, from: JSONEncoder().encode(decision))
        try require(wire == decision && wire.proposalSHA256 == shown.proposalDigest, "a decision keeps its digest over the JSON wire")

        let fields: [(String, (inout CodexApprovalRequest) -> Void)] = [
            ("command", { $0.command = "rm -rf build" }), ("cwd", { $0.cwd = "/another" }), ("reason", { $0.reason = "다른 이유" }),
            ("expiry", { $0.expiresAt.addTimeInterval(120) }), ("standing", { $0.standing = "run|com.other.app|삭제" }),
            ("irreversible", { $0.irreversible = "delete_file" }),
        ]
        for (name, change) in fields {
            let task = try await pending(asked)
            guard let old = task.pendingApproval else { throw CheckError.failed("the old proposal is pending") }
            var replaced = asked
            change(&replaced)
            try await store.resolveApproval(task.id, approvalID: old.id)
            try await store.awaitApproval(task.id, generation: 0, approval: replaced)
            let stale = CodexApprovalSubmission(approval: old, decision: .accept)
            do {
                _ = try await store.claimApproval(task.id, generation: 0, submission: stale)
                throw CheckError.failed("a decision on the old \(name) was accepted")
            } catch DarvisError.replayConflict { }
            let after = await store.get(task.id)
            try require(after?.pendingApproval == replaced && after?.status == .awaitingApproval
                        && (after?.approvalHistory ?? []).isEmpty, "a decision on the old \(name) is refused and the new proposal stays pending")
        }

        let forged = try await pending(asked)
        for digest in ["00", String(repeating: "ab", count: 32)] {
            var bad = CodexApprovalSubmission(approval: forged.pendingApproval!, decision: .accept)
            bad.proposalSHA256 = digest
            do {
                _ = try await store.claimApproval(forged.id, generation: 0, submission: bad)
                throw CheckError.failed("digest \"\(digest)\" was accepted")
            } catch DarvisError.replayConflict { }
            let after = await store.get(forged.id)
            try require(after?.pendingApproval == forged.pendingApproval && after?.status == .awaitingApproval
                        && (after?.approvalHistory ?? []).isEmpty, "digest \"\(digest.prefix(8))\" is refused and changes nothing")
        }

        async let first = store.claimApproval(record.id, generation: 0, submission: wire)
        async let retry = store.claimApproval(record.id, generation: 0, submission: wire)
        let results = try await [first, retry]
        try require(results.filter { $0 }.count == 1, "the same decision sent twice at once makes one claim")
        var stripped = wire
        stripped.proposalSHA256 = nil
        try await refusedUnstamped("a resend without the digest was accepted") {
            try await store.claimApproval(record.id, generation: 0, submission: stripped)
        }

        let reopened = try TaskStore(directory: root)
        try require(await reopened.get(record.id)?.approvalHistory?.first?.submission == wire,
                    "history keeps the decision with its digest after a reopen")

        var secret = CodexApprovalRequest(kind: .command, command: "curl -H 'access_token=ya29bindingsecret' https://example.com", cwd: "/synthetic")
        secret.reason = "확인"
        let secretTask = try await pending(secret)
        let bigDiff = "+" + String(repeating: "x", count: 300_000)
        let fileTask = try await pending(CodexApprovalRequest(kind: .fileChange, files: [CodexFileChange(path: "big.swift", operation: "update", diff: bigDiff)]))
        var oversized = fileTask
        oversized.result = String(repeating: "a", count: ReplyFrame.pageBudget)
        let copies: [(String, TaskRecord, (CodexApprovalRequest) -> Bool)] = [
            ("command hidden", secretTask, { $0.command == SecretText.Strict.hiddenLine }),
            ("diff clipped", oversized, { $0.files.first?.diff != bigDiff && ($0.files.first?.diff.utf8.count ?? 0) <= 8_000 }),
        ]
        for (name, stored, changed) in copies {
            let phone = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(ReplyFrame.fit(stored)))
            guard let card = phone.pendingApproval else { throw CheckError.failed("the phone copy (\(name)) shows the card") }
            try require(changed(card) && card != stored.pendingApproval, "the phone copy differs from the store (\(name))")
            try require(card.proposalDigest == stored.pendingApproval?.proposalDigest, "the phone copy keeps the digest (\(name))")
            let claimed = try await store.claimApproval(stored.id, generation: 0,
                                                        submission: CodexApprovalSubmission(approval: card, decision: .decline))
            try require(claimed, "a decision from the phone copy is claimed (\(name))")
        }

        let legacyTask = try await pending(asked)
        let legacyJSON = try JSONEncoder().encode(CodexApprovalSubmission(approvalID: legacyTask.pendingApproval!.id, decision: .accept))
        try require(!String(decoding: legacyJSON, as: UTF8.self).contains("proposalSHA256"), "the older decision has no digest key")
        let legacy = try JSONDecoder().decode(CodexApprovalSubmission.self, from: legacyJSON)
        try await refusedUnstamped("a decision with no stamp was recorded") {
            try await store.claimApproval(legacyTask.id, generation: 0, submission: legacy)
        }
        let legacyAfter = await store.get(legacyTask.id)
        try require(legacyAfter?.status == .awaitingApproval && (legacyAfter?.approvalHistory ?? []).isEmpty,
                    "a decision with no stamp was recorded")
        let barTask = try await pending(CodexApprovalRequest(kind: .command, command: "pwd", cwd: "/synthetic"))
        let barShown = barTask.pendingApproval!
        try await store.resolveApproval(barTask.id, approvalID: barShown.id)
        var relisted = barShown
        relisted.command = "ls"
        relisted.proposalDigest = nil
        try await store.awaitApproval(barTask.id, generation: 0, approval: relisted)
        guard let now = await store.get(barTask.id), let nowDigest = now.pendingApproval?.proposalDigest else { throw CheckError.failed("re-asked") }
        let bar = BubbleBar.Bar(taskID: barTask.id, kind: barTask.kind,
                                content: .approve(command: "pwd", approvalID: barShown.id, digest: barShown.proposalDigest))
        try require(BubbleBar.stillHolds(bar, task: barTask) && !BubbleBar.stillHolds(bar, task: now)
                    && BubbleBar.watchKey(for: barTask, stopping: false) != BubbleBar.watchKey(for: now, stopping: false),
                    "the notch bar folds when the proposal under its approval id is replaced")
        let phoneOld = PhoneCallWaiting.candidates(tasks: [barTask], machine: "Mac").first?.source
        let phoneNew = PhoneCallWaiting.candidates(tasks: [now], machine: "Mac").first?.source
        try require(phoneOld == .approval(taskID: barTask.id, approvalID: barShown.id, digest: barShown.proposalDigest)
                    && phoneNew == .approval(taskID: barTask.id, approvalID: barShown.id, digest: nowDigest) && phoneOld != phoneNew,
                    "the phone call card carries the shown proposal's stamp")
        try await approvalEntryCases(store: store)
        try await liveShownCases(store: store)
        print("APPROVAL_BINDING_OK")
    }

    @MainActor
    static func approvalEntryCases(store: TaskStore) async throws {
        func pending(_ approval: CodexApprovalRequest, kind: TaskKind = .codex) async throws -> TaskRecord {
            let task = try await store.submit(.init(kind: kind, prompt: "synthetic"))
            _ = try await store.update(task.id, generation: 0, status: .running)
            try await store.awaitApproval(task.id, generation: 0, approval: approval)
            guard let record = await store.get(task.id) else { throw CheckError.failed("task kept") }
            return record
        }
        func reask(_ task: TaskRecord, _ replaced: CodexApprovalRequest) async throws -> TaskRecord {
            try await store.resolveApproval(task.id, approvalID: task.pendingApproval!.id)
            try await store.awaitApproval(task.id, generation: 0, approval: replaced)
            guard let record = await store.get(task.id) else { throw CheckError.failed("task kept") }
            return record
        }
        func model(_ listed: [TaskRecord]) async -> (DarvisViewModel, BindingClient) {
            let client = BindingClient(store: store, listed: listed)
            let model = DarvisViewModel(client: client)
            model.isConnected = true
            model.tasks = listed
            return (model, client)
        }
        func settle() async throws {
            for _ in 0..<40 { await Task.yield() }
            try await Task.sleep(for: .milliseconds(30))
            for _ in 0..<40 { await Task.yield() }
        }
        func nothingSent(_ client: BindingClient, _ task: TaskRecord, _ message: String) async throws {
            let after = await store.get(task.id)
            let none = await client.calls.isEmpty
            try require(none && after?.status == .awaitingApproval
                        && after?.pendingApproval?.proposalDigest == task.pendingApproval?.proposalDigest
                        && (after?.approvalHistory ?? []).isEmpty, message)
        }
        func claimed(_ client: BindingClient, _ task: TaskRecord, _ message: String) async throws {
            let after = await store.get(task.id)
            let calls = await client.calls.count, claims = await client.claims
            try require(calls == 1 && claims == 1 && after?.pendingApproval == nil
                        && after?.approvalHistory?.count == 1, message)
        }

        let first = CodexApprovalRequest(kind: .fileChange, files: [CodexFileChange(path: "big.swift", operation: "update",
                                                                                     diff: String(repeating: "+let first = 1\n", count: 20_000))])
        var second = first
        second.files = [CodexFileChange(path: "big.swift", operation: "update", diff: String(repeating: "+let second = 2\n", count: 20_000))]
        func phoneCopy(_ record: TaskRecord) throws -> TaskRecord {
            var oversized = record
            oversized.result = String(repeating: "build step done\n", count: ReplyFrame.pageBudget / 15)
            return try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(ReplyFrame.fit(oversized)))
        }
        do {
            let a = try await pending(first)
            let copyA = try phoneCopy(a)
            let b = try await reask(a, second)
            let copyB = try phoneCopy(b)
            try require(copyA.pendingApproval == copyB.pendingApproval
                        && copyA.pendingApproval?.proposalDigest != copyB.pendingApproval?.proposalDigest
                        && copyA.pendingApproval?.proposalDigest != nil && copyB.pendingApproval?.proposalDigest != nil,
                        "the clipped copies of A and B compare == and keep different stamps")
            let (vm, client) = await model([copyB])
            vm.decideApproval(task: copyA, decision: .accept)
            try await settle()
            let oldSent = await client.calls.isEmpty
            try require(oldSent, "an old card's decision was sent")
            let reread = await client.listCalls
            try require(reread > 0, "an old card's decision reads the list again")
            try await nothingSent(client, copyB, "A's card sends nothing and B stays pending")
            vm.decideApproval(task: copyB, decision: .accept)
            try await settle()
            try await claimed(client, copyB, "B's card is claimed")
            let sentB = await client.calls.first?.proposalSHA256
            try require(sentB == copyB.pendingApproval?.proposalDigest, "B's decision carries B's stamp")
        }

        for side in ["card", "record"] {
            let task = try await pending(CodexApprovalRequest(kind: .command, command: "swift build", cwd: "/synthetic"))
            var bare = task
            bare.pendingApproval?.proposalDigest = nil
            let (vm, client) = await model([side == "card" ? task : bare])
            vm.decideApproval(task: side == "card" ? bare : task, decision: .accept)
            try await settle()
            try await nothingSent(client, task, "a stamp on the \(side == "card" ? "record" : "card") only sends nothing")
        }

        do {
            let a = try await pending(CodexApprovalRequest(kind: .command, command: "pwd", cwd: "/synthetic"))
            var nextProposal = a.pendingApproval!
            nextProposal.command = "ls"
            nextProposal.proposalDigest = nil
            let (vm, client) = await model([a])
            let call = PhoneCallController(model: vm, host: nil)
            call.tick()
            guard let shownA = call.waiting else { throw CheckError.failed("the call card shows A") }
            let b = try await reask(a, nextProposal)
            vm.tasks = [b]
            await client.list([b])
            call.tick()
            guard let shownB = call.waiting, shownB != shownA else { throw CheckError.failed("the call card now shows B") }
            call.choose(1, shown: shownA)
            try await settle()
            try await nothingSent(client, b, "a phone button rendered for A sends nothing while B is waiting")
            call.choose(1, shown: shownB)
            try await settle()
            try await claimed(client, b, "a phone button rendered for B is claimed")
        }

        do {
            let a = try await pending(CodexApprovalRequest(kind: .command, command: "pwd", cwd: "/synthetic"))
            var lsProposal = a.pendingApproval!
            lsProposal.command = "ls"
            lsProposal.proposalDigest = nil
            let b = try await reask(a, lsProposal)
            let (vm, client) = await model([b])
            vm.decideApproval(task: a, decision: .decline)
            try await settle()
            try await nothingSent(client, b, "the `pwd` card sends nothing while `ls` is pending")
            let reread = await client.listCalls
            try require(reread > 0, "the `pwd` card's decision reads the list again")
        }

        do {
            let a = try await pending(CodexApprovalRequest(kind: .command, command: "pwd", cwd: "/synthetic"))
            let (vm, client) = await model([a])
            let call = PhoneCallController(model: vm, host: nil)
            call.tick()
            guard let shownA = call.waiting else { throw CheckError.failed("the call card shows A") }
            var question = TaskRecord(kind: .codex, title: "질문", prompt: "질문", target: "Codex", status: .awaitingInput)
            question.pendingInput = CodexInputRequest(questions: [.init(id: "go", header: "진행", question: "계속할까요?",
                                                                        options: [.init(label: "예", description: "")], allowsFreeText: false)],
                                                      isBlocking: true)
            vm.tasks = [question]
            await client.list([question])
            call.tick()
            guard case .input? = call.waiting?.source else { throw CheckError.failed("the call card now shows the question") }
            call.choose(1, shown: shownA)
            try await settle()
            let answers = await client.answers, calls = await client.calls.count
            try require(answers == 0 && calls == 0, "a button rendered for approval A answers nothing once a question replaced it")
        }

        do {
            func asking(_ id: String, _ text: String, _ label: String) -> TaskRecord {
                var record = TaskRecord(kind: .codex, title: "질문", prompt: "질문", target: "Codex", status: .awaitingInput)
                record.pendingInput = CodexInputRequest(questions: [.init(id: id, header: "진행", question: text,
                                                                          options: [.init(label: label, description: "")], allowsFreeText: false)],
                                                        isBlocking: true)
                return record
            }
            let questionA = asking("a", "계속할까요?", "예")
            let (vm, client) = await model([questionA])
            let call = PhoneCallController(model: vm, host: nil)
            call.tick()
            guard let shownA = call.waiting, case .input = shownA.source else { throw CheckError.failed("the call card shows question A") }
            var questionB = asking("b", "지울까요?", "예")
            questionB.id = questionA.id
            vm.tasks = [questionB]
            await client.list([questionB])
            call.tick()
            guard let shownB = call.waiting, shownB != shownA else { throw CheckError.failed("the call card now shows question B") }
            call.choose(1, shown: shownA)
            try await settle()
            let staleAnswers = await client.answers
            try require(staleAnswers == 0 && call.waiting == shownB, "a button rendered for question A answers nothing once B replaced it")
            call.choose(1, shown: shownB)
            try await settle()
            let liveAnswers = await client.answers
            try require(liveAnswers == 1, "question B's own button answers it")
        }

        do {
            var press = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget, reason: "r")
            press.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: "새 문서")
            let talk = try await pending(press, kind: .conversation)
            let coding = try await pending(CodexApprovalRequest(kind: .command, command: "pwd", cwd: "/synthetic"))
            let talkCard = PhoneCallWaiting.candidates(tasks: [talk], machine: "Mac").first
            let codingCard = PhoneCallWaiting.candidates(tasks: [coding], machine: "Mac").first
            try require(talkCard?.spokenApproval?.approvalID == talk.pendingApproval?.id && talkCard?.spokenApproval?.taskID == talk.id
                        && talkCard?.spokenApproval?.digest == talk.pendingApproval?.proposalDigest
                        && codingCard != nil && codingCard?.spokenApproval == nil,
                        "only a shown conversation approval card is noted for voice, with its stamp")
        }

        do {
            var press = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget, reason: "r")
            press.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: "새 문서")
            let a = try await pending(press, kind: .conversation)
            let shownA = a.pendingApproval!
            var nextProposal = shownA
            nextProposal.command = "앱 버튼 누르기: Numbers · 표 붙여넣기"
            nextProposal.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: "표 붙여넣기")
            nextProposal.proposalDigest = nil
            let b = try await reask(a, nextProposal)
            let shownB = b.pendingApproval!
            let listener = HandsFreeListener(transcriber: { SilentTranscriber() }, inputAvailable: { true }, permission: { true },
                                             speechPermission: { .authorized })
            listener.engineEnabled = false
            let now = HandsFreeClock.now()
            listener.noteApproval(shownA.id, digest: shownA.proposalDigest, task: a.id, at: now - 2)
            listener.noteApproval(shownB.id, digest: shownB.proposalDigest, task: b.id, at: now - 1)
            listener.audioStarted(at: now - 1.5, bargeIn: false)
            try require(listener.openSegment?.approval == shownA.id && listener.openSegment?.approvalDigest == shownA.proposalDigest
                        && listener.openSegment?.approvalTask == a.id,
                        "a segment begun while A was on screen carries A's task, id and stamp")
            listener.audioStarted(at: now - 0.5, bargeIn: false)
            try require(listener.openSegment?.approvalDigest == shownB.proposalDigest, "a segment begun after B appeared carries B's stamp")
            let (vm, client) = await model([b])
            let pairB = ShownApproval(pendingOf: b)
            vm.sendHandsFree("응 해줘", heard: HandsFreeUtterance(text: "응 해줘", approvalID: shownA.id, approvalDigest: shownA.proposalDigest,
                                                                approvalTask: a.id, startedAt: Date(), voiced: 1.2), shown: pairB)
            try await settle()
            try await nothingSent(client, b, "a voice answer recorded for A sends nothing while B is pending")
            vm.sendHandsFree("응 해줘", heard: HandsFreeUtterance(text: "응 해줘", approvalID: shownB.id, approvalDigest: shownB.proposalDigest,
                                                                approvalTask: b.id, startedAt: Date(), voiced: 1.2), shown: pairB)
            try await settle()
            try await claimed(client, b, "a voice answer recorded for B decides B")
        }

        do {
            let task = try await pending(CodexApprovalRequest(kind: .command, command: "swift test", cwd: "/synthetic"))
            var bare = task
            bare.pendingApproval?.proposalDigest = nil
            let (vm, client) = await model([bare])
            vm.decideApproval(task: bare, decision: .accept)
            try await settle()
            try await nothingSent(client, task, "both stamps nil: nothing is sent")
            try require(vm.errorMessage == DarvisViewModel.unstampedMacLine, "both stamps nil: the Mac update line shows")
        }

        do {
            let a = try await pending(screenPress("새 문서"), kind: .conversation)
            let pairA = ShownApproval(pendingOf: a)
            var nextProposal = a.pendingApproval!
            nextProposal.command = "앱 버튼 누르기: Numbers · 표 붙여넣기"
            nextProposal.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: "표 붙여넣기")
            nextProposal.proposalDigest = nil
            let b = try await reask(a, nextProposal)
            let pairB = ShownApproval(pendingOf: b)
            try require(pairA != nil && pairB != nil && pairA != pairB, "A and B have different shown pairs")
            let (vm, client) = await model([b])
            vm.sendHandsFree("1", heard: nil, shown: pairA)
            try await settle()
            try await nothingSent(client, b, "a typed answer decided a proposal the screen did not show")
            vm.sendHandsFree("1", heard: nil, shown: nil)
            try await settle()
            try await nothingSent(client, b, "a typed answer with no card shown sent a decision")
            vm.sendHandsFree("1", heard: nil, shown: pairB)
            try await settle()
            try await claimed(client, b, "a typed answer on B's shown card decides B")
        }

        do {
            let since = Date().addingTimeInterval(-60)
            func turn(_ command: String, plan: Bool = false) -> TaskRecord {
                var record = TaskRecord(kind: .conversation, title: "대화", prompt: "x", target: "Darvis", status: .awaitingApproval)
                var approval = CodexApprovalRequest(kind: .browser, command: command, cwd: CallApproval.screenTarget, reason: "r")
                approval.proposalDigest = String(repeating: "cd", count: 32)
                record.pendingApproval = approval
                if plan { record.conversationPlan = ConversationPlan(title: "t", steps: [AgentPlanItem(text: "a", status: .inProgress)]) }
                return record
            }
            let one = turn("앱 버튼 누르기: Numbers · 새 문서", plan: true)
            let two = turn("앱 버튼 누르기: Numbers · 표 붙여넣기")
            func rule(_ tasks: [TaskRecord], lite: Bool, card: CallLiteCard = .transcript, layout: CallLayout = .pill,
                      visible: Bool = true) -> ShownApproval? {
                CallWindowState.shownApproval(tasks: tasks, since: since, lite: lite, liteCard: card, layout: layout, visible: visible)
            }
            var bare = one
            bare.pendingApproval?.proposalDigest = nil
            try require(rule([one], lite: true, card: .settings) == nil, "lite with Settings open shows no approval")
            try require(rule([one], lite: true, visible: false) == nil && rule([one], lite: false, layout: .work, visible: false) == nil,
                        "a window that is not visible shows no approval")
            try require(rule([one, two], lite: true) == nil, "lite with two waiting turns shows no approval")
            try require(rule([one], lite: false, layout: .call) == nil, "the full call layout shows no approval")
            try require(rule([bare], lite: true) == nil, "an unstamped approval is never shown for a decision")
            try require(rule([one], lite: true) == ShownApproval(pendingOf: one), "lite transcript shows its one waiting turn")
            var older = one, newer = two
            older.createdAt = since.addingTimeInterval(5); newer.createdAt = since.addingTimeInterval(9)
            try require(rule([newer, older], lite: true, card: .answer) == ShownApproval(pendingOf: older),
                        "the lite answer card shows (and binds) the oldest waiting turn")
            try require(rule([newer, older], lite: true, card: .answer, visible: false) == nil, "a hidden answer card binds nothing")
            var bareOlder = older
            bareOlder.pendingApproval?.proposalDigest = nil
            try require(rule([newer, bareOlder], lite: true, card: .answer) == nil,
                        "the shown (oldest) approval has no stamp: the newer one does not bind in its place")
            try require(rule([one], lite: true, card: .none) == nil, "the folded pill shows no approval")
            try require(rule([one, two], lite: false, layout: .work) == ShownApproval(pendingOf: one)
                        && CallWorkPanel.turn(in: [one, two], since: since)?.id == one.id,
                        "the full work layout shows the work panel's turn")
        }

        do {
            let a = try await pending(screenPress("새 문서"), kind: .conversation)
            let shownA = a.pendingApproval!
            let (vm, client) = await model([a])
            vm.sendHandsFree("응 해줘", heard: HandsFreeUtterance(text: "응 해줘", approvalID: shownA.id, approvalDigest: shownA.proposalDigest,
                                                                approvalTask: a.id, startedAt: Date(), voiced: 1.2), shown: nil)
            try await settle()
            try await nothingSent(client, a, "a voice answer delivered with no card shown sent a decision")
        }
    }

    @MainActor
    static func liveShownCases(store: TaskStore) async throws {
        func pending(_ approval: CodexApprovalRequest) async throws -> TaskRecord {
            let task = try await store.submit(.init(kind: .conversation, prompt: "synthetic"))
            _ = try await store.update(task.id, generation: 0, status: .running)
            try await store.awaitApproval(task.id, generation: 0, approval: approval)
            guard let record = await store.get(task.id) else { throw CheckError.failed("task kept") }
            return record
        }
        do {
            let a = try await pending(screenPress("새 문서"))
            let vm = DarvisViewModel(client: nil)
            vm.tasks = [a]
            let call = PhoneCallController(model: vm, host: nil)
            call.tick()
            try require(call.shownApproval == ShownApproval(pendingOf: a), "the phone call shows A")
            var question = TaskRecord(kind: .codex, title: "질문", prompt: "질문", target: "Codex", status: .awaitingInput)
            question.pendingInput = CodexInputRequest(questions: [.init(id: "go", header: "진행", question: "계속할까요?",
                                                                        options: [.init(label: "예", description: "")], allowsFreeText: false)],
                                                      isBlocking: true)
            vm.tasks = [a, question]
            try require(call.shownApproval == nil, "a phone card replaced since the last tick is no longer shown")
        }
        do {
            let a = try await pending(screenPress("새 문서"))
            let shownA = ShownApproval(pendingOf: a)
            let listener = HandsFreeListener(transcriber: { SilentTranscriber() }, inputAvailable: { true }, permission: { true },
                                             speechPermission: { .authorized })
            listener.engineEnabled = false
            var live: ShownApproval? = shownA
            listener.liveShown = { live }
            let now = HandsFreeClock.now()
            listener.noteShown(shownA, at: now - 2)
            live = nil
            listener.audioStarted(at: now - 1, bargeIn: false)
            try require(listener.openSegment?.approval == nil && listener.openSegment?.approvalTask == nil,
                        "a recording begun while the window showed no card keeps no pair")
            live = shownA
            listener.audioStarted(at: now - 0.5, bargeIn: false)
            try require(listener.openSegment?.approvalTask == a.id, "a recording begun while A is shown keeps A")
        }
    }

    private static func screenPress(_ label: String) -> CodexApprovalRequest {
        var press = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · \(label)", cwd: CallApproval.screenTarget, reason: "r")
        press.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: label)
        return press
    }
}

private actor BindingClient: DarvisClient {
    let store: TaskStore
    private var listed: [TaskRecord]
    private(set) var calls: [CodexApprovalSubmission] = []
    private(set) var claims = 0
    private(set) var listCalls = 0
    private(set) var answers = 0
    init(store: TaskStore, listed: [TaskRecord]) { self.store = store; self.listed = listed }
    func list(_ records: [TaskRecord]) { listed = records }
    func listTasks() async throws -> [TaskRecord] { listCalls += 1; return listed }
    func answer(_ id: UUID, submission: CodexInputSubmission) async throws -> TaskRecord {
        answers += 1
        throw DarvisError.missingTask
    }
    func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord {
        calls.append(submission)
        if try await store.claimApproval(id, generation: 0, submission: submission) { claims += 1 }
        guard let record = await store.get(id) else { throw DarvisError.missingTask }
        listed = listed.map { $0.id == id ? record : $0 }
        return record
    }
    func submit(_ request: TaskRequest) async throws -> TaskRecord { throw DarvisError.missingTask }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
}

@MainActor
private final class SilentTranscriber: HandsFreeTranscribing {
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {}
    func cancel() {}
}

extension CodexApprovalSubmission {
    func withForeignID() -> CodexApprovalSubmission {
        var foreign = self
        foreign.approvalID = UUID()
        return foreign
    }
}
