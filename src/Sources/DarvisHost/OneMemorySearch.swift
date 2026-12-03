import Foundation
import DarvisCore

public struct WorkRecallHit: Sendable, Equatable {
    public let doc: String
    public let title: String
    public let text: String
    public let at: String
    public let type: String
    public let status: String
    public let stale: Bool
    public let revokedWriter: Bool
    public let scope: String
    public init(doc: String, title: String, text: String, at: String, type: String = "", status: String = "", stale: Bool = false,
                revokedWriter: Bool = false, scope: String = "") {
        self.doc = doc; self.title = title; self.text = text; self.at = at
        self.type = type; self.status = status; self.stale = stale; self.revokedWriter = revokedWriter; self.scope = scope
    }

    public var line: String {
        let kind = [type, status].filter { !$0.isEmpty }.joined(separator: " ")
        let marks = [kind, stale ? "오래됨" : "", revokedWriter ? "경고: 폐기된 서명자의 기록" : ""].filter { !$0.isEmpty }
        return "일 기록 \(doc)\(at.isEmpty ? "" : " \(at)")\(marks.isEmpty ? "" : " [\(marks.joined(separator: ", "))]"): "
            + "\(title.isEmpty ? "" : "\(title) — ")\(text)"
    }
}

public struct OneMemorySearch: Sendable {
    public static let remoteServer = "$HOME/.local/share/one-memory/bin/one-mcp"
    public static let writer = "agent:darvis@studio"
    public let sshHost: String
    public let server: String
    public let root: String
    public let timeout: TimeInterval
    public let budget: Int
    private let log: ProcessLog?
    private let run: ChildProcess.Run

    public init(sshHost: String = MachineRegistry.host(for: .localModel), server: String = OneMemorySearch.remoteServer, root: String = "$HOME/.one", timeout: TimeInterval = 6, budget: Int = 600,
                log: ProcessLog? = nil, run: ChildProcess.Run? = nil) {
        self.sshHost = sshHost
        self.server = server
        self.root = root
        self.timeout = timeout
        self.budget = budget
        self.log = log
        self.run = run ?? { command, timeout in await ChildProcess.executeEstate(command, timeout: timeout) }
    }

    public var remoteCommand: String { "exec env ONE_WRITER=\(Self.writer) ONE_ROOT=\(root) \(server)" }

    public func command(for query: String) -> ChildProcess.Command {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return SSHCommand.command(host: sshHost, remote: [remoteCommand], connectTimeout: 4, environment: environment, input: OneMCP.requests(tool: "slice", arguments: ["question": query, "budget": budget]))
    }

    public func localCommand(for query: String) -> ChildProcess.Command {
        let remote = command(for: query)
        return ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", remoteCommand],
                                            environment: remote.environment, input: remote.input)
    }

    public func search(_ query: String) async -> [WorkRecallHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300 else { return [] }
        let started = Date()
        let result = await run(command(for: trimmed), timeout)
        let hits = Self.parse(result.output)
        log?.append("work recall rc=\(result.status) hits=\(hits.count) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return hits
    }

    public static func parse(_ output: String) -> [WorkRecallHit] {
        guard let result = OneMCP.answer(output)?["result"] as? [String: Any], result["isError"] as? Bool != true,
              let content = result["structuredContent"] as? [String: Any],
              let hits = content["hits"] as? [[String: Any]] else { return [] }
        return hits.lazy.compactMap { hit -> WorkRecallHit? in
            guard hit["space"] as? String == "shared", let scope = hit["scope"] as? String, scope.hasPrefix("project:"),
                  let snippet = hit["snippet"] as? String else { return nil }
            let text = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let revoked = !((hit["revoked"] as? [Any]) ?? []).isEmpty || (hit["card"] as? String ?? "").contains("revoked-writer")
            func word(_ key: String) -> String { String((hit[key] as? String ?? "").prefix(20)) }
            return WorkRecallHit(doc: hit["doc"] as? String ?? "", title: String((hit["title"] as? String ?? "").prefix(120)),
                                 text: String(text.prefix(300)), at: String((hit["at"] as? String ?? "").prefix(10)),
                                 type: word("type"), status: word("status"), stale: hit["stale"] as? Bool ?? false, revokedWriter: revoked,
                                 scope: scope)
        }.prefix(5).map { $0 }
    }
}

enum OneMCP {
    static func requests(tool: String, arguments: [String: Any]) -> Data {
        let messages: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "darvis", "version": "1"]]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": tool, "arguments": arguments]],
        ]
        var data = Data()
        for message in messages {
            data.append((try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])) ?? Data())
            data.append(0x0A)
        }
        return data
    }

    static func answer(_ output: String) -> [String: Any]? {
        output.split(whereSeparator: \.isNewline).lazy.compactMap { line -> [String: Any]? in
            guard line.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  (object["id"] as? Int) == 2 else { return nil }
            return object
        }.first
    }
}
