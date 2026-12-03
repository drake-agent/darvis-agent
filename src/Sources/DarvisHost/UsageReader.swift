import Foundation
import DarvisCore

public actor UsageReader {
    public typealias Probe = @Sendable (UsageAgent) async -> UsageReading?

    private let probe: Probe
    private let interval: Duration
    private let settle: Duration
    private let minimumGap: TimeInterval
    private let onChange: @Sendable (PlanUsageSnapshot) async -> Void
    private var snapshot = PlanUsageSnapshot.empty
    private var loop: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var reading = false
    private var lastRead: Date?

    public init(probe: @escaping Probe, interval: Duration = .seconds(600), settle: Duration = .seconds(20), minimumGap: TimeInterval = 60,
                onChange: @escaping @Sendable (PlanUsageSnapshot) async -> Void) {
        self.probe = probe; self.interval = interval; self.settle = settle; self.minimumGap = minimumGap; self.onChange = onChange
    }

    public static func live(codex: URL?, claude: URL?, onChange: @escaping @Sendable (PlanUsageSnapshot) async -> Void) -> UsageReader {
        UsageReader(probe: { agent in
            switch agent {
            case .codex: return await codex.asyncFlatMap { await UsageProbes.codex($0) }
            case .claude: return await claude.asyncFlatMap { await UsageProbes.claude($0) }
            }
        }, onChange: onChange)
    }

    public var current: PlanUsageSnapshot { snapshot }

    public func start() {
        guard loop == nil else { return }
        let interval = self.interval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        loop?.cancel(); loop = nil
        pending?.cancel(); pending = nil
    }

    public func noteActivity() {
        pending?.cancel()
        let settle = self.settle
        pending = Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    public func refresh(now: @Sendable () -> Date = Date.init) async {
        guard !reading else { return }
        if let lastRead, now().timeIntervalSince(lastRead) < minimumGap { return }
        reading = true
        defer { reading = false }
        lastRead = now()
        let probe = self.probe
        async let claude = probe(.claude)
        async let codex = probe(.codex)
        let fresh = await [claude, codex].compactMap { $0 }
        guard !fresh.isEmpty else { return }
        var next = snapshot
        for reading in fresh { next = next.replacing(reading) }
        guard next != snapshot else { return }
        snapshot = next
        await onChange(next)
    }
}

private extension Optional {
    func asyncFlatMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}

public enum UsageProbes {
    static let timeout: TimeInterval = 20

    public static func codex(_ executable: URL, now: @Sendable () -> Date = Date.init) async -> UsageReading? {
        let lines: [[String: Any]] = [
            ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "darvis", "title": "Darvis", "version": "0.1.0"]]],
            ["method": "initialized"],
            ["id": 2, "method": "account/rateLimits/read", "params": ["excludeResetCreditDetails": true]],
        ]
        let arguments = SealedEnvironment.codexConfig.flatMap { ["-c", $0] } + ["app-server"]
        let answer = await exchange(AgentExecutables.direct(executable), arguments: arguments,
                                    environment: SealedEnvironment.build(for: .codex), lines: lines) { message in
            (message["id"] as? Int) == 2
        }
        guard let result = answer?["result"] as? [String: Any] else { return nil }
        return UsageParse.codex(result, now: now())
    }

    public static func claude(_ executable: URL, now: @Sendable () -> Date = Date.init) async -> UsageReading? {
        let arguments = ["--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}"]
        let request: [String: Any] = ["type": "control_request", "request_id": "darvis-usage",
                                      "request": ["subtype": "get_usage", "skip_behaviors": true]]
        let answer = await exchange(executable, arguments: arguments, environment: SealedEnvironment.build(for: .claude),
                                    lines: [request]) { message in
            message["type"] as? String == "control_response"
                && (message["response"] as? [String: Any])?["request_id"] as? String == "darvis-usage"
        }
        guard let response = answer?["response"] as? [String: Any], response["subtype"] as? String == "success",
              let body = response["response"] as? [String: Any] else { return nil }
        return UsageParse.claude(body, now: now())
    }

    static func exchange(_ executable: URL, arguments: [String], environment: [String: String], lines: [[String: Any]],
                         timeout: TimeInterval = UsageProbes.timeout, matches: @escaping @Sendable ([String: Any]) -> Bool) async -> [String: Any]? {
        let input = lines.compactMap { try? JSONSerialization.data(withJSONObject: $0) }.reduce(into: Data()) { $0 += $1 + Data([0x0A]) }
        let box = AnswerBox()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                box.set(run(executable, arguments: arguments, environment: environment, input: input, timeout: timeout, matches: matches))
                continuation.resume()
            }
        }
        return box.value
    }

    private final class AnswerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        func set(_ value: Data?) { lock.withLock { stored = value } }
        var value: [String: Any]? { lock.withLock { stored }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    }

    private static func run(_ executable: URL, arguments: [String], environment: [String: String], input: Data,
                            timeout: TimeInterval, matches: ([String: Any]) -> Bool) -> Data? {
        guard let child = try? ProcessGroup.spawn(executable: executable, arguments: arguments, environment: environment,
                                                  directory: FileManager.default.temporaryDirectory, failure: "usage read") else { return nil }
        let stdin = FileHandle(fileDescriptor: child.stdin, closeOnDealloc: true)
        let stdout = FileHandle(fileDescriptor: child.stdout, closeOnDealloc: true)
        let stderr = FileHandle(fileDescriptor: child.stderr, closeOnDealloc: true)
        DispatchQueue.global().async {
            while case .data = ChildProcess.readSome(stderr, until: .distantFuture, stop: { ProcessGroup.gone(child.pid) }) {}
        }
        defer {
            try? stdin.close()
            Task.detached { await ProcessGroup.stop(pid: child.pid) }
        }
        let deadline = DispatchTime.now() + timeout
        guard ChildProcess.writeAll(stdin, input, until: deadline) else { return nil }
        var buffer = Data()
        while true {
            switch ChildProcess.readSome(stdout, until: deadline, stop: { ProcessGroup.gone(child.pid) }) {
            case .data(let chunk):
                buffer += chunk
                guard buffer.count <= 4 * 1024 * 1024 else { return nil }
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], matches(message) { return Data(line) }
                }
            case .end, .gaveUp: return nil
            }
        }
    }
}

public final class UsageBoard: @unchecked Sendable {
    public static let shared = UsageBoard()
    private let lock = NSLock()
    private var stored = PlanUsageSnapshot.empty
    private var isBound = false
    public init() {}

    public var bound: Bool { lock.withLock { isBound } }
    public var snapshot: PlanUsageSnapshot { lock.withLock { stored } }
    public func bind() { lock.withLock { isBound = true } }
    public func set(_ snapshot: PlanUsageSnapshot) { lock.withLock { stored = snapshot } }
}
