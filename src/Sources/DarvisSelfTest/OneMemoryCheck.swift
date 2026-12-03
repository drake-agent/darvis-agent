import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func memoryWorkRecallCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func hit(_ doc: String, scope: String, space: String = "shared", title: String, snippet: String, at: String? = nil,
                 type: String = "event", status: String = "done", stale: Bool = false, card: String = "card", revoked: [[String: Any]]? = nil) -> [String: Any] {
            var hit: [String: Any] = ["record": "\(doc)/x", "doc": doc, "id": "x", "path": "projects/\(doc).one", "type": type, "status": status,
                                      "title": title, "scope": scope, "space": space, "snippet": snippet, "card": card, "tokens": 9,
                                      "score": 1.0, "stale": stale]
            if let at { hit["at"] = at }
            if let revoked { hit["revoked"] = revoked }
            return hit
        }
        func reply(id: Int = 2, isError: Bool = false, hits: [[String: Any]]) throws -> String {
            let object: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": [
                "content": [["type": "text", "text": "slice"]], "isError": isError,
                "structuredContent": ["question": "q", "budget_tokens": 600, "used_tokens": 10, "hits": hits, "omitted": 0, "text": "slice"]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        let initialize = #"{"id":1,"jsonrpc":"2.0","result":{"protocolVersion":"2025-06-18","serverInfo":{"name":"one-memory"}}}"#
        let good = try reply(hits: [
            hit("darvis-log-2026-10", scope: "project:darvis", title: "Darvis v2 계획", snippet: "W21 기억 기능은 one-memory 연결부터", at: "2026-10-24T00:25:00Z"),
            hit("me", scope: "me", space: "personal", title: "개인", snippet: "개인 기록"),
            hit("agent-darvis", scope: "agent:darvis", space: "shared", title: "에이전트 공간", snippet: "에이전트 기록"),
            hit("dash-log", scope: "project:dash", space: "personal", title: "private 태그", snippet: "사적 기록"),
            hit("dash-log", scope: "project:dash", title: "빈 조각", snippet: "   "),
            hit("one-log", scope: "project:one", title: "", snippet: "Studio one-mcp 판 확인", type: "task", status: "todo", stale: true,
                revoked: [["rev": 4, "writer": "agent:old@air", "recorded": "2026-10-01T00:00:00Z"]]),
            hit("one-log", scope: "project:one", title: "카드 경고", snippet: "경고만 있는 기록", card: "warning: revoked-writer"),
        ])
        let parsed = OneMemorySearch.parse("Warning: banner\n" + initialize + "\n" + good + "\n")
        try require(parsed == [WorkRecallHit(doc: "darvis-log-2026-10", title: "Darvis v2 계획", text: "W21 기억 기능은 one-memory 연결부터", at: "2026-10-24",
                                             type: "event", status: "done", scope: "project:darvis"),
                               WorkRecallHit(doc: "one-log", title: "", text: "Studio one-mcp 판 확인", at: "", type: "task", status: "todo",
                                             stale: true, revokedWriter: true, scope: "project:one"),
                               WorkRecallHit(doc: "one-log", title: "카드 경고", text: "경고만 있는 기록", at: "", type: "event", status: "done",
                                             revokedWriter: true, scope: "project:one")],
                    "the slice reply parses after ssh noise; personal space, non-project scopes and empty snippets are dropped; "
                    + "type, status, scope, staleness and the revoked-writer warning are kept")
        try require(parsed[1].line == "일 기록 one-log [task todo, 오래됨, 경고: 폐기된 서명자의 기록]: Studio one-mcp 판 확인",
                    "the recall line shows status, staleness and the revoked-writer warning")
        let errorReply = #"{"id":2,"jsonrpc":"2.0","result":{"content":[{"type":"text","text":"E_WRITER"}],"isError":true,"structuredContent":{"error":{"code":"E_WRITER","message":"registry does not verify"}}}}"#
        for bad in ["", "not json", initialize, errorReply, try reply(id: 3, hits: [hit("a", scope: "project:a", title: "t", snippet: "s")]),
                    #"{"id":2,"jsonrpc":"2.0","error":{"code":-32601,"message":"unknown"}}"#, #"{"id":2,"jsonrpc":"2.0","result":{}}"#] {
            try require(OneMemorySearch.parse(bad).isEmpty, "other replies yield no hits: \(bad.prefix(40))")
        }
        let emptyReply = try reply(hits: [])
        try require(sliceAnswered(initialize + "\n" + emptyReply) && !sliceAnswered("") && !sliceAnswered(initialize)
                    && !sliceAnswered(errorReply) && !sliceAnswered(#"{"id":2,"jsonrpc":"2.0","error":{"code":-32601,"message":"unknown"}}"#),
                    "only a real slice answer counts as an empty result")
        let many = try reply(hits: (0..<8).map { hit("d\($0)", scope: "project:one", title: "t", snippet: "s\($0)") })
        try require(OneMemorySearch.parse(many).count == 5, "at most five work records")

        let search = OneMemorySearch(sshHost: "studio-test")
        let command = search.command(for: "Darvis \"계획\"\n다음")
        try require(command.executable.path == "/usr/bin/ssh"
                    && command.arguments == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "studio-test",
                                             "exec env ONE_WRITER=agent:darvis@studio ONE_ROOT=$HOME/.one $HOME/.local/share/one-memory/bin/one-mcp"],
                    "one-mcp runs on the Studio as agent:darvis@studio (no key, so read only), so access.toml [agent.darvis] applies")
        try require(OneMemorySearch(root: "/tmp/x").remoteCommand.hasSuffix("ONE_ROOT=/tmp/x $HOME/.local/share/one-memory/bin/one-mcp"),
                    "the root is passed to one-mcp as ONE_ROOT")
        let local = OneMemorySearch(root: "/tmp/x").localCommand(for: "q")
        try require(local.executable.path == "/bin/sh" && local.arguments == ["-c", OneMemorySearch(root: "/tmp/x").remoteCommand]
                    && local.input == OneMemorySearch(root: "/tmp/x").command(for: "q").input,
                    "the local command runs the same remote command through /bin/sh with the same stdin")
        for (bad, message) in [(["--root", "a b"], "unsupported path"), (["--root", "~/x"], "unsupported path"), (["--bogus"], "unknown option"),
                               (["--root"], "missing value"), (["--root", "--local"], "missing value"), (["--local", "--local"], "given twice"),
                               (["--root", "/tmp/x", "--root"], "given twice"), (["--require-scope", "me"], "unsupported scope")] {
            do {
                _ = try parseLiveOptions(bad)
                throw CheckError.failed("live options \(bad) were accepted")
            } catch CheckError.failed(let text) where text.contains(message) {
                print("PASS: live options \(bad) refused: \(message)")
            }
        }
        let options = try parseLiveOptions(["--local", "--root", "/tmp/x", "--", "--odd", "query"])
        try require(options.local && options.root == "/tmp/x" && options.query == "--odd query" && options.server == OneMemorySearch.remoteServer
                    && !options.allowEmpty && options.requireScope == nil && options.forbidScope == nil && options.onlyScope == nil,
                    "-- ends the options; the rest is the query")
        let defaults = try parseLiveOptions([])
        try require(!defaults.local && defaults.root == "$HOME/.one" && defaults.query == "Darvis", "no options: ssh to the Studio, query Darvis")
        let full = try parseLiveOptions(["--allow-empty", "--server", "$HOME/bin/one-mcp", "--require-scope", "project:darvis",
                                         "--forbid-scope", "project:dash", "--only-scope", "project:darvis", "Darvis", "plan"])
        try require(full.allowEmpty && full.server == "$HOME/bin/one-mcp" && full.requireScope == "project:darvis" && full.forbidScope == "project:dash"
                    && full.onlyScope == "project:darvis" && full.query == "Darvis plan", "every live option parses in any order")
        let lines = String(decoding: command.input, as: UTF8.self).split(separator: "\n").map(String.init)
        let messages = lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let call = messages.last?["params"] as? [String: Any], arguments = call?["arguments"] as? [String: Any]
        try require(lines.count == 3 && messages.count == 3 && messages[0]["method"] as? String == "initialize"
                    && messages[1]["method"] as? String == "notifications/initialized" && messages[2]["id"] as? Int == 2
                    && call?["name"] as? String == "slice" && arguments?["question"] as? String == "Darvis \"계획\"\n다음"
                    && arguments?["budget"] as? Int == 600 && arguments?["personal"] == nil && arguments?.count == 2,
                    "the query travels on stdin as one JSON-encoded slice call, never asking for personal records")
        let blank = await search.search("   "), oversize = await search.search(String(repeating: "가", count: 301))
        try require(blank.isEmpty && oversize.isEmpty, "blank or oversize queries never leave the Mac")

        let fake = root.appendingPathComponent("fake-ssh.sh")
        try Data("""
        #!/bin/bash
        input=$(cat)
        [ "$1" = "-o" ] || exit 9
        case "$input" in
          *'"question":"Darvis"'*) printf '%s\\n' '\(initialize)' '\(good)' ;;
          *'"question":"slow"'*) sleep 30 ;;
          *) echo "garbage" ;;
        esac
        """.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let runner: ChildProcess.Run = { command, timeout in
            await ChildProcess.executeEstate(ChildProcess.Command(executable: fake, arguments: command.arguments, environment: command.environment, input: command.input), timeout: timeout)
        }
        let viaFake = OneMemorySearch(timeout: 1, log: ProcessLog(directory: root, name: "work"), run: runner)
        let hits = await viaFake.search("Darvis")
        try require(hits.count == 3 && hits[0].doc == "darvis-log-2026-10", "the real runner reads one-mcp's slice reply")
        let started = Date()
        let slow = await viaFake.search("slow")
        try require(slow.isEmpty && Date().timeIntervalSince(started) < 4, "a slow Studio is cut off at the timeout with no hits")
        let garbage = await viaFake.search("other")
        try require(garbage.isEmpty, "garbage replies yield no hits")
        let logged = try String(contentsOf: root.appendingPathComponent("logs/work.log"), encoding: .utf8)
        try require(logged.contains("work recall") && logged.contains("hits=3") && logged.contains("hits=0") && !logged.contains("Darvis"),
                    "each lookup leaves one log line without the query")

        let memory = ConversationMemory(directory: root)
        _ = try await memory.remember("기본 도시는 부산")
        let tools = ConversationTools(memory: memory,
                                      estateRecall: { $0 == "부산" ? [EstateRecallHit(title: "t", text: "정본에 있는 부산 사실", since: "2026-09-01")] : [] },
                                      workRecall: { $0 == "부산" ? [WorkRecallHit(doc: "darvis-log", title: "출장", text: "부산 출장 카드", at: "2026-10-20",
                                                                                 type: "task", status: "done"),
                                                                   WorkRecallHit(doc: "one-log", title: "", text: "부산 메모", at: "")] : [] })
        let merged = try await tools.perform(.recall("부산"))
        try require(merged == "기억: 기본 도시는 부산\nestate 정본 2026-09-01: 정본에 있는 부산 사실\n일 기록 darvis-log 2026-10-20 [task done]: 출장 — 부산 출장 카드\n일 기록 one-log: 부산 메모",
                    "recall lists local facts, then eve's personal facts, then one-memory work records, each labelled")
        let none = try await tools.perform(.recall("서울"))
        try require(none == "관련된 지난 대화나 기억을 찾지 못했어요.", "no hit anywhere says so")
        print("PASS: recall asks one-memory's work area (read only, no personal records) alongside eve")
    }

    struct LiveOptions: Equatable {
        var server = OneMemorySearch.remoteServer, root = "$HOME/.one"
        var requireScope: String?, forbidScope: String?, onlyScope: String?
        var local = false, allowEmpty = false
        var query = "Darvis"
    }

    static func parseLiveOptions(_ args: [String]) throws -> LiveOptions {
        var options = LiveOptions(), seen = Set<String>(), index = 0
        func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        func path(_ value: String) throws -> String {
            let chars = "[A-Za-z0-9._/-]+"
            guard matches(value, "^/\(chars)$") || matches(value, "^\\$HOME/\(chars)$") else {
                throw CheckError.failed("unsupported path: \(value)")
            }
            return value
        }
        func scope(_ value: String) throws -> String {
            guard matches(value, "^project:[a-z0-9-]+$") else { throw CheckError.failed("unsupported scope: \(value)") }
            return value
        }
        let valueOptions: Set<String> = ["--server", "--root", "--require-scope", "--forbid-scope", "--only-scope"]
        let flags: Set<String> = ["--local", "--allow-empty"]
        while index < args.count {
            let token = args[index]
            if token == "--" { index += 1; break }
            guard token.hasPrefix("--") else { break }
            guard valueOptions.contains(token) || flags.contains(token) else { throw CheckError.failed("unknown option: \(token)") }
            guard seen.insert(token).inserted else { throw CheckError.failed("given twice: \(token)") }
            if flags.contains(token) {
                if token == "--local" { options.local = true } else { options.allowEmpty = true }
                index += 1
                continue
            }
            guard index + 1 < args.count, !args[index + 1].hasPrefix("--") else { throw CheckError.failed("missing value: \(token)") }
            let value = args[index + 1]
            switch token {
            case "--server": options.server = try path(value)
            case "--root": options.root = try path(value)
            case "--require-scope": options.requireScope = try scope(value)
            case "--forbid-scope": options.forbidScope = try scope(value)
            default: options.onlyScope = try scope(value)
            }
            index += 2
        }
        let rest = args[index...]
        if !rest.isEmpty { options.query = rest.joined(separator: " ") }
        return options
    }

    static func sliceAnswered(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { line in
            guard line.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  (object["id"] as? Int) == 2, let result = object["result"] as? [String: Any], result["isError"] as? Bool != true,
                  let content = result["structuredContent"] as? [String: Any] else { return false }
            return content["hits"] is [Any]
        }
    }

    static func oneMemoryLiveCheck() async throws {
        setbuf(stdout, nil)
        let arguments = CommandLine.arguments
        let index = arguments.firstIndex(of: "--one-memory-live")!
        let options = try parseLiveOptions(Array(arguments[(index + 1)...]))
        let query = options.query
        let search = OneMemorySearch(sshHost: MachineRegistry.machine(for: .localModel)?.sshHost ?? "studio", server: options.server, root: options.root, timeout: options.local ? 240 : 10)
        let started = Date()
        let command = options.local ? search.localCommand(for: query) : search.command(for: query)
        let result = await ChildProcess.executeEstate(command, timeout: search.timeout)
        let hits = OneMemorySearch.parse(result.output)
        print("QUERY: \(query) (\(Int(Date().timeIntervalSince(started) * 1000)) ms)")
        guard sliceAnswered(result.output) else {
            throw CheckError.failed("one-mcp gave no slice answer (rc=\(result.status)): a crash, timeout or MCP error is never an empty result")
        }
        for hit in hits { print("- \(hit.scope) \(hit.doc) \(hit.at) \(hit.title) — \(hit.text.prefix(120))") }
        guard !hits.isEmpty || options.allowEmpty else { throw CheckError.failed("one-memory returned no work records for '\(query)'") }
        if let scope = options.requireScope, !hits.contains(where: { $0.scope == scope }) {
            throw CheckError.failed("no hit has the required scope \(scope)")
        }
        if let scope = options.forbidScope, hits.contains(where: { $0.scope == scope }) {
            throw CheckError.failed("a hit has the forbidden scope \(scope)")
        }
        if let scope = options.onlyScope, let other = hits.first(where: { $0.scope != scope }) {
            throw CheckError.failed("a hit has scope \(other.scope), only \(scope) is allowed")
        }
        print("ONE_MEMORY_LIVE_OK hits=\(hits.count)")
    }
}
