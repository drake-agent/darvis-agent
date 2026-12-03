import Foundation
#if os(macOS)
import Darwin
#endif

public enum IdeaCapture {
    public static let askLine = "어떤 생각을 적을까요?"
    public static let defaultTool = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/idea")
    public static let timeout: TimeInterval = 40

    private static let triggers = [#"생각\s+적어\s*줘"#, #"생각\s+적어"#, #"아이디어\s*[:：]"#, "아이디어", #"idea\s*[:：]"#]

    public static func parse(_ request: String) -> String? {
        let text = request.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        for trigger in triggers {
            let boundary = trigger.hasSuffix("]") ? "" : #"(?=\s|[:：]|$)"#
            guard let regex = try? NSRegularExpression(pattern: "^" + trigger + boundary, options: [.caseInsensitive]),
                  let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(hit.range, in: text) else { continue }
            var rest = text[range.upperBound...]
            rest = rest.drop { $0.isWhitespace }
            if let first = rest.first, first == ":" || first == "：" { rest = rest.dropFirst().drop { $0.isWhitespace } }
            if rest.hasPrefix("앱") { return nil }
            return String(rest)
        }
        return nil
    }

    public enum Result: Sendable, Equatable {
        case saved(String)
        case queued
        case missing
        case failed(String)

        public var line: String {
            switch self {
            case .saved(let id): "Halo에 저장했어요 (\(id))"
            case .queued: "eve에 못 닿아서 대기열에 넣었어요"
            case .missing: "idea 도구가 이 Mac에 없어요"
            case .failed(let reason): "Halo에 저장하지 못했어요: \(reason)"
            }
        }
    }

    public static func reply(_ text: String, tool: URL = defaultTool, timeout: TimeInterval = timeout) async -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return askLine }
        return await run(text, tool: tool, timeout: timeout).line
    }

    public static func run(_ text: String, tool: URL = defaultTool, timeout: TimeInterval = timeout) async -> Result {
        #if os(macOS)
        guard FileManager.default.fileExists(atPath: tool.path) else { return .missing } // pattern-ok:
        return await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: runBlocking(text, tool: tool.path, timeout: timeout)) }
            thread.name = "darvis.idea-capture"
            thread.start()
        }
        #else
        return .missing
        #endif
    }

    static func interpret(status: Int32, stdout: String, stderr: String) -> Result {
        if status == 0 {
            if let match = stdout.range(of: #"saved to Halo: th_[0-9a-f]{16}\b"#, options: .regularExpression) {
                return .saved(String(stdout[match].dropFirst("saved to Halo: ".count)))
            }
            if stdout.contains("kept in") { return .queued }
            return .failed("결과를 알 수 없어요")
        }
        let first = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return .failed(first.map { String($0.prefix(120)) } ?? "종료 코드 \(status)")
    }

    #if os(macOS)
    private static let launchFailed = Result.failed("실행하지 못했어요")
    static let timedOut = "시간이 지났어요 (뒤에서 계속 보내요)"

    private static func runBlocking(_ text: String, tool: String, timeout: TimeInterval) -> Result {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-idea-\(UUID().uuidString).txt").path
        let fd = PrivateFile.create(path)
        guard fd >= 0 else { return launchFailed }
        var keepFile = false
        defer { if !keepFile { unlink(path) } }
        guard PrivateFile.writeAll(Data(text.utf8), to: fd) else { close(fd); return launchFailed }
        guard fchmod(fd, 0o600) == 0, close(fd) == 0 else { return launchFailed }

        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { return launchFailed }
        guard pipe(&errPipe) == 0 else { close(outPipe[0]); close(outPipe[1]); return launchFailed }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(tool), strdup("--file"), strdup(path), nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, tool, &actions, &attributes, argv, environ)
        close(outPipe[1]); close(errPipe[1])
        guard spawned == 0 else { close(outPipe[0]); close(errPipe[0]); return launchFailed }

        let readers = DispatchGroup()
        let output = Collected(), errors = Collected()
        for (fd, sink) in [(outPipe[0], output), (errPipe[0], errors)] {
            readers.enter()
            Thread {
                sink.drain(fd)
                close(fd)
                readers.leave()
            }.start()
        }
        let exited = DispatchSemaphore(value: 0)
        let waited = Collected()
        Thread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            waited.status = status
            exited.signal()
        }.start()
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            keepFile = true
            Thread {
                exited.wait()
                _ = readers.wait(timeout: .now() + 2)
                unlink(path)
            }.start()
            return .failed(timedOut)
        }
        if readers.wait(timeout: .now() + 2) == .timedOut {
            kill(-pid, SIGKILL)
            _ = readers.wait(timeout: .now() + 2)
        }
        let status = waited.status
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return interpret(status: code, stdout: output.text, stderr: errors.text)
    }

    private final class Collected: @unchecked Sendable {
        private var data = Data()
        var status: Int32 = 0
        var text: String { String(decoding: data, as: UTF8.self) }
        func drain(_ fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return }
                if data.count < 65_536 { data.append(contentsOf: buffer[0..<n]) }
            }
        }
    }
    #endif
}
