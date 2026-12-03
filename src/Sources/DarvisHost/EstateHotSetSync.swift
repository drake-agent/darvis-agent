import Foundation
import DarvisCore

public struct EstateHotSetSync: Sendable {
    public static let remoteScript = "$HOME/.wiki/bin/darvis-recall.py"
    public let sshHost: String
    public let timeout: TimeInterval
    public let interval: TimeInterval
    private let log: ProcessLog?
    private let run: ChildProcess.Run

    public init(sshHost: String = EstateLiterals.eveHost, timeout: TimeInterval = 10, interval: TimeInterval = 24 * 3600,
                log: ProcessLog? = nil, run: ChildProcess.Run? = nil) {
        self.sshHost = sshHost
        self.timeout = timeout
        self.interval = interval
        self.log = log
        self.run = run ?? { command, timeout in await ChildProcess.executeEstate(command, timeout: timeout) }
    }

    public var command: ChildProcess.Command {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return SSHCommand.command(host: sshHost, remote: [Self.remoteScript, "--hot"], connectTimeout: 4, environment: environment, input: Data())
    }

    public func fetch() async -> [ConversationMemory.EstateFact]? {
        let result = await run(command, timeout)
        let facts = Self.parse(result.output)
        log?.append("fetch rc=\(result.status) facts=\(facts.map { String($0.count) } ?? "invalid")")
        return facts
    }

    public func syncOnce(into memory: ConversationMemory) async -> ConversationMemory.SyncResult? {
        guard let facts = await fetch() else { return nil }
        do {
            let result = try await memory.syncEstate(facts)
            log?.append("sync added=\(result.added.count) removed=\(result.removed.count) skipped=\(result.skipped)")
            return result
        } catch {
            log?.append("sync failed: \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    public func start(into memory: ConversationMemory) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                _ = await syncOnce(into: memory)
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
        }
    }

    public static func parse(_ output: String) -> [ConversationMemory.EstateFact]? {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("{") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              object["schema"] as? String == "darvis-hot/1", object["status"] as? String == "success",
              let facts = object["facts"] as? [[String: Any]] else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return facts.prefix(ConversationMemory.hotSetLimit).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty, let text = item["text"] as? String, !text.isEmpty else { return nil }
            return ConversationMemory.EstateFact(id: id, text: String(text.prefix(200)), since: (item["since"] as? String).flatMap(formatter.date))
        }
    }
}
