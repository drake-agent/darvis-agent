import Foundation
import DarvisCore
import DarvisUI

func viewModelReducerCases() -> [(id: String, label: String, body: () throws -> Void)] {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    return [
        ("R1", "VoiceState from talk phase, dictation and owner", {
            let talks: [TalkPhase] = [.idle, .armed, .preparing, .listening, .finishing]
            let expectDictation: [DictationPhase] = [.waiting, .waiting, .waiting, .capturing, .finishing]
            for (talk, phase) in zip(talks, expectDictation) {
                try require(VoiceReducer.dictationPhase(talk) == phase, "dictation phase of \(talk)")
                for owner in [VoiceOutputOwner.idle, .speaking, .recordingThought] {
                    try require(VoiceReducer.state(talk: talk, dictating: true, output: owner) == .dictating(phase),
                                "dictating \(talk) under \(owner)")
                }
            }
            let held: [(TalkPhase, VoiceState)] = [(.preparing, .preparing), (.listening, .listening), (.finishing, .finishing)]
            for (talk, state) in held {
                for owner in [VoiceOutputOwner.idle, .speaking, .recordingThought] {
                    try require(VoiceReducer.state(talk: talk, dictating: false, output: owner) == state, "\(talk) under \(owner)")
                }
            }
            for talk in [TalkPhase.idle, .armed] {
                try require(VoiceReducer.state(talk: talk, dictating: false, output: .idle) == .idle, "\(talk) idle")
                try require(VoiceReducer.state(talk: talk, dictating: false, output: .speaking) == .speaking, "\(talk) speaking")
                try require(VoiceReducer.state(talk: talk, dictating: false, output: .recordingThought) == .recordingThought,
                            "\(talk) thought")
            }
        }),
        ("R2", "state publication order over one hold", {
            let steps: [TalkPhase] = [.idle, .armed, .preparing, .listening, .finishing, .idle]
            func published(dictating: Bool) -> [VoiceState] {
                var out: [VoiceState] = []
                for step in steps {
                    let state = VoiceReducer.state(talk: step, dictating: dictating && step != .idle, output: .idle)
                    if out.last != state { out.append(state) }
                }
                return out
            }
            try require(published(dictating: false) == [.idle, .preparing, .listening, .finishing, .idle],
                        "ordinary order \(published(dictating: false))")
            try require(published(dictating: true)
                        == [.idle, .dictating(.waiting), .dictating(.capturing), .dictating(.finishing), .idle],
                        "dictation order \(published(dictating: true))")
        }),
        ("R3", "output owner: only its own owner lets go", {
            try require(VoiceReducer.speaking(true, owner: .idle) == .speaking, "playback takes an idle owner")
            try require(VoiceReducer.speaking(true, owner: .recordingThought) == .recordingThought, "playback never takes a recording")
            try require(VoiceReducer.speaking(false, owner: .recordingThought) == .recordingThought,
                        "a playback end never ends a recording")
            try require(VoiceReducer.speaking(false, owner: .speaking) == .idle, "playback end lets go of its own")
            let on = VoiceReducer.recordingThought(true, owner: .speaking)
            try require(on.owner == .recordingThought && on.effect == .stopSpeaking, "a recording takes the voice and stops playback")
            let again = VoiceReducer.recordingThought(true, owner: .recordingThought)
            try require(again.owner == .recordingThought && again.effect == .none, "a second start does nothing")
            let off = VoiceReducer.recordingThought(false, owner: .recordingThought)
            try require(off.owner == .idle && off.effect == .scheduleNotices, "stopping lets go and schedules notices")
            let stray = VoiceReducer.recordingThought(false, owner: .speaking)
            try require(stray.owner == .speaking && stray.effect == .none, "a stray stop leaves playback alone")
        }),
        ("R4", "late callback after cancel is dropped", {
            var current = 7
            let hold = current
            try require(VoiceReducer.accepts(generation: hold, current: current), "the live hold's callback counts")
            current += 1
            try require(!VoiceReducer.accepts(generation: hold, current: current), "a stopped hold's late transcript is dropped")
            var slot = CallIntakeReducer.HeldSlot()
            slot.hold(jobID: "3", held: true)
            slot.dropped(stillHeldActive: false)
            slot.hold(jobID: "4", held: true)
            slot.started("3")
            try require(slot.id == "4", "a late start of a dropped job leaves the newer hold (\(slot.id ?? "nil"))")
        }),
        ("R5", "spoken line joins only the same answer within the window", {
            let a = UUID(), b = UUID()
            let id1 = UUID(), id2 = UUID(), id3 = UUID(), id4 = UUID()
            let first = VoiceReducer.lineStarted("하나", answer: a, previous: nil, now: start, id: id1)
            let repeatFirst = VoiceReducer.lineStarted("하나", answer: a, previous: nil, now: start, id: id1)
            try require(first == SpokenNow(text: "하나", answer: a, startedAt: start, id: id1) && first == repeatFirst,
                        "a new line starts at now and is pure for fixed id")
            let joined = VoiceReducer.lineStarted("둘", answer: a, previous: first, now: start.addingTimeInterval(0.1), id: id2)
            try require(joined == SpokenNow(text: "하나 둘", answer: a, startedAt: start, id: id2),
                        "inside the window the lines join")
            let atEdge = start.addingTimeInterval(VoiceReducer.joinWindow)
            let late = VoiceReducer.lineStarted("셋", answer: a, previous: joined, now: atEdge, id: id3)
            try require(late == SpokenNow(text: "셋", answer: a, startedAt: atEdge, id: id3),
                        "at the window it is new")
            let other = VoiceReducer.lineStarted("넷", answer: b, previous: first, now: start, id: id4)
            try require(other == SpokenNow(text: "넷", answer: b, startedAt: start, id: id4),
                        "another answer never joins")
        }),
        ("R6", "question and approval deadlines at a pinned now", {
            var task = TaskRecord(kind: .codex, title: "질문", prompt: "질문", target: "Codex", status: .awaitingInput)
            var input = CodexInputRequest(questions: [.init(id: "q", header: "h", question: "?", options: [], allowsFreeText: true)],
                                          isBlocking: true)
            input.expiresAt = start.addingTimeInterval(60)
            task.pendingInput = input
            let target = QuestionSpeechTarget(taskID: task.id, inputID: input.id, questionID: "q")
            try require(VoiceReducer.canAnswer(target, task: task, now: start), "an open question can be answered")
            try require(!VoiceReducer.canAnswer(target, task: task, now: start.addingTimeInterval(60)), "expired at the deadline")
            try require(!VoiceReducer.canAnswer(QuestionSpeechTarget(taskID: task.id, inputID: input.id, questionID: "x"),
                                                task: task, now: start), "an unknown question is refused")
            try require(!VoiceReducer.canAnswer(target, task: nil, now: start), "a missing task is refused")
            var done = task; done.status = .running
            try require(!VoiceReducer.canAnswer(target, task: done, now: start), "a task no longer waiting is refused")

            var approval = TaskRecord(kind: .codex, title: "승인", prompt: "p", target: "Codex", status: .awaitingApproval)
            approval.pendingApproval = .init(kind: .command, command: "swift test", cwd: "/tmp/project")
            approval.pendingApproval?.expiresAt = start.addingTimeInterval(30)
            try require(ConversationReducer.openApproval(approval, now: start) == approval.pendingApproval, "an open approval")
            try require(ConversationReducer.openApproval(approval, now: start.addingTimeInterval(30)) == nil, "expired approval")
            var decided = approval; decided.status = .running
            try require(ConversationReducer.openApproval(decided, now: start) == nil, "a record no longer waiting")
            try require(ConversationReducer.openApproval(nil, now: start) == nil, "a missing record")
        }),
        ("R7", "CallIntake line names only what was saved", {
            let ok = CallIntakeFacts(persistenceFailed: false, durable: true, wouldStart: true)
            try require(CallIntakeReducer.line(jobID: "2", state: .queued, summary: nil, held: true, facts: ok)
                        == "2번 받았어요 · 2초 뒤 시작해요", "held, would start") // copy:fixture
            try require(CallIntakeReducer.line(jobID: "2", state: .running, summary: nil, held: false, facts: ok)
                        == "2번 받았어요 · 시작해요", "launched running") // copy:fixture
            var waits = ok; waits.wouldStart = false
            try require(CallIntakeReducer.line(jobID: "2", state: .queued, summary: nil, held: true, facts: waits)
                        == "2번 받았어요 · 앞 일이 끝나면 시작해요", "held behind another job") // copy:fixture
            var memory = ok; memory.durable = false
            try require(CallIntakeReducer.line(jobID: "2", state: .running, summary: nil, held: false, facts: memory)
                        == "2번 · 시작해요", "a store that is not durable says no 받았어요") // copy:fixture
            var broken = ok; broken.persistenceFailed = true
            try require(CallIntakeReducer.line(jobID: "2", state: .running, summary: nil, held: false, facts: broken)
                        == "2번 · 저장을 확인하지 못해 멈췄어요", "an unproven save says it stopped") // copy:fixture
            try require(CallIntakeReducer.line(jobID: "2", state: .failed, summary: "요약", held: false, facts: ok) == "요약",
                        "a failed job says its summary")
            try require(CallIntakeReducer.line(jobID: "2", state: .failed, summary: nil, held: false, facts: ok)
                        == CallIntakeReducer.refusedLine, "a failed job with no summary is refused")
            try require(CallIntakeReducer.launchUnproven(jobID: "2", state: .running, unproven: true, heldOnDisk: false) != nil,
                        "an unproven active launch warns")
            try require(CallIntakeReducer.launchUnproven(jobID: "2", state: .running, unproven: true, heldOnDisk: true) == nil
                        && CallIntakeReducer.launchUnproven(jobID: "2", state: .done, unproven: true, heldOnDisk: false) == nil
                        && CallIntakeReducer.launchUnproven(jobID: "2", state: .running, unproven: false, heldOnDisk: false) == nil,
                        "a proven, held-on-disk or finished launch does not warn")
            try require(CallIntakeReducer.lostOnSave(state: .failed, interrupted: true)
                        && !CallIntakeReducer.lostOnSave(state: .failed, interrupted: false), "lost on save")
            try require(CallIntakeReducer.refused.jobID == nil && CallIntakeReducer.refused.state == nil
                        && CallIntakeReducer.refused.line == CallIntakeReducer.refusedLine,
                        "refused saves nothing")
        }),
        ("R8", "held slot transitions", {
            var slot = CallIntakeReducer.HeldSlot()
            slot.hold(jobID: "1", held: false)
            try require(slot.id == nil, "a job the store did not hold takes no slot")
            slot.hold(jobID: "1", held: true)
            try require(slot.id == "1", "a held job takes the slot")
            slot.dropped(stillHeldActive: true)
            try require(slot.id == "1", "an unsaved cancel keeps the slot")
            slot.started("9")
            try require(slot.id == "1", "another job starting keeps the slot")
            try require(slot.take() == "1" && slot.id == nil, "take hands it back once and empties the slot")
            try require(slot.take() == nil, "a second take gets nothing")
            slot.hold(jobID: "2", held: true)
            slot.started("2")
            try require(slot.id == nil, "its own start empties the slot")
        }),
    ]
}
