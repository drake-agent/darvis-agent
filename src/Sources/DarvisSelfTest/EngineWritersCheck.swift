import Foundation
import DarvisCore
import DarvisHost

func engineWritersCheck() async throws {
    var failures = 0
    func check(_ ok: Bool, _ what: String) { if ok { print("PASS: engine writers: \(what)") } else { failures += 1; print("FAIL: engine writers: \(what)") } }

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var log = ""
        func add(_ c: Character) { lock.lock(); log.append(c); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return log }
    }
    struct Failed: Error {}
    func stub(_ name: Character, _ calls: Calls, answer: Bool = false) -> AgentBrief.Writer {
        { _, _, _ in calls.add(name); if answer { return String(name) }; throw Failed() }
    }
    let none = DarvisError.unsupported("none-available")

    typealias Row = (EngineWriters.Order, String, Bool, ModelPreferences.Conversation, String, String, String)
    let table: [Row] = [
        (.chosenOnly, "brief", false, .gpt, "L", "", "L"),
        (.chosenOnly, "brief", false, .claude, "C", "C", "L"),
        (.chosenOnly, "brief", false, .local, "L", "", "L"),
        (.chosenOnly, "brief", true, .gpt, "L", "", "L"),
        (.chosenOnly, "brief", true, .claude, "C", "C", "L"),
        (.chosenOnlyOrBothForGuest, "thought", false, .gpt, "L", "", "L"),
        (.chosenOnlyOrBothForGuest, "thought", false, .claude, "C", "C", "L"),
        (.chosenOnlyOrBothForGuest, "thought", false, .local, "L", "", "L"),
        (.chosenOnlyOrBothForGuest, "thought", true, .gpt, "LC", "C", "L"),
        (.chosenOnlyOrBothForGuest, "thought", true, .claude, "CL", "C", "L"),
        (.chosenOnlyOrBothForGuest, "thought", true, .local, "CL", "C", "L"),
        (.lunaFirstClaudeWhenChosenOrGuest, "route", false, .gpt, "L", "", "L"),
        (.lunaFirstClaudeWhenChosenOrGuest, "route", false, .claude, "CL", "C", "L"),
        (.lunaFirstClaudeWhenChosenOrGuest, "route", false, .local, "L", "", "L"),
        (.lunaFirstClaudeWhenChosenOrGuest, "route", true, .gpt, "LC", "C", "L"),
        (.lunaFirstClaudeWhenChosenOrGuest, "route", true, .claude, "CL", "C", "L"),
        (.lunaFirstClaudeWhenChosenOrGuest, "route", true, .local, "LC", "C", "L"),
        (.bothClaudeFirstWhenChosenOrGuest, "compare", false, .gpt, "LC", "C", "L"),
        (.bothClaudeFirstWhenChosenOrGuest, "compare", false, .claude, "CL", "C", "L"),
        (.bothClaudeFirstWhenChosenOrGuest, "compare", false, .local, "LC", "C", "L"),
        (.bothClaudeFirstWhenChosenOrGuest, "compare", true, .gpt, "CL", "C", "L"),
        (.bothClaudeFirstWhenChosenOrGuest, "compare", true, .claude, "CL", "C", "L"),
    ]
    for (order, site, guest, chosen, both, claudeOnly, lunaOnly) in table {
        for (hasClaude, hasLuna, expected) in [(true, true, both), (true, false, claudeOnly), (false, true, lunaOnly), (false, false, "")] {
            let calls = Calls()
            let writers = EngineWriters(claude: hasClaude ? stub("C", calls) : nil, luna: hasLuna ? stub("L", calls) : nil,
                                        guest: guest, settings: { chosen })
            var thrown = ""
            do { _ = try await writers.answer(order, none: none, "sys", "in") } catch { thrown = error.localizedDescription }
            let what = "\(site) guest=\(guest) chosen=\(chosen.rawValue) claude=\(hasClaude) luna=\(hasLuna)"
            check(calls.text == expected, "\(what) tries [\(expected)] (got [\(calls.text)])")
            check(expected.isEmpty ? thrown == "none-available" : thrown != "none-available", "\(what): none-available text only with no engine")
        }
    }

    for (requested, settings, guest, expected) in [(ModelPreferences.Conversation.claude, ModelPreferences.Conversation.gpt, false, "CL"),
                                                    (.gpt, .claude, false, "LC"), (.gpt, .claude, true, "CL")] {
        let calls = Calls()
        let writers = EngineWriters(claude: stub("C", calls), luna: stub("L", calls), guest: guest, settings: { settings })
        _ = try? await writers.answer(.bothClaudeFirstWhenChosenOrGuest, requested: requested, none: none, "sys", "in")
        check(calls.text == expected, "compare requested=\(requested.rawValue) settings=\(settings.rawValue) guest=\(guest) tries [\(expected)] (got [\(calls.text)])")
    }

    let calls = Calls()
    let answered = try? await EngineWriters(claude: stub("C", calls, answer: true), luna: stub("L", calls), guest: true, settings: { .claude })
        .answer(.bothClaudeFirstWhenChosenOrGuest, none: none, "sys", "in")
    check(answered == "C" && calls.text == "C", "the first answer wins, the next writer is not tried")
    struct Last: Error {}
    do {
        _ = try await EngineWriters.firstAnswer([{ throw Failed() }, { throw Last() }], none: none)
        check(false, "all failing: threw")
    } catch { check(error is Last, "all failing: the last failure is thrown") }
    let cancelCalls = Calls()
    do {
        _ = try await EngineWriters.firstAnswer([{ throw CancellationError() }, { cancelCalls.add("L"); return "L" }], none: none)
        check(false, "cancellation: threw")
    } catch { check(error is CancellationError && cancelCalls.text.isEmpty, "a cancellation stops, the next writer is not tried") }

    guard failures == 0 else { throw CheckError.failed("engine writers: \(failures) failed") }
    print("DARVIS_ENGINE_WRITERS_OK")
}
