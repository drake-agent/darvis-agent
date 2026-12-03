import Foundation

public enum CallRecap {
    public static let enabledKey = "darvis.call.recall"
    public static let minutesKey = "darvis.call.recallMinutes"
    public static let allowedMinutes = [10, 30, 60, 120]
    public static let defaultMinutes = 30
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static let minutesSetting = Setting(minutesKey, default: defaultMinutes)
    public static let lineLimit = 300
    public static let lineCount = 20
    public static let totalLimit = 3_000
    public static let chatLimit = 2_000
    public static let chatPairs = 4
    public static let futureSlack: TimeInterval = 60
    public static let heading = "[지난 통화 — 참고용] 몇 분 전 통화에서 나눈 말이에요. 참고만 하고, 이번 말에 답하세요."
    public static let chatHeading = "[최근 채팅]"

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        enabledSetting.value(in: defaults)
    }

    public static func minutes(_ defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: minutesKey)
        return allowedMinutes.contains(stored) ? stored : defaultMinutes
    }

    public static func window(_ defaults: UserDefaults = .standard) -> TimeInterval { TimeInterval(minutes(defaults) * 60) }

    public static func setEnabled(_ on: Bool, defaults: UserDefaults = .standard, store: CallRecapStore = CallRecapStore()) {
        defaults.set(on, forKey: enabledKey)
        if !on { store.delete() }
    }

    public static func cut(_ text: String, bytes: Int = lineLimit) -> String {
        guard text.utf8.count > bytes else { return text }
        guard bytes >= "…".utf8.count else { return "" }
        let room = bytes - "…".utf8.count
        var kept = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > room { break }
            kept.append(character)
            used += size
        }
        return kept + "…"
    }

    static func clean(_ text: String) -> String {
        guard !holdsSecret(text) else { return "" }
        let redacted = SecretText.scrub(text)
        let flat = redacted.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cut(flat)
    }

    public static let heldText = "통화 메모에 인증키로 보이는 내용이 있어 보내지 않았어요." // copy:prompt

    public static func holdsSecret(_ raw: String) -> Bool {
        if SecretText.containsCredentials(raw) || SecretText.scrub(raw) != raw { return true }
        let source = raw as NSString
        let range = NSRange(location: 0, length: source.length)
        if holdsSecretField(raw) { return true }
        return base64Run.matches(in: raw, range: range).contains { match in
            let value = source.substring(with: match.range)
            return value.count >= 44 && !value.trimmingCharacters(in: CharacterSet(charactersIn: "=")).allSatisfy(\.isHexDigit)
        }
    }

    private static let base64Run = try! NSRegularExpression(pattern: SecretText.base64RunPattern)
    private static let secretName = try! NSRegularExpression(pattern: SecretText.fieldNamePattern)

    public static func holdsSecretField(_ raw: String) -> Bool {
        let units = Array(raw.utf16)
        let quotes: Set<UInt16> = [0x22, 0x27, 0x60]
        let space: UInt16 = 0x20, tab: UInt16 = 0x09, newline: UInt16 = 0x0A, ret: UInt16 = 0x0D, backslash: UInt16 = 0x5C
        func isWhitespace(_ unit: UInt16) -> Bool {
            Unicode.Scalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
        }
        func value(after end: Int) -> Bool {
            var index = end
            if index < units.count, quotes.contains(units[index]) { index += 1 }
            while index < units.count, units[index] == space || units[index] == tab { index += 1 }
            guard index < units.count, units[index] == 0x3A || units[index] == 0x3D else { return false }
            let sep = units[index]
            index += 1
            while index < units.count, units[index] == space || units[index] == tab { index += 1 }
            guard index < units.count else { return false }
            if sep == 0x3A, units[index] == newline || units[index] == ret {
                if units[index] == ret, index + 1 < units.count, units[index + 1] == newline { index += 2 } else { index += 1 }
                guard index < units.count, units[index] == space || units[index] == tab else { return false }
                while index < units.count, units[index] == space || units[index] == tab { index += 1 }
                return index < units.count && units[index] != newline && units[index] != ret && !isWhitespace(units[index])
            }
            if quotes.contains(units[index]) {
                let quote = units[index]
                index += 1
                var length = 0
                while index < units.count, units[index] != newline, units[index] != ret {
                    if units[index] == backslash, index + 1 < units.count { index += 2; length += 1; continue }
                    if units[index] == quote { break }
                    index += 1; length += 1
                }
                return length > 0
            }
            return !isWhitespace(units[index])
        }
        return secretName.matches(in: raw, range: NSRange(location: 0, length: units.count)).contains { value(after: NSMaxRange($0.range)) }
    }

    static func newest<T>(_ items: [T], limit: Int, size: (T) -> Int) -> [T] {
        var kept: [T] = []
        var used = 0
        for item in items.reversed() {
            let bytes = size(item)
            if used + bytes > limit { break }
            kept.append(item)
            used += bytes
        }
        return kept.reversed()
    }

    public static func block(record: CallRecapRecord?, recentChat: [ConversationMessage], now: Date = Date(),
                             window: TimeInterval = CallRecap.window()) -> String? {
        guard let record, now.timeIntervalSince(record.endedAt) <= window,
              record.endedAt.timeIntervalSince(now) <= futureSlack, !record.lines.isEmpty else { return nil }
        let kept = record.lines.compactMap { line -> String? in
            let text = clean(line.text)
            return text.isEmpty ? nil : (line.role == .user ? "사용자: " : "Darvis: ") + text
        }
        guard !kept.isEmpty else { return nil }
        var text = heading
        for line in kept { text += "\n" + line }
        let pairs = chatPairs(recentChat, now: now, window: window)
        if !pairs.isEmpty {
            text += "\n" + chatHeading
            for pair in pairs {
                text += "\n사용자: " + pair.user + "\nDarvis: " + pair.assistant
            }
        }
        return text
    }

    static func chatPairs(_ messages: [ConversationMessage], now: Date, window: TimeInterval) -> [(user: String, assistant: String)] {
        func inside(_ message: ConversationMessage) -> Bool {
            now.timeIntervalSince(message.createdAt) <= window && message.createdAt.timeIntervalSince(now) <= futureSlack
        }
        var pairs: [(user: String, assistant: String)] = []
        var index = messages.count - 1
        while index > 0, pairs.count < chatPairs {
            let answer = messages[index], question = messages[index - 1]
            let overlapped = (index >= 2 && messages[index - 2].role == .user)
                || (index + 1 < messages.count && messages[index + 1].role == .assistant)
            if answer.role == .assistant, question.role == .user, !overlapped, inside(answer), inside(question) {
                let pair = (clean(question.text), clean(answer.text))
                if !pair.0.isEmpty && !pair.1.isEmpty { pairs.append(pair) }
                index -= 2
            } else {
                index -= 1
            }
        }
        return newest(pairs.reversed(), limit: chatLimit) { $0.user.utf8.count + $0.assistant.utf8.count }
    }
}

public struct CallRecapLine: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, darvis }
    public var role: Role
    public var text: String
    public var at: Date

    public init(role: Role, text: String, at: Date = Date()) {
        self.role = role; self.text = text; self.at = at
    }
}

public struct CallRecapRecord: Codable, Equatable, Sendable {
    public var version: Int
    public var startedAt: Date
    public var endedAt: Date
    public var lines: [CallRecapLine]

    public static let currentVersion = 2

    public init(version: Int = CallRecapRecord.currentVersion, startedAt: Date, endedAt: Date, lines: [CallRecapLine]) {
        self.version = version; self.startedAt = startedAt; self.endedAt = endedAt; self.lines = lines
    }
}

public final class CallRecapRecorder {
    public let startedAt: Date
    public private(set) var lines: [CallRecapLine] = []

    public init(startedAt: Date = Date()) { self.startedAt = startedAt }

    public func add(_ role: CallRecapLine.Role, _ text: String, at: Date = Date()) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lines.append(CallRecapLine(role: role, text: trimmed, at: at))
        if lines.count > CallRecap.lineCount * 2 { lines.removeFirst(lines.count - CallRecap.lineCount) }
    }

    public func record(endedAt: Date = Date()) -> CallRecapRecord {
        CallRecapRecord(startedAt: startedAt, endedAt: endedAt, lines: lines)
    }
}

public struct CallRecapStore: Sendable {
    public static let environmentKey = "DARVIS_CALL_RECAP_DIRECTORY"
    public let directory: URL

    public init(directory: URL = CallRecapStore.directory()) { self.directory = directory }

    public var fileURL: URL { directory.appendingPathComponent("calls", isDirectory: true).appendingPathComponent("last-call.json") }

    public static func directory(base: URL = DarvisProfile.applicationSupport,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        DarvisProfile.overrideFolder(environmentKey, environment: environment) ?? base.appendingPathComponent(DarvisProfile.supportFolderName)
    }

    @discardableResult public func save(_ record: CallRecapRecord) -> Bool {
        guard record.lines.contains(where: { $0.role == .user }) else { return false }
        var kept = record
        let cleaned = record.lines.suffix(CallRecap.lineCount).map { CallRecapLine(role: $0.role, text: CallRecap.clean($0.text), at: $0.at) }
            .filter { !$0.text.isEmpty }
        kept.version = CallRecapRecord.currentVersion
        kept.lines = CallRecap.newest(cleaned, limit: CallRecap.totalLimit) { $0.text.utf8.count }
        guard kept.lines.contains(where: { $0.role == .user }) else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try ProtectedFile.replace(fileURL, with: encoder.encode(kept), protectionClass: ProtectedFile.untilFirstUnlock)
            return true
        } catch {
            return false
        }
    }

    public func load(now: Date = Date(), defaults: UserDefaults = .standard) -> CallRecapRecord? {
        guard CallRecap.isEnabled(defaults) else { delete(); return nil }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        struct Stamp: Decodable { var version: Int? }
        guard let stamp = try? JSONDecoder().decode(Stamp.self, from: data),
              stamp.version == CallRecapRecord.currentVersion else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let record = try? decoder.decode(CallRecapRecord.self, from: data), Self.valid(record),
              now.timeIntervalSince(record.endedAt) <= CallRecap.window(defaults),
              record.endedAt.timeIntervalSince(now) <= CallRecap.futureSlack else {
            delete()
            return nil
        }
        return record
    }

    static func valid(_ record: CallRecapRecord) -> Bool {
        record.version == CallRecapRecord.currentVersion && record.startedAt <= record.endedAt && record.lines.count <= CallRecap.lineCount
            && record.lines.allSatisfy { $0.text.utf8.count <= CallRecap.lineLimit }
            && record.lines.map { $0.text.utf8.count }.reduce(0, +) <= CallRecap.totalLimit
    }

    public func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
