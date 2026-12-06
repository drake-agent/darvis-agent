import Foundation
import CryptoKit

public struct TraceEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case wireOut = "wire.out", wireIn = "wire.in"
        case toolCall = "tool.call", toolResult = "tool.result"
        case agentStep = "agent.step"
        case acceptPersisted = "accept.persisted", acceptAck = "accept.ack"
        case status
        case generation
        case approvalAwait = "approval.await", approvalClaim = "approval.claim", approvalSent = "approval.sent"
        case approvalDispatch = "approval.dispatch"
        case approvalAuto = "approval.auto", approvalCleared = "approval.cleared"
        case cancel
        case truncated
        case timerFired = "timer.fired"
        case launch
        case steerClaim = "steer.claim"
        case inputAnswer = "input.answer"
    }

    public var v = 2
    public var seq: Int
    public var time: Date
    public var trace: UUID
    public var kind: Kind
    public var source: String
    public var generation: Int?
    public var status: String?
    public var approval: UUID?
    public var request: UUID?
    public var digest: String?
    public var expires: Date?
    public var project: String?
    public var name: String?
    public var text: String?
    public var ok: Bool?
    public var call: String?
    public var basis: String?
    public var stamp: String?
    public var spoken: Bool?
    public var wholeDraft: Bool?
    public var origin: String?
    public var standing: [String]?

    public init(seq: Int = 0, time: Date = Date(), trace: UUID, kind: Kind, source: String, generation: Int? = nil,
                status: String? = nil, approval: UUID? = nil, request: UUID? = nil, digest: String? = nil,
                expires: Date? = nil, project: String? = nil, name: String? = nil, text: String? = nil, ok: Bool? = nil,
                call: String? = nil, basis: String? = nil, stamp: String? = nil, spoken: Bool? = nil, wholeDraft: Bool? = nil,
                origin: String? = nil, standing: [String]? = nil) {
        self.seq = seq; self.time = time; self.trace = trace; self.kind = kind; self.source = source; self.project = project
        self.generation = generation; self.status = status; self.approval = approval; self.request = request
        self.digest = digest; self.expires = expires; self.name = name; self.text = text; self.ok = ok
        self.call = call; self.basis = basis; self.stamp = stamp; self.spoken = spoken; self.wholeDraft = wholeDraft
        self.origin = origin; self.standing = standing
    }

    var isWire: Bool { kind == .wireIn || kind == .wireOut }
}

public final class TraceRecorder: @unchecked Sendable {
    public static let enabledKey = "darvis.trace.enabled"
    public static let shared = TraceRecorder()

    public static let textLimit = 16_000
    public static let fileLimit = 8_000_000
    public static let keepFiles = 300
    public static let keepBytes = 200_000_000
    public static let keepRecent: TimeInterval = 3600
    public static let backlogLimit = 5_000

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "darvis.trace", qos: .utility)
    private let environmentOn = ProcessInfo.processInfo.environment["DARVIS_TRACE"] == "1"
    private var directoryOverride: URL?
    private var enabledOverride: Bool?
    private var seq = 0
    private var backlog = 0
    private var lossy: Set<UUID> = []
    private var full: Set<UUID> = []
    private var writes = 0
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public init() {}

    public static func isolateForTesting(in folder: URL) {
        isolation.withLock { isolatedFolder = folder }
    }

    private static let isolation = NSLock()
    nonisolated(unsafe) private static var isolatedFolder: URL?
    private static var isolated: URL? { isolation.withLock { isolatedFolder } }

    public func configure(directory: URL?, enabled: Bool?) {
        flush()
        lock.withLock { directoryOverride = directory; enabledOverride = enabled; lossy.removeAll() }
        queue.sync { full.removeAll() }
    }

    public var isEnabled: Bool {
        lock.withLock { enabledOverride }
            ?? (Self.isolated == nil && (environmentOn || UserDefaults.standard.bool(forKey: Self.enabledKey)))
    }

    public var directory: URL {
        lock.withLock { directoryOverride } ?? Self.isolated ?? Self.defaultDirectory
    }

    public static var defaultDirectory: URL { DarvisProfile.supportDirectory.appendingPathComponent("traces", isDirectory: true) }

    public func file(for trace: UUID) -> URL { directory.appendingPathComponent("\(trace.uuidString).jsonl") }

    public func flush() { queue.sync {} }

    public func record(_ make: @autoclosure () -> TraceEvent) {
        guard isEnabled else { return }
        var event = make()
        var marker: TraceEvent?
        let folder: URL
        let isolated = Self.isolated
        lock.lock()
        folder = directoryOverride ?? isolated ?? Self.defaultDirectory
        if event.isWire, backlog >= Self.backlogLimit {
            if lossy.insert(event.trace).inserted {
                seq += 1
                marker = TraceEvent(seq: seq, trace: event.trace, kind: .truncated, source: event.source,
                                    text: "wire lines dropped: the trace writer fell behind")
                backlog += 1
            }
            lock.unlock()
            guard let marker else { return }
            queue.async { self.write(marker, to: folder) }
            return
        }
        seq += 1
        event.seq = seq
        backlog += 1
        lock.unlock()
        queue.async { self.write(event, to: folder) }
    }

    public static func read(_ file: URL) throws -> (events: [TraceEvent], skipped: Int) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var events: [TraceEvent] = []
        var skipped = 0
        for line in try Data(contentsOf: file).split(separator: 0x0a) where !line.isEmpty {
            if let event = try? decoder.decode(TraceEvent.self, from: Data(line)) { events.append(event) } else { skipped += 1 }
        }
        return (events, skipped)
    }

    public static func digest(_ approval: CodexApprovalRequest, project: String? = nil) -> String {
        var copy = approval
        copy.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        copy.expiresAt = Date(timeIntervalSince1970: 0)
        copy.proposalDigest = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var text = redacted(String(decoding: (try? encoder.encode(copy)) ?? Data(), as: UTF8.self))
        if let project, !project.isEmpty {
            for form in pathForms(project) {
                let encoded = String(decoding: (try? JSONSerialization.data(withJSONObject: [form], options: .withoutEscapingSlashes)) ?? Data(),
                                     as: UTF8.self).dropFirst(2).dropLast(2)
                text = text.replacingOccurrences(of: encoded, with: "$PROJECT")
            }
        }
        return contentDigest(text)
    }

    public static func contentDigest(_ text: String, project: String?) -> String {
        guard let project, !project.isEmpty else { return contentDigest(text) }
        return contentDigest(pathForms(project).reduce(text) { $0.replacingOccurrences(of: $1, with: "$PROJECT") })
    }

    public static func contentDigest(_ text: String) -> String {
        String(Data(text.utf8).sha256Hex.prefix(16))
    }

    public static func pathForms(_ path: String) -> [String] {
        let forms = path.hasPrefix("/private/") ? [path, String(path.dropFirst("/private".count))] : [path, "/private" + path]
        return forms.sorted { $0.count > $1.count }
    }

    public static func sanitize(_ text: String, wire: Bool) -> String {
        if wire, partial.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return "[partial \(text.utf8.count) bytes]"
        }
        return clip(redacted(text))
    }

    static func redacted(_ text: String) -> String {
        SecretText.scrub(scrubEscaped(commandValues(cutBinary(text))))
    }

    private static let commandValue = try! NSRegularExpression(pattern: #""command"\s*:\s*"((?:[^"\\\n]|\\.)*+)""#)
    private static let toolTitleValue = try! NSRegularExpression(pattern: #""title"\s*:\s*"((?:[^"\\\n]|\\.)*+)""#)
    static func commandValues(_ text: String) -> String {
        let result = NSMutableString(string: text)
        let titles = text.contains(#""sessionUpdate""#) ? toolTitleValue.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) : []
        let found = (commandValue.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) + titles)
            .sorted { $0.range.location < $1.range.location }
        for found in found.reversed() {
            let inner = found.range(at: 1)
            let literal = "\"" + (text as NSString).substring(with: inner) + "\""
            guard let value = try? JSONSerialization.jsonObject(with: Data(literal.utf8), options: .fragmentsAllowed) as? String else { continue }
            let cut = SecretText.scrubCommand(value)
            guard cut != value, let data = try? JSONSerialization.data(withJSONObject: cut, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
                  let encoded = String(data: data, encoding: .utf8), encoded.count >= 2 else { continue }
            result.replaceCharacters(in: inner, with: String(encoded.dropFirst().dropLast()))
        }
        return result as String
    }

    private static func scrubEscaped(_ text: String) -> String {
        let ending = text.hasSuffix("\r") ? "\r" : ""
        let body = ending.isEmpty ? text : String(text.unicodeScalars.dropLast())
        let escapes = [(#"\n"#, "\n"), (#"\t"#, "\t"), (#"\r"#, "\r")]
        guard escapes.contains(where: { body.contains($0.0) }) else { return text }
        let hasReal = body.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\t" || $0 == "\r" })
        let pua: [(Unicode.Scalar, String, String)] = [("\u{E000}", "\n", "\n"), ("\u{E001}", "\t", "\t"), ("\u{E002}", "\r", "\r")]
        if hasReal, body.unicodeScalars.contains(where: { $0 == "\u{E000}" || $0 == "\u{E001}" || $0 == "\u{E002}" }) { return text }
        var decoded = String.UnicodeScalarView()
        var pending = false
        for scalar in body.unicodeScalars {
            if pending {
                pending = false
                switch scalar {
                case "n": decoded.append("\n")
                case "t": decoded.append("\t")
                case "r": decoded.append("\r")
                default: decoded.append("\\"); decoded.append(scalar)
                }
            } else if scalar == "\\" {
                pending = true
            } else if hasReal, scalar == "\n" {
                decoded.append("\u{E000}")
            } else if hasReal, scalar == "\t" {
                decoded.append("\u{E001}")
            } else if hasReal, scalar == "\r" {
                decoded.append("\u{E002}")
            } else {
                decoded.append(scalar)
            }
        }
        if pending { decoded.append("\\") }
        let decodedText = String(decoded)
        let scrubbed = SecretText.scrub(decodedText)
        guard scrubbed != decodedText else { return text }
        var out = escapes.reduce(scrubbed) { $0.replacingOccurrences(of: $1.1, with: $1.0) }
        if hasReal {
            for (marker, real, _) in pua { out = out.replacingOccurrences(of: String(marker), with: real) }
        }
        return out + ending
    }

    private static let partial = try! NSRegularExpression(pattern: #""(?:method|type)"\s*:\s*"[^"]*(?:[Dd]elta|stream_event)"#)
    private static let binary = try! NSRegularExpression(
        pattern: #"data:[A-Za-z]+/[A-Za-z0-9.+-]+;base64,(?:[A-Za-z0-9+=]|\\?/)+|(?<="data"\s{0,4}:\s{0,4}")(?:[A-Za-z0-9+=]|\\?/){8,}(?=")|(?:[A-Za-z0-9+=]|\\?/){256,}"#)

    private static func cutBinary(_ text: String) -> String {
        let source = text as NSString
        let matches = binary.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        let cut = NSMutableString(string: source)
        for match in matches.reversed() { cut.replaceCharacters(in: match.range, with: "[encoded \(match.range.length) chars]") }
        return cut as String
    }

    private static func clip(_ text: String, limit: Int = textLimit) -> String {
        guard text.utf8.count > limit else { return text }
        var cut = text.prefix(limit)
        while cut.utf8.count > limit { cut = cut.dropLast() }
        return cut + "…[+\(text.utf8.count - cut.utf8.count) bytes]"
    }

    private func write(_ event: TraceEvent, to folder: URL) {
        defer { lock.withLock { backlog -= 1 } }
        var event = event
        if let text = event.text { event.text = Self.sanitize(text, wire: event.isWire) }
        if let name = event.name { event.name = Self.clip(SecretText.scrub(name), limit: 200) }
        if let project = event.project { event.project = Self.clip(SecretText.scrub(project), limit: 4096) }
        if event.isWire, full.contains(event.trace) { return }
        let file = folder.appendingPathComponent("\(event.trace.uuidString).jsonl")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            writes += 1
            if size < 0 || writes % 500 == 0 { prune(folder, keeping: file) }
            if event.isWire, size >= Self.fileLimit {
                full.insert(event.trace)
                event = TraceEvent(seq: event.seq, trace: event.trace, kind: .truncated, source: event.source,
                                   text: "wire lines stopped at \(Self.fileLimit) bytes")
            }
            var data = try encoder.encode(event)
            data.append(0x0a)
            let descriptor = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            _ = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        } catch { }
    }

    private func prune(_ folder: URL, keeping current: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
            .filter({ $0.pathExtension == "jsonl" }) else { return }
        let dated = files.map { url -> (URL, Date, Int) in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        let recent = Date().addingTimeInterval(-Self.keepRecent) // pattern-ok:
        var count = 1, bytes = 0
        for (url, modified, size) in dated where url.lastPathComponent != current.lastPathComponent {
            count += 1; bytes += size
            if (count > Self.keepFiles || bytes > Self.keepBytes) && modified < recent { try? FileManager.default.removeItem(at: url) }
        }
    }
}

enum TaskTrace {
    static func standing(_ approval: CodexApprovalRequest, kind: TaskKind) -> [CodexApprovalDecision] {
        if kind == .conversation { return CallApproval.offersStanding(approval) ? [.acceptForSession] : [] }
        return kind.isCodingAgent && approval.offersStandingDecisions(conversation: false) ? [.acceptForSession, .acceptAlways] : []
    }
    static func committed(old: [TaskRecord], new: [TaskRecord], source: String = "store",
                          recorder: TraceRecorder = .shared) {
        guard recorder.isEnabled else { return }
        let aligned = old.count == new.count
        var before: [UUID: TaskRecord]?
        for (index, record) in new.enumerated() {
            let previous: TaskRecord?
            if aligned, old[index].id == record.id {
                previous = old[index]
            } else {
                if before == nil { before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
                previous = before?[record.id]
            }
            if let previous, previous.updatedAt == record.updatedAt, previous == record { continue }
            if let previous, previous == record { continue }
            func line(_ kind: TraceEvent.Kind, approval: UUID? = nil, request: UUID? = nil, digest: String? = nil,
                      expires: Date? = nil, project: String? = nil, text: String? = nil, basis: String? = nil,
                      decided: CodexApprovalSubmission? = nil, shown: CodexApprovalRequest? = nil) {
                var event = TraceEvent(time: record.updatedAt, trace: record.id, kind: kind, source: source, generation: record.generation,
                                       status: record.status.rawValue, approval: approval, request: request, digest: digest,
                                       expires: expires, project: project, name: record.kind.rawValue, text: text, basis: basis)
                if let decided {
                    event.stamp = decided.proposalSHA256; event.spoken = decided.spoken; event.wholeDraft = decided.wholeDraft
                    event.origin = decided.fromPairedDevice == true ? "phone" : "mac"
                }
                if let shown {
                    event.stamp = shown.proposalDigest
                    event.wholeDraft = shown.acceptsOnlyWholeDraft ? true : nil
                    event.standing = TaskTrace.standing(shown, kind: record.kind).map(\.rawValue)
                }
                recorder.record(event)
            }
            guard let previous else {
                line(.acceptPersisted, request: record.requestID, project: record.projectPath, text: record.prompt)
                continue
            }
            if previous.generation != record.generation { line(.generation, text: "\(previous.generation)→\(record.generation)") }
            let notesBefore = Set((previous.steerNotes ?? []).map(\.id))
            for note in record.steerNotes ?? [] where !notesBefore.contains(note.id) && note.afterDone != true {
                line(.steerClaim, request: note.id, text: note.text)
            }
            let answersBefore = Set((previous.inputHistory ?? []).map(\.id))
            for exchange in record.inputHistory ?? [] where !answersBefore.contains(exchange.id) {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                line(.inputAnswer, approval: exchange.submission.inputID, request: exchange.submission.requestID,
                     text: String(decoding: (try? encoder.encode(exchange.submission.answers)) ?? Data(), as: UTF8.self))
            }
            if let pending = record.pendingApproval, pending.id != previous.pendingApproval?.id {
                line(.approvalAwait, approval: pending.id, digest: TraceRecorder.digest(pending, project: record.projectPath), expires: pending.expiresAt,
                     shown: pending)
            }
            let newHistory = record.approvalHistory ?? []
            let oldHistory = previous.approvalHistory ?? []
            var decided: Set<UUID> = []
            if newHistory != oldHistory {
                let earlier = Dictionary(oldHistory.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for exchange in newHistory {
                    let decision = exchange.submission.decision.rawValue
                    guard let was = earlier[exchange.id] else {
                        let digest = TraceRecorder.digest(exchange.approval, project: record.projectPath)
                        decided.insert(exchange.submission.approvalID)
                        line(exchange.automatic == true ? .approvalAuto : .approvalClaim, approval: exchange.submission.approvalID,
                             request: exchange.submission.requestID, digest: digest, text: decision, basis: exchange.basis?.rawValue,
                             decided: exchange.automatic == true ? nil : exchange.submission)
                        continue
                    }
                    if exchange.automatic != true, was.sentAt == nil, exchange.sentAt != nil {
                        let digest = TraceRecorder.digest(exchange.approval, project: record.projectPath)
                        line(.approvalSent, approval: exchange.submission.approvalID, request: exchange.submission.requestID,
                             digest: digest, text: decision)
                    }
                }
            }
            if let cleared = previous.pendingApproval, record.pendingApproval?.id != cleared.id, !decided.contains(cleared.id) {
                line(.approvalCleared, approval: cleared.id)
            }
            if previous.status != record.status {
                let result = record.status.isTerminal ? record.result.map { TraceRecorder.contentDigest($0, project: record.projectPath) } : nil
                line(.status, digest: result, text: "\(previous.status.rawValue)→\(record.status.rawValue)")
            }
        }
    }
}
