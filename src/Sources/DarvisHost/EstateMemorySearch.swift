import Foundation
import DarvisCore

public struct EstateRecallHit: Sendable, Equatable {
    public let title: String
    public let text: String
    public let since: String
    public init(title: String, text: String, since: String) { self.title = title; self.text = text; self.since = since }
}

public struct EstateMemorySearch: Sendable {
    public static let remoteScript = "$HOME/.wiki/bin/darvis-recall.py"
    public let sshHost: String
    public let timeout: TimeInterval
    private let log: ProcessLog?
    private let run: ChildProcess.Run

    public init(sshHost: String = EstateLiterals.eveHost, timeout: TimeInterval = 5, log: ProcessLog? = nil, run: ChildProcess.Run? = nil) {
        self.sshHost = sshHost
        self.timeout = timeout
        self.log = log
        self.run = run ?? { command, timeout in await ChildProcess.executeEstate(command, timeout: timeout) }
    }

    public func command(for query: String) -> ChildProcess.Command {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return SSHCommand.command(host: sshHost, remote: [Self.remoteScript], connectTimeout: 4, environment: environment, input: Data(query.utf8))
    }

    public func search(_ query: String) async -> [EstateRecallHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300 else { return [] }
        let started = Date()
        let result = await run(command(for: trimmed), timeout)
        let hits = Self.parse(result.output)
        log?.append("recall rc=\(result.status) hits=\(hits.count) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return hits
    }

    public static func parse(_ output: String) -> [EstateRecallHit] {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("{") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              object["schema"] as? String == "darvis-recall/1", object["status"] as? String == "success",
              let results = object["results"] as? [[String: Any]] else { return [] }
        return results.prefix(5).compactMap { item in
            guard let text = item["text"] as? String, !text.isEmpty else { return nil }
            return EstateRecallHit(title: item["title"] as? String ?? "", text: String(text.prefix(300)), since: item["since"] as? String ?? "")
        }
    }
}
