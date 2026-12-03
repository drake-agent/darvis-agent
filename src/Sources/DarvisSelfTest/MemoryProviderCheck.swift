import Foundation
import SQLite3
import DarvisCore
import DarvisHost

extension SelfTest {
    static func memoryProviderCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-provider-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        func folder(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return url
        }
        try await providerRoundTrip(try folder("a"))
        try await providerSecretRefused(try folder("b"))
        try await providerFTSSpecialCharacters(try folder("c"))
        try await providerFreshHome(try folder("d"))
        try await providerEstatePin(try folder("e"))
        try await providerExistingFacts(try folder("f"))
        try await providerDamagedStore(try folder("g"))
        print("DARVIS_MEMORY_PROVIDER_OK")
    }

    private actor ProviderRecorder {
        var commands: [ChildProcess.Command] = []
        var output = ""
        func add(_ command: ChildProcess.Command) -> String { commands.append(command); return output }
        func set(_ text: String) { output = text }
    }

    private static func providerFact(_ text: String) -> ConversationMemory.Fact { .init(id: UUID(), text: text, createdAt: Date()) }

    private static func mode(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1 }

    private static func eventually(_ seconds: Double = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    private static func providerRoundTrip(_ directory: URL) async throws {
        let store = SQLiteMemory(directory: directory)
        try require(store.kind == .local && store.recallLabel == "저장된 기억", "the local provider's kind and label")
        let meeting = providerFact("팀 회의는 목요일 10시")
        await store.save(meeting)
        let byWord = await store.search("목요일")
        let byShort = await store.search("회의")
        try require(byWord.map(\.text) == [meeting.text] && byShort.map(\.text) == [meeting.text], "search finds the saved fact: \(byWord) \(byShort)")
        let hot = await store.hotSet() ?? []
        try require(hot.contains { $0.text == meeting.text && $0.id.hasPrefix("sqlite:") }, "the hot set holds it with the sqlite: prefix: \(hot)")
        let reopened = await SQLiteMemory(directory: directory).search("목요일")
        try require(reopened.map(\.text) == [meeting.text], "a reopened store sees the saved fact")
        let forgotten = await store.forget(matching: "목요일")
        let after = await store.search("목요일")
        try require(forgotten == [meeting.text] && after.isEmpty, "forget(matching:) returns and removes it: \(forgotten) \(after)")
        try require(mode(store.file) == 0o600 && mode(directory) == 0o700, "memory.sqlite 0600 in a 0700 folder")
        let again = SQLiteMemory(directory: directory)
        let againHits = await again.search("목요일")
        let againHot = await again.hotSet() ?? []
        try require(againHits.isEmpty && !againHot.contains { $0.text == meeting.text }, "a reopened store sees the forget")
        let late = providerFact("늦게 도착한 저장")
        await store.forget(late)
        await store.save(late)
        let lateHits = await store.search("늦게 도착한")
        try require(lateHits.isEmpty, "a save after its forget stores nothing: \(lateHits)")
        print("PASS A: round trip save → search → hot set → forget, owner-only file, same state after reopening")
    }

    private static func providerSecretRefused(_ directory: URL) async throws {
        let key = ["sk", "proj", "abcdefghij0123456789KLMNOPQRST0123456789"].joined(separator: "-")
        let store = SQLiteMemory(directory: directory)
        await store.save(providerFact("아침은 커피"))
        let before = store.count()
        let stored = await store.insert(providerFact("my key is " + key))
        await store.save(providerFact("my key is " + key))
        try require(!stored && store.count() == before, "a secret-looking fact is refused (rows \(before) → \(store.count()))")
        store.close()
        for name in ["memory.sqlite", "memory.sqlite-wal", "memory.sqlite-shm"] {
            guard let bytes = try? Data(contentsOf: directory.appendingPathComponent(name)) else { continue }
            try require(bytes.range(of: Data(key.utf8)) == nil, "\(name) does not contain the key")
        }
        print("PASS B: a secret is refused and its bytes are in no memory.sqlite file")
    }

    private static func providerFTSSpecialCharacters(_ directory: URL) async throws {
        let store = SQLiteMemory(directory: directory)
        let odd = #"C++ "quote" test: a*b (x) OR y"#
        await store.save(providerFact(odd))
        let quoted = await store.search(#""quote" test:"#)
        try require(quoted.map(\.text) == [odd], "a query with quotes finds the fact: \(quoted)")
        let log = directory.appendingPathComponent("logs/memory-sqlite.log")
        for query in [") OR (", "*", "NEAR(", "'; DROP TABLE"] { _ = await store.search(query) }
        try require(!FileManager.default.fileExists(atPath: log.path), "hostile queries log nothing")
        let plain = await store.search("quote")
        try require(plain.map(\.text) == [odd], "the store still answers after hostile queries")
        print("PASS C: FTS and SQL syntax in queries is literal text")
    }

    private static func providerFreshHome(_ directory: URL) async throws {
        let oldHome = ProcessInfo.processInfo.environment["HOME"]
        let home = directory.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("HOME", home.path, 1)
        defer { if let oldHome { setenv("HOME", oldHome, 1) } else { unsetenv("HOME") } }
        let suiteName = "darvis-memory-provider-\(UUID().uuidString)"
        let fresh = UserDefaults(suiteName: suiteName)!
        defer { fresh.removePersistentDomain(forName: suiteName) }
        _ = MachineMigration.run(fresh, guest: false, usedBefore: false)
        let machines = MachineRegistry.load(fresh)
        for (name, guest) in [("guest", true), ("fresh", false)] {
            let support = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let recorder = ProviderRecorder()
            let run: ChildProcess.Run = { command, _ in (0, await recorder.add(command)) }
            let services = EstateServices.make(guest: guest, directory: support, run: run, machines: guest ? [] : machines)
            let provider = MemoryProviders.make(estate: services, directory: support)
            try require(provider.kind == .local, "\(name): the provider is local")
            let memory = ConversationMemory(directory: support)
            provider.start(memory: memory)
            let tools = ConversationTools(memory: memory, memoryProvider: provider)
            _ = try await tools.perform(.remember("고양이 이름은 나비"))
            let recalled = try await tools.perform(.recall("고양이"))
            let forgot = try await tools.perform(.forget("고양이"))
            try require(recalled.contains("고양이 이름은 나비") && forgot == "잊었어요: 고양이 이름은 나비", "\(name): remember → recall → forget: \(recalled) / \(forgot)")
            try await Task.sleep(for: .milliseconds(200))
            let commands = await recorder.commands
            try require(commands.isEmpty, "\(name): no process runs (\(commands.map(\.executable.lastPathComponent)))")
            let logs = (try? FileManager.default.contentsOfDirectory(atPath: support.appendingPathComponent("logs").path)) ?? []
            try require(!logs.contains { $0.hasPrefix("estate-memory-") || $0.hasPrefix("one-memory-") }, "\(name): no estate log file: \(logs)")
        }
        print("PASS D: guest and fresh installs use memory.sqlite and run no process")
    }

    private static func providerEstatePin(_ directory: URL) async throws {
        let recorder = ProviderRecorder()
        let run: ChildProcess.Run = { command, _ in (0, await recorder.add(command)) }
        let server = Machine(name: "test-host", sshHost: "test-host", roles: [.memoryServer])
        let services = EstateServices.make(guest: false, directory: directory, run: run, machines: [server])
        let provider = MemoryProviders.make(estate: services, directory: directory)
        try require(provider.kind == .estate && provider.recallLabel == "estate 정본", "a memory-server machine gives the estate provider")
        await recorder.set(#"{"schema":"darvis-recall/1","status":"success","results":[{"title":"t","text":"정본 X 사실","since":"2026-09-01"}]}"#)
        let memory = ConversationMemory(directory: directory.appendingPathComponent("new"))
        let tools = ConversationTools(memory: memory, memoryProvider: provider)
        let oldRecorder = ProviderRecorder()
        await oldRecorder.set(await recorder.output)
        let oldRun: ChildProcess.Run = { command, _ in (0, await oldRecorder.add(command)) }
        let oldServices = EstateServices.make(guest: false, directory: directory, run: oldRun, machines: [server])
        let old = ConversationTools(memory: ConversationMemory(directory: directory.appendingPathComponent("old")), proposer: oldServices.proposer,
                                    estateRecall: { await oldServices.recall($0) })

        func step(_ call: ConversationToolCall) async throws -> (reply: String, commands: [ChildProcess.Command]) {
            let before = await recorder.commands.count
            let oldBefore = await oldRecorder.commands.count
            let reply = try await tools.perform(call)
            let oldReply = try await old.perform(call)
            try require(reply == oldReply, "\(call): the reply equals the old path's: \(reply) / \(oldReply)")
            _ = await eventually {
                let now = await recorder.commands.count, oldNow = await oldRecorder.commands.count
                return now > before && oldNow > oldBefore
            }
            try await Task.sleep(for: .milliseconds(200))
            return (reply, Array(await recorder.commands.dropFirst(before)))
        }
        func same(_ a: ChildProcess.Command, _ b: ChildProcess.Command) -> Bool {
            a.executable == b.executable && a.arguments == b.arguments && a.input == b.input
        }
        let remembered = try await step(.remember("X"))
        let fact = try await memory.snapshot().facts.first { $0.text == "X" }.unwrapped("the remembered fact")
        try require(remembered.commands.count == 1 && same(remembered.commands[0], services.proposer!.command(for: MemoryProposal(kind: .remember, fact: fact))),
                    "remember sends exactly the remember proposal")
        let recalled = try await step(.recall("X"))
        try require(recalled.commands.count == 1 && same(recalled.commands[0], services.search!.command(for: "X")) && recalled.reply.contains("estate 정본 2026-09-01: 정본 X 사실"),
                    "recall sends exactly the estate search: \(recalled.reply)")
        let forgot = try await step(.forget("X"))
        try require(forgot.commands.count == 1 && same(forgot.commands[0], services.proposer!.command(for: MemoryProposal(kind: .forget, fact: fact))),
                    "forget sends exactly the forget proposal and nothing else")
        let before = await recorder.commands.count
        _ = await provider.hotSet()
        let hotCommands = Array(await recorder.commands.dropFirst(before))
        try require(hotCommands.count == 1 && same(hotCommands[0], services.hotSet!.command), "hotSet runs the estate hot-set command")
        try require(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("memory.sqlite").path), "the estate install makes no memory.sqlite")
        print("PASS E: the estate install sends exactly the old commands and gives the old replies")
    }

    private static func providerExistingFacts(_ directory: URL) async throws {
        let json = Data(#"""
            {"version":2,"facts":[{"id":"6F1C7E59-6A47-4F1E-9B36-6B9D4E7B0A11","text":"강아지 이름은 콩","createdAt":"2026-01-01T00:00:00Z"},{"id":"6F1C7E59-6A47-4F1E-9B36-6B9D4E7B0A12","text":"정본 강아지 사료","createdAt":"2026-01-01T00:00:00Z","estateID":"personal/x"}]}
            """#.utf8)
        let file = directory.appendingPathComponent("memory.json")
        try json.write(to: file)
        let memory = ConversationMemory(directory: directory)
        let store = SQLiteMemory(directory: directory)
        store.start(memory: memory)
        await store.started()
        let hits = await store.search("강아지")
        try require(hits.map(\.text) == ["강아지 이름은 콩"], "the local fact is copied, the estate mirror is not: \(hits)")
        store.start(memory: memory)
        await store.started()
        try require(store.count() == 1 && (try Data(contentsOf: file)) == json, "a second start adds nothing; memory.json is unchanged")
        print("PASS F: memory.json's own facts are copied once, mirrors are not, memory.json untouched")
    }

    private static func providerDamagedStore(_ directory: URL) async throws {
        let garbage = directory.appendingPathComponent("garbage")
        let foreign = directory.appendingPathComponent("foreign")
        for folder in [garbage, foreign] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let garbageFile = garbage.appendingPathComponent("memory.sqlite")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: garbageFile)
        let foreignFile = foreign.appendingPathComponent("memory.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(foreignFile.path, &db) == SQLITE_OK else { throw CheckError.failed("could not make the foreign database") }
        _ = sqlite3_exec(db, "PRAGMA application_id=1234; CREATE TABLE t(x); INSERT INTO t VALUES('남의 데이터')", nil, nil, nil)
        sqlite3_close(db)
        for (folder, file) in [(garbage, garbageFile), (foreign, foreignFile)] {
            _ = chmod(file.path, 0o600)
            let bytes = try Data(contentsOf: file)
            let store = SQLiteMemory(directory: folder)
            await store.save(providerFact("새 사실"))
            let hits = await store.search("사실")
            let forgot = await store.forget(matching: "사실")
            let hot = await store.hotSet()
            try require(hits.isEmpty && forgot.isEmpty && hot == nil, "\(folder.lastPathComponent): the store answers nothing")
            try require((try Data(contentsOf: file)) == bytes, "\(folder.lastPathComponent): memory.sqlite is byte-for-byte unchanged")
            let memory = ConversationMemory(directory: folder)
            let tools = ConversationTools(memory: memory, memoryProvider: store)
            let reply = try await tools.perform(.remember("점심은 국수"))
            let kept = await memory.snapshot().facts.map(\.text)
            try require(reply == "기억했어요: 점심은 국수" && kept == ["점심은 국수"], "\(folder.lastPathComponent): memory.json still stores")
        }
        print("PASS G: a damaged or foreign memory.sqlite is never changed; memory.json keeps working")
    }
}

private extension Optional {
    func unwrapped(_ what: String) throws -> Wrapped {
        guard let self else { throw CheckError.failed("missing \(what)") }
        return self
    }
}
