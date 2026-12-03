import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func textFormattingProperties(_ failures: inout [String]) {
        forAll("a byte cap never cuts inside a character and never passes its limit", &failures) { generator in
            let text = generator.text(0...80)
            let limit = generator.int(0...60)
            let cut = ConversationCatchUp.truncated(text, maxBytes: limit)
            if text.utf8.count <= limit { return cut == text ? nil : text }
            guard cut.utf8.count <= limit else { return text }
            if cut.isEmpty { return nil }
            guard cut.hasSuffix("…") else { return text }
            let kept = String(cut.dropLast())
            return text.hasPrefix(kept) && Array(text).starts(with: Array(kept)) ? nil : text
        }
        forAll("the catch-up block keeps the newest whole turns within every cap, oldest first", &failures) { generator in
            let pairs = generator.list(0...20) { generator -> (user: String, answer: String) in
                let long = generator.bool(0.2)
                return (user: generator.prose(0...(long ? 400 : 10)), answer: generator.text(0...(long ? 900 : 30)))
            }
            let block = ConversationCatchUp.capped(pairs)
            let kept = block.messages.count / 2
            let bytes = block.messages.reduce(0) { $0 + $1.text.utf8.count }
            let roles = block.messages.enumerated().allSatisfy { $0.element.role == ($0.offset.isMultiple(of: 2) ? .user : .assistant) }
            let sizes = block.messages.allSatisfy { $0.text.utf8.count <= ConversationCatchUp.maximumMessageBytes }
            let newest = zip(block.messages.filter { $0.role == .user }, pairs.suffix(kept)).allSatisfy { message, pair in
                message.text == ConversationCatchUp.truncated(SecretText.redact(pair.user).text, maxBytes: ConversationCatchUp.maximumMessageBytes)
            }
            let next = pairs.count - kept - 1
            let full = kept == min(pairs.count, ConversationCatchUp.maximumPairs) || (next >= 0 && bytes
                + ConversationCatchUp.capped([pairs[next]]).messages.reduce(0) { $0 + $1.text.utf8.count } > ConversationCatchUp.maximumBytes)
            let ok = full && block.messages.count.isMultiple(of: 2) && kept <= ConversationCatchUp.maximumPairs
                && kept + block.omitted == pairs.count && bytes <= ConversationCatchUp.maximumBytes && roles && sizes && newest
            return ok ? nil : "\(pairs.count) pairs → kept \(kept), omitted \(block.omitted), \(bytes) bytes"
        }
        forAll("soft breaks only ever add zero-width spaces, and adding them twice changes nothing", &failures) { generator in
            let hosts = ["alex@example.com", "https://a.example/x-y/z.html", "www.ex-ample.org", "`a.b-c@d.ef`", "[t](https://x.y-z)"]
            let text = generator.list(0...6) { $0.bool() ? $0.pick(hosts) : $0.prose(0...3) }.joined(separator: generator.pick([" ", "\n"]))
            let once = DisplaySoftBreak.text(text)
            let same = once.replacingOccurrences(of: "\u{200B}", with: "") == text.replacingOccurrences(of: "\u{200B}", with: "")
            return same && DisplaySoftBreak.text(once) == once ? nil : text
        }
        forAll("a fenced code block keeps every line, its indentation and its asterisks", &failures) { generator in
            let code = generator.list(1...6) { generator in
                String(repeating: " ", count: generator.int(0...8)) + generator.pick(["let a = b * c", "**not bold**", "x_y_z()", "# not a heading", "- not a list", "`tick`"])
            }.joined(separator: "\n")
            let text = generator.prose(0...4) + "\n```" + generator.pick(["", "swift", "sh"]) + "\n" + code + "\n```\n" + generator.prose(0...4)
            return String(AnswerText.attributed(text).characters).contains(code) ? nil : text
        }
        forAll("an answer of three sentences or fewer is spoken whole, however it streamed", &failures) { generator in
            let sentences = generator.list(1...3) { generator in generator.list(1...6) { $0.word(1...6) }.joined(separator: " ") + "." }
            var opening = SpokenOpening()
            let streamed = generator.int(0...sentences.count)
            var spoken = sentences.prefix(streamed).filter { opening.admit($0) }
            spoken += opening.finish(remaining: Array(sentences.dropFirst(streamed)))
            return spoken == sentences ? nil : sentences.joined(separator: " ")
        }
        forAll("a streamed answer speaks exactly the opening of the whole answer, never a later sentence", &failures) { generator in
            let sentences = generator.list(1...9) { generator in generator.list(1...6) { $0.word(1...6) }.joined(separator: " ") + "." }
            var opening = SpokenOpening()
            let streamed = generator.int(0...sentences.count)
            var spoken = sentences.prefix(streamed).filter { opening.admit($0) }
            spoken += opening.finish(remaining: Array(sentences.dropFirst(streamed)))
            let whole = sentences.joined(separator: " ")
            return Array(sentences.prefix(spoken.count)) == spoken && spoken.joined(separator: " ") == SpokenOpening.opening(of: whole) ? nil : whole
        }
        forAll("a sentence holding a secret never goes to an outside voice", &failures) { generator in
            let text = generator.prose(0...5) + " " + generator.credential().token + " " + generator.prose(0...3)
            return CloudVoice.holdsSecret(text) && SpokenReply.holdsSecret(text) ? nil : text
        }
    }

    static func parsingProperties(_ failures: inout [String]) {
        forAll("a Codex hand-off prefix is always coding work that needs a project", &failures) { generator in
            let prompt = generator.pick(["codex: ", "Codex : ", "코덱스에게 ", "ask codex "]) + generator.prose(1...6)
                + generator.pick(["", " 구현해 줘", " fix it"])
            let needsProject = !prompt.contains("구현해") && !prompt.contains("fix") || CodingCommand.requiresProject(prompt)
            return CodingCommand.matches(prompt) && needsProject ? nil : prompt
        }
        forAll("naming Claude or Codex before an app or window word leaves the request to Darvis", &failures) { generator in
            let prompt = generator.pick(["클로드", "Claude", "코덱스", "codex", "클로드 코드"]) + " "
                + generator.pick(["앱", "창", "화면", "app", "window", "앱을", "창에서"]) + " " + generator.prose(1...4)
            return ((try? AgentCommand.parse(prompt)) ?? nil) == nil ? nil : prompt
        }
        forAll("a named worker with a real task always gets that task, trimmed", &failures) { generator in
            let worker = generator.pick([("클로드한테 ", TaskKind.claude), ("Claude: ", .claude), ("코덱스에게 ", .codex), ("codex: ", .codex)])
            let task = generator.pick(["오늘 회의 정리해 줘", "README.md 고쳐 줘", "테스트 돌려 줘", "summarize the build log"])
            let prompt = "  " + worker.0 + task + generator.pick(["", " ", "\n"])
            guard let command = (try? AgentCommand.parse(prompt)) ?? nil else { return prompt }
            return command.kind == worker.1 && command.instruction == task ? nil : prompt
        }
    }
}
