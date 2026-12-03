#if os(macOS)
import Foundation
import OSLog

public enum CourierKeys {
    public static let sinkFlag = "--courier-key-sink"

    public static func installed(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> URL? {
        guard !DarvisProfile.isGuest else { return nil }
        let url = home.appendingPathComponent(".local/bin/estate-secret-courier")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    public static func label(for provider: AgentProvider) -> String {
        switch provider { case .claude: "anthropic-api-key"; case .chatGPT: "openai-api-key"; case .grok: "xai-api-key" }
    }

    public static let workerLabels: [(variable: String, label: String)] = [
        ("GEMINI_API_KEY", "gemini-api-key"),
    ]

    public static func label(forVariable name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return workerLabels.first { $0.variable.utf8.elementsEqual(trimmed.utf8) }?.label
    }

    static func known(_ label: String) -> Bool {
        AgentProvider.allCases.contains { self.label(for: $0).utf8.elementsEqual(label.utf8) }
            || workerLabels.contains { $0.label.utf8.elementsEqual(label.utf8) }
    }

    public static func variable(forLabel label: String) -> String {
        label.uppercased().replacingOccurrences(of: "-", with: "_")
    }

    static func validVariable(_ name: String) -> Bool {
        name.range(of: #"^[A-Z][A-Z0-9_]{0,63}$"#, options: .regularExpression) != nil
    }

    public enum Purpose: Equatable, Sendable {
        case provider(AgentProvider)
        case worker

        public var why: String {
            switch self {
            case .provider(let provider): "Darvis에 \(provider.title) 키 연결"
            case .worker: "Darvis 일꾼 키 넣기"
            }
        }
    }

    public struct Ticket: Equatable, Sendable {
        public let form: Int
        public let worker: UUID
        public let variable: String
        public init(form: Int, worker: UUID, variable: String) { self.form = form; self.worker = worker; self.variable = variable }
        public func accepts(_ current: Ticket?) -> Bool { current == self }
    }

    public enum Failure: Error, Equatable, Sendable {
        case missing, declined, notAllowed, inactive, unavailable, empty, timedOut, failed

        static func from(code: String) -> Failure {
            switch code {
            case "label_missing", "label_not_found": .missing
            case "denied", "user_cancelled", "system_cancelled": .declined
            case "agent_not_allowed", "agent_mismatch": .notAllowed
            case "inactive": .inactive
            case "window_unavailable", "transport_unavailable", "transport_failed": .unavailable
            default: .failed
            }
        }

        public func message(label: String) -> String {
            switch self {
            case .missing: "코리어에 \(label) 없음 · 코리어 창에 넣은 뒤 다시 받기"
            case .declined: "코리어 승인 취소됨"
            case .notAllowed, .inactive: "코리어 \(label) 사용 불가"
            case .unavailable: "코리어 연결 실패"
            case .empty, .failed: "코리어 키 받기 실패"
            case .timedOut: "코리어 응답 없음"
            }
        }
    }

    public static let logger = Logger(subsystem: "app.darvis", category: "CourierKeys")

    public static func fetch(label: String, for purpose: Purpose, courier: URL, sink: URL,
                             environment: [String: String] = ProcessInfo.processInfo.environment,
                             timeout: TimeInterval = 300,
                             log: @escaping @Sendable (String) -> Void = { logger.notice("\($0, privacy: .public)") }) async -> Result<APIKey, Failure> {
        guard known(label) else { log("courier: unknown label"); return .failure(.failed) }
        let variable = variable(forLabel: label)
        var env = environment
        env[variable] = nil
        let command = ChildProcess.Command(executable: courier,
                                           arguments: ["run", "--labels", label, "--why", purpose.why, "--", sink.path, sinkFlag, variable],
                                           environment: env, input: Data())
        let (status, output) = await ChildProcess.spawn(command, timeout: timeout)
        if status == -1 {
            let failure: Failure = output == "cancelled" ? .timedOut : output == "output too large" ? .empty : .failed
            log("courier \(label): \(failure)")
            return .failure(failure)
        }
        if status != 0 {
            let line = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let code = line.trimmingCharacters(in: .whitespaces)
            let failure = code.range(of: #"^[a-z_]{1,40}$"#, options: .regularExpression) != nil ? Failure.from(code: code) : .failed
            log("courier \(label): \(failure) (exit \(status))")
            return .failure(failure)
        }
        guard let key = unframe(output) else {
            log("courier \(label): empty")
            return .failure(.empty)
        }
        log("courier \(label): received")
        return .success(key)
    }

    static let sinkFrame = "darvis-courier-key:"
    static let keyLimit = 8_192

    static func unframe(_ output: String) -> APIKey? {
        let frames = output.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(sinkFrame) }
        guard frames.count == 1, let data = Data(base64Encoded: String(frames[0].dropFirst(sinkFrame.count))),
              data.count <= keyLimit, let text = String(data: data, encoding: .utf8) else { return nil }
        return APIKey(text)
    }

    public static func runSinkIfAsked(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.count == 3, arguments[1] == sinkFlag else { return }
        let name = arguments[2]
        guard validVariable(name), let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else { exit(3) }
        FileHandle.standardOutput.write(Data((sinkFrame + Data(value.utf8).base64EncodedString() + "\n").utf8))
        exit(0)
    }
}
#endif
