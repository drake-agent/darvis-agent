import Foundation
import DarvisCore

extension SelfTest {
    @MainActor static func courierKeysCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dv-courier-keys-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let argvFile = root.appendingPathComponent("argv.txt")
        let key = "sk-courierfake" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24))
        let decoy = "sk-inheriteddecoy0123456789abcdef"

        try require(CourierKeys.installed(home: root) == nil, "no courier binary: nothing offered")
        let courier = bin.appendingPathComponent("estate-secret-courier")
        let script = #"""
        #!/bin/sh
        # Fake estate-secret-courier: run --labels L --why W -- cmd...
        [ "$1" = run ] || exit 9
        shift; label=""; why=""
        while [ "$1" != "--" ]; do case "$1" in --labels) label="$2"; shift 2;; --why) why="$2"; shift 2;; *) exit 9;; esac; done
        shift
        printf '%s\n' "$label" "$why" "$@" > "$FAKE_ARGV"
        var=$(printf '%s' "$label" | tr 'a-z-' 'A-Z_')
        case "$FAKE_MODE" in
          ok) export "$var=$FAKE_VALUE"; exec "$@";;
          noisy) echo "approved for $label" >&2; export "$var=$FAKE_VALUE"; exec "$@";;
          unset) exec "$@";;
          missing) echo label_missing >&2; exit 2;;
          denied) echo user_cancelled >&2; exit 2;;
          leak) echo "$FAKE_VALUE" >&2; exit 2;;
          big) export "$var=$(head -c 9000 /dev/zero | tr '\0' 'a')"; exec "$@";;
        esac
        exit 9
        """#
        try script.write(to: courier, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: courier.path)
        try require(CourierKeys.installed(home: root) == courier, "courier binary present: offered")
        DarvisProfile.setGuestForTesting(true)
        let guest = CourierKeys.installed(home: root)
        DarvisProfile.setGuestForTesting(nil)
        try require(guest == nil, "guest build: never offered")

        try require(CourierKeys.label(for: .chatGPT) == "openai-api-key" && CourierKeys.label(for: .grok) == "xai-api-key"
                    && CourierKeys.label(for: .claude) == "anthropic-api-key", "provider labels")
        try require(CourierKeys.label(forVariable: "GEMINI_API_KEY") == "gemini-api-key", "worker variable → label")
        try require(CourierKeys.label(forVariable: "bad name") == nil && CourierKeys.label(forVariable: "") == nil, "a bad variable: no label")
        for (variable, label) in CourierKeys.workerLabels {
            try require(CourierKeys.label(forVariable: variable) == label, "table: \(variable) → \(label)")
            try require(CourierKeys.label(forVariable: "  \(variable) \t") == label, "table: \(variable) with spaces → \(label)")
        }
        let pastedHex = String(String(repeating: "AB12CD34EF56", count: 3).prefix(32))
        for typed in [pastedHex, "0123456789ABCDEF0123456789ABCDEF", "AB12CD34EF56AB12CD34EF56AB12CD34_KEY", "SOMETHING_TOKEN", "PROJECT_ID",
                      "GEMINI_API_KEY_2", "gemini_api_key", "GEMINI_API_\u{212A}EY"] {
            try require(CourierKeys.label(forVariable: typed) == nil, "typed \(typed.count)-char text: no label")
        }
        try require(CourierKeys.variable(forLabel: "openai-api-key") == "OPENAI_API_KEY", "label → variable")

        guard let sink = Bundle.main.executableURL else { throw CheckError.failed("no sink binary") }
        final class Lines: @unchecked Sendable {
            private let lock = NSLock(); private var all: [String] = []
            func add(_ line: String) { lock.withLock { all.append(line) } }
            var text: String { lock.withLock { all.joined(separator: "\n") } }
        }
        let logs = Lines()
        func fetch(_ mode: String, label: String = "openai-api-key", purpose: CourierKeys.Purpose = .provider(.chatGPT),
                   sink: URL = sink) async -> Result<APIKey, CourierKeys.Failure> {
            var env = ProcessInfo.processInfo.environment
            env["FAKE_MODE"] = mode; env["FAKE_VALUE"] = key; env["FAKE_ARGV"] = argvFile.path
            env["OPENAI_API_KEY"] = decoy
            return await CourierKeys.fetch(label: label, for: purpose, courier: courier, sink: sink,
                                           environment: env, timeout: 30, log: { logs.add($0) })
        }

        let got = await fetch("ok")
        guard case .success(let apiKey) = got else { throw CheckError.failed("ok: \(got)") }
        try require(apiKey.reveal() == key, "ok: the courier's key arrives whole")
        try require(!"\(got)".contains(key) && !String(reflecting: apiKey).contains(key), "ok: the result never prints the key")
        let argv = (try? String(contentsOf: argvFile, encoding: .utf8)) ?? ""
        try require(argv == "openai-api-key\nDarvis에 ChatGPT 키 연결\n\(sink.path)\n\(CourierKeys.sinkFlag)\nOPENAI_API_KEY\n", // copy:fixture
                    "ok: courier ran `<sink> --courier-key-sink OPENAI_API_KEY` (\(argv.count) bytes)")

        let noisy = await fetch("noisy")
        try require((try? noisy.get())?.reveal() == key, "noisy courier: the key arrives whole")

        guard case .success = await fetch("ok", label: "gemini-api-key", purpose: .worker) else { throw CheckError.failed("worker fetch") }
        let workerArgv = (try? String(contentsOf: argvFile, encoding: .utf8)) ?? ""
        try require(workerArgv == "gemini-api-key\nDarvis 일꾼 키 넣기\n\(sink.path)\n\(CourierKeys.sinkFlag)\nGEMINI_API_KEY\n", // copy:fixture
                    "worker: --why is the fixed text, no worker name")

        let worker = UUID()
        let ticket = CourierKeys.Ticket(form: 3, worker: worker, variable: "GEMINI_API_KEY")
        try require(ticket.accepts(CourierKeys.Ticket(form: 3, worker: worker, variable: "GEMINI_API_KEY")), "ticket: same form accepts")
        try require(!ticket.accepts(nil), "ticket: the editor closed: dropped")
        try require(!ticket.accepts(CourierKeys.Ticket(form: 4, worker: UUID(), variable: "GEMINI_API_KEY")), "ticket: another worker opened: dropped")
        try require(!ticket.accepts(CourierKeys.Ticket(form: 4, worker: worker, variable: "GEMINI_API_KEY")), "ticket: the same worker reopened: dropped")
        try require(!ticket.accepts(CourierKeys.Ticket(form: 3, worker: worker, variable: "OTHER_API_KEY")), "ticket: variable changed: dropped")

        let app = sink.deletingLastPathComponent().appendingPathComponent("darvis")
        if FileManager.default.isExecutableFile(atPath: app.path) {
            let real = await fetch("ok", sink: app)
            try require((try? real.get())?.reveal() == key, "darvis binary: the sink returns the key before app setup")
        } else if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
            throw CheckError.failed("darvis binary not beside darvis-selftest in CI")
        } else {
            print("SKIP: darvis binary not built beside darvis-selftest")
        }

        let store = MemoryAgentKeyStore()
        let suite = "darvis-selftest-courier-keys-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let connector = AgentConnector(provider: .chatGPT, store: store, transport: MockPingTransport(delay: .zero), defaults: defaults)
        connector.begin()
        await connector.submit(apiKey.reveal())?.value
        guard case .connected(let masked) = connector.phase else { throw CheckError.failed("connect: \(connector.phase)") }
        try require(!masked.contains(key), "connect: only the masked key is shown")
        try require((try? store.read(.chatGPT))??.reveal() == key, "connect: the key is stored after the ping")

        let cases: [(String, CourierKeys.Failure)] = [("missing", .missing), ("denied", .declined), ("leak", .failed),
                                                      ("unset", .failed), ("big", .empty)]
        for (mode, expected) in cases {
            let result = await fetch(mode)
            try require(result == .failure(expected), "\(mode): \(expected) (got \(result))")
            if case .failure(let failure) = result {
                let message = failure.message(label: "openai-api-key")
                try require(!message.contains(key) && !message.contains(decoy), "\(mode): the message carries no key")
            }
        }
        try? FileManager.default.removeItem(at: argvFile)
        for label in ["bad label!", pastedHex.lowercased(), "ab12cd34ef56ab12cd34ef56ab12cd34-key", "something-token"] {
            let bad = await fetch("ok", label: label, purpose: .worker)
            try require(bad == .failure(.failed), "an unknown label never runs the courier")
        }
        try require(!FileManager.default.fileExists(atPath: argvFile.path), "an unknown label: the courier never started")

        let logText = logs.text, lowered = logText.lowercased()
        try require(!logText.isEmpty && logText.contains("openai-api-key: received"), "log names the label and outcome")
        try require(!logText.contains(key) && !logText.contains(decoy) && !logText.contains("aaaaaaaa"), "no key text in any log line")
        try require(!lowered.contains(pastedHex.lowercased()) && !lowered.contains("bad label") && !lowered.contains("something"),
                    "no typed text in any log line")
        try require(!argv.contains(key) && !workerArgv.contains(key), "no key text in the courier's arguments")
        print("COURIER-KEYS-CHECK ok")
    }
}
