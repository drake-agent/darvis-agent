import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func memoryCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await memoryStoreCheck(root: root.appendingPathComponent("store"))
        try await memoryToolsCheck(root: root.appendingPathComponent("tools"))
        try await memoryPayloadCheck(root: root.appendingPathComponent("payload"))
        try await memoryProposalCheck(root: root.appendingPathComponent("proposal"))
        try await memoryEstateRecallCheck(root: root.appendingPathComponent("estate-recall"))
        try await memoryWorkRecallCheck(root: root.appendingPathComponent("work-recall"))
        try await memoryHotSetCheck(root: root.appendingPathComponent("hot-set"))
        print("DARVIS_MEMORY_OK")
    }

    private static func memoryHotSetCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        typealias EstateFact = ConversationMemory.EstateFact
        let day = Date(timeIntervalSince1970: 1_758_000_000)
        let memory = ConversationMemory(directory: root)
        _ = try await memory.remember("로컬 사실")
        let first = try await memory.syncEstate([EstateFact(id: "personal/city", text: "기본 도시는 부산", since: day),
                                                  EstateFact(id: "personal/coffee", text: " 플랫화이트를 좋아한다 ", since: nil),
                                                  EstateFact(id: "personal/dup", text: "로컬 사실", since: nil),
                                                  EstateFact(id: "personal/secret", text: "password=Secret123!", since: nil),
                                                  EstateFact(id: "", text: "id 없음", since: nil)])
        var facts = await memory.snapshot().facts
        try require(first.added.map(\.text) == ["기본 도시는 부산", "플랫화이트를 좋아한다"] && first.removed.isEmpty && first.skipped == 0
                    && facts.map(\.text) == ["로컬 사실", "기본 도시는 부산", "플랫화이트를 좋아한다"]
                    && facts[1].estateID == "personal/city" && facts[1].createdAt == day && facts[2].estateID == "personal/coffee" && facts[0].estateID == nil,
                    "sync adds trimmed estate facts with their id and date; local duplicates, credentials and blank ids are ignored")
        let same = try await memory.syncEstate([EstateFact(id: "personal/city", text: "기본 도시는 부산", since: day),
                                                 EstateFact(id: "personal/coffee", text: "플랫화이트를 좋아한다", since: nil)])
        let versionAfterSame = await memory.snapshot().version
        try require(!same.changed && versionAfterSame == 2, "an unchanged hot set writes nothing")
        let changed = try await memory.syncEstate([EstateFact(id: "personal/city", text: "기본 도시는 서울", since: day)])
        facts = await memory.snapshot().facts
        try require(changed.removed.map(\.text).sorted() == ["기본 도시는 부산", "플랫화이트를 좋아한다"] && changed.added.map(\.text) == ["기본 도시는 서울"]
                    && facts.map(\.text) == ["로컬 사실", "기본 도시는 서울"], "a changed text is replaced and a dropped id is removed; local facts stay")
        let forgotten = try await memory.forget("서울")
        let afterForget = try await memory.syncEstate([EstateFact(id: "personal/city", text: "기본 도시는 서울", since: day)])
        facts = await memory.snapshot().facts
        try require(forgotten.count == 1 && !afterForget.changed && facts.map(\.text) == ["로컬 사실"], "a forgotten estate fact does not come back while eve still sends it")
        let released = try await memory.syncEstate([])
        let back = try await memory.syncEstate([EstateFact(id: "personal/city", text: "기본 도시는 서울", since: day)])
        try require(!released.changed && back.added.count == 1, "once eve stops sending an id its tombstone clears and a later promotion returns")
        let reopened = await ConversationMemory(directory: root).snapshot()
        try require(reopened.facts.map(\.estateID) == [nil, "personal/city"], "estateID survives a reopen")
        let many = (0..<12).map { EstateFact(id: "x/\($0)", text: "뜨거운 \($0)", since: nil) }
        let capped = try await memory.syncEstate(many)
        let estateCount = await memory.snapshot().facts.filter { $0.estateID != nil }.count
        try require(capped.added.count == ConversationMemory.hotSetLimit && capped.removed.count == 1 && estateCount == ConversationMemory.hotSetLimit,
                    "the hot set is capped at \(ConversationMemory.hotSetLimit) incoming facts")

        let good = #"{"schema":"darvis-hot/1","status":"success","count":2,"facts":[{"id":"personal/city","text":"기본 도시는 부산","since":"2026-09-20","rule":"cites darvis claim"},{"id":"tech/t","text":"태그된 사실","since":"","rule":"darvis: hot"},{"id":"","text":"x"},{"id":"y","text":""}]}"#
        let parsed = EstateHotSetSync.parse("banner\n" + good)
        try require(parsed?.map(\.id) == ["personal/city", "tech/t"] && parsed?[0].since != nil && parsed?[1].since == nil, "the hot-set shape parses; blank ids or texts are dropped")
        for bad in ["", "junk", #"{"schema":"darvis-recall/1","status":"success","facts":[]}"#, #"{"schema":"darvis-hot/1","status":"refused"}"#] {
            try require(EstateHotSetSync.parse(bad) == nil, "other shapes are invalid, not empty: \(bad.prefix(30))")
        }
        let sync = EstateHotSetSync(sshHost: "eve-test")
        try require(sync.command.executable.path == "/usr/bin/ssh" && sync.command.arguments.suffix(3) == ["eve-test", "$HOME/.wiki/bin/darvis-recall.py", "--hot"]
                    && sync.command.input.isEmpty, "the hot set is fetched with --hot over ssh")
        let fake = root.appendingPathComponent("fake-ssh.sh")
        try Data("""
        #!/bin/bash
        case "$FAKE_MODE" in
          good) printf '%s\n' '\(good)' ;;
          slow) sleep 30 ;;
          *) echo "ssh: connect to host eve port 22: No route to host" >&2; exit 255 ;;
        esac
        """.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        func runner(_ mode: String) -> ChildProcess.Run {
            { command, timeout in
                var environment = command.environment
                environment["FAKE_MODE"] = mode
                return await ChildProcess.executeEstate(ChildProcess.Command(executable: fake, arguments: command.arguments, environment: environment, input: command.input), timeout: timeout)
            }
        }
        let fresh = ConversationMemory(directory: root.appendingPathComponent("fresh"))
        let log = ProcessLog(directory: root, name: "hot")
        let applied = await EstateHotSetSync(timeout: 5, log: log, run: runner("good")).syncOnce(into: fresh)
        let freshFacts = await fresh.snapshot().facts
        try require(applied?.added.count == 2 && freshFacts.map(\.text) == ["기본 도시는 부산", "태그된 사실"], "a good reply lands in memory.json")
        let down = await EstateHotSetSync(timeout: 5, log: log, run: runner("down")).syncOnce(into: fresh)
        let started = Date()
        let slow = await EstateHotSetSync(timeout: 1, log: log, run: runner("slow")).syncOnce(into: fresh)
        let untouched = await fresh.snapshot().facts
        try require(down == nil && slow == nil && Date().timeIntervalSince(started) < 4 && untouched.map(\.text) == ["기본 도시는 부산", "태그된 사실"],
                    "an unreachable or slow eve changes nothing")
        let logged = try String(contentsOf: root.appendingPathComponent("logs/hot.log"), encoding: .utf8)
        try require(logged.contains("facts=2") && logged.contains("sync added=2") && logged.contains("facts=invalid"), "fetch and sync outcomes are logged")
        print("PASS: the estate hot set is mirrored into memory.json with forget tombstones and caps")
    }

    static func hotSetLiveCheck() async throws {
        setbuf(stdout, nil)
        let sync = EstateHotSetSync(timeout: 10)
        guard let facts = await sync.fetch() else { throw CheckError.failed("eve did not answer --hot with the documented shape") }
        print("HOT SET (\(facts.count)):")
        for fact in facts { print("- [\(fact.id)] \(fact.text.prefix(120))") }
        print("HOT_LIVE_OK count=\(facts.count)")
    }

    private static func memoryEstateRecallCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let good = #"{"schema":"darvis-recall/1","status":"success","store":"personal","visible_total":2,"results":[{"id":"alex-1","title":"기본 도시","text":"Alex의 기본 도시는 부산이다.","since":"2026-09-20","rule":"cites darvis claim abc"},{"id":"alex-2","title":"커피","text":"플랫화이트를 좋아한다.","since":"","rule":"darvis: visible"},{"id":"empty","title":"x","text":"","since":""}]}"#
        let parsed = EstateMemorySearch.parse("Warning: banner line\n" + good + "\n")
        try require(parsed == [EstateRecallHit(title: "기본 도시", text: "Alex의 기본 도시는 부산이다.", since: "2026-09-20"),
                               EstateRecallHit(title: "커피", text: "플랫화이트를 좋아한다.", since: "")],
                    "the documented shape parses after ssh noise; empty texts are dropped")
        for bad in ["", "not json", #"{"schema":"estate-recall/1","status":"success","results":[{"text":"x"}]}"#,
                    #"{"schema":"darvis-recall/1","status":"refused","reason":"..."}"#, #"{"schema":"darvis-recall/1","status":"success"}"#] {
            try require(EstateMemorySearch.parse(bad).isEmpty, "other shapes yield no hits: \(bad.prefix(30))")
        }
        let search = EstateMemorySearch(sshHost: "eve-test")
        let command = search.command(for: "기본 도시")
        try require(command.executable.path == "/usr/bin/ssh" && command.arguments == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "eve-test", "$HOME/.wiki/bin/darvis-recall.py"]
                    && String(decoding: command.input, as: UTF8.self) == "기본 도시", "the query travels on stdin to eve's darvis-recall.py")
        let blank = await search.search("   "), oversize = await search.search(String(repeating: "가", count: 301))
        try require(blank.isEmpty && oversize.isEmpty, "blank or oversize queries never leave the Mac")
        let fake = root.appendingPathComponent("fake-ssh.sh")
        try Data("""
        #!/bin/bash
        q=$(cat)
        [ "$1" = "-o" ] || exit 9
        case "$q" in
          "기본 도시") printf '%s\n' '\(good)' ;;
          slow) sleep 30 ;;
          *) echo "garbage" ;;
        esac
        """.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let runner: ChildProcess.Run = { command, timeout in
            await ChildProcess.executeEstate(ChildProcess.Command(executable: fake, arguments: command.arguments, environment: command.environment, input: command.input), timeout: timeout)
        }
        let viaFake = EstateMemorySearch(timeout: 1, log: ProcessLog(directory: root, name: "recall"), run: runner)
        let hits = await viaFake.search("기본 도시")
        try require(hits.count == 2 && hits[0].text.contains("부산"), "the real runner reads eve's JSON reply")
        let started = Date()
        let slow = await viaFake.search("slow")
        try require(slow.isEmpty && Date().timeIntervalSince(started) < 4, "a slow eve is cut off at the timeout with no hits")
        let garbage = await viaFake.search("other")
        try require(garbage.isEmpty, "garbage replies yield no hits")
        let logged = try String(contentsOf: root.appendingPathComponent("logs/recall.log"), encoding: .utf8)
        try require(logged.contains("hits=2") && logged.contains("hits=0"), "each estate lookup leaves one log line")
        let memory = ConversationMemory(directory: root)
        _ = try await memory.remember("기본 도시는 부산")
        let tools = ConversationTools(memory: memory, estateRecall: { query in query == "부산" ? [EstateRecallHit(title: "t", text: "정본에 있는 부산 사실", since: "2026-09-01")] : [] })
        let merged = try await tools.perform(.recall("부산"))
        try require(merged == "기억: 기본 도시는 부산\nestate 정본 2026-09-01: 정본에 있는 부산 사실", "recall lists local facts first, then estate facts with their date")
        let none = try await tools.perform(.recall("서울"))
        try require(none == "관련된 지난 대화나 기억을 찾지 못했어요.", "no local and no estate hit says so")
        print("PASS: recall asks eve's filtered personal search alongside local memory")
    }

    private actor ProposalLog {
        var entries: [MemoryProposal] = []
        func record(_ proposal: MemoryProposal) { entries.append(proposal) }
    }

    private struct RecordingProposer: MemoryProposing {
        let log: ProposalLog
        func propose(_ proposal: MemoryProposal) async { await log.record(proposal) }
    }

    private static func memoryProposalCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = ProposalLog()
        let memory = ConversationMemory(directory: root)
        let tools = ConversationTools(memory: memory, proposer: RecordingProposer(log: log))
        _ = try await tools.perform(.remember("기본 도시는 부산"))
        _ = try await tools.perform(.remember("기본 도시는 부산"))
        _ = try await tools.perform(.remember("이름은 Alex"))
        _ = try await tools.perform(.forget("없는 것"))
        _ = try await tools.perform(.forget("부산"))
        let proposals = await log.entries
        try require(proposals.map(\.kind) == [.remember, .remember, .forget]
                    && proposals.map(\.fact.text) == ["기본 도시는 부산", "이름은 Alex", "기본 도시는 부산"]
                    && proposals[0].fact.id == proposals[2].fact.id,
                    "stored and removed facts are proposed once each; duplicates and misses are not")
        let quiet = try await ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("quiet"))).perform(.remember("제안자 없음"))
        try require(quiet == "기억했어요: 제안자 없음", "remember works without a proposer")

        let fact = proposals[0].fact
        let remember = MemoryProposal(kind: .remember, fact: fact), forget = MemoryProposal(kind: .forget, fact: fact)
        try require(EstateMemoryProposer.claimText(for: remember) == "기본 도시는 부산" && EstateMemoryProposer.claimText(for: forget) == "[잊기 요청] 기본 도시는 부산"
                    && EstateMemoryProposer.locator(for: remember) == "darvis://memory/" + fact.id.uuidString.lowercased(),
                    "claim text is the fact itself; a forget is marked; the locator names the fact id")
        let script = root.appendingPathComponent("fake-claim.sh")
        let record = root.appendingPathComponent("claim.log")
        try Data("""
        #!/bin/bash
        printf '%s\n' "$WIKI_AGENT" "$#" "$@" > "\(record.path)"
        echo "fake spooled"
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let viaScript = EstateMemoryProposer(claimScript: script, timeout: 10).command(for: remember)
        try require(viaScript.executable == script && viaScript.arguments.count == 9 && viaScript.arguments[0] == "기본 도시는 부산"
                    && Array(viaScript.arguments[1...4]) == ["5", "personal", "private", "extracted"]
                    && viaScript.arguments[5] == EstateMemoryProposer.locator(for: remember) && viaScript.arguments[6] == "eve"
                    && viaScript.arguments[7].contains("remember") && viaScript.arguments[8] == "self_report"
                    && viaScript.environment["WIKI_AGENT"] == "darvis" && viaScript.input.isEmpty,
                    "with wiki-claim.sh present the claim goes as argv: importance 5, personal, private, extracted, locator, eve, intent, self_report")
        let viaSSH = EstateMemoryProposer(claimScript: root.appendingPathComponent("missing.sh"), sshHost: "eve-test").command(for: forget)
        let remote = viaSSH.arguments.last ?? ""
        try require(viaSSH.executable.path == "/usr/bin/ssh" && viaSSH.arguments.contains("eve-test") && viaSSH.arguments.contains("BatchMode=yes")
                    && remote.hasPrefix("$HOME/.wiki/bin/wiki-claim-append.sh 'darvis' 'darvis' '5' 'extracted' '")
                    && remote.contains("'personal' 'private' 'eve' '") && remote.hasSuffix(" 'self_report'") && remote.contains("SUPERSEDE")
                    && String(decoding: viaSSH.input, as: UTF8.self) == "[잊기 요청] 기본 도시는 부산",
                    "without wiki-claim.sh the proposal goes over ssh with the claim on stdin and quoted arguments")
        try require(ShellCommand.quoted("it's") == "'it'\\''s'", "single quotes inside a value survive shell quoting")

        let proposer = EstateMemoryProposer(claimScript: script, timeout: 10, log: ProcessLog(directory: root, name: "proposals"))
        await proposer.propose(remember)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: record.path) { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        let recorded = try String(contentsOf: record, encoding: .utf8).split(separator: "\n").map(String.init)
        try require(recorded.count == 11 && recorded[0] == "darvis" && recorded[1] == "9" && recorded[2] == "기본 도시는 부산" && recorded[10] == "self_report",
                    "the real runner executes the transport with WIKI_AGENT=darvis and nine arguments")
        let logged = try String(contentsOf: root.appendingPathComponent("logs/proposals.log"), encoding: .utf8)
        try require(logged.contains("remember \(fact.id.uuidString.lowercased()) via fake-claim.sh rc=0 fake spooled"), "each proposal leaves one log line with the transport's last line")
        let slow = root.appendingPathComponent("slow.sh")
        try Data("#!/bin/bash\nsleep 30\n".utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow.path)
        let started = Date()
        let timedOut = await ChildProcess.executeEstate(EstateMemoryProposer(claimScript: slow).command(for: remember), timeout: 1)
        try require(timedOut.status != 0 && Date().timeIntervalSince(started) < 5, "a hung transport is terminated at the timeout")
        print("PASS: memory changes are proposed to the estate through the claim transport")
    }

    private static func memoryStoreCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("memory.json")
        let memory = ConversationMemory(directory: root)
        let fresh = await memory.snapshot()
        try require(fresh.facts.isEmpty && !FileManager.default.fileExists(atPath: file.path), "a fresh memory has no file and no facts")
        guard case .stored(let first) = try await memory.remember("  기본 도시는 부산  ") else { throw CheckError.failed("first fact stored") }
        var version = await memory.snapshot().version
        try require(first.text == "기본 도시는 부산" && version == 1, "remember trims, stores and bumps the version")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        try require(mode == 0o600, "memory.json is user-only (0600)")
        guard case .existing(let same) = try await memory.remember("기본 도시는 부산") else { throw CheckError.failed("duplicate returns existing") }
        version = await memory.snapshot().version
        try require(same.id == first.id && version == 1, "an existing fact is returned without a write")
        _ = try await memory.remember("이름은 Alex")
        let reopened = ConversationMemory(directory: root)
        let reopenedSnapshot = await reopened.snapshot()
        try require(reopenedSnapshot.facts.map(\.text) == ["기본 도시는 부산", "이름은 Alex"] && reopenedSnapshot.version == 2,
                    "facts and version survive a reopen")
        for bad in ["password=Secret123!", "sk-abcdefghijklmnopqrst"] {
            do { _ = try await memory.remember(bad); throw CheckError.failed("credential remembered") }
            catch let error as DarvisError { try require(error.localizedDescription.contains("비밀번호나 인증키"), "credential-looking text is refused") }
        }
        do { _ = try await memory.remember(String(repeating: "가", count: 201)); throw CheckError.failed("long fact accepted") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("200자"), "a fact over 200 characters names the limit") }
        do { _ = try await memory.remember("줄\n바꿈"); throw CheckError.failed("control characters accepted") }
        catch DarvisError.invalidRequest { print("PASS: control characters are refused") }
        let removed = try await memory.forget("alex")
        var remaining = await memory.snapshot()
        try require(removed.map(\.text) == ["이름은 Alex"] && remaining.facts.count == 1, "forget matches case-insensitively and lists what it removed")
        let missed = try await memory.forget("없는 것")
        remaining = await memory.snapshot()
        try require(missed.isEmpty && remaining.version == 3, "forget without a match writes nothing")
        let full = ConversationMemory(directory: root.appendingPathComponent("full"))
        for index in 0..<80 { _ = try await full.remember("사실 \(index)") }
        do { _ = try await full.remember("81번째"); throw CheckError.failed("81st fact accepted") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("무엇을 잊을지"), "the 80-fact limit asks what to forget") }
        let fullSnapshot = await full.snapshot()
        try require(fullSnapshot.facts.count == 80, "nothing is dropped silently at the limit")
        try await memoryDamagedCheck(root: root.appendingPathComponent("damaged"))
    }

    private static func keptCopies(_ folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("memory.damaged-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func memoryDamagedCheck(root: URL) async throws {
        let manager = FileManager.default
        let corrupt = root.appendingPathComponent("corrupt")
        try manager.createDirectory(at: corrupt, withIntermediateDirectories: true)
        let corruptBytes = Data("{\"version\":3,\"facts\":[{\"id\":\"9C1E3B1A-0000-4000-8000-000000000001\",\"text\":\"기본 도시는 부산\",\"createdAt\":\"2026-11-01T00:00:00Z\"}".utf8)
        try corruptBytes.write(to: corrupt.appendingPathComponent("memory.json"))
        let recovered = ConversationMemory(directory: corrupt)
        let recoveredSnapshot = await recovered.snapshot()
        try require(recoveredSnapshot.facts.isEmpty, "a corrupt file starts as empty memory")
        _ = try await recovered.remember("복구 뒤 저장")
        let kept = try keptCopies(corrupt)
        try require(kept.count == 1 && (try Data(contentsOf: kept[0])) == corruptBytes,
                    "a damaged memory.json is kept byte for byte before the next write: \(kept.map(\.lastPathComponent))")
        let mode = (try manager.attributesOfItem(atPath: kept[0].path)[.posixPermissions] as? NSNumber)?.intValue
        try require(mode == 0o600, "the kept copy is owner-only")
        let replaced = await ConversationMemory(directory: corrupt).snapshot()
        try require(replaced.facts.map(\.text) == ["복구 뒤 저장"], "after the copy is kept the new fact is stored")
        print("PASS: damaged memory.json kept as \(kept[0].lastPathComponent) before the next write")

        let over = root.appendingPathComponent("over-limit")
        try manager.createDirectory(at: over, withIntermediateDirectories: true)
        let facts = (0..<81).map { index in
            #"{"id":"\#(UUID().uuidString)","text":"사실 \#(index)","createdAt":"2026-11-01T00:00:00Z"}"#
        }.joined(separator: ",")
        let overBytes = Data(#"{"version":7,"facts":[\#(facts)]}"#.utf8)
        try overBytes.write(to: over.appendingPathComponent("memory.json"))
        let overMemory = ConversationMemory(directory: over)
        _ = try await overMemory.syncEstate([.init(id: "personal/city", text: "기본 도시는 부산", since: nil)])
        try require(try keptCopies(over).map { try Data(contentsOf: $0) } == [overBytes], "an 81-fact file is kept byte for byte before the sync writes")
        let long = root.appendingPathComponent("long-fact")
        try manager.createDirectory(at: long, withIntermediateDirectories: true)
        let longBytes = Data(#"{"version":1,"facts":[{"id":"\#(UUID().uuidString)","text":"\#(String(repeating: "가", count: 201))","createdAt":"2026-11-01T00:00:00Z"}]}"#.utf8)
        try longBytes.write(to: long.appendingPathComponent("memory.json"))
        _ = try await ConversationMemory(directory: long).remember("짧은 사실")
        try require(try keptCopies(long).map { try Data(contentsOf: $0) } == [longBytes], "a fact over 200 characters keeps its file byte for byte")

        let newer = root.appendingPathComponent("newer")
        try manager.createDirectory(at: newer, withIntermediateDirectories: true)
        let newerBytes = Data(#"{"version":2,"facts":[{"id":"\#(UUID().uuidString)","text":"이름은 Alex","createdAt":"2026-11-01T00:00:00Z","pinned":true}],"tags":["a"]}"#.utf8)
        try newerBytes.write(to: newer.appendingPathComponent("memory.json"))
        let newerMemory = ConversationMemory(directory: newer)
        _ = try await newerMemory.remember("새 사실")
        try require(try keptCopies(newer).map { try Data(contentsOf: $0) } == [newerBytes], "a file with unknown fields is kept before it is rewritten")

        let secondBytes = Data("{\"version\":".utf8)
        try secondBytes.write(to: corrupt.appendingPathComponent("memory.json"))
        _ = try await ConversationMemory(directory: corrupt).remember("두 번째 복구")
        let both = try keptCopies(corrupt).map { try Data(contentsOf: $0) }
        try require(both.count == 2 && both.contains(corruptBytes) && both.contains(secondBytes), "a later damaged file gets its own copy; the first stays")

        let locked = root.appendingPathComponent("locked")
        try manager.createDirectory(at: locked, withIntermediateDirectories: true)
        try corruptBytes.write(to: locked.appendingPathComponent("memory.json"))
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        let lockedMemory = ConversationMemory(directory: locked)
        do {
            _ = try await lockedMemory.remember("저장 실패")
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            throw CheckError.failed("a write into an unwritable folder reported success")
        } catch let error as CheckError { throw error } catch {}
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        let lockedSnapshot = await lockedMemory.snapshot()
        try require((try Data(contentsOf: locked.appendingPathComponent("memory.json"))) == corruptBytes && lockedSnapshot.facts.isEmpty
                    && (try keptCopies(locked)).isEmpty, "a copy that cannot be kept fails the write; memory.json and the held memory stay")
        let good = ConversationMemory(directory: root.appendingPathComponent("good"))
        _ = try await good.remember("첫 사실")
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.appendingPathComponent("good").path)
        let failed: Bool
        do { _ = try await good.remember("둘째 사실"); failed = false } catch { failed = true }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("good").path)
        let goodSnapshot = await good.snapshot()
        try require(failed && goodSnapshot.facts.map(\.text) == ["첫 사실"], "a failed write throws and the in-memory state is unchanged")
        try Data("{".utf8).write(to: root.appendingPathComponent("good/memory.json"))
        await good.reload()
        let held = await good.snapshot()
        try require(held.facts.map(\.text) == ["첫 사실"], "reload keeps what is held when the file is damaged")
        let other = ConversationMemory(directory: root.appendingPathComponent("unreadable"))
        _ = try await other.remember("가 사실")
        let unreadableFile = root.appendingPathComponent("unreadable/memory.json")
        let before = try Data(contentsOf: unreadableFile)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableFile.path)
        await other.reload()
        let refused: Bool
        do { _ = try await other.remember("나 사실"); refused = false } catch { refused = true }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableFile.path)
        try require(refused && (try Data(contentsOf: unreadableFile)) == before, "after reload finds memory.json unreadable, no write replaces it")
        print("PASS: over-limit, newer-schema and unwritable-folder memory files are kept, writes throw")
    }

    private static func memoryToolsCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try require(["remember", "forget", "recall"].allSatisfy(ConversationTools.names.contains), "memory tools are registered")
        try require(try ConversationTools.parse("remember", arguments: ["text": "기본 도시는 부산"]) == .remember("기본 도시는 부산")
                    && (try ConversationTools.parse("forget", arguments: #"{"query":"부산"}"#)) == .forget("부산")
                    && (try ConversationTools.parse("recall", arguments: ["query": "환율"])) == .recall("환율"), "memory tool arguments parse")
        for (tool, arguments) in [("remember", ["text": "x", "extra": "y"]), ("remember", ["text": "   "]), ("forget", ["text": "x"]), ("recall", [:])] as [(String, [String: String])] {
            do { _ = try ConversationTools.parse(tool, arguments: arguments); throw CheckError.failed("invalid \(tool) arguments accepted") }
            catch is CheckError { throw CheckError.failed("invalid \(tool) arguments accepted") } catch {}
        }
        let day: TimeInterval = 86_400
        let records = [
            TaskRecord(kind: .conversation, title: "환율", prompt: "오늘 환율 얼마야?", target: "Darvis", status: .completed, result: "1달러에 1,364원이에요.", createdAt: Date(timeIntervalSinceNow: -3 * day)),
            TaskRecord(kind: .conversation, title: "환율 2", prompt: "환율 다시 알려 줘", target: "Darvis", status: .completed, result: "1,370원이에요.", createdAt: Date(timeIntervalSinceNow: -1 * day)),
            TaskRecord(kind: .conversation, title: "실패", prompt: "환율 알려 줘", target: "Darvis", status: .failed, createdAt: Date(timeIntervalSinceNow: -2 * day)),
            TaskRecord(kind: .codex, title: "코딩", prompt: "환율 파서 고쳐 줘", target: "Codex", status: .completed, result: "고쳤어요", createdAt: Date())
        ]
        try JSONEncoder().encode(records).write(to: root.appendingPathComponent("tasks.json"), options: .withoutOverwriting)
        let store = try TaskStore(directory: root)
        let memory = ConversationMemory(directory: root)
        let tools = ConversationTools(memory: memory, recall: { query in
            await store.all().filter { $0.kind == .conversation && !($0.result ?? "").isEmpty &&
                ($0.prompt.localizedCaseInsensitiveContains(query) || ($0.result ?? "").localizedCaseInsensitiveContains(query)) }
                .map { RecallHit(date: $0.createdAt, prompt: $0.prompt, answer: $0.result ?? "") }
        })
        let (rememberCard, forgetCard, recallCard) = (await tools.approval(for: .remember("x")), await tools.approval(for: .forget("x")), await tools.approval(for: .recall("x")))
        try require(rememberCard != nil && forgetCard != nil && recallCard == nil,
                    "remember and forget need the on-screen confirmation; recall does not")
        let stored = try await tools.perform(.remember("기본 도시는 부산"))
        try require(stored == "기억했어요: 기본 도시는 부산", "remember reply names the fact")
        let duplicate = try await tools.perform(.remember("기본 도시는 부산"))
        try require(duplicate == "이미 기억하고 있어요: 기본 도시는 부산", "duplicate remember says so")
        _ = try await tools.perform(.remember("환율은 매일 아침 확인"))
        let recalled = try await tools.perform(.recall("환율"))
        let lines = recalled.split(separator: "\n").map(String.init)
        try require(lines.count == 3 && lines[0].contains("사용자: 환율 다시 알려 줘 · Darvis: 1,370원이에요.") && lines[1].contains("사용자: 오늘 환율 얼마야?")
                    && lines[2] == "기억: 환율은 매일 아침 확인" && lines[0].range(of: #"^\d{4}-\d{2}-\d{2} · "#, options: .regularExpression) != nil,
                    "recall lists completed conversations newest first, then matching facts")
        let miss = try await tools.perform(.recall("주식"))
        try require(miss == "관련된 지난 대화나 기억을 찾지 못했어요.", "recall without a hit says so")
        let forgotten = try await tools.perform(.forget("부산"))
        let forgottenAgain = try await tools.perform(.forget("부산"))
        try require(forgotten == "잊었어요: 기본 도시는 부산" && forgottenAgain == "그런 기억이 없어요.", "forget lists removed facts and reports a miss")
        do { _ = try await tools.perform(.remember("비밀번호: Abc12345!x")); throw CheckError.failed("credential remembered through the tool") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("저장하지 않아요"), "the tool refuses credential-looking facts") }
        let weather = try await ConversationTools(memory: memory, perform: { call in "stub \(call)" }).perform(.weather("서울"))
        try require(weather.hasPrefix("stub"), "an injected perform still handles the other tools")

        let kakaoTurn = TaskRecord(kind: .conversation, title: "카톡",
                                   prompt: "너가 내 카톡에 Alex (나) 한테 안녕하세요 보내봐", target: "Darvis",
                                   status: .completed, result: "Mac이 사용 중이라 못 보냈어요.", createdAt: Date())
        let fakeToken = "sk-" + "proj-" + String(repeating: "0", count: 20)
        let secretTurn = TaskRecord(kind: .conversation, title: "비밀 카톡",
                                    prompt: "카톡에 내 키 \(fakeToken) 보내줘", target: "Darvis",
                                    status: .completed, result: "안 보냈어요", createdAt: Date(timeIntervalSinceNow: 10))
        let allWithSecret = records + [kakaoTurn, secretTurn]
        let aliasHits = ConversationTools.recallConversations(query: "카카오톡", in: allWithSecret, excluding: nil)
        let multiHits = ConversationTools.recallConversations(query: "카톡 보내기", in: allWithSecret, excluding: nil)
        let recentHits = ConversationTools.recallConversations(query: "방금", in: allWithSecret, excluding: nil)
        let noSecret = (aliasHits + multiHits + recentHits).allSatisfy { !$0.prompt.contains(fakeToken) && !$0.answer.contains(fakeToken) }
        try require(aliasHits.first?.prompt == kakaoTurn.prompt && multiHits.first?.prompt == kakaoTurn.prompt
                    && recentHits.first?.prompt == kakaoTurn.prompt && noSecret,
                    "recallConversations resolves aliases (카카오톡↔카톡), multi-word, and '방금' while excluding credentials")
    }

    private static func memoryPayloadCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("turns.log")
        let script = try fakeMemoryLuna(root: root, log: log)
        let memory = ConversationMemory(directory: root)
        let server = CodexConversationServer(executable: script, tools: ConversationTools(memory: memory))
        let chain = UUID(), other = UUID()
        func turn(_ chain: UUID, _ prompt: String) async throws -> String {
            try await ConversationTools.$confirmation.withValue({ _ in .accepted }) {
                try await server.turn(chain: chain, prompt: prompt, history: [], effort: "low", onDelta: { _ in })
            }
        }
        do {
            let first = try await turn(chain, "안녕")
            try require(first == "답변", "first turn answers")
            let second = try await turn(chain, "기본 도시는 부산이야, 기억해")
            try require(second == "기억했어요: 기본 도시는 부산", "the fake model stores a fact through the remember tool")
            let written = await memory.snapshot()
            try require(written.facts.map(\.text) == ["기본 도시는 부산"], "the remember tool wrote the fact")
            let third = try await turn(chain, "날씨 어때"), fourth = try await turn(chain, "고마워"), fifth = try await turn(other, "새 대화")
            try require(third == "답변" && fourth == "답변" && fifth == "답변", "later turns and a new chain answer")
        } catch { await server.stop(); throw error }
        await server.stop()
        let entries = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let payloads = entries.filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
        try require(payloads.count == 5, "five turns reached the fake app-server")
        try require(payloads.allSatisfy { $0["prompt"] is String && $0["replyLanguage"] is String && $0["today"] is String && $0["now"] is String },
                    "existing payload keys are unchanged")
        try require((payloads[0]["memory"] as? [[String: Any]])?.isEmpty == true && payloads[0]["history"] is [Any], "a new thread receives memory with history")
        try require(payloads[1]["memory"] == nil && payloads[1]["history"] == nil, "an unchanged memory is not resent on the same thread")
        let resent = payloads[2]["memory"] as? [[String: Any]]
        try require(resent?.count == 1 && resent?[0]["text"] as? String == "기본 도시는 부산"
                    && (resent?[0]["since"] as? String)?.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
                    "the turn after a remember resends memory with a since date")
        try require(payloads[3]["memory"] == nil, "memory is not resent again without a change")
        try require((payloads[4]["memory"] as? [[String: Any]])?.count == 1 && payloads[4]["history"] is [Any], "a new chain receives the stored memory on its first turn")
        let threads = entries.filter { $0["kind"] as? String == "thread" }.compactMap { $0["value"] as? [String: Any] }
        try require(threads.count == 2 && threads.allSatisfy { ($0["developerInstructions"] as? String)?.contains("memory는 이전 대화에서 기억해 둔") == true
                    && (($0["dynamicTools"] as? [[String: Any]])?.contains { $0["name"] as? String == "remember" }) == true },
                    "threads carry the memory instruction and the remember tool")
    }

    static func fakeMemoryLuna(root: URL, log: URL) throws -> URL {
        let script = root.appendingPathComponent("fake-luna-memory")
        let source = #"""
        #!/usr/bin/python3
        import json, sys
        LOG = "LOGPATH"
        def record(kind, value):
            with open(LOG, "a") as f: f.write(json.dumps({"kind": kind, "value": value}, ensure_ascii=False) + "\n")
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        def read():
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            return json.loads(line)
        threads = 0
        thread = None
        def item(kind, extra=None):
            body = {"type": kind, "id": "item-" + kind}
            body.update(extra or {})
            for method in ("item/started", "item/completed"):
                out({"method": method, "params": {"threadId": thread, "turnId": "fake-turn", "item": body}})
        def tool(request_id, name, arguments):
            out({"id": request_id, "method": "item/tool/call", "params": {"threadId": thread, "turnId": "fake-turn",
                 "callId": "call-%d" % request_id, "namespace": None, "tool": name, "arguments": arguments}})
            return read()
        def finish(text):
            item("agentMessage", {"text": text})
            out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": "fake-turn", "status": "completed"}}})
        while True:
            value = read()
            method = value.get("method")
            if method == "initialized": continue
            if "id" in value and "method" not in value: continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}, {"reasoningEffort": "max"}]}]}
            elif method == "thread/start":
                threads += 1
                thread = "fake-thread-%d" % threads
                record("thread", value["params"])
                result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": thread}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start":
                thread = value["params"]["threadId"]
                payload = json.loads(value["params"]["input"][0]["text"])
                record("turn", payload)
                result = {"turn": {"id": "fake-turn"}}
            else: raise RuntimeError(method)
            out({"id": value["id"], "result": result})
            if method == "turn/start":
                if "기억해" in payload["prompt"]:
                    reply = tool(900 + threads, "remember", {"text": "기본 도시는 부산"})
                    finish(reply.get("result", {}).get("contentItems", [{}])[0].get("text", "실패"))
                else:
                    finish("답변")
        """#.replacingOccurrences(of: "LOGPATH", with: log.path)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    static func memoryProposeLiveCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-propose-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let fact = ConversationMemory.Fact(id: UUID(), text: "Darvis→estate 제안 다리 점검 항목 (\(stamp), 판정 불필요)", createdAt: Date())
        let proposer = EstateMemoryProposer(timeout: 40, log: ProcessLog(directory: root, name: "proposals"))
        let command = proposer.command(for: MemoryProposal(kind: .remember, fact: fact))
        print("transport: \(command.executable.path)")
        let result = await ChildProcess.executeEstate(command, timeout: 40)
        print(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        try require(result.status == 0, "the real transport accepted the proposal (rc \(result.status))")
        print("MEMORY_PROPOSE_LIVE_OK locator=\(EstateMemoryProposer.locator(for: MemoryProposal(kind: .remember, fact: fact)))")
    }

    static func recallLiveCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-recall-live-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let arguments = CommandLine.arguments
        let index = arguments.firstIndex(of: "--recall-live")!
        let prompt = arguments.count > index + 1 ? arguments[(index + 1)...].joined(separator: " ") : "내 배우자 음악 경로에 대해 estate에 기록된 게 있으면 찾아봐."
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        let search = EstateMemorySearch(log: ProcessLog(directory: root, name: "estate-recall"))
        let calls = CallLog()
        let tools = ConversationTools(memory: ConversationMemory(directory: root), estateRecall: { query in
            await calls.record("recall(\(query))")
            let hits = await search.search(query)
            await calls.record("estate hits=\(hits.count)")
            return hits
        })
        let server = CodexConversationServer(executable: executable, tools: tools)
        defer { Task { await server.stop() } }
        let start = Date()
        let answer = try await server.turn(chain: UUID(), prompt: prompt, history: [], effort: "low", onDelta: { _ in })
        print("PROMPT: \(prompt)")
        for entry in await calls.entries { print("TOOL: \(entry)") }
        print("ANSWER (\(String(format: "%.1f", Date().timeIntervalSince(start))) s): \(answer)")
        print((try? String(contentsOf: root.appendingPathComponent("logs/estate-recall.log"), encoding: .utf8)) ?? "")
        print("RECALL_LIVE_DONE")
    }
}
