import Foundation
import DarvisCore

func invariantSequences<T>(_ alphabet: [T], depth: Int) -> [[T]] {
    var all: [[T]] = []
    var layer: [[T]] = [[]]
    for _ in 0..<depth {
        layer = layer.flatMap { prefix in alphabet.map { prefix + [$0] } }
        all += layer
    }
    return all
}

func requireAll(_ label: String, _ cases: Int, _ firstFailure: String?) throws {
    if let firstFailure { throw CheckError.failed("\(label): counterexample \(firstFailure)") }
    print("PASS: \(label) (\(cases) cases)")
}

func invariantsCheck() async throws {
    if let index = CommandLine.arguments.firstIndex(of: "--trap"), CommandLine.arguments.count > index + 1 {
        try invariantTrapChild(CommandLine.arguments[index + 1]); return
    }
    try taskStatusInvariants()
    try taskIndexInvariants()
    try taskOrderInvariants()
    try secretTextInvariants()
    try ipv4Invariants()
    try pairingInvariants()
    try shellAndTerminalInvariants()
    try deadlineInvariants()
    try await onceInvariants()
    try eventInboxInvariants()
    try eventInboxFailureScenario()
    try knownCounterexamples()
    try await taskStoreInvariants()
    try await invariantTraps()
    try await deepInvariantsCheck()
    print("DARVIS_INVARIANTS_OK")
}

private let allKinds: [TaskKind] = [.launchApp, .appControl, .calculate, .browser, .readPage, .readChromeTab, .research, .codex,
                                    .claude, .conversation, .mission, .workPlan, .acp]

private func taskStatusInvariants() throws {
    var failure: String?
    var cases = 0
    let terminal: Set<TaskStatus> = [.cancelled, .completed, .failed, .unknown]
    let single: [TaskFlags] = [.queued, .running, .awaitingInput, .awaitingApproval, .cancelling, .terminal]
    for status in TaskStatus.allCases {
        if status.isTerminal != terminal.contains(status) { failure = failure ?? "isTerminal \(status)" }
        let decoded = try JSONDecoder().decode(TaskStatus.self, from: JSONEncoder().encode(status))
        if decoded != status { failure = failure ?? "codable \(status)" }
        let state = LocalAsk.TaskState(id: UUID(), status: status)
        if state.needsPerson != (status == .awaitingInput || status == .awaitingApproval) { failure = failure ?? "needsPerson \(status)" }
        for kind in allKinds {
            for approval in [false, true] {
                for input in [false, true] {
                    cases += 1
                    let flags = TaskFlags(status: status, kind: kind, hasApproval: approval, hasInput: input)
                    if single.filter(flags.contains).count != 1 { failure = failure ?? "one status bit \(status)" }
                    if flags.contains(.terminal) != status.isTerminal { failure = failure ?? "terminal bit \(status)" }
                    if flags.showsApproval != (status == .awaitingApproval && approval) { failure = failure ?? "showsApproval \(status) \(approval)" }
                    if flags.showsInput != (status == .awaitingInput && input) { failure = failure ?? "showsInput \(status) \(input)" }
                    if flags.contains(.codingAgent) != kind.isCodingAgent { failure = failure ?? "coding bit \(kind)" }
                }
            }
        }
    }
    let titles = TaskStatus.allCases.map(\.title)
    if Set(titles).count != titles.count || titles.contains(where: \.isEmpty) { failure = failure ?? "titles not distinct" }
    try requireAll("status: isTerminal, the flag column, needsPerson and Codable agree for every status, kind and pending pair", cases, failure)
}

private let indexIDs: [UUID] = (0..<6).map { n in
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(n * (n % 2 == 0 ? 1 : 40))))
}

private func taskIndexInvariants() throws {
    var failure: String?
    let absent = UUID(uuid: (9, 9, 9, 9, 9, 9, 0x49, 9, 0x89, 9, 9, 9, 9, 9, 9, 9))
    let lists = [[]] + invariantSequences(indexIDs, depth: 5)
    for list in lists {
        for firstWins in [true, false] {
            let index = TaskIndex(list, firstWins: firstWins)
            for id in indexIDs + [absent] {
                let expected = firstWins ? list.firstIndex(of: id) : list.lastIndex(of: id)
                if index.position(of: id) != expected || index.contains(id) != (expected != nil) {
                    failure = failure ?? "\(list.map { indexIDs.firstIndex(of: $0)! }) firstWins=\(firstWins)"
                }
            }
        }
    }
    try requireAll("TaskIndex.position equals firstIndex/lastIndex for every list of up to 5 of 6 colliding ids", lists.count * 2, failure)
}

private func taskOrderInvariants() throws {
    var failure: String?
    let values: [Double] = [0, -0.0, 1, 2, .infinity]
    let keyLists = [[]] + invariantSequences(values, depth: 5)
    for keys in keyLists {
        let items = Array(keys.indices)
        var reference: [Int] = []
        for item in items {
            let at = reference.firstIndex { keys[item] < keys[$0] } ?? reference.count
            reference.insert(item, at: at)
        }
        if TaskOrder.ordered(items, keys: keys) != reference { failure = failure ?? "\(keys)" }
    }
    var nanFailure: String?
    for keys in invariantSequences([0, 1, Double.nan], depth: 5) {
        let ordered = TaskOrder.ordered(Array(keys.indices), keys: keys)
        if ordered.sorted() != Array(keys.indices) { nanFailure = nanFailure ?? "\(keys)" }
    }
    try requireAll("TaskOrder.ordered equals a stable sort for every key list of up to 5 of {0,-0,1,2,inf}", keyLists.count, failure)
    try requireAll("TaskOrder.ordered keeps every item exactly once even with NaN keys", 363, nanFailure)
}

private func secretTextInvariants() throws {
    let tokens = ["password", "=", ":", " ", "\n", "'", "\"", "Abc123!xyz", "sk-", "abcdefghijklmnop", "://", "@", "Bearer ", "\\",
                  "token", "--token", "-----BEGIN RSA " + "PRIVATE KEY-----", "%3A%2F%2F", "%40", "eyJabcd.efgh.ijkl", SecretText.mark, "비밀번호는 "]
    var texts = invariantSequences(tokens, depth: 3).map { $0.joined() }
    let small = ["password", "=", " ", "'", "Abc123!xyz", "--token", "\n", SecretText.mark]
    texts += invariantSequences(small, depth: 4).filter { $0.count == 4 }.map { $0.joined() }
    var leftover: String?, scrubTwice: String?, commandTwice: String?, untouched: String?, codingSend: String?, strict: String?
    for text in texts {
        let redacted = SecretText.redact(text)
        if SecretText.containsCredentials(redacted.text) { leftover = leftover ?? text.debugDescription }
        if redacted.removed == 0, redacted.text != text { untouched = untouched ?? text.debugDescription }
        let scrubbed = SecretText.scrub(text)
        if SecretText.scrub(scrubbed) != scrubbed { scrubTwice = scrubTwice ?? text.debugDescription }
        let command = SecretText.scrubCommand(text)
        if SecretText.scrubCommand(command) != command { commandTwice = commandTwice ?? text.debugDescription }
        let secret = SecretText.isSecret(text)
        if secret, !SecretText.refusesCodingSend(text) { codingSend = codingSend ?? text.debugDescription }
        if secret, !SecretText.Strict.trips(text) { strict = strict ?? text.debugDescription }
    }
    let mark = SecretText.mark
    try require(!SecretText.containsCredentials(mark) && SecretText.redact(mark).removed == 0 && SecretText.scrub(mark) == mark
                && SecretText.scrubCommand(mark) == mark, "secret: the mark itself is never a credential")
    try requireAll("secret: redact leaves no credential match", texts.count, leftover)
    try requireAll("secret: redact with nothing removed returns the text unchanged", texts.count, untouched)
    try requireAll("secret: scrub is idempotent", texts.count, scrubTwice)
    try requireAll("secret: scrubCommand is idempotent", texts.count, commandTwice)
    try requireAll("secret: every isSecret text is refused for a coding send", texts.count, codingSend)
    try requireAll("secret: every isSecret text trips the phone's strict gate", texts.count, strict)
}

private func ipv4Invariants() throws {
    let alphabet = Array("0123456789a-+ ").map(String.init)
    let parts = invariantSequences(alphabet, depth: 3).map { $0.joined() } + ["", "0000", "1234"]
    var failure: String?
    for part in parts {
        let digits = (1...3).contains(part.count) && part.allSatisfy { ("0"..."9").contains($0) }
        let value = digits ? Int(part)! : 999
        for leadingZeros in [true, false] {
            let valid = digits && value <= 255 && (leadingZeros || part.count == 1 || part.first != "0")
            for host in ["\(part).0.0.0", "1.2.3.\(part)"] {
                let octets = IPv4.octets(host, leadingZeros: leadingZeros)
                if (octets != nil) != valid { failure = failure ?? "\(host) leadingZeros=\(leadingZeros)" }
                if let octets, octets.count != 4 { failure = failure ?? "count \(host)" }
            }
        }
    }
    try requireAll("IPv4.octets accepts a part exactly when it is 1-3 ASCII digits up to 255 (no leading zero when refused)", parts.count * 4, failure)
    var trip: String?
    for a in 0...255 { for b in 0...255 {
        let octets = IPv4.octets("\(a).\(b).\(255 - a).\(255 - b)", leadingZeros: false)
        if octets != [UInt8(a), UInt8(b), UInt8(255 - a), UInt8(255 - b)] { trip = trip ?? "\(a).\(b)" }
        let first = [UInt8(a), UInt8(b), 0, 0]
        let cgnat = a == 100 && (64...127).contains(b)
        let isPrivate = a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || cgnat
        if IPv4.isCGNAT(first) != cgnat || IPv4.isPrivate(first) != isPrivate || IPv4.isLoopback(first) != (a == 127) { trip = trip ?? "range \(a).\(b)" }
    } }
    try requireAll("IPv4: octets round-trips and the private, CGNAT and loopback ranges match their CIDR blocks", 65_536, trip)
}

private func pairingInvariants() throws {
    let secrets = [Data(repeating: 0xA5, count: 32), Data((0..<32).map { UInt8($0 * 7 % 256) })]
    var failure: String?
    var cases = 0
    for host in ["localhost", "a.local", "my-mac.local", "10.0.0.1", "192.168.1.20", "100.64.0.1", "127.0.0.1", "172.31.255.255"] {
        for port: UInt16 in [1, 80, 65_535] {
            for name in ["d", "맥북", String(repeating: "n", count: 100)] {
                for secret in secrets {
                    cases += 1
                    let endpoint = try PairingEndpoint(host: host, port: port, name: name, identity: UUID(), secret: secret)
                    let back = try PairingEndpoint(pairingCode: endpoint.pairingCode())
                    if back != endpoint || back.pushID != endpoint.pushID { failure = failure ?? "\(host):\(port) \(name)" }
                    let shown = endpoint.description + endpoint.debugDescription
                    if shown.contains(secret.base64EncodedString()) || shown.contains(host) { failure = failure ?? "description \(host)" }
                }
            }
        }
    }
    for host in ["8.8.8.8", "010.0.0.1", "", "-a.local", "a..local", "1.2.3", "256.0.0.1", "a.local.", "LOCALHOST "] {
        cases += 1
        if (try? PairingEndpoint(host: host, port: 1, name: "d", identity: UUID(), secret: secrets[0])) != nil { failure = failure ?? "accepted \(host)" }
    }
    if (try? PairingEndpoint(host: "localhost", port: 0, name: "d", identity: UUID(), secret: secrets[0])) != nil { failure = failure ?? "port 0" }
    try requireAll("pairing: a valid endpoint round-trips through its code with the same pushID, never shows its secret, and bad hosts refuse", cases, failure)
}

private func shellAndTerminalInvariants() throws {
    let pieces = ["a", " ", "'", "\"", "-", "$"]
    let inners = invariantSequences(pieces, depth: 3).map { $0.joined() }
    var failure: String?
    var cases = 0
    for shell in ["/bin/zsh", "/bin/bash", "/bin/sh", "zsh", "bash", "sh"] {
        for flag in ["-lc", "-c"] {
            for quote in ["'", "\""] {
                for inner in inners {
                    cases += 1
                    let wrapped = "\(shell) \(flag) \(quote)\(inner)\(quote)"
                    let expected = inner.contains(quote) ? wrapped : inner.trimmingCharacters(in: .whitespaces)
                    if ShellCommand.unwrapped(wrapped) != expected { failure = failure ?? wrapped }
                }
            }
        }
    }
    for inner in inners where ShellCommand.unwrapped(inner) != inner { failure = failure ?? "bare \(inner)" }
    try requireAll("ShellCommand.unwrapped returns the inner text of every simple wrapper and leaves anything else unchanged", cases + inners.count, failure)

    var introduced: String?
    var folded: [UInt32] = []
    var scalars = 0
    for value in UInt32(0)...0x10FFFF {
        guard let scalar = Unicode.Scalar(value) else { continue }
        scalars += 1
        let text = "a" + String(Character(scalar)) + "b"
        let line = TerminalText.oneLine(text)
        let before = TerminalText.hasUnsafeCharacters(text), after = TerminalText.hasUnsafeCharacters(line)
        if after && !before { introduced = introduced ?? String(value, radix: 16) }
        if before && !after { folded.append(value) }
        if line.contains("\n") || TerminalText.oneLine(line) != line { introduced = introduced ?? "fold \(String(value, radix: 16))" }
    }
    try requireAll("TerminalText.oneLine never adds an unsafe character and is idempotent, over every Unicode scalar", scalars, introduced)
    try require(folded == [0x0B, 0x0C, 0x85, 0x2028, 0x2029], "TerminalText: exactly VT, FF, NEL, U+2028 and U+2029 lose their refusal when folded first")
}

private func deadlineInvariants() throws {
    let base = ContinuousClock.now
    let offset = Locked<Duration>(.zero)
    var failure: String?
    var cases = 0
    for interval in -2...2 {
        offset.mutate { $0 = .zero }
        let deadline = Deadline(after: .seconds(interval), now: { base + offset.value })
        for cap in -2...3 {
            for later in -3...3 {
                cases += 1
                offset.mutate { $0 = .seconds(later) }
                let remaining = deadline.remaining
                if remaining < .zero || deadline.remainingSeconds < 0 { failure = failure ?? "negative \(interval) \(later)" }
                if deadline.expired != (remaining == .zero) { failure = failure ?? "expired \(interval) \(later)" }
                let capped = deadline.capped(at: .seconds(cap))
                if capped.instant > deadline.instant || capped.instant > base + .seconds(later + cap) { failure = failure ?? "cap \(interval) \(cap) \(later)" }
            }
        }
    }
    try requireAll("Deadline: remaining is never negative, expired exactly at zero, and capped never moves the end later", cases, failure)
}

private func onceInvariants() async throws {
    var failure: String?
    for round in 0..<500 {
        let once = OnceClaim()
        let wins = Locked(0)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in if once.claim() { wins.mutate { $0 += 1 } } }
        if wins.value != 1 { failure = failure ?? "round \(round): \(wins.value) winners" }
    }
    try requireAll("OnceClaim: exactly one of 8 concurrent claims wins", 500, failure)
    var stray: String?
    for round in 0..<200 {
        let value = await withDeadline(.zero, fallback: -1) { round }
        if value != round && value != -1 { stray = stray ?? "round \(round): \(value)" }
    }
    try requireAll("withDeadline: every race of work and fallback returns one of the two, once", 200, stray)
}
