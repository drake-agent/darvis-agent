import Foundation

public enum UsageAgent: String, Codable, Sendable, CaseIterable {
    case claude, codex
    public var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

public struct UsageWindow: Codable, Sendable, Equatable {
    public var id: String
    public var minutes: Int?
    public var usedPercent: Double
    public var resetsAt: Date?
    public var scope: String?

    public init(id: String, minutes: Int? = nil, usedPercent: Double, resetsAt: Date? = nil, scope: String? = nil) {
        self.id = id; self.minutes = minutes; self.usedPercent = usedPercent; self.resetsAt = resetsAt; self.scope = scope
    }

    public var title: String {
        let base: String
        switch minutes {
        case .some(let m) where m >= 6 * 24 * 60: base = "주간"
        case .some(let m) where m >= 24 * 60: base = "\(m / (24 * 60))일"
        case .some(let m) where m >= 60: base = "\(m / 60)시간"
        case .some(let m): base = "\(m)분"
        case nil: base = "한도"
        }
        return scope.map { base + " " + $0 } ?? base
    }

    public func hasReset(at now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

public struct UsageReading: Codable, Sendable, Equatable {
    public var agent: UsageAgent
    public var windows: [UsageWindow]
    public var readAt: Date

    public init(agent: UsageAgent, windows: [UsageWindow], readAt: Date) {
        self.agent = agent; self.windows = windows; self.readAt = readAt
    }

    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(readAt) > UsageGauge.staleAfter }

    public func fullest(at now: Date) -> UsageWindow? {
        windows.filter { !$0.hasReset(at: now) }.max { $0.usedPercent < $1.usedPercent }
    }
}

public struct PlanUsageSnapshot: Codable, Sendable, Equatable {
    public var readings: [UsageReading]
    public init(readings: [UsageReading] = []) { self.readings = readings }
    public static let empty = PlanUsageSnapshot()

    public func reading(_ agent: UsageAgent) -> UsageReading? { readings.first { $0.agent == agent } }

    public func replacing(_ reading: UsageReading) -> PlanUsageSnapshot {
        var next = readings.filter { $0.agent != reading.agent }
        next.append(reading)
        return PlanUsageSnapshot(readings: next.sorted { $0.agent.rawValue < $1.agent.rawValue })
    }
}

public struct UsageAlert: Sendable, Equatable {
    public var agent: UsageAgent
    public var window: UsageWindow
    public var line: String
    public var isFull: Bool
}

public enum UsageGauge {
    public static let staleAfter: TimeInterval = 30 * 60
    public static let warnAt: Double = 80
    public static let skipAt: Double = 95
    public static let fullAt: Double = 95

    public static func percentText(_ value: Double) -> String {
        guard value.isFinite else { return "?%" }
        return "\(Int(min(max(value, 0), 1_000).rounded()))%"
    }

    public static func resetText(_ resetsAt: Date?, now: Date) -> String? {
        guard let resetsAt else { return nil }
        let raw = resetsAt.timeIntervalSince(now)
        guard raw.isFinite else { return nil }
        let seconds = min(max(0, raw), 400 * 86_400)
        if seconds < 60 * 60 { return "\(max(1, Int((seconds / 60).rounded(.up))))분 뒤" }
        if seconds < 48 * 60 * 60 { return "\(Int((seconds / 3600).rounded()))시간 뒤" }
        return "\(Int((seconds / 86_400).rounded()))일 뒤"
    }

    public static func usageLine(_ window: UsageWindow, now: Date) -> String {
        let used = percentText(window.usedPercent) + " 사용"
        guard let reset = resetText(window.resetsAt, now: now) else { return used }
        return used + " · " + reset + " 리셋"
    }

    public static func alert(_ snapshot: PlanUsageSnapshot, now: Date, warnAt: Double = warnAt) -> UsageAlert? {
        let candidates = snapshot.readings.filter { !$0.isStale(at: now) }
            .compactMap { reading in reading.fullest(at: now).map { (reading.agent, $0) } }
            .filter { $0.1.usedPercent >= warnAt }
        guard let top = candidates.max(by: { $0.1.usedPercent < $1.1.usedPercent }) else { return nil }
        return UsageAlert(agent: top.0, window: top.1, line: top.0.title + " " + usageLine(top.1, now: now),
                          isFull: top.1.usedPercent >= fullAt)
    }

    public static func skipReason(_ snapshot: PlanUsageSnapshot, agent: UsageAgent, now: Date, skipAt: Double = skipAt) -> String? {
        guard let reading = snapshot.reading(agent), !reading.isStale(at: now),
              let window = reading.fullest(at: now), window.usedPercent >= skipAt else { return nil }
        let reset = resetText(window.resetsAt, now: now).map { " · \($0) 리셋" } ?? ""
        return "\(agent.title) \(window.title) \(percentText(window.usedPercent))" + reset
    }
}

public enum UsageParse {
    public static func codex(_ result: [String: Any], now: Date) -> UsageReading? {
        var buckets: [(String, [String: Any])] = []
        if let byID = result["rateLimitsByLimitId"] as? [String: Any] {
            buckets = byID.compactMap { key, value in (value as? [String: Any]).map { (key, $0) } }.sorted { $0.0 < $1.0 }
        }
        if buckets.isEmpty, let single = result["rateLimits"] as? [String: Any] {
            buckets = [((single["limitId"] as? String) ?? "codex", single)]
        }
        var windows: [UsageWindow] = []
        for (id, bucket) in buckets {
            let scope = id == "codex" ? nil : ((bucket["limitName"] as? String) ?? id)
            for slot in ["primary", "secondary"] {
                guard let window = bucket[slot] as? [String: Any], let used = percent(window["usedPercent"]) else { continue }
                let minutes = number(window["windowDurationMins"]).flatMap { $0 > 0 && $0 <= 1_000_000 ? Int($0) : nil }
                let resets = number(window["resetsAt"]).flatMap(epoch)
                windows.append(UsageWindow(id: "\(id).\(slot)", minutes: minutes, usedPercent: used, resetsAt: resets, scope: scope))
            }
        }
        return windows.isEmpty ? nil : UsageReading(agent: .codex, windows: windows, readAt: now)
    }

    public static func claude(_ response: [String: Any], now: Date) -> UsageReading? {
        guard response["rate_limits_available"] as? Bool != false, let limits = response["rate_limits"] as? [String: Any] else { return nil }
        let known: [(key: String, minutes: Int, scope: String?)] = [
            ("five_hour", 5 * 60, nil), ("seven_day", 7 * 24 * 60, nil),
            ("seven_day_opus", 7 * 24 * 60, "Opus"), ("seven_day_sonnet", 7 * 24 * 60, "Sonnet"),
        ]
        var windows: [UsageWindow] = []
        for entry in known {
            guard let window = limits[entry.key] as? [String: Any], let used = percent(window["utilization"]) else { continue }
            let resets = (window["resets_at"] as? String).flatMap(isoDate).flatMap { epoch($0.timeIntervalSince1970) }
            windows.append(UsageWindow(id: entry.key, minutes: entry.minutes, usedPercent: used, resetsAt: resets, scope: entry.scope))
        }
        return windows.isEmpty ? nil : UsageReading(agent: .claude, windows: windows, readAt: now)
    }

    static func number(_ value: Any?) -> Double? {
        let parsed: Double? = switch value {
        case let value as NSNumber where CFGetTypeID(value) != CFBooleanGetTypeID(): value.doubleValue
        case let value as String: Double(value)
        default: nil
        }
        return parsed.flatMap { $0.isFinite ? $0 : nil }
    }

    static func percent(_ value: Any?) -> Double? { number(value).flatMap { (0...1_000).contains($0) ? $0 : nil } }

    static func epoch(_ seconds: Double) -> Date? { (978_307_200...4_102_444_800).contains(seconds) ? Date(timeIntervalSince1970: seconds) : nil }

    static func isoDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        guard let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) else { return nil }
        let digits = text[text.index(after: dot)..<end].prefix(3)
        return fractional.date(from: String(text[..<dot]) + "." + digits + String(text[end...]))
    }
}
