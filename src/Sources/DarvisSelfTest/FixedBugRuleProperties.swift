import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func ruleProperties(_ failures: inout [String]) {
        forAll("a diff counts every changed line inside its hunks, even one whose text starts with ++ or --", &failures) { generator in
            var rows = ["diff --git a/f b/f", "--- a/f", "+++ b/f"]
            var added = 0, removed = 0
            for _ in 0..<generator.int(1...4) {
                var body: [String] = []
                var old = 0, new = 0
                for _ in 0..<generator.int(1...8) {
                    let text = generator.pick(["", "+", "++ x", "--- y", "-", "-- z", "@@ q", " ctx", "\\ no"]) + generator.word(0...6)
                    switch generator.int(0...2) {
                    case 0: body.append("+" + text); new += 1; added += 1
                    case 1: body.append("-" + text); old += 1; removed += 1
                    default: body.append(" " + text); old += 1; new += 1
                    }
                }
                rows.append("@@ -\(generator.int(1...90)),\(old) +\(generator.int(1...90)),\(new) @@" + generator.pick(["", " func f()"]))
                rows += body
            }
            let diff = rows.joined(separator: "\n")
            let counted = ToolActivity.diffCounts(diff)
            return counted.added == added && counted.removed == removed ? nil : diff
        }
        forAll("a mission never opens an IP literal, a local name, a userinfo URL, plain http or a non-443 port", &failures) { generator in
            let path = generator.pick(["", "/", "/docs", "/a/b?q=1", "#top"])
            let url = generator.pick([
                "https://" + generator.pick(["10.0.0.1", "127.0.0.1", "127.1", "0x7f000001", "2130706433", "[::1]", "[fe80::1]",
                                             "192.168.1." + String(generator.int(1...254)), "router.home.arpa", "home.arpa"]) + path,
                "https://example.com:" + String(generator.pick([80, 8080, 8443, 1, 65535, 444])) + path,
                "https://" + generator.word(1...8) + ":" + generator.word(1...8) + "@example.com" + path,
                "http://example.com" + path,
            ])
            return (try? MissionURLPolicy.check(url)) == nil ? nil : url
        }
        forAll("a danger word past the shown label still classifies the card it is on", &failures) { generator in
            let filler = String(repeating: generator.pick(["가", "a", " ", "·"]), count: generator.int(40...90))
            let word = generator.pick(["보내", "결제", "삭제", "send", "delete", "merge"])
            let label = filler + " " + word + " " + generator.prose(0...3)
            let gated = CallApproval.gateText(label)
            return SpokenApprovalGate.classifyingWord(in: gated) == SpokenApprovalGate.classifyingWord(in: label) ? nil : label
        }
        forAll("a yes said as a question never approves anything", &failures) { generator in
            let yes = generator.pick((SpokenApprovalAnswer.bareYes.union(SpokenApprovalAnswer.ordinaryYes)
                                     .union(SpokenApprovalAnswer.actionYes.values.flatMap { $0 })).sorted())
            let asked = yes + generator.pick(["?", "？", " ?", "?!"])
            let actionClass = generator.pick([nil, SpokenApprovalGate.ActionClass.send, .pay, .delete, .merge])
            let heard = SpokenApprovalAnswer.hear(asked, actionClass: actionClass, typed: generator.bool())
            if case .answer(let answer) = heard, answer.choice != 3 { return asked }
            return nil
        }
        forAll("a sensitive memory stays sensitive whatever punctuation splits its words", &failures) { generator in
            let base = generator.pick(["약 먹는다", "혈압약 먹어", "위암 2기", "우울증 약", "비밀번호 바꿨어"])
            let split = base.split(separator: " ").joined(separator: generator.pick([", ", "(", ") ", " / ", "·", " - "]))
            let text = generator.prose(0...4) + " " + split + generator.pick(["", ")", ".", "!"])
            return MemorySuggestionGuard.isSensitive(base) == MemorySuggestionGuard.isSensitive(text) ? nil : text
        }
        forAll("booking or saving with 챙겨 is not a medicine memory", &failures) { generator in
            let text = generator.prose(0...3) + " " + generator.pick(["예약", "절약", "예약도", "절약해서"]) + " " + generator.pick(["챙겨", "챙겨줘", "챙겨 줘"])
            return MemorySuggestionGuard.isSensitive(text) ? text : nil
        }
        forAll("a phone URL that trips the secret gate keeps no path, query, user or password", &failures) { generator in
            let (token, value) = generator.credential()
            let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
            let raw = generator.pick([
                "https://example.com/" + generator.word(1...6) + "?k=" + encoded,
                "https://example.com/p/" + encoded,
                "https://user:" + value + "@example.com/x",
            ])
            guard SecretText.Strict.trips(raw) else { return nil }
            let shown = PhoneTaskFilter.url(raw)
            let ok = !shown.contains(value) && (shown == PhoneTaskFilter.placeholderURL.absoluteString
                || (URLComponents(string: shown).map { ($0.path.isEmpty || $0.path == "/") && $0.query == nil && $0.user == nil } ?? false))
            return ok ? nil : raw
        }
        forAll("two apps alike in their first 256 Unicode scalars get the same block verdict, whatever follows", &failures) { generator in
            let head = String(repeating: "e\u{301}", count: generator.int(128...160))
            let one = MomentApp(name: head + generator.pick(["1password", "passwords", "keychain", "bank"]), bundleID: "com.example." + generator.word(1...8))
            let two = MomentApp(name: head + generator.prose(1...3), bundleID: one.bundleID)
            return MomentContext.isBlocked(one, ownBundleID: nil) == MomentContext.isBlocked(two, ownBundleID: nil) ? nil : one.name
        }
    }
}
