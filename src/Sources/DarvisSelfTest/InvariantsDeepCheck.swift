import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

func deepInvariantsCheck() async throws {
    try standingApprovalTruthTable()
    try publicSourceCIDRProof()
    try routineDSTExhaustiveProof()
    try canvasDiagramAuthorBFS()
    try await callWindowShownApprovalProof()
    try await deepPinnedCounterexamples()
}

private func standingApprovalTruthTable() throws {
    let kinds: [CodexApprovalKind] = [.command, .fileChange, .browser]
    var cases = 0
    var failure: String?
    for kind in kinds {
        for deletes in [false, true] {
            let files: [CodexFileChange] = kind == .fileChange
                ? [CodexFileChange(path: "a.swift", operation: deletes ? "delete" : "update", diff: "+x")]
                : []
            let request = CodexApprovalRequest(kind: kind, command: kind == .fileChange ? nil : "echo hi",
                                               cwd: kind == .fileChange ? nil : "/tmp", files: files)
            for ruleMatches in [false, true] {
                for standingRulesOff in [false, true] {
                    for taskGrant in [false, true] {
                        cases += 1
                        let got = StandingApproval.answer(for: request, ruleMatches: ruleMatches,
                                                          standingRulesOff: standingRulesOff, taskGrant: taskGrant)
                        let expected: StandingApproval.Answer = (!standingRulesOff && ruleMatches)
                            ? .rule
                            : (taskGrant && kind == .fileChange && !request.deletesFiles ? .taskGrant : .ask)
                        if got != expected {
                            failure = failure ?? "\(kind) del=\(deletes) rule=\(ruleMatches) off=\(standingRulesOff) grant=\(taskGrant): got \(got)"
                        }
                        if request.deletesFiles && got == .taskGrant { failure = failure ?? "taskGrant allowed delete" }
                        if standingRulesOff && got == .rule { failure = failure ?? "standingRulesOff allowed rule" }
                        if (got.recorded == nil) != (got == .ask) { failure = failure ?? "recorded mismatch \(got)" }
                    }
                }
            }
        }
    }
    try requireAll("StandingApproval.answer matches full 48-case precedence & safety truth table", cases, failure)
}

private func publicSourceCIDRProof() throws {
    func specPublicIPv4(_ a: Int, _ b: Int, _ c: Int) -> Bool {
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) { return false }
        if a == 169 && b == 254 { return false }
        if a == 172 && (16...31).contains(b) { return false }
        if a == 192 && (b == 168 || (b == 0 && (c == 0 || c == 2)) || (b == 88 && c == 99)) { return false }
        if a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100)) { return false }
        if a == 203 && b == 0 && c == 113 { return false }
        return true
    }
    var cases = 0
    var failure: String?
    let edgeOctets = [0, 1, 2, 15, 16, 17, 18, 19, 20, 31, 32, 51, 63, 64, 88, 99, 100, 113, 127, 128, 168, 254, 255]
    for a in 0...255 {
        for b in edgeOctets {
            for c in [0, 1, 2, 99, 100, 113, 255] {
                cases += 1
                let ip = "\(a).\(b).\(c).1"
                let got = PublicSourceNetwork.isPublicAddress(ip)
                let expected = specPublicIPv4(a, b, c)
                if got != expected { failure = failure ?? "\(ip): got \(got) expected \(expected)" }
            }
        }
    }
    let v6Cases: [(String, Bool)] = [
        ("::", false), ("::1", false), ("fc00::1", false), ("fd12:3456::1", false), ("fe80::1", false), ("ff02::1", false),
        ("2001::1", false), ("2001:1::1", false), ("2001:db8::1", false), ("2002::1", false), ("3fff::1", false),
        ("3fff:0fff::1", false), ("::ffff:127.0.0.1", false), ("::ffff:8.8.8.8", false),
        ("2001:4860:4860::8888", true), ("2606:4700:4700::1111", true), ("2a00:1450:4001:800::200e", true), ("3fff:1000::1", true),
    ]
    for (addr, expected) in v6Cases {
        cases += 1
        if PublicSourceNetwork.isPublicAddress(addr) != expected { failure = failure ?? "v6 \(addr)" }
    }
    try requireAll("PublicSourceNetwork.isPublicAddress matches RFC 6890 IPv4/IPv6 special-use boundaries", cases, failure)
}

private func routineDSTExhaustiveProof() throws {
    let zones = ["UTC", "Asia/Seoul", "America/New_York", "Australia/Lord_Howe"].compactMap(TimeZone.init(identifier:))
    let iso = ISO8601DateFormatter()
    let anchors = [
        "2026-03-08T05:30:00Z",
        "2026-11-01T04:30:00Z",
        "2026-04-04T14:30:00Z",
        "2026-10-03T15:00:00Z",
        "2028-02-28T23:30:00Z",
    ].compactMap { iso.date(from: $0) }
    let schedules: [RoutineSchedule] = [
        .daily(hour: 1, minute: 30),
        .daily(hour: 2, minute: 15),
        .weekly(weekdays: [1, 3, 5], hour: 1, minute: 30),
        .every(minutes: 15),
        .every(minutes: 60),
    ]
    var cases = 0
    var failure: String?
    for zone in zones {
        for anchor in anchors {
            for schedule in schedules {
                cases += 1
                let routine = Routine(title: "t", schedule: schedule, action: .remind(text: "x"), createdAt: anchor.addingTimeInterval(-7_200))
                guard let first = routine.next(after: anchor, in: zone) else {
                    failure = failure ?? "nil next \(zone.identifier) \(schedule)"; continue
                }
                if !(first > anchor) { failure = failure ?? "non-strict \(zone.identifier) \(schedule)" }
                var cursor = first
                var seen = [first]
                for _ in 0..<6 {
                    guard let nxt = routine.next(after: cursor, in: zone), nxt > cursor else {
                        failure = failure ?? "non-monotone \(zone.identifier) \(schedule)"; break
                    }
                    seen.append(nxt)
                    cursor = nxt
                }
                let end = seen.last!
                let slots = routine.dueSlots(from: first, to: end, in: zone)
                if slots.count != seen.count || slots.latest != end {
                    failure = failure ?? "dueSlots mismatch \(zone.identifier) \(schedule): \(slots) vs \(seen.count)"
                }
            }
        }
    }
    let ny = TimeZone(identifier: "America/New_York")!
    let preFallBack = iso.date(from: "2026-11-01T05:00:00Z")!
    let dailyNY = Routine(title: "fb", schedule: .daily(hour: 1, minute: 30), action: .remind(text: "x"), createdAt: preFallBack)
    let firstOcc = dailyNY.next(after: preFallBack, in: ny)!
    let secondOcc = dailyNY.next(after: firstOcc, in: ny)!
    if secondOcc.timeIntervalSince(firstOcc) < 23 * 3600 {
        failure = failure ?? "fall-back fired twice: gap=\(secondOcc.timeIntervalSince(firstOcc))s"
    }
    try requireAll("Routine.next & dueSlots: strict monotonicity, DST single-fire, and slot count equivalence", cases + 1, failure)
}

private func canvasDiagramAuthorBFS() throws {
    let darvis = CanvasAuthor.darvis
    let botA = CanvasAuthor(bot: BotReference(namespace: UUID(), botID: UUID()), name: "BotA")
    let botB = CanvasAuthor(bot: BotReference(namespace: UUID(), botID: UUID()), name: "BotB")
    let turn = UUID()

    let base = try CanvasDiagram(groups: [], boxes: [], edges: []).applying(
        .draw(CanvasDiagram(
            groups: [.init(id: "g-d", label: "Core")],
            boxes: [.init(id: "b-d1", label: "API", group: "g-d"), .init(id: "b-d2", label: "DB", group: "g-d")],
            edges: [.init(from: "b-d1", to: "b-d2", label: "sql")]
        )), by: darvis, turn: turn)
    let withA = try base.applying(
        .update(CanvasDiagramUpdate(
            groups: [.init(id: "g-a", label: "UI")],
            boxes: [.init(id: "b-a1", label: "Web", group: "g-a")],
            edges: [.init(from: "b-a1", to: "b-d1", label: "http")]
        )), by: botA, turn: turn)

    let authors = [darvis, botA, botB]
    let calls: [CanvasDiagramCall] = [
        .update(CanvasDiagramUpdate(boxes: [.init(id: "b-d1", label: "Hijack")])),
        .update(CanvasDiagramUpdate(groups: [.init(id: "g-d", label: "HijackG")])),
        .update(CanvasDiagramUpdate(removeBoxes: ["b-d1"])),
        .update(CanvasDiagramUpdate(removeBoxes: ["b-d2"])),
        .update(CanvasDiagramUpdate(removeBoxes: ["b-a1"])),
        .update(CanvasDiagramUpdate(removeEdges: [.init(from: "b-a1", to: "b-d1")])),
        .update(CanvasDiagramUpdate(edges: [.init(from: "b-a1", to: "b-d1", label: "override")])),
        .update(CanvasDiagramUpdate(boxes: [.init(id: "b-b1", label: "Worker", group: "g-d")])),
        .draw(CanvasDiagram(groups: [], boxes: [.init(id: "b-d2", label: "OnlyD2")], edges: [])),
        .draw(CanvasDiagram(groups: [], boxes: [.init(id: "b-new", label: "Fresh")], edges: [])),
    ]
    var cases = 0
    var failure: String?
    for start in [base, withA] {
        for author in authors {
            for call in calls {
                cases += 1
                let otherBoxes = start.boxes.filter { $0.author?.bot != author.bot }
                let otherGroups = start.groups.filter { $0.author?.bot != author.bot }
                let otherEdges = start.edges.filter { $0.author?.bot != author.bot }
                if let next = try? start.applying(call, by: author, turn: turn) {
                    if !next.isEmpty && next.refusal != nil { failure = failure ?? "accepted invalid diagram" }
                    if (next.revision ?? 0) != (start.revision ?? 0) + 1 { failure = failure ?? "revision did not increment" }
                    if next.boxes.filter({ $0.author?.bot != author.bot }) != otherBoxes { failure = failure ?? "foreign box mutated" }
                    if next.groups.filter({ $0.author?.bot != author.bot }) != otherGroups { failure = failure ?? "foreign group mutated" }
                    if next.edges.filter({ $0.author?.bot != author.bot }) != otherEdges { failure = failure ?? "foreign edge mutated" }
                }
            }
        }
    }
    try requireAll("CanvasDiagram.applying: multi-author ownership immutability, revision monotonicity, and validity", cases, failure)
}

@MainActor
private func callWindowShownApprovalProof() async throws {
    let since = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func waitingTask(_ offset: TimeInterval) -> TaskRecord {
        var r = TaskRecord(kind: .conversation, title: "t", prompt: "p", target: "t", status: .awaitingApproval,
                           createdAt: since.addingTimeInterval(offset))
        var approval = CodexApprovalRequest(kind: .command, command: "ls", cwd: "/tmp")
        approval.proposalDigest = "stamp-\(Int(offset))"
        r.pendingApproval = approval
        r.conversationPlan = ConversationPlan(title: "plan", steps: [AgentPlanItem(text: "step", status: .inProgress)],
                                              startedAt: since.addingTimeInterval(offset))
        return r
    }
    let taskLists: [[TaskRecord]] = [[], [waitingTask(1)], [waitingTask(1), waitingTask(2)]]
    let layouts: [CallLayout] = [.call, .work, .column, .bubble, .pill, .canvas]
    let cards: [CallLiteCard] = [.none, .settings, .transcript, .answer]
    let ladders: [CallLiteLadder.Step] = [.notch, .column, .canvas]
    var cases = 0
    var failure: String?
    for visible in [false, true] {
        for lite in [false, true] {
            for card in cards {
                for layout in layouts {
                    for ladder in ladders {
                        for tasks in taskLists {
                            cases += 1
                            let shown = CallWindowState.shownApproval(tasks: tasks, since: since, lite: lite,
                                                                      liteCard: card, layout: layout, visible: visible, ladder: ladder)
                            if !visible && shown != nil { failure = failure ?? "visible=false returned approval" }
                            if lite && ladder == .notch && card == .none && shown != nil { failure = failure ?? "lite none returned approval" }
                            if lite && ladder != .notch && layout == .canvas && tasks.count == 2 && shown != nil {
                                failure = failure ?? "lite grown canvas failed open with 2 waiting"
                            }
                        }
                    }
                }
            }
        }
    }
    try requireAll("CallWindowState.shownApproval: hidden window & ambiguous lite-canvas fail-closed truth table", cases, failure)
    let canvasApproval = CallWindowState.shownApproval(tasks: [waitingTask(1)], since: since, lite: false,
                                                       liteCard: .none, layout: .canvas, visible: true, detail: nil)
    try require(canvasApproval != nil, "CallWindowState.shownApproval: full-mode .canvas exposes the work panel's waiting approval")
}

@MainActor
private func deepPinnedCounterexamples() async throws {
    let swarmDir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("darvis-xa3-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: swarmDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: swarmDir) }
    let registry = CallJobRegistry()
    try registry.configurePersistence(directory: swarmDir)
    let firstJob = registry.add(text: "Safari 열어줘", kind: "conversation")
    let queuedJob = registry.add(text: "Notes 열어줘", kind: "conversation")
    let bound = registry.bind(id: queuedJob.id, taskID: UUID(), requestID: UUID())
    registry.closePersistence()
    let reopened = try SwarmStore(directory: swarmDir)
    reopened.release()
    try require(firstJob.state == .running && queuedJob.state == .queued && !bound,
                "CallJobRegistry.bind refuses a .queued job and keeps SwarmStore valid on reopen")

    let secret = "sk-" + "proj-" + String(repeating: "1", count: 20)
    var leakTask = TaskRecord(kind: .workPlan, title: "plan", prompt: "p", target: "t")
    var stepResult = WorkStepResult(id: 1)
    stepResult.artifact = WorkArtifact(path: "/tmp/\(secret).md", sha256: String(repeating: "b", count: 64))
    var screen = ScreenEvidence(url: "https://example.com", title: "ok", regions: [], viewports: 1, complete: true)
    screen.frames = [WorkArtifact(path: "/tmp/\(secret).png", sha256: String(repeating: "a", count: 64))]
    screen.scope = secret
    stepResult.screenEvidence = screen
    var wpState = WorkPlanState(plan: WorkPlan(goal: "g", steps: [WorkStep(id: 1, title: "s", kind: .draft, instruction: "do")], projectPath: "/tmp/\(secret)"))
    wpState.results = [stepResult]
    leakTask.workPlan = wpState
    let inputQ = CodexInputRequest(
        questions: [CodexInputQuestion(id: "q1", header: "h", question: "q", options: [], allowsFreeText: true)],
        isBlocking: true)
    leakTask.inputHistory = [CodexInputExchange(question: inputQ, submission: CodexInputSubmission(inputID: inputQ.id, answers: [secret: "ok"]))]
    let filtered = PhoneTaskFilter.record(leakTask)
    let filteredJSON = String(data: try JSONEncoder().encode(filtered), encoding: .utf8) ?? ""
    try require(!filteredJSON.contains(secret),
                "PhoneTaskFilter strips planted secret from WorkPlan.projectPath, artifacts, ScreenEvidence, and inputHistory keys")

    let storeDir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("darvis-xa10-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: storeDir) }
    let store = try TaskStore(directory: storeDir)
    var wpReq = TaskRequest(kind: .workPlan, prompt: "g", target: "Darvis")
    wpReq.workPlan = WorkPlan(goal: "g", steps: [WorkStep(id: 1, title: "s", kind: .draft, instruction: "do")])
    let wpTask = try await store.submit(wpReq)
    _ = try await store.cancel(wpTask.id)
    let resumeRefused: Bool = await {
        do { _ = try await store.resumeWorkPlan(wpTask.id, generation: 0); return false }
        catch DarvisError.staleGeneration { return true }
        catch { return false }
    }()
    try require(resumeRefused, "resumeWorkPlan refuses stale generation bumped by cancel()")

    let codexTask = try await store.submit(TaskRequest(kind: .codex, prompt: "p", target: "t", projectPath: "/tmp"))
    _ = try await store.update(codexTask.id, generation: 0, status: .running, progress: "run", result: nil, error: nil)
    let noteID = UUID()
    let note = SteerNote(id: noteID, text: "do this next")
    _ = try await store.claimSteerAfter(codexTask.id, note: note)
    let steerConflict: Bool = await {
        do { _ = try await store.claimSteer(codexTask.id, generation: 0, note: note); return false }
        catch DarvisError.replayConflict { return true }
        catch { return false }
    }()
    try require(steerConflict, "claimSteer throws replayConflict for a note.id owned by claimSteerAfter")

    let punyURL = try MissionURLPolicy.check("https://xn--3e0b707e.kr/")
    try await PublicSourceNetwork.validate(punyURL, resolve: { _ in ["93.184.216.34"] })
    let semiDenied = (try? MissionURLPolicy.check("https://example.com/logout;a=1")) == nil
    let fragHashDenied = (try? MissionURLPolicy.check("https://example.com/#/home?action=logout#foo")) == nil
    try require(semiDenied && fragHashDenied,
                "MissionURLPolicy agrees with PublicSourceNetwork on punycode and blocks /logout;a=1 and #/home?action=logout#foo")

    let traceID = UUID()
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let events = [
        TraceEvent(seq: 1, time: t0, trace: traceID, kind: .acceptPersisted, source: "store", generation: 0, status: TaskStatus.queued.rawValue, request: UUID()),
        TraceEvent(seq: 2, time: t0.addingTimeInterval(1), trace: traceID, kind: .status, source: "store", generation: 0, status: TaskStatus.completed.rawValue),
        TraceEvent(seq: 3, time: t0.addingTimeInterval(2), trace: traceID, kind: .generation, source: "store", generation: 1, status: TaskStatus.running.rawValue),
        TraceEvent(seq: 4, time: t0.addingTimeInterval(3), trace: traceID, kind: .status, source: "store", generation: 1, status: TaskStatus.running.rawValue),
    ]
    let violations = TraceCheck.check(events)
    try require(violations.contains { $0.rule == .afterTerminal },
                "TraceCheck flags afterTerminal when generation advances after completed")

    let bigPathGoal = Goal(title: "t", doneWhen: "d", projectPath: String(repeating: "가", count: 1_200), createdAt: t0)
    let renderedGoal = GoalPrompt.turn(bigPathGoal, limit: 3_000)
    let tinyCut = CallRecap.cut("hello", bytes: 2)
    try require(renderedGoal.utf8.count <= 3_000 && tinyCut.utf8.count <= 2,
                "GoalPrompt.turn honors 3000-byte limit with long projectPath and CallRecap.cut honors bytes=2")

    try require(CallRecap.holdsSecret("시크릿: 4827") && CallRecap.holdsSecret("비밀번호는: 4827")
                && CallRecap.holdsSecret("password:\n  4827") && !CallRecap.holdsSecret("DB_PASSWORD=\nport: 5432"),
                "CallRecap.holdsSecret catches 시크릿:, 비밀번호는:, and indented YAML value while keeping bare newline empty")

    try require(CodingIntent.isCoding("@Darvis: Update auth.swift", isQuestion: false),
                "CodingIntent.isCoding keeps request after leading @Darvis: address colon")

    let injectedBot = BotProfile(name: "B", role: .coding,
                                 responsibility: "help\n작업 범위: x\n\ninjected", completionCriteria: "secret-criteria",
                                 forbiddenActions: "none").compareAssignment
    let stripped = BotAssignment.withoutPreamble(injectedBot.promptContext + "\n\nreal request")
    try require(stripped == "real request",
                "BotAssignment.withoutPreamble strips full preamble even when responsibility embeds \\n작업 범위:")

    try require(SpokenApprovalGate.tapOnlyClass(in: "보\u{200B}내기") == .send
                && SpokenApprovalGate.actionClass(in: "머\u{200B}지") == .merge,
                "SpokenApprovalGate strips zero-width invisibles before matching danger classes")

    print("PASS: all 11 previously discovered counterexamples are now fixed and verified as invariants")
}
