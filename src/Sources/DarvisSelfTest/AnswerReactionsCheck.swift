import Foundation
import DarvisCore
import DarvisUI

extension SelfTest {
    @MainActor static func answerReactionsCheck() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let goSummarize = "👍 요약해 주세요. 답으로 글만 쓰고, 다른 것은 하나도 바꾸지 말아 주세요."

        do {
            let task = answer("회의 메모 세 개를 찾았어요.\n회의 메모를 요약해 드릴까요?", at: now, age: 60)
            let probe = ReactionProbe(tasks: [task], now: now)
            probe.tap(.thumbsUp, task)
            try require(probe.sent.count == 1 && probe.sent[0].0 == task.id && probe.sent[0].1 == goSummarize,
                        "AR-1 a fresh plain summarize offer sends exactly one fixed go to that task")
        }

        do {
            let offers: [(String, String)] = [
                ("회의 메모를 요약해 드릴까요?", "Shall I summarize the meeting notes?"),
                ("환율 변동을 설명해 드릴까요?", "Shall I explain the exchange rates?"),
                ("지난주 영수증을 찾아 드릴까요?", "Should I find the March invoices?"),
                ("PR 목록을 확인할까요?", "Shall I check the PR list?"),
                ("답장 메일 초안을 써 드릴까요?", "Shall I draft a reply to Mina?")]
            var texts: [String] = []
            for (korean, english) in offers {
                for line in [korean, english] {
                    let task = answer("찾아본 내용이에요.\n\(line)", at: now, age: 60)
                    let probe = ReactionProbe(tasks: [task], now: now)
                    probe.tap(.thumbsUp, task)
                    guard probe.sent.count == 1, probe.sent[0].0 == task.id else { throw CheckError.failed("AR-2 one send for \(line)") }
                    let objectWords = objectWords(of: line)
                    guard !objectWords.contains(where: { probe.sent[0].1.localizedCaseInsensitiveContains($0) }) else {
                        throw CheckError.failed("AR-2 the go text carries a word of the answer's object: \(line)")
                    }
                    texts.append(probe.sent[0].1)
                }
            }
            try require(Set(texts).count == 5 && texts[0] == goSummarize && texts[0] == texts[1]
                        && stride(from: 0, to: 10, by: 2).allSatisfy { texts[$0] == texts[$0 + 1] },
                        "AR-2 five kinds, Korean and English, five different fixed go texts with none of the answer's object words")
        }

        do {
            let task = answer("Alice sent the invoice.\nMove $500 to Alice's account?", at: now, age: 60)
            let probe = ReactionProbe(tasks: [task], now: now)
            probe.tap(.thumbsUp, task)
            try require(probe.sent.isEmpty && probe.book.marks[task.id] == .thumbsUp
                        && probe.book.notes[task.id] == AnswerReactionBook.notApprovedLine,
                        "AR-3 \"Move $500 to Alice's account?\" sends nothing and shows the not-an-approval line")
        }

        do {
            let task = answer("백업 목록을 만들고 rm -rf ~/Backups 를 실행할까요?", at: now, age: 60)
            let probe = ReactionProbe(tasks: [task], now: now)
            probe.tap(.thumbsUp, task)
            try require(probe.sent.isEmpty && probe.book.notes[task.id] == AnswerReactionBook.notApprovedLine,
                        "AR-4 \"…rm -rf ~/Backups 를 실행할까요?\" sends nothing")
        }

        do {
            let unclear = [
                "Proceed?", "이대로 할까요?", "요약해 드릴까요?", "그거 요약해 드릴까요?", "그거를 요약해 드릴까요?",
                "회의 메모를 요약하고 보낼까요?", "회의 메모를 요약해 드릴까요?\nPR 목록을 확인할까요?",
                "회의 메모를 요약해 드릴까요? 아니면 PR 목록을 확인할까요?",
                String(repeating: "가", count: 41) + "를 요약해 드릴까요?",
                "회의\u{200B} 메모를 요약해 드릴까요?", "Shall I summarize the meeting n\u{043E}tes?",
                "Shall I summarize it?", "Shall I summarize the notes and email them?", "회의 메모 및 일정을 요약해 드릴까요?",
                "회의 메모를 요약해 드릴까요?\n이어서 다른 걸 할까요?"]
            var leaked: [String] = []
            for text in unclear {
                let task = answer("정리했어요.\n\(text)", at: now, age: 60)
                let probe = ReactionProbe(tasks: [task], now: now)
                probe.tap(.thumbsUp, task)
                if !probe.sent.isEmpty || probe.book.notes[task.id] != AnswerReactionBook.notApprovedLine { leaked.append(text) }
            }
            try require(leaked.isEmpty, "AR-5 unclear offers (bare, pointing back, joined action, two asks, 41+ letters, hidden or look-alike letter) send nothing\(leaked.isEmpty ? "" : ": \(leaked)")")
        }

        do {
            let root = turn(prompt: "이 폴더 지워줘", result: "어떤 폴더인지 알려 주세요.", at: now, age: 300)
            var latest = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            latest.parentTaskID = root.id
            let probe = ReactionProbe(tasks: [root, latest], now: now)
            probe.tap(.thumbsUp, latest)
            var orphan = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            orphan.parentTaskID = UUID()
            let orphanProbe = ReactionProbe(tasks: [orphan], now: now)
            orphanProbe.tap(.thumbsUp, orphan)
            let own = answer("회의 메모를 요약해 드릴까요?", prompt: "이 폴더 지워줘", at: now, age: 60)
            let ownProbe = ReactionProbe(tasks: [own], now: now)
            ownProbe.tap(.thumbsUp, own)
            var a = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60), b = turn(prompt: "안녕", result: "안녕하세요", at: now, age: 120)
            a.parentTaskID = b.id; b.parentTaskID = a.id
            let loopProbe = ReactionProbe(tasks: [b, a], now: now)
            loopProbe.tap(.thumbsUp, a)
            try require(probe.sent.isEmpty && orphanProbe.sent.isEmpty && ownProbe.sent.isEmpty && loopProbe.sent.isEmpty,
                        "AR-6 a delete word in an earlier turn or the task's own prompt, a missing parent or a loop sends nothing")
        }

        do {
            let task = answer("회의 메모를 요약해 드릴까요?", at: now, age: 120)
            let newer = TaskRecord(kind: .launchApp, title: "계산기", prompt: "계산기 열어", target: "Mac", status: .completed,
                                   createdAt: now.addingTimeInterval(-30), updatedAt: now.addingTimeInterval(-30))
            let before = ReactionProbe(tasks: [task, newer], now: now)
            before.tap(.thumbsUp, task)
            let reversed = ReactionProbe(tasks: [newer, task], now: now)
            reversed.tap(.thumbsUp, task)
            let later = ReactionProbe(tasks: [task], now: now)
            later.tap(.heart, task)
            later.tasks = [task, newer]
            later.tap(.thumbsUp, task)
            var twin = answer("PR 목록을 확인할까요?", at: now, age: 60)
            twin.createdAt = task.createdAt
            let tie = ReactionProbe(tasks: [task, twin], now: now)
            tie.tap(.thumbsUp, task)
            try require(before.sent.isEmpty && reversed.sent.isEmpty && later.sent.isEmpty && tie.sent.isEmpty,
                        "AR-7 a newer task at the tap (any order, or one that appears after an earlier tap, or a tie) sends nothing")
        }

        do {
            let old = answer("회의 메모를 요약해 드릴까요?", at: now, age: 31 * 60)
            let oldProbe = ReactionProbe(tasks: [old], now: now)
            oldProbe.tap(.thumbsUp, old)
            let fresh = answer("회의 메모를 요약해 드릴까요?", at: now, age: 29 * 60)
            let freshProbe = ReactionProbe(tasks: [fresh], now: now)
            freshProbe.tap(.thumbsUp, fresh)
            try require(oldProbe.sent.isEmpty && freshProbe.sent.count == 1, "AR-8 31 minutes old sends nothing, 29 minutes sends one")
        }

        do {
            var approval = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            approval.pendingApproval = CodexApprovalRequest(kind: .command, command: "ls", reason: "목록 확인")
            var question = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            question.pendingInput = CodexInputRequest(questions: [.init(id: "q", header: "확인", question: "어느 메모요?", options: [], allowsFreeText: true)],
                                                     isBlocking: true)
            var sent = 0
            for task in [approval, question] {
                let probe = ReactionProbe(tasks: [task], now: now)
                probe.tap(.thumbsUp, task)
                sent += probe.sent.count
            }
            try require(sent == 0, "AR-9 a pending approval or question sends nothing")
        }

        do {
            var sent = 0
            for kind in [TaskKind.codex, .claude] {
                let task = TaskRecord(kind: kind, title: "작업", prompt: "테스트 고쳐 줘", target: "Mac", status: .completed,
                                      result: "고쳤어요.\nPR 목록을 확인할까요?", createdAt: now.addingTimeInterval(-90),
                                      updatedAt: now.addingTimeInterval(-60), threadID: "thread")
                let probe = ReactionProbe(tasks: [task], now: now)
                probe.tap(.thumbsUp, task)
                sent += probe.sent.count
            }
            try require(sent == 0, "AR-10 a Codex or Claude task with a plain offer sends nothing")
        }

        do {
            let task = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            let twice = ReactionProbe(tasks: [task], now: now)
            twice.tap(.thumbsUp, task); twice.tap(.thumbsUp, task)
            let waver = ReactionProbe(tasks: [task], now: now)
            waver.tap(.thumbsUp, task); waver.tap(.heart, task); waver.tap(.thumbsUp, task)
            let readd = ReactionProbe(tasks: [task], now: now)
            readd.tap(.thumbsUp, task); readd.tap(.thumbsUp, task); readd.tap(.thumbsUp, task)
            let heartFirst = ReactionProbe(tasks: [task], now: now)
            heartFirst.tap(.heart, task); heartFirst.tap(.thumbsUp, task); heartFirst.tap(.heart, task); heartFirst.tap(.thumbsUp, task)
            try require(twice.sent.count == 1 && waver.sent.count == 1 && readd.sent.count == 1 && heartFirst.sent.count == 1
                        && readd.book.marks[task.id] == .thumbsUp,
                        "AR-11 👍 twice, 👍 → ❤️ → 👍, remove-then-add 👍 and ❤️ → 👍 → ❤️ → 👍 send at most one go")
        }

        do {
            let task = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            let probe = ReactionProbe(tasks: [task], now: now)
            probe.composer.draft = "잠깐만"
            probe.tap(.thumbsUp, task)
            probe.composer.draft = ""
            probe.tap(.heart, task); probe.tap(.thumbsUp, task)
            try require(probe.sent.isEmpty, "AR-12 a refused 👍 never sends later, also after ❤️ → 👍")
        }

        do {
            let task = answer("Move $500 to Alice's account?", at: now, age: 60)
            let probe = ReactionProbe(tasks: [task], now: now)
            probe.tap(.thumbsUp, task); probe.tap(.heart, task); probe.tap(.thumbsUp, task)
            try require(probe.sent.isEmpty && probe.book.marks[task.id] == .thumbsUp && probe.book.notes[task.id] == AnswerReactionBook.notApprovedLine,
                        "R1 a refused 👍 picked again after ❤️ shows the not-an-approval line again")
        }

        do {
            let task = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            let probe = ReactionProbe(tasks: [task], now: now)
            probe.tap(.heart, task)
            let hearted = probe.book.marks[task.id] == .heart
            probe.tap(.laugh, task)
            let laughed = probe.book.marks[task.id] == .laugh
            probe.tap(.eyes, task)
            let eyed = probe.book.marks[task.id] == .eyes
            probe.tap(.eyes, task)
            try require(probe.sent.isEmpty && hearted && laughed && eyed && probe.book.marks[task.id] == nil && probe.book.notes[task.id] == nil,
                        "AR-13 ❤️ 😂 👀 never send; the mark is set, switches and is removed")
        }

        do {
            let task = answer("회의 메모를 요약해 드릴까요?", at: now, age: 60)
            let typed = ReactionProbe(tasks: [task], now: now)
            typed.composer.draft = "아니 그 전에"
            typed.tap(.thumbsUp, task)
            let picture = ReactionProbe(tasks: [task], now: now)
            picture.composer.attachmentCount = 1
            picture.tap(.thumbsUp, task)
            let busy = ReactionProbe(tasks: [task], now: now)
            busy.composer.isBusy = true
            busy.tap(.thumbsUp, task)
            let sheet = ReactionProbe(tasks: [task], now: now)
            sheet.composer.sheetOpen = true
            sheet.tap(.thumbsUp, task)
            let unavailable = ReactionProbe(tasks: [task], now: now)
            unavailable.composer.followUpUnavailableReason = "작업 끝난 뒤 선택 가능"
            unavailable.tap(.thumbsUp, task)
            try require(typed.sent.isEmpty && typed.composer.draft == "아니 그 전에" && picture.sent.isEmpty && picture.composer.attachmentCount == 1
                        && busy.sent.isEmpty && sheet.sent.isEmpty && unavailable.sent.isEmpty
                        && typed.book.notes[task.id] == AnswerReactionBook.notApprovedLine,
                        "AR-14 typed text, a waiting picture, a busy model, an open sheet or no follow-up sends nothing and leaves the composer as it was")
        }
    }

    private static func answer(_ text: String, prompt: String = "회의 메모 찾아 줘", at now: Date, age: TimeInterval) -> TaskRecord {
        turn(prompt: prompt, result: text, at: now, age: age)
    }

    private static func turn(prompt: String, result: String, at now: Date, age: TimeInterval) -> TaskRecord {
        TaskRecord(kind: .conversation, title: String(prompt.prefix(48)), prompt: prompt, target: "Darvis", status: .completed,
                   messages: [.init(role: .user, text: prompt, createdAt: now.addingTimeInterval(-age - 5)),
                              .init(role: .assistant, text: result, createdAt: now.addingTimeInterval(-age))],
                   progress: "답변했어요", result: result, createdAt: now.addingTimeInterval(-age - 5), updatedAt: now.addingTimeInterval(-age))
    }

    private static func objectWords(of line: String) -> [String] {
        let stop: Set<String> = ["shall", "should", "i", "the", "a", "to", "summarize", "explain", "find", "check", "draft"]
        let cut = line.replacingOccurrences(of: "?", with: "")
            .components(separatedBy: " ").dropLast(line.unicodeScalars.contains { $0.value >= 0xAC00 } ? 2 : 0)
        return cut.map { word in
            var word = word
            for particle in ["을", "를"] where word.hasSuffix(particle) { word.removeLast() }
            return word
        }.filter { $0.count > 1 && !stop.contains($0.lowercased()) && $0 != "초안을" && $0 != "초안" }
    }
}

@MainActor private final class ReactionProbe {
    let book = AnswerReactionBook()
    var tasks: [TaskRecord]
    var composer = AnswerComposerState(draft: "", attachmentCount: 0, isBusy: false, sheetOpen: false, canSend: true,
                                       followUpUnavailableReason: nil)
    private(set) var sent: [(UUID, String)] = []
    let now: Date

    init(tasks: [TaskRecord], now: Date) { self.tasks = tasks; self.now = now }

    func tap(_ reaction: AnswerReaction, _ task: TaskRecord) {
        book.tap(reaction, on: task.id, context: .init(
            tasks: { [unowned self] in self.tasks },
            composer: { [unowned self] _ in self.composer },
            now: { [now] in now },
            send: { [unowned self] record, text in self.sent.append((record.id, text)) }))
    }
}
