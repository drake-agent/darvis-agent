import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func logicBugProperties(_ failures: inout [String]) {
        forAll("RequestRoute lets a named coding worker outrank textOnly/browser/app and keeps subset monotonicity", &failures) { g in
            let prefix = g.pick(["Codex로 ", "코덱스한테 ", "클로드 코드로 ", "Claude Code: "])
            let task = g.pick(["README.md 고쳐서 번역해 줘", "https://example.com 보고 코드 수정해 줘", "Safari 열지 말고 테스트 고쳐 줘"])
            let prompt = prefix + task
            guard RequestRoute.namesCodingWorker(prompt) else { return "not named worker: \(prompt)" }
            let all = Set(RequestRoute.Step.allCases)
            guard let winner = RequestRoute.first(prompt, among: all), winner == .agent || winner == .coding else {
                return "wrong winner for \(prompt)"
            }
            let subset = Set(RequestRoute.Step.allCases.filter { $0 == winner || g.bool() })
            guard RequestRoute.first(prompt, among: subset) == winner else { return "subset changed winner for \(prompt)" }
            return nil
        }

        forAll("CalculationCommand returns nil (never throws) on digit-led Korean/English prose", &failures) { g in
            let prose = g.pick([
                "\(g.int(1...12))시 회의 잡아줘",
                "\(g.int(1...9))-\(g.int(10...12))시 일정 확인해 줘",
                "\(g.int(1...5))/\(g.int(6...9)) 정도 정리해 줘",
                "2026-11-\(g.int(10...30)) 일정 알려줘",
                "\(g.int(1...99))개 파일 리뷰해 줘",
            ])
            do {
                if try CalculationCommand.parse(prose) != nil { return "parsed prose as calc: \(prose)" }
                return nil
            } catch {
                return "threw on prose: \(prose) (\(error))"
            }
        }

        forAll("TaskPRFollow ignores cited-only PRs and always preserves a worker's branch PR within the 3-PR cap", &failures) { g in
            let prNum = g.int(1...999)
            let cited = "참고로 https://github.com/o/r/pull/\(prNum) 와 비슷해요. " + g.prose(1...3)
            let base = Date(timeIntervalSince1970: 1_790_000_000)
            let workerID = UUID()
            let branchPR = TaskPRFollow.Target(repo: "o/r", number: 5000 + g.int(1...99))
            let extras = (0..<g.int(4...7)).map { k in "https://github.com/o/r/pull/\(100 + k)" }.joined(separator: " ")
            let task = TaskRecord(id: workerID, kind: .codex, title: "work", prompt: extras, target: "Codex",
                                  status: .running, result: cited, createdAt: base, updatedAt: base)
            let key = TaskPRFollow.workerKey(task, in: [task])
            let removed = TaskPRFollow.Target(repo: "o/r", number: 100)
            let follows = TaskPRFollow.follows(tasks: [task], branch: [key: branchPR], removed: [key: [removed]])
            if follows.count > TaskPRFollow.perWorker { return "exceeded cap: \(follows.count)" }
            if follows.contains(where: { $0.target == removed }) { return "returned removed PR" }
            if !follows.contains(where: { $0.target == branchPR }) { return "evicted branch PR" }
            if follows.contains(where: { $0.origin == .opened && $0.target.number == prNum }) { return "followed cited PR" }
            return nil
        }

        forAll("BotAssignment.promptContext stays within 1200 UTF-8 bytes while preserving 완료 기준 and 금지 행동 intact", &failures) { g in
            let resp = String(repeating: g.pick(["담당 설명 ", "코드 리뷰 ", "테스트 확인 ", "한글 설명 "]), count: g.int(20...120))
            let criteria = "모든 테스트 통과 " + g.word(3...8)
            let forbidden = "프로덕션 배포 금지 " + g.word(3...8)
            let bot = BotProfile(name: "리뷰봇", role: .coding,
                                 responsibility: resp, completionCriteria: criteria, forbiddenActions: forbidden,
                                 defaultWorkspace: "/tmp/repo")
            let assignment = bot.compareAssignment
            let ctx = assignment.promptContext
            if ctx.utf8.count > BotAssignment.promptContextBytes { return "exceeded byte cap: \(ctx.utf8.count)" }
            if !ctx.contains("완료 기준: " + criteria) { return "truncated 완료 기준" }
            if !ctx.contains("금지 행동: " + forbidden) { return "truncated 금지 행동" }
            return nil
        }

        forAll("ClaudeTranscripts.projectFolder maps every path to [A-Za-z0-9-] with equal scalar count and idempotence", &failures) { g in
            let path = "/" + g.list(1...5) { $0.text(1...8) }.joined(separator: "/")
            let slug = ClaudeTranscripts.projectFolder(path)
            if slug.unicodeScalars.count != path.unicodeScalars.count { return "scalar count changed: \(path)" }
            if !slug.unicodeScalars.allSatisfy({ ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A) || $0.value == 0x2D }) {
                return "non-slug scalar in \(slug)"
            }
            if ClaudeTranscripts.projectFolder(slug) != slug { return "not idempotent: \(slug)" }
            return nil
        }

        forAll("CompareRun.headAndTail + writerAnswer preserves both the opening and the conclusion", &failures) { g in
            let head = "HEAD-" + g.word(10...20) + "-"
            let tail = "-TAIL-" + g.word(10...20)
            let mid = String(repeating: g.pick(["가나다라 ", "abcdef ", "123456 "]), count: g.int(100...900))
            let full = head + mid + tail
            let stored = CompareRun.headAndTail(full, limit: 20_000)
            let shown = CompareRun.writerAnswer(stored)
            if !shown.hasPrefix(head) || !shown.hasSuffix(tail) { return "lost head or tail (len \(full.count))" }
            return nil
        }

        forAll("DasksAnswered keeps the 300 newest distinct keys in record order, never evicting newer ask keys for older note keys", runs: 20, &failures) { g in
            let suiteName = "darvis.prop.dasks.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = DasksAnswered(board: URL(string: "https://board.example.com")!, defaults: defaults)
            var order: [String] = []
            for i in 0..<340 {
                let key = i < 310 ? "note|c-\(i)" : "ask|c-\(i)-\(g.word(2...4))"
                store.record(key)
                order.removeAll { $0 == key }
                order.append(key)
            }
            let expected = Set(order.suffix(300))
            let actual = store.keys
            if actual != expected { return "expected \(expected.count) newest keys, got \(actual.count)" }
            return nil
        }

        forAll("Routine.next is strictly increasing and finite, never fires twice on DST fall-back, and whenLine never traps on invalid weekdays", &failures) { g in
            let tz = TimeZone(identifier: g.pick(["UTC", "Asia/Seoul", "America/New_York", "America/Los_Angeles"]))!
            let base = Date(timeIntervalSince1970: 1_793_500_000 + Double(g.int(-86_400...86_400)))
            let schedule: RoutineSchedule = g.pick([
                .daily(hour: g.int(0...23), minute: g.int(0...59)),
                .weekly(weekdays: [g.int(1...7)], hour: g.int(0...23), minute: g.int(0...59)),
                .every(minutes: g.int(5...120)),
            ])
            let r = Routine(title: "check", schedule: schedule, action: .remind(text: "hi"), delivery: .notch, createdAt: base.addingTimeInterval(-7200))
            guard let t1 = r.next(after: base, in: tz), let t2 = r.next(after: t1, in: tz) else { return "nil next for \(schedule)" }
            if !(t1 > base && t2 > t1 && t1.timeIntervalSince1970.isFinite && t2.timeIntervalSince1970.isFinite) {
                return "non-monotonic \(base) -> \(t1) -> \(t2)"
            }
            if case .daily = schedule {
                var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
                let c1 = cal.dateComponents([.year, .month, .day, .hour, .minute], from: t1)
                let c2 = cal.dateComponents([.year, .month, .day, .hour, .minute], from: t2)
                if c1 == c2 { return "DST duplicate wall time: \(t1) and \(t2)" }
            }
            let zeroEvery = Routine(title: "bad", schedule: .every(minutes: 0), action: .remind(text: "x"), delivery: .notch, createdAt: base)
            if zeroEvery.next(after: base, in: tz) != nil { return "every(0) returned non-nil" }
            let badWeek = RoutineSchedule.weekly(weekdays: [g.pick([0, -1, 8, Int.max])], hour: 9, minute: 0)
            _ = Routine.whenLine(badWeek, in: tz)
            return nil
        }

        forAll("EventInbox seen-key replacement keeps seen count bounded while still rejecting duplicates of the current key", runs: 30, &failures) { g in
            var state = EventInboxState()
            state.subscriptions = [EventSubscription(id: "sub", source: EventInbox.localSource, targetID: "sub",
                                                     eventTypes: [], selfActors: [], enabled: true)]
            let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
            var prev: String?
            for step in 0..<25 {
                let key = "f-\(step)-\(g.word(3...6))"
                let (verdict, next) = EventInbox.decideLocal(LocalEvent(subscriptionID: "sub", key: key, separate: true, replaces: prev), state: state, now: now)
                state = next
                if verdict.reason != .accepted { return "step \(step) not accepted: \(verdict.reason)" }
                if state.seen.count != 1 { return "seen count grew to \(state.seen.count)" }
                let (dup, _) = EventInbox.decideLocal(LocalEvent(subscriptionID: "sub", key: key), state: state, now: now)
                if dup.reason != .duplicate { return "current key not duplicate" }
                prev = key
            }
            return nil
        }

        forAll("CanvasMark.target is translation and scale invariant, CanvasCardBatch is order-independent, and FixPlan refuses path traversal", &failures) { g in
            let nodes = (0..<4).map { i in
                CanvasNodeFrame(id: "n\(i)", kind: .agent, name: "A\(i)",
                                frame: CGRect(x: Double(g.int(0...200)), y: Double(g.int(0...200)),
                                              width: Double(g.int(40...120)), height: Double(g.int(40...120))))
            }
            let box = CGRect(x: Double(g.int(0...220)), y: Double(g.int(0...220)),
                             width: Double(g.int(20...100)), height: Double(g.int(20...100)))
            let dx = Double(g.int(-500...500)), dy = Double(g.int(-500...500))
            let k = Double(g.pick([1, 2, 4]))
            let baseHit = CanvasMark.target(box, nodes: nodes)?.id
            let shiftedNodes = nodes.map { CanvasNodeFrame(id: $0.id, kind: $0.kind, name: $0.name, frame: $0.frame.offsetBy(dx: dx, dy: dy)) }
            if CanvasMark.target(box.offsetBy(dx: dx, dy: dy), nodes: shiftedNodes)?.id != baseHit { return "not translation invariant" }
            let scaledNodes = nodes.map {
                CanvasNodeFrame(id: $0.id, kind: $0.kind, name: $0.name,
                                frame: CGRect(x: $0.frame.minX * k, y: $0.frame.minY * k, width: $0.frame.width * k, height: $0.frame.height * k))
            }
            let scaledBox = CGRect(x: box.minX * k, y: box.minY * k, width: box.width * k, height: box.height * k)
            if CanvasMark.target(scaledBox, nodes: scaledNodes)?.id != baseHit { return "not scale invariant" }
            let t = Date(timeIntervalSince1970: 1_790_000_000)
            let board = CanvasBoard(name: "테스트", folder: "/tmp/repo")
            let d1 = CanvasDraft(words: "첫째", nodeID: "n1", createdAt: t)
            let d2 = CanvasDraft(words: "둘째", nodeID: "n1", createdAt: t)
            let b1 = CanvasCardBatch.make(board: board, drafts: [d1, d2])
            let b2 = CanvasCardBatch.make(board: board, drafts: [d2, d1])
            if b1?.cards.map(\.requestID) != b2?.cards.map(\.requestID) { return "batch requestID order-dependent" }
            let badStamp = g.pick(["../../escape", "a/b", "..", ".", "x y"])
            if CanvasCardFixPlan.make(card: "t1", status: "todo", claimedBy: nil, prHead: nil, prOpen: false, base: "main", stamp: badStamp) != nil {
                return "accepted traversal stamp \(badStamp)"
            }
            if CanvasCardFixPlan.make(card: "..", status: "todo", claimedBy: nil, prHead: nil, prOpen: false, base: "main", stamp: "20261130") != nil {
                return "accepted .. card slug"
            }
            return nil
        }

        forAll("PhoneOutbox refuses both setHeld and saveEdit once a line has been marked attempted", runs: 40, &failures) { g in
            let suite = "darvis.prop.outbox.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            guard let endpoint = try? PairingEndpoint(host: "127.0.0.1", port: 8080, name: "Mac", identity: UUID(), secret: Data(repeating: 0x11, count: 32)) else {
                return "endpoint failed"
            }
            let outbox = PhoneOutbox(endpoint: endpoint, suiteName: suite)
            let original = g.prose(1...5)
            let item = PhoneOutboxItem(text: original, followUpTaskID: nil)
            guard outbox.append(item), outbox.markAttempted(item.id) else { return "setup failed" }
            if outbox.setHeld(item.id, true) { return "setHeld succeeded after attempted" }
            if outbox.saveEdit(item.id, text: "modified " + g.word(3...6)) { return "saveEdit succeeded after attempted" }
            guard let kept = outbox.items.first(where: { $0.id == item.id }), kept.text == original, kept.attempted == true else {
                return "item mutated after attempted"
            }
            return nil
        }

        forAll("SignalGroups.normalize is idempotent, <=160 chars, and invariant to appended log tails and UUIDs", &failures) { g in
            let uuid1 = UUID().uuidString
            let uuid2 = UUID().uuidString
            let base = "Error at /tmp/\(g.word(3...6)).swift line \(g.int(1...999)): task \(uuid1) failed"
            let sameShape = "Error at /var/\(g.word(3...6)).swift line \(g.int(1...999)): task \(uuid2) failed"
            let withTail = base + g.pick([" (마지막 로그: ", " · 로그: ", " stderr: "]) + g.prose(1...4)
            let n1 = SignalGroups.normalize(base)
            let n2 = SignalGroups.normalize(sameShape)
            let n3 = SignalGroups.normalize(withTail)
            if n1.isEmpty || n1.count > 160 || n1.contains("\n") { return "bad shape: \(n1)" }
            if SignalGroups.normalize(n1) != n1 { return "not idempotent: \(n1)" }
            if n1 != n2 { return "UUID/path/line changed norm: \(n1) vs \(n2)" }
            if n1 != n3 { return "tail changed norm: \(n1) vs \(n3)" }
            return nil
        }
    }
}
