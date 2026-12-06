import Foundation
@_spi(SelfTest) import DarvisCore
import DarvisHost
import DarvisUI
import UserNotifications

extension SelfTest {
    @MainActor
    static func phoneCallWakeCheck() async throws {
        setbuf(stdout, nil)
        let mac = "a4:83:e7:01:02:0f"
        let macBytes: [UInt8] = [0xa4, 0x83, 0xe7, 0x01, 0x02, 0x0f]

        do {
            let packet = try wakeValue(MacWaker.magicPacket(mac: "A4:83:E7:01:02:0f"), "PW-1 packet")
            let bytes = [UInt8](packet)
            var shape = bytes.count == 102 && bytes[0..<6].allSatisfy { $0 == 0xFF }
            for block in 0..<16 { shape = shape && Array(bytes[(6 + block * 6)..<(12 + block * 6)]) == macBytes }
            try require(shape && MacWaker.magicPacket(mac: "a4-83-e7-01-02-0f") == packet
                        && MacWaker.magicPacket(mac: "a4:83:e7:01:02") == nil && MacWaker.magicPacket(mac: "zz:83:e7:01:02:0f") == nil,
                        "PW-1 magic packet: 6 × FF then the MAC 16 times (102 bytes); dashes too; bad MACs nil")
        }

        try require(["192.168.0.12", "10.0.0.5", "172.16.3.4"].allSatisfy(MacWaker.sendsPacket(to:))
                    && !["100.101.102.103", "127.0.0.1", "mac.local"].contains(where: MacWaker.sendsPacket(to:)),
                    "PW-2 a LAN IPv4 gets a packet; Tailscale, loopback and names do not")

        do {
            let sends = WakeBox<[(Data, String, UInt16)]>([])
            let answers = WakeBox([false, false, false, true])
            let waker = MacWaker(mac: mac, host: "192.168.0.12",
                                 send: { data, host, port in sends.with { $0.append((data, host, port)) } },
                                 probe: { answers.with { $0.isEmpty ? true : $0.removeFirst() } },
                                 probeEvery: .milliseconds(20), limit: .seconds(2))
            let result = await waker.wake()
            let sent = sends.with { $0 }
            try require(result == .awake(probes: 4) && sent.count == 3
                        && sent.allSatisfy { $0.0.count == 102 && $0.1 == "192.168.0.12" && $0.2 == 9 },
                        "PW-3 awake after 4 probes; exactly 3 packets of 102 bytes to 192.168.0.12:9 (\(result))")
        }

        do {
            let probes = WakeBox(0)
            let waker = MacWaker(mac: mac, host: "192.168.0.12", send: { _, _, _ in },
                                 probe: { probes.with { $0 += 1 }; return false },
                                 probeEvery: .milliseconds(20), limit: .milliseconds(200))
            let result = await waker.wake()
            let counted = probes.with { $0 }
            try await Task.sleep(for: .milliseconds(200))
            let later = probes.with { $0 }
            guard case .asleep(let reported) = result else { throw CheckError.failed("PW-4 not asleep: \(result)") }
            let sends = WakeBox(0)
            let tailnetProbes = WakeBox(0)
            let tailnet = MacWaker(mac: mac, host: "100.101.102.103", send: { _, _, _ in sends.with { $0 += 1 } },
                                   probe: { tailnetProbes.with { $0 += 1 }; return false },
                                   probeEvery: .milliseconds(20), limit: .milliseconds(100))
            _ = await tailnet.wake()
            try require((8...12).contains(counted) && reported == counted && later == counted
                        && sends.with { $0 } == 0 && tailnetProbes.with { $0 } > 0,
                        "PW-4 asleep after \(counted) probes in 200 ms, none afterwards; a Tailscale host gets 0 packets and is still probed")
        }

        do {
            let calls = WakeBox(0)
            let afterCancel = WakeBox(false)
            let waker = MacWaker(mac: mac, host: "192.168.0.12",
                                 send: { _, _, _ in calls.with { $0 += 1 }; if Task.isCancelled { afterCancel.with { $0 = true } } },
                                 probe: { calls.with { $0 += 1 }; if Task.isCancelled { afterCancel.with { $0 = true } }; return false },
                                 probeEvery: .milliseconds(20), limit: .seconds(5))
            let task = Task.detached { await waker.wake() }
            try await Task.sleep(for: .milliseconds(50))
            task.cancel()
            let cancelledAt = calls.with { $0 }
            let started = ContinuousClock.now
            let result = await task.value
            let took = ContinuousClock.now - started
            try await Task.sleep(for: .milliseconds(150))
            guard case .asleep = result else { throw CheckError.failed("PW-5 not asleep: \(result)") }
            try require(took < .milliseconds(100) && calls.with { $0 } == cancelledAt && !afterCancel.with { $0 },
                        "PW-5 a cancelled wake returns within 100 ms (\(took)) and sends or probes nothing afterwards")
        }

        do {
            let sleepAt = WakeBox(ContinuousClock.Instant?.none)
            let now: @Sendable () -> ContinuousClock.Instant = {
                let real = ContinuousClock.now
                return sleepAt.with { $0 }.map { real >= $0 ? real + .seconds(3) : real } ?? real
            }
            var started = ContinuousClock.now
            await MacWaker.waitBetweenProbes(until: now() + .milliseconds(300), now: now)
            let plain = ContinuousClock.now - started
            started = ContinuousClock.now
            sleepAt.with { $0 = started + .milliseconds(50) }
            await MacWaker.waitBetweenProbes(until: now() + .seconds(2), now: now)
            let slept = ContinuousClock.now - started
            try require(plain >= .milliseconds(290) && plain < .milliseconds(450) && slept < .milliseconds(150),
                        "PW-14 a 300 ms wait takes \(plain); a 2 s wait with a simulated 3 s sleep 50 ms in ends in \(slept) (under 150 ms)")
        }

        do {
            let wokeAt = WakeBox(ContinuousClock.Instant?.none)
            let now: @Sendable () -> ContinuousClock.Instant = {
                let real = ContinuousClock.now
                return wokeAt.with { $0 }.map { real >= $0 ? real + .seconds(3) : real } ?? real
            }
            func wait(_ interval: Duration) async {
                await MacWaker.waitBetweenProbes(until: now() + interval, now: now, step: .seconds(1), wallClockTimer: false)
            }
            var started = ContinuousClock.now
            let change = strictly(after: .milliseconds(50)) {
                NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
            }
            await wait(.milliseconds(300))
            let plain = ContinuousClock.now - started
            change.cancel()
            started = ContinuousClock.now
            let wake = strictly(after: .milliseconds(50)) {
                wokeAt.with { $0 = ContinuousClock.now }
                NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
            }
            await wait(.seconds(2))
            let woke = ContinuousClock.now - started
            wake.cancel()
            try require(plain >= .milliseconds(290) && plain < .milliseconds(450) && woke < .milliseconds(500),
                        "PW-15 a 300 ms wait with a clock change 50 ms in takes \(plain); a 2 s wait with a simulated 3 s sleep "
                        + "and a clock set back 50 ms in, no wall-clock tick, 1 s steps, ends in \(woke) (under 500 ms)")
        }

        func utterance(_ text: String) -> HandsFreeUtterance {
            HandsFreeUtterance(text: text, approvalID: nil, startedAt: Date(), voiced: 1.2)
        }
        func settle(_ condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        }

        do {
            let model = DarvisViewModel()
            let call = PhoneCallController(model: model, host: nil)
            let waker = SignalWaker()
            var sent: [String] = []
            call.reachable = { false }
            call.waker = waker
            call.send = { text, _ in sent.append(text) }
            await call.start()
            try expect(call.waking && call.line == "Mac을 깨우는 중…", "PW-6 the call opens waking: \(call.line)")
            call.heard(utterance("내일 일정 알려 줘"))
            call.heard(utterance("메일도"))
            try expect(sent.isEmpty, "PW-6 nothing is sent while waking")
            waker.resolve(.awake(probes: 3))
            try await settle { sent.count == 2 }
            try require(sent == ["내일 일정 알려 줘", "메일도"] && !call.waking && model.callNotice == "Mac 깨어남",
                        "PW-6 awake: the held lines go once, in order, and the call says Mac 깨어남")
            call.end()
        }

        do {
            let model = DarvisViewModel()
            let call = PhoneCallController(model: model, host: nil)
            let waker = SignalWaker()
            var sent: [String] = []
            call.reachable = { false }
            call.waker = waker
            call.send = { text, _ in sent.append(text) }
            await call.start()
            call.heard(utterance("하나"))
            call.heard(utterance("둘"))
            waker.resolve(.asleep(probes: 15))
            try await settle { !call.waking }
            try expect(call.line == "Mac 잠듦 · 깨우기 실패" && sent.isEmpty, "PW-7 asleep line, nothing sent: \(call.line)")
            let summary = call.end(at: call.startedAt.addingTimeInterval(10))
            try expect(summary.ignored.contains("하나") && summary.ignored.contains("둘") && summary.line.hasSuffix("안 보낸 말 2개"),
                        "PW-7 the held lines are in the summary's unsent list: \(summary.line)")

            let many = PhoneCallController(model: model, host: nil)
            let manyWaker = SignalWaker()
            var manySent: [String] = []
            let five = ["첫째", "둘째", "셋째", "넷째", "다섯째"]
            many.reachable = { false }
            many.waker = manyWaker
            many.send = { text, _ in manySent.append(text) }
            await many.start()
            for line in five { many.heard(utterance(line)) }
            manyWaker.resolve(.asleep(probes: 15))
            try await settle { !many.waking }
            let manySummary = many.end()
            try require(manySent.isEmpty && manySummary.ignored.count == 5 && Set(manySummary.ignored) == Set(five),
                        "PW-7 five lines heard while waking: all five unsent after asleep, none sent")
        }

        do {
            let model = DarvisViewModel()
            let call = PhoneCallController(model: model, host: nil)
            let waker = SignalWaker()
            var sent: [String] = []
            var reachable = false
            call.reachable = { reachable }
            call.waker = waker
            call.send = { text, _ in sent.append(text) }
            await call.start()
            call.heard(utterance("보내 줘"))
            let summary = call.end()
            try await settle { waker.cancelled }
            reachable = true
            call.tick()
            try await Task.sleep(for: .milliseconds(100))
            try require(waker.cancelled && sent.isEmpty && summary.ignored.contains("보내 줘"),
                        "PW-8 end() cancels the wake, nothing is sent afterwards, the held line is unsent")
        }

        do {
            let model = DarvisViewModel()
            let gates = GateAnswers()
            let host = PhoneCallJudgeHost(supportsAddressee: { await gates.next() }, judge: { _, _ in .toDarvis })
            let call = PhoneCallController(model: model, host: host)
            let waker = SignalWaker()
            var sent: [String] = []
            var reachable = false
            call.reachable = { reachable }
            call.waker = waker
            call.send = { text, _ in sent.append(text) }
            let opening = Task { await call.start() }
            try await settle { gates.waiting == 1 }
            call.heard(utterance("하나"))
            gates.answer(false)
            await opening.value
            reachable = true
            waker.resolve(.awake(probes: 2))
            try await settle { gates.waiting == 1 }
            try expect(call.wake == .releasing && sent.isEmpty, "PW-11 awake: the held line waits for the gate check")
            reachable = false
            call.heard(utterance("둘"))
            try expect(call.waking, "PW-11 the Mac dropped again: a new wake starts")
            gates.answer(false)
            try await Task.sleep(for: .milliseconds(100))
            try expect(sent.isEmpty && call.waking, "PW-11 the finished gate check sends nothing to the unreachable Mac: \(sent)")
            reachable = true
            waker.resolve(.awake(probes: 1))
            try await settle { gates.waiting == 1 }
            gates.answer(false)
            try await settle { sent.count == 2 }
            try await Task.sleep(for: .milliseconds(50))
            try require(sent == ["하나", "둘"] && call.wake == .none,
                        "PW-11 a release overtaken by a new wake leaves the lines to it; they go once, in order, when it ends awake")
            call.end()
        }

        do {
            let old = try JSONDecoder().decode(HostInfo.self, from: Data(#"{"name":"Mac"}"#.utf8))
            let info = HostInfo(name: "Mac", projectPath: nil, wakeMAC: mac)
            let encoded = try JSONEncoder().encode(info)
            let back = try JSONDecoder().decode(HostInfo.self, from: encoded)
            let bare = String(decoding: try JSONEncoder().encode(HostInfo(name: "Mac", projectPath: nil)), as: UTF8.self)
            let own = HostSharing.wakeMAC()
            let shaped = own.map { $0.range(of: "^([0-9a-f]{2}:){5}[0-9a-f]{2}$", options: .regularExpression) != nil } ?? true
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-call-wake-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try TaskStore(directory: root)
            let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/false"), allowedProjects: [], approvalDirectory: root)
            let listener = PairedListener()
            let endpoint = try await startOnFreePort(listener, name: "Darvis phone call wake check") { try await HostRPC.handle($0, client: host) }
            let remote = try await RemoteClient(endpoint: endpoint).hostInfo()
            await listener.stop()
            try require(old.wakeMAC == nil && back.wakeMAC == mac && !bare.contains("wakeMAC") && shaped && remote?.wakeMAC == own,
                        "PW-9 wakeMAC: absent decodes nil, round-trips, left out when nil, \(own ?? "nil") over paired TLS")
        }

        do {
            var combos: [Bool] = []
            for appActive in [false, true] { for callOpen in [false, true] { for authorized in [false, true] {
                combos.append(PhoneCallPush.shouldNotify(appActive: appActive, callOpen: callOpen, authorized: authorized)
                              == (!appActive && !callOpen && authorized))
            } } }
            let model = DarvisViewModel()
            let call = PhoneCallController(model: model, host: nil)
            let openDuring = model.phoneCallOpen
            let liveDuring = model.callLive
            call.end()
            let openAfter = model.phoneCallOpen
            let liveAfter = model.callLive

            let after = DarvisViewModel()
            let secret = "회의록 요약: 3분기 매출 12억"
            var pushes: [String] = []
            after.pushCallUpdate = { line, _ in pushes.append(line) }
            let id = try wakeValue(after.launchCallJob("테스트 수정해 줘"), "PW-10 job")
            after.endCall()
            try await settle { after.callJobs.job(id)?.state.isTerminal == true }
            try await Task.sleep(for: .milliseconds(200))
            try require(combos.count == 8 && combos.allSatisfy { $0 } && openDuring && liveDuring && !openAfter && !liveAfter
                        && pushes == [CallJobPush.phoneSafe(jobID: id, result: secret)] && !pushes[0].contains(secret),
                        "PW-10 one phone-safe push for work finished after hang-up (\(pushes)); phoneCallOpen & callLive follow the call")
        }

        do {
            let done = CallJobPush.phoneSafe(jobID: "3", result: "회의록 요약: 3분기 매출 12억")
            let decision = DarvisViewModel.phoneDecisionLine(jobID: "4")
            let doneRequest = PhoneCallPush.request(done, appActive: false, callOpen: false, status: .authorized)
            let decisionRequest = PhoneCallPush.request(decision, appActive: false, callOpen: false, status: .authorized)
            let shaped = [(doneRequest, done), (decisionRequest, decision)].allSatisfy { request, line in
                request?.trigger == nil && request?.content.title == "Darvis" && request?.content.body == line
            }
            let ownIDs = doneRequest != nil && decisionRequest != nil && doneRequest?.identifier != decisionRequest?.identifier
            let provisional = PhoneCallPush.request(done, appActive: false, callOpen: false, status: .provisional)
            let blocked = [done, decision].allSatisfy { line in
                PhoneCallPush.request(line, appActive: true, callOpen: false, status: .authorized) == nil
                    && PhoneCallPush.request(line, appActive: false, callOpen: true, status: .authorized) == nil
                    && [.denied, .notDetermined].allSatisfy {
                        PhoneCallPush.request(line, appActive: false, callOpen: false, status: $0) == nil
                    }
            }
            try require(shaped && ownIDs && provisional?.trigger == nil && blocked && !done.contains("12억"),
                        "PW-19 a 03:00 KST done line and approval line each go at once (no trigger, title Darvis, body the "
                        + "line, two different ids); provisional too; app in front, a call open, denied or not decided add none")
        }

        do {
            let ask = { (status: UNAuthorizationStatus, work: Bool, active: Bool) in
                PhoneCallPush.shouldAskPermission(status: status, workRunning: work, appActive: active)
            }
            let decided: [UNAuthorizationStatus] = [.authorized, .provisional, .denied]
            try require(ask(.notDetermined, true, true) && !ask(.notDetermined, false, true)
                        && !ask(.notDetermined, true, false) && decided.allSatisfy { !ask($0, true, true) },
                        "PW-16 permission ask: not-determined + work running + app active asks; no work, app not active, "
                        + "authorized, provisional or denied do not")
        }
        do {
            func line(_ text: String) -> PhoneCallPermissionWait.Line {
                .init(text: text, appActive: false, callOpen: false)
            }
            var released: [Bool] = []
            for status: UNAuthorizationStatus in [.authorized, .provisional] {
                var wait = PhoneCallPermissionWait()
                let id = wait.begin()
                let keptFirst = wait.keep(line("3번 끝났어요"), waitAtReceipt: id, status: .notDetermined)
                let keptSecond = wait.keep(line("4번 끝났어요"), waitAtReceipt: id, status: .notDetermined)
                let out = wait.answered(status: status)
                let requests = out.map {
                    PhoneCallPush.request($0.text, appActive: $0.appActive, callOpen: $0.callOpen, status: status)
                }
                let immediate = requests.count == 2 && zip(requests, out).allSatisfy { request, kept in
                    request?.trigger == nil && request?.content.body == kept.text
                }
                released.append(keptFirst && keptSecond && out.map(\.text) == ["3번 끝났어요", "4번 끝났어요"]
                                && immediate && wait.answered(status: status).isEmpty && wait.kept.isEmpty)
            }
            let dropped = [UNAuthorizationStatus.denied, .notDetermined].allSatisfy { status in
                var wait = PhoneCallPermissionWait()
                let id = wait.begin()
                return wait.keep(line("3번 끝났어요"), waitAtReceipt: id, status: .notDetermined)
                    && wait.answered(status: status).isEmpty
            }
            var idle = PhoneCallPermissionWait()
            let noWait = !idle.keep(line("3번 끝났어요"), waitAtReceipt: nil, status: .notDetermined)
            let id = idle.begin()
            let beforeWait = !idle.keep(line("3번 끝났어요"), waitAtReceipt: nil, status: .notDetermined)
            let callOpen = !idle.keep(.init(text: "3번 끝났어요", appActive: false, callOpen: true), waitAtReceipt: id,
                                      status: .notDetermined)
            let decided = !idle.keep(line("3번 끝났어요"), waitAtReceipt: id, status: .denied)
            var race = PhoneCallPermissionWait()
            let raceID = race.begin()
            let raceFirst = race.keep(line("3번 끝났어요"), waitAtReceipt: raceID, status: .notDetermined)
            let raceSecond = race.keep(line("4번 끝났어요"), waitAtReceipt: raceID, status: .authorized)
            let inOrder = raceFirst && raceSecond
                && race.answered(status: .authorized).map(\.text) == ["3번 끝났어요", "4번 끝났어요"]
            try require(released.allSatisfy { $0 } && dropped && noWait && beforeWait && callOpen && decided && inOrder,
                        "PW-17 permission wait: lines kept while the request waits; on authorized and provisional each "
                        + "released once, in order, as an immediate notification (no trigger, body the line); a second "
                        + "answer returns nothing; denied or not determined drops; no waiting request, a call open or a "
                        + "denied status is not kept; a line read as allowed before the answer waits behind the kept ones "
                        + "(3번 then 4번)")
        }

        do {
            setbuf(stdout, nil)
            var seoul = Calendar(identifier: .gregorian)
            seoul.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
            func kst(_ hour: Int, _ minute: Int) throws -> Date {
                try wakeValue(seoul.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: hour, minute: minute)), "PW-18 date")
            }
            let instant = try kst(3, 10)

            let asked = PhoneCallRefresh.request(at: instant, active: true)
            let quiet = PhoneCallRefresh.request(at: instant, active: false)
            let ruleOK = asked == instant.addingTimeInterval(PhoneCallRefresh.interval) && quiet == nil
                && PhoneCallRefresh.interval > 0

            let client = RefreshClient()
            let model = DarvisViewModel(client: client)
            model.isConnected = true
            let pushes = WakeBox<[(String, PhoneCallPush.Kind)]>([])
            model.pushCallUpdate = { line, kind in pushes.with { $0.append((line, kind)) } }
            model.beginCall()
            let id = try wakeValue(model.launchCallJob("서울 날씨 알아봐"), "PW-18 job")
            try await settle { model.callJobs.job(id)?.taskID != nil }
            let taskID = try wakeValue(model.callJobs.job(id)?.taskID, "PW-18 job bound to a host task")
            model.endCall()
            try await Task.sleep(for: .milliseconds(50))
            let activeBefore = PhoneCallRefresh.active(model)
            let pushedBefore = pushes.with { $0.count }
            let secret = "회의록 요약: 3분기 매출 12억"
            client.finish(taskID, result: secret)

            let order = WakeBox<[String]>([])
            let run = PhoneCallRefreshRun(budget: .seconds(5)) { ok in order.with { $0.append("complete \(ok)") } }
            run.start(refresh: {
                          let read = await model.refreshed()
                          order.with { $0.append("refreshed \(read) \(pushes.with { $0.count })") }
                          return read
                      },
                      notify: {
                          try? await Task.sleep(for: .milliseconds(150))
                          order.with { $0.append("notified") }
                      })
            try await settle { run.completed != nil }
            try await Task.sleep(for: .milliseconds(100))
            let lines = pushes.with { $0 }
            let steps = order.with { $0 }
            let oneLine = lines.count == 1 && lines[0].0 == CallJobPush.phoneSafe(jobID: id, result: secret)
                && lines[0].1 == .done && !lines[0].0.contains(secret)
            let line = try wakeValue(lines.first, "PW-18 no line pushed")
            let request = PhoneCallPush.request(line.0, appActive: false, callOpen: false, status: .authorized)
            let immediate = request?.trigger == nil && request?.content.body == line.0
            try expect(activeBefore && pushedBefore == 0, "PW-18 (b) the job is active and nothing pushed before the refresh")
            try expect(oneLine, "PW-18 (b) exactly one phone-safe line from the refresh: \(lines.map(\.0))")
            try expect(immediate, "PW-18 (b) the 03:10 KST line becomes a notification added at once (no trigger)")

            let afterNone = PhoneCallRefresh.request(at: instant, active: [model].contains(where: PhoneCallRefresh.active))
            let other = DarvisViewModel(client: RefreshClient())
            other.isConnected = true
            other.beginCall()
            let otherID = try wakeValue(other.launchCallJob("부산 날씨 알아봐"), "PW-18 second job")
            try await settle { other.callJobs.job(otherID)?.taskID != nil }
            other.endCall()
            let afterOther = PhoneCallRefresh.request(at: instant, active: [model, other].contains(where: PhoneCallRefresh.active))
            try expect(afterNone == nil && afterOther == asked, "PW-18 (c) none active → none; another active → one more")

            try expect(steps == ["refreshed true 1", "notified", "complete true"] && run.completed == true,
                       "PW-18 (d) order \(steps)")
            let late = WakeBox<[Bool]>([])
            let stuck = PhoneCallRefreshRun(budget: .milliseconds(100)) { ok in late.with { $0.append(ok) } }
            stuck.start(refresh: { true }, notify: { try? await Task.sleep(for: .seconds(1)) })
            try await settle { stuck.completed != nil }
            stuck.expire()
            try await Task.sleep(for: .milliseconds(100))
            let expired = WakeBox<[Bool]>([])
            let cut = PhoneCallRefreshRun(budget: .seconds(5)) { ok in expired.with { $0.append(ok) } }
            cut.start(refresh: { true }, notify: { try? await Task.sleep(for: .milliseconds(150)) })
            try await Task.sleep(for: .milliseconds(30))
            cut.expire()
            try await Task.sleep(for: .milliseconds(300))
            let refused = WakeBox<[String]>([])
            let offline = DarvisViewModel(client: RefreshClient(refuses: true))
            offline.isConnected = true
            let failed = PhoneCallRefreshRun(budget: .seconds(5)) { ok in refused.with { $0.append("complete \(ok)") } }
            failed.start(refresh: { await offline.refreshed() }, notify: { refused.with { $0.append("notified") } })
            try await settle { failed.completed != nil }
            try expect(late.with { $0 } == [false] && expired.with { $0 } == [false]
                       && refused.with { $0 } == ["notified", "complete false"],
                       "PW-18 (d) budget, expiration and a failed read complete once, failed: \(late.with { $0 }) "
                       + "\(expired.with { $0 }) \(refused.with { $0 })")
            try require(ruleOK,
                        "PW-18 background refresh: (a) active jobs → a request at the instant + \(Int(PhoneCallRefresh.interval)) s, "
                        + "none → no request; (b) a job finished during the refresh hands exactly one phone-safe line to "
                        + "pushCallUpdate, at 03:10 KST a notification added at once; (c) after it "
                        + "another active job → another request, none → none; (d) the task completes only after the slower "
                        + "notification step, once; the budget, iOS's expiration or a failed host read completes it once as failed")
        }

        do {
            let instant = Date(timeIntervalSince1970: 1_790_000_000)
            func activeModel(_ client: RefreshClient, _ prompt: String) async throws -> DarvisViewModel {
                let model = DarvisViewModel(client: client)
                model.isConnected = true
                model.beginCall()
                let id = try wakeValue(model.launchCallJob(prompt), "PW-20 job")
                try await settle { model.callJobs.job(id)?.taskID != nil }
                model.endCall()
                return model
            }
            let removed = try await activeModel(RefreshClient(), "서울 날씨 알아봐")
            let before = PhoneCallRefresh.active(removed)
            removed.disconnect()
            let jobKept = removed.callJobs.jobs.contains { $0.state.isActive }
            let after = PhoneCallRefresh.active(removed)
            let alone = PhoneCallRefresh.request(at: instant, active: [removed].contains(where: PhoneCallRefresh.active))
            let kept = try await activeModel(RefreshClient(), "부산 날씨 알아봐")
            let beside = PhoneCallRefresh.request(at: instant, active: [removed, kept].contains(where: PhoneCallRefresh.active))
            let unreachableClient = RefreshClient()
            let unreachable = try await activeModel(unreachableClient, "대구 날씨 알아봐")
            unreachableClient.refusing = true
            let read = await unreachable.refreshed()
            let stillTarget = PhoneCallRefresh.active(unreachable)
            try require(before && jobKept && !after && alone == nil
                            && beside == instant.addingTimeInterval(PhoneCallRefresh.interval) && !read && stillTarget,
                        "PW-20 a removed Mac (disconnected, call job still active) is no refresh target: alone → no request, "
                        + "beside a connected active Mac → one request; an unreachable Mac with its client stays a target "
                        + "(before \(before) kept job \(jobKept) after \(after) alone \(String(describing: alone)) "
                        + "beside \(String(describing: beside)) read \(read) unreachable \(stillTarget))")
        }
        print("DARVIS_PHONE_CALL_WAKE_OK")
    }
}

private func expect(_ value: Bool, _ label: String) throws {
    guard value else { throw CheckError.failed(label) }
}

private func strictly(after delay: Duration, _ body: @escaping @Sendable () -> Void) -> DispatchSourceTimer {
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global())
    timer.schedule(deadline: .now() + .nanoseconds(Int(delay / .nanoseconds(1))), leeway: .nanoseconds(0))
    timer.setEventHandler(handler: body)
    timer.resume()
    return timer
}

private func wakeValue<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}

private final class GateAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [CheckedContinuation<Bool, Never>] = []
    var waiting: Int { lock.withLock { pending.count } }
    func next() async -> Bool { await withCheckedContinuation { continuation in lock.withLock { pending.append(continuation) } } }
    func answer(_ value: Bool) {
        let first = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
        first?.resume(returning: value)
    }
}

private final class SignalWaker: MacWaking, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<MacWakeResult, Never>?
    private var ready: MacWakeResult?
    private var wasCancelled = false
    var cancelled: Bool { lock.withLock { wasCancelled } }

    func wake() async -> MacWakeResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    if let ready { self.ready = nil; continuation.resume(returning: ready) } else { waiting = continuation }
                }
            }
        } onCancel: {
            lock.withLock { wasCancelled = true }
            resolve(.asleep(probes: 0))
        }
    }

    func resolve(_ result: MacWakeResult) {
        lock.withLock {
            if let waiting { self.waiting = nil; waiting.resume(returning: result) } else { ready = result }
        }
    }
}

private final class WakeBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    @discardableResult func with<T>(_ body: (inout Value) throws -> T) rethrows -> T { try lock.withLock { try body(&value) } }
}

@MainActor
private final class RefreshClient: DarvisClient {
    var records: [TaskRecord] = []
    var refusing: Bool

    init(refuses: Bool = false) { refusing = refuses }

    func listTasks() async throws -> [TaskRecord] {
        if refusing { throw DarvisError.unsupported("refused") }
        return records
    }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        let record = TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                                target: "Darvis", status: .running)
        records.append(record)
        return record
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        let record = TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
        records.append(record)
        return record
    }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        finish(id, result: nil, status: .cancelled)
        return records.first { $0.id == id }
            ?? TaskRecord(id: id, kind: .conversation, title: "", prompt: "", target: "Darvis", status: .cancelled)
    }

    func finish(_ id: UUID, result: String?, status: TaskStatus = .completed) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].status = status
        records[index].result = result
        records[index].updatedAt = Date()
    }
}
