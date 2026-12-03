import Foundation
import DarvisCore

func patternGuardCheck() throws {
    var failures = 0
    func check(_ ok: Bool, _ what: String) { if ok { print("PASS: pattern guard: \(what)") } else { failures += 1; print("FAIL: pattern guard: \(what)") } }
    func rules(_ line: String, path: String? = nil) -> [String] { PatternGuard.rules(line: line, path: path).map(\.rawValue) }

    check(rules("        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }") == ["read-as-missing"],
          "read-as-missing flags a load that trusts fileExists")
    check(rules("        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { return nil }").isEmpty,
          "read-as-missing leaves a directory probe alone")
    check(rules("            try? file?.write(from: buffer)") == ["silent-write"], "silent-write flags try? on a write")
    check(rules("            try? await store.save(record)") == ["silent-write"], "silent-write flags try? on a save")
    check(rules("            try file.write(from: buffer)").isEmpty, "silent-write leaves a throwing write alone")
    check(rules("        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? \"\"").isEmpty, "silent-write leaves a read alone")
    check(rules("        let data = pipe.fileHandleForReading.readDataToEndOfFile()") == ["unbounded-child-wait"],
          "unbounded-child-wait flags readDataToEndOfFile")
    check(rules("        process.waitUntilExit()") == ["unbounded-child-wait"], "unbounded-child-wait flags waitUntilExit")
    check(rules("        let result = try await ChildProcess.executeLocal(command, timeout: 10)").isEmpty,
          "unbounded-child-wait leaves the shared runner alone")
    check(rules("        let process = Process()") == ["raw-process-spawn"], "raw-process-spawn flags a hand-made Process")
    check(rules("        let spawned = posix_spawn(&pid, tool, &actions, &attributes, argv, environ)") == ["raw-process-spawn"],
          "raw-process-spawn flags posix_spawn")
    check(rules("        _ = posix_spawnp(&pid, command[0], &actions, &attributes, argv, environ)") == ["raw-process-spawn"],
          "raw-process-spawn flags posix_spawnp")
    check(rules("        else { stopProcess() }").isEmpty && rules("        let child = AsideProcess()").isEmpty,
          "raw-process-spawn leaves names that end in Process alone")
    check(rules("        let process = Process()", path: "src/Sources/DarvisCore/ChildProcess.swift").isEmpty
          && rules("        let process = Process()", path: "src/Sources/DarvisSelfTest/AsideCheck.swift").isEmpty,
          "raw-process-spawn leaves the runners and the selftest alone")
    check(rules("        /// The old runner called waitUntilExit() here.").isEmpty, "comments are not code")
    check(rules("        process.waitUntilExit() // pattern-ok: reaped child, already exited").isEmpty, "pattern-ok opts a line out")
    check(rules("        guard rename(temporary.path, file.path) == 0 else {") == ["hand-rolled-atomic-write"]
          && rules("        guard renameat(root, temporary, root, \"manifest.json\") == 0 else { throw Failure.write }") == ["hand-rolled-atomic-write"],
          "hand-rolled-atomic-write flags rename and renameat")
    check(rules("    public func rename(_ id: String, title: String) throws -> LivePage {").isEmpty
          && rules("        let page = try store.rename(id, title: title)").isEmpty
          && rules("        if renamex_np(temporary.path, file.path, UInt32(RENAME_SWAP)) == 0 { return .swapped }").isEmpty
          && rules("        guard rename(temporary, file.path) == 0 else {", path: "src/Sources/DarvisCore/ProtectedFile.swift").isEmpty,
          "hand-rolled-atomic-write leaves a method named rename, renamex_np and ProtectedFile itself alone")
    check(rules(#"        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()"#) == ["inline-hex"]
          && rules(#"        let hex = digest.map { String(format: "%02X", $0) }.joined()"#) == ["inline-hex"], "inline-hex flags a hand-made hex loop")
    check(rules(##"        return String(format: "#%02X%02X%02X", r, g, b)"##).isEmpty && rules("        data.sha256Hex").isEmpty,
          "inline-hex leaves a colour string and Data.sha256Hex alone")
    check(rules("        let deadline = Date().addingTimeInterval(25)") == ["wallclock-deadline"], "wallclock-deadline flags a Date() deadline")
    check(rules("            guard Date() < deadline else { break }") == ["wallclock-deadline"]
          && rules("              approval.expiresAt > Date() else { return }") == ["wallclock-deadline"],
          "wallclock-deadline flags a comparison with Date()")
    check(rules("            let left = deadline.timeIntervalSinceNow") == ["wallclock-deadline"], "wallclock-deadline flags timeIntervalSinceNow")
    check(rules("        let deadline = Deadline(seconds: 25)").isEmpty && rules("        while !deadline.expired {").isEmpty
          && rules("    public var now: @Sendable () -> Date = { Date() }").isEmpty, "wallclock-deadline leaves Deadline and a Date clock alone")
    check(rules("        let end = Date().addingTimeInterval(5)", path: "src/Sources/DarvisSelfTest/X.swift").isEmpty,
          "wallclock-deadline leaves the selftest alone")
    check(rules("        if let failedAt, Date().timeIntervalSince(failedAt) < 60 { return }") == ["wallclock-deadline"]
          && rules("        guard lock.lock(before: Date(timeIntervalSinceNow: 2)) else { return }") == ["wallclock-deadline"],
          "wallclock-deadline flags an elapsed comparison and Date(timeIntervalSinceNow:)")
    check(rules("        let ms = Int(Date().timeIntervalSince(started) * 1000)").isEmpty, "wallclock-deadline leaves a logged elapsed time alone")
    check(rules(#"        print("wait until Date() < deadline, then \"go\"")"#).isEmpty
          && rules(#"        let s = "a"; while Date() < end { }"#) == ["wallclock-deadline"],
          "a shape inside a string literal is not code; the same shape after one is")
    check(rules(#"        print("stdout: \(pipe.fileHandleForReading.readDataToEndOfFile())")"#) == ["unbounded-child-wait"],
          "unbounded-child-wait still sees a read inside an interpolation")
    check(rules(#"        print("left: \(Date() < deadline)")"#) == ["wallclock-deadline"],
          "wallclock-deadline sees code inside an interpolation")
    check(rules("        while Date().timeIntervalSince(started()) < 60 { tick() }") == ["wallclock-deadline"],
          "wallclock-deadline flags an elapsed comparison whose argument has parentheses")
    check(rules(##"        print(#"wait until "Date() < deadline" is false"#)"##).isEmpty
          && rules(##"        print(#"at \#(Date() < end)"#)"##) == ["wallclock-deadline"],
          "a raw string's text is not code; its interpolation is")
    check(rules(#"        return ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/ssh"),"#) == ["ssh-outside-builder"]
          && rules("            arguments: ChildProcess.sshOptions(connectTimeout: 4) + [host, script],") == ["ssh-outside-builder"]
          && rules(#"        arguments = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host]"#) == ["ssh-outside-builder"],
          "ssh-outside-builder flags an ssh line built by hand")
    let studioSSH = "src/Sources/DarvisHost/StudioSSH.swift"
    check(rules(#"        return .init(executable: URL(fileURLWithPath: Self.ssh), arguments: options + ["--", host, line],"#, path: studioSSH)
            == ["ssh-outside-builder"]
          && rules(#"        ["-T", "-x", "-a"] + ChildProcess.sshOptions(connectTimeout: 5)"#, path: studioSSH) == ["ssh-outside-builder"]
          && rules(#"               "-o", "ControlMaster=auto", "-o", "ControlPersist=120", "-S", controlPath, "-o", "LogLevel=ERROR"]"#,
                   path: studioSSH) == ["ssh-outside-builder"],
          "ssh-outside-builder flags SSHRemote's old hand-built argv in StudioSSH.swift")
    check(rules("        SSHCommand.arguments(host: host, remote: [line], connectTimeout: 5, noTTY: true, keepAlive: true, controlPath: controlPath)",
                path: studioSSH).isEmpty
          && rules(#"        await value(folder, ["add", "-A", "--", ":/"], index: index, writes: writes) != nil,"#).isEmpty,
          "ssh-outside-builder leaves SSHRemote's SSHCommand call and a git `--` alone")
    check(rules(#"    public static let path = "/usr/bin/ssh""#, path: "src/Sources/DarvisCore/SSHCommand.swift").isEmpty
          && rules("        SSHCommand.command(host: sshHost, remote: [script], connectTimeout: 4, environment: env, input: Data())").isEmpty
          && rules(#"        scheme == "ssh" && url.user == nil"#).isEmpty, "ssh-outside-builder leaves SSHCommand and its callers alone")
    check(rules(##"        let name = #"(?i)(?:password|passwd|비밀번호|인증키)"#"##) == ["secret-regex-outside-filter"]
          && rules(##"            (#"\b(?:sk|ghp|github_pat|xox[abpr]|AKIA)[-_A-Za-z0-9]{6,}"#, "<키>"),"##) == ["secret-regex-outside-filter"],
          "secret-regex-outside-filter flags a secret pattern outside SecretText")
    check(rules(##"    private static let base64Run = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/]+=*"#)"##,
                path: "src/Sources/DarvisCore/CallRecap.swift") == ["secret-regex-outside-filter"]
          && rules(##"        if CallRecap.holdsSecret(summary) || summary.range(of: #"[A-Za-z0-9_+/=\-]{8,}…$"#, options: .regularExpression) != nil {"##,
                   path: "src/Sources/DarvisCore/CallJobs.swift") == ["secret-regex-outside-filter"],
          "secret-regex-outside-filter flags CallRecap's base64 run and CallJobs' cut-key tail")
    check(rules(##"    package static let keyNamePattern = #"(?i)key|passw(or)?d"#"##, path: "src/Sources/DarvisCore/SecretText.swift").isEmpty
          && rules(#"        Text("비밀번호를 입력하세요")"#).isEmpty
          && rules("        let regex = try! NSRegularExpression(pattern: SecretText.keyNamePattern)").isEmpty,
          "secret-regex-outside-filter leaves SecretText, plain UI text and uses of SecretText alone")
    oneHomeCheck(check)
    let oldName = "has" + "Estate"
    check(rules("        guard DarvisProfile.\(oldName) else { return nil }") == ["second-guest-predicate"]
          && rules("    public static var \(oldName): Bool { !isGuest }") == ["second-guest-predicate"],
          "second-guest-predicate flags the old name for !isGuest")
    check(rules("        guard !DarvisProfile.isGuest else { return nil }").isEmpty
          && rules(#"        guard DarvisProfile.allowsEstate("board") else { return }"#).isEmpty,
          "second-guest-predicate leaves isGuest and allowsEstate alone")
    try deadlineCheck(check)

    let baseline = "silent-write\tsrc/Sources/A/Old.swift\ttry? data.write(to: url)\n"
    try withPatternTree { root in
        try writeFixture(root, "src/Sources/A/Old.swift", "try? data.write(to: url)\n")
        try writeFixture(root, "src/Sources/A/New.swift", "func f() {\n    try? data.write(to: url)\n}\n")
        let result = try PatternGuard.evaluate(repo: root, baselineText: baseline)
        check(result.new.map { "\($0.path):\($0.line)" } == ["src/Sources/A/New.swift:2"], "a new occurrence fails; the baselined one passes")
        check(result.stale.isEmpty, "nothing is stale while the baselined line is still there")
    }
    try withPatternTree { root in
        try writeFixture(root, "src/Sources/A/Old.swift", "try data.write(to: url)\n")
        let result = try PatternGuard.evaluate(repo: root, baselineText: baseline)
        check(result.new.isEmpty && result.stale.count == 1, "a fixed line with its baseline entry left behind fails")
    }

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
    let baselineText = try String(contentsOf: repo.appendingPathComponent("pattern-guard-baseline.tsv"), encoding: .utf8)
    let result = try PatternGuard.evaluate(repo: repo, baselineText: baselineText)
    for hit in result.new {
        failures += 1
        print("FAIL: pattern guard \(hit.rule.rawValue): \(hit.path):\(hit.line) \(hit.text) — \(hit.rule.advice)")
    }
    for line in result.stale {
        failures += 1
        print("FAIL: pattern guard: baseline line no longer matches (fixed? remove it from pattern-guard-baseline.tsv): \(line)")
    }
    fflush(stdout)
    guard failures == 0 else { throw CheckError.failed("pattern guard: \(failures) failed") }
    print("pattern guard: \(result.baselined) baseline occurrences, no new ones")
    print("DARVIS_PATTERN_GUARD_OK")
}

enum PatternGuard {
    enum Rule: String, CaseIterable {
        case readAsMissing = "read-as-missing", silentWrite = "silent-write", unboundedChildWait = "unbounded-child-wait"
        case rawProcessSpawn = "raw-process-spawn", wallclockDeadline = "wallclock-deadline"
        case handRolledAtomicWrite = "hand-rolled-atomic-write", inlineHex = "inline-hex"
        case sshOutsideBuilder = "ssh-outside-builder", secretRegexOutsideFilter = "secret-regex-outside-filter"
        case secondGuestPredicate = "second-guest-predicate"

        var pattern: String {
            switch self {
            case .readAsMissing: return #"guard\s+FileManager\.default\.fileExists\(atPath:\s*[A-Za-z_][A-Za-z0-9_.]*\)\s*else\s*\{"#
            case .silentWrite: return #"try\?\s+[^=]*\.(write\((to|contentsOf|from)|save\(|replace\()"#
            case .unboundedChildWait: return #"\b(readDataToEndOfFile|readToEnd|waitUntilExit)\(\)"#
            case .rawProcessSpawn: return #"\bProcess\(\)|\bposix_spawnp?\("#
            case .handRolledAtomicWrite: return #"(?<![\w.])(?<!func )rename(?:at)?\("#
            case .inlineHex: return #"\"%02[xX]\",\s*\$0"#
            case .wallclockDeadline:
                return #"\bDate\(\)\.addingTimeInterval\(|\.timeIntervalSinceNow\b|\bDate\(timeIntervalSinceNow:|\bDate\(\)\s*[<>]|(?<!-)[<>]=?\s*Date\(\)|\bDate\(\)\.timeIntervalSince\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\s*[<>]"#
            case .sshOutsideBuilder:
                return #""/usr/bin/ssh"|\bsshOptions\(|ConnectTimeout=|StrictHostKeyChecking|"ssh"\s*[,\]]|ControlMaster=|"--"\s*,\s*host\b"#
            case .secretRegexOutsideFilter:
                return #"(?i)passw|\bpwd\b|\bghp|github_pat|\bxox|\bAKIA|api\[|apikey|private\[|비밀\S{0,4}번호|인증키|시크릿|\bbearer\b|\[A-Za-z0-9\+/\]|\{\d+,\}…"#
            case .secondGuestPredicate: return #"\bhas[E]state\b"#
            }
        }

        var advice: String {
            switch self {
            case .readAsMissing: return "read the file and treat only ENOENT as missing; any other failure is unavailable and save refuses (TextGrabHistory.load)"
            case .silentWrite: return "use try in do/catch and surface the failure through the component's error state"
            case .unboundedChildWait: return "run the child through ChildProcess (spawn / executeLocal with a timeout)"
            case .rawProcessSpawn: return "start the child through ChildProcess.spawn (a deadline, stop and reap) or ProcessGroup"
            case .handRolledAtomicWrite: return "replace a file with ProtectedFile.replace (temporary file, fsync, rename, permissions, protection class)"
            case .inlineHex: return "use Data.hex or Data.sha256Hex (DarvisCore/DataHex.swift)"
            case .wallclockDeadline: return "time an in-process wait with Deadline (ContinuousClock); a stored, shown or shared cutoff says so with pattern-ok"
            case .sshOutsideBuilder: return "build the ssh call with SSHCommand (DarvisCore/SSHCommand.swift) or SSHRemote"
            case .secretRegexOutsideFilter: return "put the secret pattern in SecretText (DarvisCore/SecretText.swift) and use it from there"
            case .secondGuestPredicate: return "guest build = no estate: write !DarvisProfile.isGuest, or DarvisProfile.allowsEstate(_:) before contacting an estate service"
            }
        }

        func applies(to path: String?) -> Bool {
            guard let path else { return true }
            switch self {
            case .rawProcessSpawn:
                return !path.hasPrefix("src/Sources/DarvisSelfTest/")
                    && !["src/Sources/DarvisCore/ChildProcess.swift", "src/Sources/DarvisHost/ProcessGroup.swift"].contains(path)
            case .wallclockDeadline: return !path.hasPrefix("src/Sources/DarvisSelfTest/")
            case .handRolledAtomicWrite:
                return !path.hasPrefix("src/Sources/DarvisSelfTest/") && path != "src/Sources/DarvisCore/ProtectedFile.swift"
            case .sshOutsideBuilder:
                return !path.hasPrefix("src/Sources/DarvisSelfTest/")
                    && !["src/Sources/DarvisCore/SSHCommand.swift", "src/Sources/DarvisCore/ChildProcess.swift"].contains(path)
            case .secretRegexOutsideFilter:
                return !path.hasPrefix("src/Sources/DarvisSelfTest/") && path != "src/Sources/DarvisCore/SecretText.swift"
            default: return true
            }
        }

        var regex: NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    }

    struct Hit {
        let rule: Rule
        let path: String
        let line: Int
        let text: String
        var baselineLine: String { "\(rule.rawValue)\t\(path)\t\(text)" }
    }

    struct Result {
        let new: [Hit]
        let stale: [String]
        let baselined: Int
    }

    static let ownFile = "src/Sources/DarvisSelfTest/PatternGuardCheck.swift"
    private static let compiled = Rule.allCases.map { ($0, $0.regex) }

    static func rules(line: String, path: String? = nil) -> [Rule] {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.isEmpty || code.hasPrefix("//") || code.contains("// pattern-ok:") { return [] }
        var matched: [Rule] = []
        var bare: String?
        for (rule, regex) in compiled {
            guard rule.applies(to: path) else { continue }
            switch rule {
            case .readAsMissing:
                guard code.contains("fileExists(") else { continue }
            case .silentWrite:
                guard code.contains("try?") else { continue }
            case .unboundedChildWait:
                guard code.contains("()") && (code.contains("readDataToEndOfFile") || code.contains("readToEnd") || code.contains("waitUntilExit")) else { continue }
            case .rawProcessSpawn:
                guard code.contains("Process()") || code.contains("posix_spawn") else { continue }
            case .wallclockDeadline:
                guard code.contains("Date(") || code.contains("timeIntervalSinceNow") else { continue }
            case .handRolledAtomicWrite:
                guard code.contains("rename") else { continue }
            case .inlineHex:
                guard code.contains("%02") else { continue }
            case .sshOutsideBuilder:
                guard code.contains("ssh") || code.contains("ConnectTimeout") || code.contains("StrictHostKey")
                        || code.contains("ControlMaster") || code.contains(#""--""#) else { continue }
            case .secretRegexOutsideFilter:
                guard code.contains("#\"") || code.contains("regularExpression") || code.contains("NSRegularExpression") else { continue }
            case .secondGuestPredicate:
                guard code.contains("has" + "Estate") else { continue }
            }
            let text: String
            if rule == .wallclockDeadline {
                let stripped = bare ?? (code.utf8.contains(0x22) ? withoutLiteralText(code) : code)
                bare = stripped
                text = stripped
            } else {
                text = code
            }
            if regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
                matched.append(rule)
            }
        }
        return matched
    }

    static func withoutLiteralText(_ line: String) -> String {
        guard line.utf8.contains(0x22) else { return line }
        let chars = Array(line)
        func matchesToken(_ token: [Character], at index: Int) -> Bool {
            guard index + token.count <= chars.count else { return false }
            for offset in 0..<token.count where chars[index + offset] != token[offset] { return false }
            return true
        }
        var out = "", index = 0
        out.reserveCapacity(line.count)
        while index < chars.count {
            var hashes = 0
            while index + hashes < chars.count, chars[index + hashes] == "#" { hashes += 1 }
            guard index + hashes < chars.count, chars[index + hashes] == "\"" else { out.append(chars[index]); index += 1; continue }
            let marks = Array(repeating: Character("#"), count: hashes)
            let close: [Character] = ["\""] + marks
            let interpolation: [Character] = ["\\"] + marks + ["("]
            out.append("\"")
            index += hashes + 1
            while index < chars.count {
                if matchesToken(close, at: index) { index += close.count; break }
                if matchesToken(interpolation, at: index) {
                    index += interpolation.count
                    var depth = 1
                    out += "\\("
                    while index < chars.count {
                        if chars[index] == "(" { depth += 1 } else if chars[index] == ")" { depth -= 1 }
                        index += 1
                        if depth == 0 { break }
                        out.append(chars[index - 1])
                    }
                    out.append(")")
                    continue
                }
                index += hashes == 0 && chars[index] == "\\" ? 2 : 1
            }
            out.append("\"")
        }
        return out
    }

    static func scan(repo: URL) throws -> [Hit] {
        let sources = repo.appendingPathComponent("src/Sources", isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            throw CheckError.failed("pattern guard: cannot read \(sources.path)")
        }
        let prefix = repo.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        var files: [(URL, String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(prefix) else { continue }
            let path = String(full.dropFirst(prefix.count))
            if path != ownFile { files.append((url, path)) }
        }
        let ordered = files.sorted(by: { $0.1 < $1.1 })
        let lock = NSLock()
        var perFile = [[Hit]](repeating: [], count: ordered.count)
        var firstError: Error?
        DispatchQueue.concurrentPerform(iterations: ordered.count) { fileIndex in
            let (url, path) = ordered[fileIndex]
            do {
                let source = try String(contentsOf: url, encoding: .utf8)
                var local: [Hit] = []
                for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let s = String(line)
                    for rule in rules(line: s, path: path) {
                        local.append(Hit(rule: rule, path: path, line: index + 1, text: s.trimmingCharacters(in: .whitespaces)))
                    }
                }
                if !local.isEmpty { lock.withLock { perFile[fileIndex] = local } }
            } catch {
                lock.withLock { if firstError == nil { firstError = error } }
            }
        }
        if let firstError { throw firstError }
        return perFile.flatMap { $0 }
    }

    static func evaluate(repo: URL, baselineText: String) throws -> Result {
        var allowed: [String: Int] = [:]
        for line in baselineText.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#") {
            allowed[String(line), default: 0] += 1
        }
        let hits = try scan(repo: repo)
        var seen: [String: Int] = [:]
        var new: [Hit] = []
        for hit in hits {
            seen[hit.baselineLine, default: 0] += 1
            if seen[hit.baselineLine]! > allowed[hit.baselineLine, default: 0] { new.append(hit) }
        }
        let stale = allowed.flatMap { line, count in Array(repeating: line, count: max(0, count - seen[line, default: 0])) }.sorted()
        return Result(new: new, stale: stale, baselined: hits.count - new.count)
    }
}

private func deadlineCheck(_ check: (Bool, String) -> Void) throws {
    final class Clock: @unchecked Sendable {
        let base = ContinuousClock.now
        private let lock = NSLock()
        private var offset = Duration.zero
        var now: ContinuousClock.Instant { lock.withLock { base.advanced(by: offset) } }
        func advance(_ by: Duration) { lock.withLock { offset += by } }
    }
    let clock = Clock()
    let deadline = Deadline(after: .seconds(2), now: { clock.now })
    check(!deadline.expired && deadline.remaining == .seconds(2), "Deadline: not expired, 2 s left at the start")
    clock.advance(.milliseconds(1500))
    check(!deadline.expired && deadline.remaining == .milliseconds(500), "Deadline: 0.5 s left after 1.5 s")
    check(deadline.capped(at: .milliseconds(100)).remaining == .milliseconds(100)
          && deadline.capped(at: .seconds(3)).remaining == .milliseconds(500), "Deadline: capped takes the earlier end")
    clock.advance(.milliseconds(500))
    check(deadline.expired && deadline.remaining == .zero, "Deadline: expired after its interval")
    clock.advance(.seconds(3))
    check(deadline.remaining == .zero && deadline.remainingSeconds == 0, "Deadline: time left never goes negative")
    let ticking = Clock()
    let short = Deadline(after: .seconds(2), now: { defer { ticking.advance(.seconds(1)) }; return ticking.now })
    check(short.capped(at: .seconds(5)).instant <= short.instant, "Deadline: capped never ends later than the original")
    let asleep = Clock()
    let childDeadline = Deadline(after: .seconds(10), now: { asleep.now })
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { asleep.advance(.seconds(30)) }
    let started = ContinuousClock.now
    let done = ChildProcess.wait(on: DispatchSemaphore(value: 0), until: childDeadline, step: .milliseconds(100)) { false }
    let waited = ContinuousClock.now - started
    check(!done && waited < .milliseconds(600), "ChildProcess.wait: a timeout that passed during sleep ends within a step (\(waited))")
    let event = DispatchSemaphore(value: 0), finished = Clock()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { finished.advance(.seconds(1)); event.signal() }
    let signalled = ContinuousClock.now
    check(ChildProcess.wait(on: event, until: Deadline(after: .seconds(5)), step: .seconds(5)) { finished.now > finished.base }
          && ContinuousClock.now - signalled < .seconds(1), "ChildProcess.wait: a signal ends the wait at once")
    let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../DarvisCore/Deadline.swift").standardized, encoding: .utf8)
    let body = source.components(separatedBy: "public struct Deadline").dropFirst().joined()
        .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    check(!body.isEmpty && !body.contains("Date") && body.contains("ContinuousClock"), "Deadline: the type never reads Date")
}

private func withPatternTree(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("darvis-pattern-guard-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

private func writeFixture(_ root: URL, _ path: String, _ text: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}
