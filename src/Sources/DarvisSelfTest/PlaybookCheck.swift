import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func playbooksCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-playbooks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await playbookAdoptCases(root)
        try await playbookRunCases(root)
        try await playbookTurnSizeCases(root)
        try await playbookToolCases(root)
        print("PLAYBOOKS OK")
    }

    static func adoptArguments(_ overrides: [String: Any] = [:]) -> [String: Any] {
        var arguments: [String: Any] = ["id": "morning-brief", "schedule": "", "at": "", "weekdays": [Int](), "settings": "", "replace": false]
        for (key, value) in overrides { arguments[key] = value }
        return arguments
    }

    static func adopt(_ tools: ConversationTools, _ overrides: [String: Any] = [:]) async throws -> String {
        try await tools.performConfirmed(try ConversationTools.parse("adopt_playbook", arguments: adoptArguments(overrides)), confirm: nil)
    }

    static let weekdays: Set<Int> = [2, 3, 4, 5, 6]

    static func playbookAdoptCases(_ root: URL) async throws {
        do {
            let r = await rig(root, "p1", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul))
            let tools = ConversationTools(routines: r.scheduler)
            let answer = try await adopt(tools)
            let routines = await r.store.state().routines
            try require(routines.count == 1, "P1 one routine (\(routines.count))")
            let routine = routines[0]
            try require(routine.schedule == .weekly(weekdays: weekdays, hour: 8, minute: 30), "P1 the default schedule weekdays 08:30 (\(routine.schedule))")
            try require(routine.playbook == PlaybookReference(id: "morning-brief", settings: ""), "P1 the playbook reference is stored")
            try require(routine.title == "아침 브리핑" && routine.nextFire == at("2026-11-27T08:30:00+09:00"), "P1 title and next fire")
            try require(answer.contains("아침 브리핑") && answer.contains("08:30"), "P1 the answer names the routine (\(answer))")
            print("PASS: P1 adopt with no schedule → one routine on weekdays 08:30 with the playbook reference")
        }
        do {
            let r = await rig(root, "p2", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul))
            let tools = ConversationTools(routines: r.scheduler)
            _ = try await adopt(tools, ["schedule": "daily", "at": "07:00", "settings": "skip: 회의"])
            let routines = await r.store.state().routines
            try require(routines.count == 1 && routines[0].schedule == .daily(hour: 7, minute: 0), "P2 the given schedule (\(routines.map(\.schedule)))")
            try require(routines[0].playbook?.settings == "skip: 회의", "P2 the settings are stored")
            print("PASS: P2 adopt with a schedule → that schedule and the settings")
        }
        do {
            let r = await rig(root, "p3", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul))
            let tools = ConversationTools(routines: r.scheduler)
            _ = try await adopt(tools, ["settings": "skip: 회의"])
            let first = try need(await r.store.state().routines.first)
            let again = try await adopt(tools)
            let afterAgain = await r.store.state().routines
            try require(afterAgain.count == 1 && afterAgain[0] == first, "P3 a second adopt changes nothing (\(afterAgain.count))")
            try require(again.contains("이미") && again.contains("아침 브리핑") && again.contains(first.id.uuidString),
                        "P3 the refusal names the existing routine (\(again))")
            let replaced = try await adopt(tools, ["schedule": "weekly", "at": "09:00", "weekdays": [2, 4], "settings": "format: 짧게 다섯 줄", "replace": true])
            let afterReplace = await r.store.state().routines
            try require(afterReplace.count == 1 && afterReplace[0].id == first.id, "P3 replace keeps the same routine id")
            try require(afterReplace[0].schedule == .weekly(weekdays: [2, 4], hour: 9, minute: 0)
                        && afterReplace[0].playbook?.settings == "format: 짧게 다섯 줄", "P3 replace sets the new schedule and settings")
            try require(afterReplace[0].nextFire == at("2026-11-30T09:00:00+09:00"), "P3 next fire follows the new schedule (\(String(describing: afterReplace[0].nextFire)))")
            try require(replaced.contains("09:00"), "P3 the replace answer names the new time (\(replaced))")
            print("PASS: P3 adopt again → refused naming the routine; replace: true → same id, new schedule and settings")
        }
        do {
            let r = await rig(root, "p7", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul))
            let tools = ConversationTools(routines: r.scheduler)
            do {
                _ = try await adopt(tools, ["settings": String(repeating: "가", count: Playbook.settingsLimit + 1)])
                throw CheckError.failed("P7 settings over 300 characters accepted")
            } catch is CheckError { throw CheckError.failed("P7 settings over 300 characters accepted") } catch {}
            try require(await r.store.state().routines.isEmpty, "P7 nothing is stored")
            _ = try await adopt(tools, ["settings": String(repeating: "가", count: Playbook.settingsLimit)])
            try require(await r.store.state().routines.count == 1, "P7 exactly 300 characters is accepted")
            print("PASS: P7 settings over 300 characters are refused, store unchanged")
        }
        do {
            let r = await rig(root, "p11", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul))
            let tools = ConversationTools(routines: r.scheduler)
            async let one = adopt(tools)
            async let two = adopt(tools)
            async let three = adopt(tools, ["replace": true, "settings": "skip: PR"])
            _ = try await (one, two, three)
            let routines = await r.store.state().routines
            try require(routines.count == 1, "P11 concurrent adopts leave one routine (\(routines.count))")
            print("PASS: P11 concurrent adopts of one playbook leave one routine")
        }
    }

    static func playbookRunCases(_ root: URL) async throws {
        do {
            let quiet = QuietHost()
            let host = quiet.host(status: .completed, text: "브리핑", approval: false)
            let catalog = PlaybookBox(PlaybookCatalog.builtIn)
            let executor = RoutineExecutor(host: host, pollInterval: .milliseconds(20), playbooks: { catalog.value })
            let r = await rig(root, "p4", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul), host: host,
                              run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let tools = ConversationTools(routines: r.scheduler)
            _ = try await adopt(tools, ["settings": "format: 짧게 다섯 줄"])
            let stored = try need(await r.store.state().routines.first)
            try await r.scheduler.test(stored.id)
            try await idle(r)
            let howTo = try need(PlaybookCatalog.playbook("morning-brief")).howTo
            let first = try need(quiet.prompts.first)
            try require(first.contains(howTo) && first.contains("설정: format: 짧게 다섯 줄") && first.contains(RoutineQuiet.instruction),
                        "P4 the run prompt holds the how-to, the settings and the quiet instruction (\(first.prefix(120)))")
            catalog.value = catalog.value.map { playbook in
                guard playbook.id == "morning-brief" else { return playbook }
                return Playbook(id: playbook.id, title: playbook.title, summary: playbook.summary, howTo: "개선된 아침 브리핑 절차",
                                defaultSchedule: playbook.defaultSchedule, settings: playbook.settings)
            }
            r.clock.set(at("2026-11-27T08:30:00+09:00"))
            await r.scheduler.tick()
            try await idle(r)
            try require(quiet.prompts.count == 2 && quiet.prompts[1].contains("개선된 아침 브리핑 절차") && !quiet.prompts[1].contains(howTo)
                        && quiet.prompts[1].contains("설정: format: 짧게 다섯 줄"), "P4 the next run uses the changed how-to with the same settings")
            let after = try need(await r.store.state().routines.first)
            try require(after.playbook == stored.playbook && after.action == stored.action, "P4 the stored routine was not edited")
            print("PASS: P4 the run prompt is the current how-to + 설정 + the quiet instruction; a changed how-to reaches the next run")
        }
        do {
            let quiet = QuietHost()
            let host = quiet.host(status: .completed, text: "브리핑", approval: false)
            let executor = RoutineExecutor(host: host, pollInterval: .milliseconds(20), playbooks: { [] })
            let r = await rig(root, "p5", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul), host: host,
                              run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            var routine = Routine(title: "아침 브리핑", schedule: .daily(hour: 8, minute: 30), action: .ask(prompt: "아침 브리핑"),
                                  createdAt: at("2026-11-26T07:00:00+09:00"), playbook: PlaybookReference(id: "morning-brief", settings: ""))
            routine.nextFire = at("2026-11-27T08:30:00+09:00")
            let seeded = routine
            try await r.store.apply { $0.routines = [seeded] }
            r.clock.set(at("2026-11-27T08:30:00+09:00"))
            await r.scheduler.tick()
            try await idle(r)
            let row = try need(await runs(r, routine.id).last)
            try require(quiet.prompts.isEmpty, "P5 nothing ran")
            try require(row.outcome == .failed && row.detail.contains(PlaybookCatalog.missing), "P5 stored failure 절차서 없음 (\(row.detail))")
            print("PASS: P5 an unknown playbook id on a stored routine → no run, stored failure 절차서 없음")
        }
        do {
            let directory = root.appendingPathComponent("p6", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID()
            let old = #"{"routines":[{"action":{"ask":{"prompt":"열린 PR의 CI 상태를 알려 줘"}},"createdAt":"2026-11-20T00:00:00Z","delivery":"notch","id":"\#(id.uuidString)","nextFire":"2026-11-27T00:00:00Z","paused":false,"schedule":{"daily":{"hour":9,"minute":0}},"title":"PR 확인"}],"runs":[]}"#
            try Data(old.utf8).write(to: directory.appendingPathComponent("routines.json"))
            let store = RoutineStore(directory: directory)
            let decoded = try need(await store.state().routines.first)
            try require(await store.health() == .ok && decoded.id == id && decoded.playbook == nil, "P6 the old file decodes with no playbook")
            let quiet = QuietHost()
            let executor = RoutineExecutor(host: quiet.host(status: .completed, text: "ok", approval: false), pollInterval: .milliseconds(20))
            _ = await executor.run(decoded) { _ in }
            try require(quiet.prompts == ["[루틴 · PR 확인] 열린 PR의 CI 상태를 알려 줘\n" + RoutineQuiet.instruction], "P6 it runs its stored prompt as before (\(quiet.prompts))")
            print("PASS: P6 an old routines file with no playbook field decodes and runs as before")
        }
    }

    static func playbookTurnSizeCases(_ root: URL) async throws {
        let full = String(repeating: "회", count: Playbook.settingsLimit)
        for playbook in PlaybookCatalog.builtIn {
            let quiet = QuietHost()
            let host = quiet.host(status: .completed, text: "정리", approval: false)
            let executor = RoutineExecutor(host: host, pollInterval: .milliseconds(20))
            let r = await rig(root, "p13-\(playbook.id)", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul), host: host,
                              run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let tools = ConversationTools(routines: r.scheduler)
            _ = try await adopt(tools, ["id": playbook.id, "settings": full])
            let routine = try need(await r.store.state().routines.first)
            try await r.scheduler.test(routine.id)
            try await idle(r)
            let prompt = try need(quiet.prompts.last)
            try require(prompt.contains(playbook.howTo) && prompt.contains(full) && prompt.hasSuffix(RoutineQuiet.instruction),
                        "P13 \(playbook.id) the run turn holds the whole how-to and settings")
            try require(prompt.utf8.count <= LocalConversation.maximumPromptBytes,
                        "P13 \(playbook.id) the run turn fits one conversation turn (\(prompt.utf8.count) bytes)")
            try LocalConversation.validate(prompt)
        }
        print("PASS: P13 both playbooks with 300 Korean characters of settings fit one conversation turn")
    }

    final class PlaybookBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Playbook]
        init(_ items: [Playbook]) { self.items = items }
        var value: [Playbook] { get { lock.withLock { items } } set { lock.withLock { items = newValue } } }
    }

    static func playbookToolCases(_ root: URL) async throws {
        func names(_ definitions: [[String: Any]]) -> Set<String> { Set(definitions.compactMap { $0["name"] as? String }) }
        let r = await rig(root, "p8", clock: RoutineClock(at("2026-11-27T07:00:00+09:00"), zone: seoul))
        let tools = ConversationTools(routines: r.scheduler)
        let before = try await tools.performConfirmed(try ConversationTools.parse("list_playbooks", arguments: [:]), confirm: nil)
        try require(before.contains("morning-brief") && before.contains("weekly-wrap") && before.contains("skip") && before.contains("projects")
                    && !before.contains("채택함"), "P8 list_playbooks names both playbooks and their settings (\(before))")
        _ = try await adopt(tools)
        let after = try await tools.performConfirmed(try ConversationTools.parse("list_playbooks", arguments: [:]), confirm: nil)
        let morning = after.split(separator: "\n").first { $0.contains("morning-brief") } ?? ""
        let weekly = after.split(separator: "\n").first { $0.contains("weekly-wrap") } ?? ""
        try require(morning.contains("채택함") && !weekly.contains("채택함"), "P8 the adopted one is marked (\(after))")
        print("PASS: P8 list_playbooks shows id, title, schedule, settings and whether it is adopted")
        let offered = names(tools.lunaDefinitions)
        try require(offered.isSuperset(of: ["list_playbooks", "adopt_playbook"]) && names(tools.mcpDefinitions).isSuperset(of: ["list_playbooks", "adopt_playbook"]),
                    "P9 the playbook tools are offered with routines")
        try require(names(ConversationTools().lunaDefinitions).isDisjoint(with: ["list_playbooks", "adopt_playbook"]), "P9 absent without routines")
        print("PASS: P9 the playbook tools come with the routine tools")
        let count = await r.store.state().routines.count
        let unknown = try? await adopt(tools, ["id": "evening-brief"])
        try require(await r.store.state().routines.count == count, "P10 an unknown id creates nothing")
        try require(unknown == nil || unknown?.contains("list_playbooks") == true, "P10 an unknown id points to list_playbooks (\(unknown ?? "error"))")
        print("PASS: P10 an unknown playbook id is refused")
        let definitions = tools.lunaDefinitions
        let adoptText = definitions.first { $0["name"] as? String == "adopt_playbook" }?["description"] as? String ?? ""
        let createText = definitions.first { $0["name"] as? String == "create_routine" }?["description"] as? String ?? ""
        try require(adoptText.contains(ConversationPrompting.playbookRule) && createText.contains("adopt_playbook"),
                    "P12 the playbook rule is in the adopt and create descriptions")
        let routine = try need(await r.store.state().routines.first)
        try require(PlaybookCatalog.label(routine.playbook) == "절차서: 아침 브리핑", "P12 the row label (\(PlaybookCatalog.label(routine.playbook) ?? "nil"))")
        try require(PlaybookCatalog.label(PlaybookReference(id: "gone", settings: "")) == "절차서: gone · 절차서 없음", "P12 the row label of an unknown id")
        try require(PlaybookCatalog.label(nil) == nil, "P12 a free-text routine has no label")
        print("PASS: P12 the prompt rule and the Settings row label")
    }
}
