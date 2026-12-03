import Foundation

public struct DasksLiveStep: Decodable, Sendable, Equatable, Identifiable {
    public let seq: Int
    public let at: String
    public let kind: String
    public let text: String
    public var id: Int { seq }

    public init(seq: Int, at: String, kind: String, text: String) {
        self.seq = seq; self.at = at; self.kind = kind; self.text = text
    }

    public var kindLabel: String {
        switch kind {
        case "tool": return "도구"
        case "test": return "테스트"
        case "note": return "메모"
        case "warn": return "주의"
        default: return "진행"
        }
    }
}

public struct DasksLiveFile: Decodable, Sendable, Equatable, Identifiable {
    public let path: String
    public let status: String
    public let added: Int
    public let deleted: Int
    public var id: String { path }

    public init(path: String, status: String, added: Int, deleted: Int) {
        self.path = path; self.status = status; self.added = added; self.deleted = deleted
    }
}

public struct DasksLiveWindow: Decodable, Sendable, Equatable {
    public let card: String
    public let seq: Int
    public let updatedAt: String?
    public let runId: String?
    public let actor: String?
    public let phase: String?
    public let steps: [DasksLiveStep]
    public let files: [DasksLiveFile]
    public let diff: String
    public let diffTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case card, seq, actor, phase, steps, files, diff
        case updatedAt = "updated_at", runId = "run_id", diffTruncated = "diff_truncated"
    }

    public init(card: String, seq: Int = 0, updatedAt: String? = nil, runId: String? = nil, actor: String? = nil,
                phase: String? = nil, steps: [DasksLiveStep] = [], files: [DasksLiveFile] = [],
                diff: String = "", diffTruncated: Bool = false) {
        self.card = card; self.seq = seq; self.updatedAt = updatedAt; self.runId = runId; self.actor = actor
        self.phase = phase; self.steps = steps; self.files = files; self.diff = diff; self.diffTruncated = diffTruncated
    }

    public var hasData: Bool { seq > 0 || !steps.isEmpty || !files.isEmpty || !diff.isEmpty }

    public var phaseLabel: String? {
        switch phase {
        case "reading": return "읽는 중"
        case "coding": return "코드 작성"
        case "testing": return "테스트 중"
        case "review": return "리뷰 중"
        case "waiting": return "기다리는 중"
        case "idle": return "대기"
        default: return nil
        }
    }
}

public struct DasksDoingCard: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let app: String
    public let now: String?
    public let nowState: String?
    public let claimedBy: String?
    public let version: Int
    public let updated: String?

    public init(id: String, title: String, app: String, now: String? = nil, nowState: String? = nil,
                claimedBy: String? = nil, version: Int = 0, updated: String? = nil) {
        self.id = id; self.title = title; self.app = app; self.now = now
        self.nowState = nowState; self.claimedBy = claimedBy; self.version = version; self.updated = updated
    }
}

public struct DasksQuotaRow: Decodable, Sendable, Equatable, Identifiable {
    public let tool: String
    public let acct: String
    public let label: String?
    public let used7d: Double?
    public let reset7d: String?
    public let state: String?
    public var id: String { "\(tool):\(acct)" }

    enum CodingKeys: String, CodingKey {
        case tool, acct, label, state
        case used7d = "used_7d", reset7d = "reset_7d"
    }

    public init(tool: String, acct: String, label: String? = nil, used7d: Double? = nil, reset7d: String? = nil, state: String? = nil) {
        self.tool = tool; self.acct = acct; self.label = label; self.used7d = used7d; self.reset7d = reset7d; self.state = state
    }

    public var displayName: String {
        let prefix = tool.lowercased() == "codex" ? "Codex" : "Claude"
        let suffix = (label?.isEmpty == false ? label! : acct)
        return "\(prefix) \(suffix)"
    }

    public var usedPercent: Int? {
        guard let used7d, used7d.isFinite else { return nil }
        return Int(min(max(used7d * 100, 0), 100).rounded())
    }
}

public struct DasksQuotaSummary: Sendable, Equatable {
    public let updated: String?
    public let stale: Bool
    public let rows: [DasksQuotaRow]

    public init(updated: String? = nil, stale: Bool = false, rows: [DasksQuotaRow] = []) {
        self.updated = updated; self.stale = stale; self.rows = rows
    }

    public var compactLine: String? {
        let ranked = rows.compactMap { row -> (DasksQuotaRow, Int)? in
            guard let pct = row.usedPercent else { return nil }
            return (row, pct)
        }
        guard !ranked.isEmpty else { return nil }
        let claude = ranked.filter { $0.0.tool.lowercased() == "claude" }
        let pick = (claude.first { $0.1 < 95 } ?? claude.max { $0.1 < $1.1 } ?? ranked.max { $0.1 < $1.1 })!
        return "\(pick.0.displayName) \(pick.1)%"
    }

    public static func decodeStats(_ data: Data) throws -> DasksQuotaSummary {
        struct StatsEnvelope: Decodable {
            struct Limits: Decodable {
                let updated: String?
                let stale: Bool?
                let rows: [DasksQuotaRow]?
            }
            let limits: Limits?
        }
        let env = try JSONDecoder().decode(StatsEnvelope.self, from: data)
        return DasksQuotaSummary(updated: env.limits?.updated, stale: env.limits?.stale ?? false, rows: env.limits?.rows ?? [])
    }
}

public enum DasksSSEEvent: Sendable, Equatable {
    case live(card: String, seq: Int)
    case change(version: Int)
    case chat(lastSeq: Int)

    public static func parse(event: String, data: String) -> DasksSSEEvent? {
        guard let raw = data.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        switch event {
        case "live":
            guard let card = obj["card"] as? String, !card.isEmpty, let seq = obj["seq"] as? Int else { return nil }
            return .live(card: card, seq: seq)
        case "change":
            guard let version = obj["version"] as? Int else { return nil }
            return .change(version: version)
        case "chat":
            guard let seq = obj["last_seq"] as? Int else { return nil }
            return .chat(lastSeq: seq)
        default:
            return nil
        }
    }
}

public struct DasksSSEParser: Sendable {
    private var lineBytes: [UInt8] = []
    private var eventName = ""
    private var dataLines: [String] = []
    private let maxLineBytes = 64 * 1024

    public init() {}

    public mutating func feed(_ byte: UInt8) -> DasksSSEEvent? {
        if byte == 0x0A {
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            let line = String(decoding: lineBytes, as: UTF8.self)
            lineBytes.removeAll(keepingCapacity: true)
            return handleLine(line)
        }
        if lineBytes.count < maxLineBytes {
            lineBytes.append(byte)
        }
        return nil
    }

    private mutating func handleLine(_ line: String) -> DasksSSEEvent? {
        if line.isEmpty {
            defer { eventName = ""; dataLines.removeAll(keepingCapacity: true) }
            guard !dataLines.isEmpty else { return nil }
            let name = eventName.isEmpty ? "message" : eventName
            return DasksSSEEvent.parse(event: name, data: dataLines.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        if line.hasPrefix("event:") {
            eventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            let value = line.dropFirst(5)
            dataLines.append(value.first == " " ? String(value.dropFirst()) : String(value))
        }
        return nil
    }
}
