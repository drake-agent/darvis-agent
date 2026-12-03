import Foundation
import DarvisCore

public final class EstateProfile: @unchecked Sendable {
    public struct Slice: Sendable, Equatable {
        public let text: String
        public let digest: String
        public let compact: String
        public let headings: [String]
    }

    public static let enabledKey = "darvis.profile.enabled"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static let keptSections: Set<Int> = [1, 2, 3, 4, 7]
    public static let compactSections: [Int] = [1, 4]
    public static let maximumBytes = 12_000
    public static let compactBytes = 3_000
    public static let omitted = "…(생략)"

    public static let defaultEnabled: @Sendable () -> Bool = {
        enabledSetting.value()
    }

    public static let maximumFileBytes = 256 * 1024
    public static let firstLoadWait: TimeInterval = 0.05

    public typealias Reader = @Sendable (_ descriptor: Int32, _ limit: Int) -> Data?
    public static let descriptorReader: Reader = { descriptor, limit in
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < limit {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, min($0.count, limit - data.count)) }
            if count < 0 { if errno == EINTR { continue }; return nil }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }

    private let url: URL
    private let enabled: @Sendable () -> Bool
    private let recheck: TimeInterval
    private let now: @Sendable () -> Date
    private let reader: Reader
    private let log: ProcessLog?
    private let queue = DispatchQueue(label: "darvis.estate-profile", qos: .utility)
    private let loading = DispatchGroup()
    private let lock = NSLock()
    private var checkedAt: Date?
    private var signature: Signature?
    private var cached: Slice?
    private var knownAbsent = false
    private var missingSince: Date?
    private var loaded = false
    private var waitedOnce = false
    private var refreshing = false

    public init(url: URL, enabled: @escaping @Sendable () -> Bool = EstateProfile.defaultEnabled,
                recheck: TimeInterval = 60, now: @escaping @Sendable () -> Date = Date.init,
                reader: @escaping Reader = EstateProfile.descriptorReader, log: ProcessLog? = nil) {
        self.url = url; self.enabled = enabled; self.recheck = recheck; self.now = now; self.reader = reader; self.log = log
    }

    public func current() -> Slice? {
        if case .present(let slice) = profileState() { return slice }
        return nil
    }

    public func profileState() -> ProfileState {
        guard enabled(), !DarvisProfile.isGuest else { return .absent }
        let wait = lock.withLock { () -> Bool in
            startRefreshIfStale()
            defer { waitedOnce = true }
            return !loaded && !waitedOnce
        }
        if wait { _ = loading.wait(timeout: .now() + Self.firstLoadWait) }
        guard enabled(), !DarvisProfile.isGuest else { return .absent }
        return lock.withLock {
            if let cached { return .present(cached) }
            return knownAbsent ? .absent : .unavailable
        }
    }

    public func warm() {
        guard enabled(), !DarvisProfile.isGuest else { return }
        lock.withLock { startRefreshIfStale() }
    }

    @discardableResult public func waitForRefresh(timeout: TimeInterval = 5) -> Bool {
        loading.wait(timeout: .now() + timeout) == .success
    }

    @discardableResult public func reload(timeout: TimeInterval = 5) -> Bool {
        guard waitForRefresh(timeout: timeout) else { return false }
        lock.withLock { checkedAt = nil; startRefreshIfStale() }
        return waitForRefresh(timeout: timeout)
    }

    private func startRefreshIfStale() {
        let time = now()
        if refreshing { return }
        if let checkedAt, time.timeIntervalSince(checkedAt) < recheck { return }
        checkedAt = time
        refreshing = true
        loading.enter()
        let known = signature
        queue.async { [self] in
            let result = Self.load(url: url, known: known, reader: reader, log: log)
            lock.withLock {
                switch result {
                case .unchanged: missingSince = nil
                case .missing:
                    let since = missingSince ?? now()
                    missingSince = since
                    signature = nil
                    if cached != nil, now().timeIntervalSince(since) < Self.missingGrace {
                        checkedAt = nil
                    } else {
                        cached = nil; knownAbsent = true
                    }
                case .unavailable: signature = nil
                case .read(let newSignature, let slice): signature = newSignature; cached = slice; knownAbsent = slice == nil; missingSince = nil
                }
                loaded = true
                refreshing = false
            }
            loading.leave()
        }
    }

    public static let missingGrace: TimeInterval = 120

    private struct Signature: Equatable { let seconds: Int; let nanoseconds: Int; let size: Int; let inode: UInt64 }
    private enum LoadResult { case unchanged, missing, unavailable, read(Signature, Slice?) }

    private static func load(url: URL, known: Signature?, reader: Reader, log: ProcessLog?) -> LoadResult {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return [ENOENT, ENOTDIR].contains(errno) ? .missing : .unavailable }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .unavailable }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= Int64(maximumFileBytes) else { return .missing }
        let signature = Signature(seconds: Int(info.st_mtimespec.tv_sec), nanoseconds: Int(info.st_mtimespec.tv_nsec),
                                  size: Int(info.st_size), inode: UInt64(info.st_ino))
        if signature == known { return .unchanged }
        guard let data = reader(descriptor, maximumFileBytes + 1) else { return .unavailable }
        guard data.count <= maximumFileBytes, let text = String(data: data, encoding: .utf8) else { return .missing }
        if let refusal = refusal(text) { log?.append(refusal.message); return .read(signature, nil) }
        return .read(signature, slice(text))
    }

    public struct Refusal: Equatable, Sendable {
        public enum Rule: String, Sendable { case privateKeyMarker, credentialLine, valueOnNextLine, redactionPattern, htmlComment, oddLineBreak }
        public let rule: Rule
        public let line: Int
        public init(rule: Rule, line: Int) { self.rule = rule; self.line = line }
        public var message: String {
            switch rule {
            case .htmlComment: "about-me.md에 HTML 주석이 있어 프로필을 보내지 않았어요 (줄 \(line))"
            case .oddLineBreak: "about-me.md에 LF가 아닌 줄바꿈이 있어 프로필을 보내지 않았어요 (줄 \(line))"
            default: "about-me.md에 비밀값 같은 줄이 있어 프로필을 보내지 않았어요"
            }
        }
    }

    public static func refusal(_ text: String) -> Refusal? {
        let lines = rawLines(text)
        for (index, line) in lines.enumerated() {
            if line.unicodeScalars.contains(where: { ["\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"].contains($0) }) {
                return Refusal(rule: .oddLineBreak, line: index + 1)
            }
            if line.contains("<!--") || line.contains("-->") { return Refusal(rule: .htmlComment, line: index + 1) }
            if line.contains("-----BEGIN") { return Refusal(rule: .privateKeyMarker, line: index + 1) }
            for form in [line, plain(line)] {
                if SecretText.isSecret(form) { return Refusal(rule: .credentialLine, line: index + 1) }
                if valueFollows(form) { return Refusal(rule: .valueOnNextLine, line: index + 1) }
            }
        }
        let joined = lines.joined(separator: "\n")
        if let match = firstSecret(in: joined) ?? firstSecret(in: lines.map(plain).joined(separator: "\n")) {
            let before = (joined as NSString).substring(to: match.location)
            return Refusal(rule: .redactionPattern, line: before.components(separatedBy: "\n").count)
        }
        return nil
    }

    private static func plain(_ line: String) -> String {
        String(String.UnicodeScalarView(line.unicodeScalars.filter { !["*", "_", "`", "~"].contains($0) }))
    }

    private static func rawLines(_ text: String) -> [String] {
        let body = text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
        return body.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    public static func slice(_ text: String) -> Slice? {
        guard refusal(text) == nil else { return nil }
        let lines = rawLines(text)
        var sections = Self.sections(lines).filter { keptSections.contains($0.number) }
        for _ in 0..<10_000 {
            if removeFirstSecret(in: &sections, compact: false) || removeFirstSecret(in: &sections, compact: true) { continue }
            break
        }
        guard !sections.isEmpty else { return nil }
        let body = capped(bodyLines(sections), bytes: maximumBytes)
        let compact = compactSections.compactMap { number in sections.first { $0.number == number } }
            .map { capped(compactLines($0), bytes: (compactBytes - compactSections.count + 1) / compactSections.count) }
            .joined(separator: "\n")
        guard !body.isEmpty, firstSecret(in: body) == nil, firstSecret(in: compact) == nil else { return nil }
        guard refusal(body) == nil, refusal(compact) == nil else { return nil }
        let digest = Data(body.utf8).sha256Hex
        return Slice(text: body, digest: digest, compact: compact, headings: sections.map { $0.lines[0] })
    }

    private struct Section { let number: Int; var lines: [String] }

    private static func bodyLines(_ sections: [Section]) -> [String] { Array(sections.map(\.lines).joined(separator: [""])) }
    private static func compactLines(_ section: Section) -> [String] { section.lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }

    private static let secretExpressions = [SecretText.privateKeyExpression] + SecretText.expressions

    private static func firstSecret(in text: String) -> NSRange? {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return secretExpressions.compactMap { $0.firstMatch(in: text, range: range)?.range }.filter { $0.length > 0 }.min { $0.location < $1.location }
    }

    private static func removeFirstSecret(in sections: inout [Section], compact: Bool) -> Bool {
        var entries: [(section: Int, line: Int, start: Int, end: Int)] = []
        var text = ""
        var offset = 0
        func add(_ line: String, section: Int, index: Int) {
            if !text.isEmpty { text += "\n"; offset += 1 }
            let length = (line as NSString).length
            entries.append((section, index, offset, offset + length))
            text += line; offset += length
        }
        for (s, section) in sections.enumerated() {
            if compact {
                guard compactSections.contains(section.number) else { continue }
                for (i, line) in section.lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty { add(line, section: s, index: i) }
            } else {
                if s > 0 { add("", section: -1, index: -1) }
                for (i, line) in section.lines.enumerated() { add(line, section: s, index: i) }
            }
        }
        guard let match = firstSecret(in: text) else { return false }
        let touched = entries.filter { $0.section >= 0 && $0.start < match.location + max(match.length, 1) && $0.end >= match.location }
        guard !touched.isEmpty else { return false }
        let dropSections = Set(touched.filter { $0.line == 0 }.map(\.section))
        for s in Set(touched.map(\.section)).sorted(by: >) {
            if dropSections.contains(s) { sections.remove(at: s); continue }
            for i in touched.filter({ $0.section == s }).map(\.line).sorted(by: >) { sections[s].lines.remove(at: i) }
        }
        return true
    }

    private struct Fence { let marker: Character; let length: Int }

    private enum Mark { case body, endsSection, startsKept(Int) }

    private static func sections(_ lines: [String]) -> [Section] {
        var result: [Section] = []
        var current: Section?
        var fence: Fence?
        var fenceSection: Int?
        var inKeyBlock = false
        var dropNextValue = false
        var previousParagraph = false
        var lastAppended = false
        func endSection() {
            if let section = current { result.append(section) }
            current = nil
            previousParagraph = false
        }
        func keep(_ line: String) {
            lastAppended = false
            guard current != nil else { return }
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if dropNextValue && !blank { dropNextValue = false; return }
            if SecretText.isSecret(line) { return }
            if valueFollows(line) { dropNextValue = true; return }
            current?.lines.append(line)
            lastAppended = true
        }
        for line in lines {
            if inKeyBlock {
                if line.contains("-----END ") { inKeyBlock = false }
                continue
            }
            if line.contains("-----BEGIN ") {
                inKeyBlock = !line.contains("-----END ")
                previousParagraph = false
                continue
            }
            if let open = fence {
                if closesFence(line, open) { fence = nil; fenceSection = nil }
                keep(line)
                previousParagraph = false
                continue
            }
            let visible = line
            if let opened = opensFence(line) {
                fence = opened
                fenceSection = current == nil ? nil : result.count
                keep(line)
                previousParagraph = false
                continue
            }
            switch mark(visible) {
            case .startsKept(let number):
                endSection()
                if !SecretText.isSecret(visible) { current = Section(number: number, lines: [visible]) }
                dropNextValue = false
            case .endsSection:
                endSection()
                dropNextValue = false
            case .body:
                if previousParagraph, isSetextUnderline(visible) {
                    if lastAppended, current?.lines.count ?? 0 > 1 { current?.lines.removeLast() }
                    endSection()
                    continue
                }
                let blank = visible.trimmingCharacters(in: .whitespaces).isEmpty
                keep(visible)
                previousParagraph = !blank
            }
        }
        endSection()
        if fence != nil, let index = fenceSection, index < result.count { result.remove(at: index) }
        return result.map { section in
            var section = section
            while section.lines.count > 1, section.lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { section.lines.removeLast() }
            return section
        }
    }

    private static func mark(_ line: String) -> Mark {
        if let number = keptNumber(line) { return .startsKept(number) }
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return .body }
        let rest = line.dropFirst(indent)
        let hashes = rest.prefix { $0 == "#" }.count
        if hashes == 1 || hashes == 2 { return .endsSection }
        return .body
    }

    private static func keptNumber(_ line: String) -> Int? {
        let chars = Array(line)
        guard chars.count >= 5, chars[0] == "#", chars[1] == "#", chars[2] == " ",
              let digit = chars[3].wholeNumberValue, chars[3].isASCII, chars[4] == "." else { return nil }
        guard chars.count == 5 || chars[5] == " " || chars[5] == "\t" else { return nil }
        return keptSections.contains(digit) ? digit : nil
    }

    private static func isSetextUnderline(_ line: String) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return false }
        let rest = line.dropFirst(indent).trimmingCharacters(in: .whitespaces)
        guard let first = rest.first, first == "=" || first == "-" else { return false }
        return rest.allSatisfy { $0 == first }
    }

    private static let valueOnNextLine = try! NSRegularExpression(pattern: SecretText.valueOnNextLinePattern)
    private static func valueFollows(_ line: String) -> Bool {
        valueOnNextLine.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    private static func opensFence(_ line: String) -> Fence? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let marker = rest.first, marker == "`" || marker == "~" else { return nil }
        let length = rest.prefix { $0 == marker }.count
        guard length >= 3 else { return nil }
        if marker == "`" && rest.dropFirst(length).contains("`") { return nil }
        return Fence(marker: marker, length: length)
    }

    private static func closesFence(_ line: String, _ open: Fence) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return false }
        let rest = line.dropFirst(indent)
        let length = rest.prefix { $0 == open.marker }.count
        return length >= open.length && rest.dropFirst(length).allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func capped(_ lines: [String], bytes: Int) -> String {
        let whole = lines.joined(separator: "\n")
        guard whole.utf8.count > bytes else { return whole }
        let budget = bytes - omitted.utf8.count - 1
        var kept: [String] = []
        var used = 0
        for line in lines {
            let cost = line.utf8.count + (kept.isEmpty ? 0 : 1)
            guard used + cost <= budget else { break }
            kept.append(line); used += cost
        }
        return (kept + [omitted]).joined(separator: "\n")
    }

    public static let glossary = "profile = 사용자 본인이 정리한 자기 소개(사실·하루·목표·생각하는 방식·취향). 답의 말투와 판단, 먼저 제안할 것을 고를 때 기준으로 쓰되, 내용을 그대로 읽어 주거나 인용하지 마세요."

    public static func ds4Preamble(_ compact: String) -> String {
        "[사용자 프로필: 사용자 본인이 정리한 자기 소개다. 말투와 판단, 먼저 제안할 것을 고를 때 기준으로만 쓰고 그대로 읽어 주거나 인용하지 않는다.]\n" + compact + "\n[프로필 끝]\n\n"
    }
}
