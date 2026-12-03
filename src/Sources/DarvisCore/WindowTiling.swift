import Foundation
import CoreGraphics

public enum WindowTilingCommand: Codable, Sendable, Equatable {
    case tile(count: Int?)
    case next, previous
    case accessibilitySettings

    public static let maximumCount = WindowRow.maximumPerRow

    public static func parse(_ prompt: String) -> Self? {
        guard prompt.count <= 200, prompt.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        var text = prompt.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        text = text.replacingOccurrences(of: #"[.!?。]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if matches(#"지\s*마|말고|하지\s*마|(?:^|\s)안\s|\b(?:don'?t|do not|never|stop)\b"#, text) { return nil }

        let please = #"(?:\s*좀)?(?:\s*(?:줘|주세요|줄래|줄래요|해\s*줘|해\s*주세요|해|요))?"#
        let polite = #"(?:(?:please|can you|could you|darvis,?)\s+)?"#
        let englishTail = #"(?:\s+(?:please|for me|now))?"#
        let koWindow = #"(?:창|윈도우|윈도)"#
        if matches("^(?:다음|옆|오른쪽)\\s*" + koWindow + #"(?:으로|로)?\s*(?:가|넘어가|옮겨|이동해?|바꿔|전환해?)?"# + please + "$", text)
            || matches("^" + polite + #"(?:(?:go|move|switch|jump)\s+to\s+(?:the\s+)?)?next\s+window"# + englishTail + "$", text) {
            return .next
        }
        if matches("^(?:이전|왼쪽|앞)\\s*" + koWindow + #"(?:으로|로)?\s*(?:가|돌아가|옮겨|이동해?|바꿔|전환해?)?"# + please + "$", text)
            || matches("^" + polite + #"(?:(?:go|move|switch|jump)\s+(?:back\s+)?to\s+(?:the\s+)?)?(?:previous|prev|last)\s+window"# + englishTail + "$", text) {
            return .previous
        }
        if matches(#"^(?:시스템\s*)?(?:손쉬운\s*사용|접근성)\s*(?:권한\s*)?(?:설정\s*)?(?:을|를)?\s*(?:열어|켜|보여)"# + please + "$", text)
            || matches("^" + polite + #"open\s+(?:the\s+)?accessibility(?:\s+(?:settings|permission|preferences))?"# + englishTail + "$", text) {
            return .accessibilitySettings
        }

        let koCount = #"(?:(\d{1,2})\s*개|(한|두|세|네|다섯|여섯|일곱|여덟)\s*개)"#
        let koSubject = #"(?:(?:이거|이것들?|얘네|이\s*창(?:들)?|창(?:들)?|윈도우(?:들)?|열린\s*창(?:들)?|지금\s*창(?:들)?)\s*(?:을|를|은|는)?\s*)?"#
        let koVerb = #"(?:나란히|옆으로\s*나란히|한\s*줄로|가로로)\s*(?:놔|놓아|놓아줘|둬|배치해|붙여|정렬해|펼쳐|늘어놔|세워)"#
        let koTile = #"(?:타일링|타일)\s*(?:해|정렬해)?"#
        let koPattern = "^" + koSubject + "(?:" + koCount + #"\s*(?:를|을|만)?\s*)?"# + "(?:" + koVerb + "|" + koTile + ")" + please + "$"
        if let groups = captures(koPattern, text) {
            do { return .tile(count: try count(digits: groups[0], word: groups[1])) } catch { return nil }
        }
        let enCount = #"(?:(\d{1,2})|(one|two|three|four|five|six|seven|eight))"#
        let enObject = #"(?:(?:these|those|the|my|all|all the|all my|open)\s+)?(?:"# + enCount + #"\s+)?(?:windows?|apps?|ones)?"#
        let enPatterns = [
            "^" + polite + #"(?:put|place|lay out|arrange|line up|set)\s+(?:these|those|them|the|my|all|all the|all my|open)?\s*"# + enCount
                + #"?\s*(?:windows?|apps?|ones)?\s+(?:side by side|next to each other|in a row|in one row)"# + englishTail + "$",
            "^" + polite + #"(?:tile|tile up)\s+"# + enObject + #"(?:\s+(?:side by side|in a row|in one row))?"# + englishTail + "$",
            "^" + polite + #"(?:tile|tile up)(?:\s+(?:side by side|in a row))?"# + englishTail + "$",
            "^" + polite + #"(?:windows?\s+)?side by side"# + englishTail + "$"
        ]
        for pattern in enPatterns {
            if let groups = captures(pattern, text) {
                do { return .tile(count: try count(digits: groups.first ?? nil, word: groups.count > 1 ? groups[1] : nil)) }
                catch { return nil }
            }
        }
        return nil
    }

    private static func count(digits: String?, word: String?) throws -> Int? {
        let value: Int?
        if let digits { value = Int(digits) } else if let word { value = SpokenNumber.words(upTo: 8)[word] } else { value = nil }
        guard let value else { return nil }
        guard (2...maximumCount).contains(value) else { throw DarvisError.unsupported(tooMany) }
        return value
    }

    public static let tooMany = "창은 2개부터 \(WindowRow.maximumPerRow)개까지 한 줄로 놓을 수 있어요."

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func captures(_ pattern: String, _ text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<max(match.numberOfRanges, 1)).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}

public struct TileWindow: Sendable, Equatable {
    public var id: Int
    public var frame: CGRect
    public var title: String
    public var owner: Int32
    public init(id: Int, frame: CGRect, title: String = "", owner: Int32 = 0) {
        self.id = id; self.frame = frame; self.title = title; self.owner = owner
    }
    public var key: TileWindowKey { TileWindowKey(owner: owner, frame: frame) }
}

public struct TileWindowKey: Sendable, Equatable {
    public var owner: Int32
    public var frame: CGRect
    public init(owner: Int32, frame: CGRect) { self.owner = owner; self.frame = frame }
}

public struct TileDisplay: Sendable, Equatable {
    public var id: Int
    public var visibleFrame: CGRect
    public init(id: Int, visibleFrame: CGRect) { self.id = id; self.visibleFrame = visibleFrame }
}

public struct TilePlan: Sendable, Equatable {
    public struct Placement: Sendable, Equatable {
        public var windowID: Int
        public var frame: CGRect
    }
    public var display: TileDisplay
    public var placements: [Placement]
    public var skipped: [Int]
    public var order: [Int] { placements.map(\.windowID) }
}

public enum WindowRow {
    public static let gap: CGFloat = 8
    public static let minimumWidth: CGFloat = 360
    public static let maximumPerRow = 6

    public static func capacity(width: CGFloat, gap: CGFloat = gap, minimumWidth: CGFloat = minimumWidth) -> Int {
        guard width >= minimumWidth else { return width > 0 ? 1 : 0 }
        return min(maximumPerRow, Int(((width + gap) / (minimumWidth + gap)).rounded(.down)))
    }

    public static func frames(count: Int, in visible: CGRect, gap: CGFloat = gap, minimumWidths: [CGFloat] = []) -> [CGRect]? {
        guard count > 0, visible.width > 0, visible.height > 0 else { return count == 0 ? [] : nil }
        let x0 = visible.minX.rounded(.up), right = visible.maxX.rounded(.down)
        let y = visible.minY.rounded(.up), height = visible.maxY.rounded(.down) - y
        let available = right - x0 - gap * CGFloat(count - 1)
        guard available >= CGFloat(count), height > 0 else { return nil }
        let floors = (0..<count).map { index in index < minimumWidths.count ? max(0, minimumWidths[index].rounded(.up)) : 0 }
        guard floors.reduce(0, +) <= available else { return nil }
        var fixed = Set<Int>()
        var share: CGFloat = 0
        while true {
            let free = (0..<count).filter { !fixed.contains($0) }
            let room = available - fixed.reduce(0) { $0 + floors[$1] }
            share = free.isEmpty ? 0 : (room / CGFloat(free.count)).rounded(.down)
            let grown = free.filter { floors[$0] > share }
            if grown.isEmpty { break }
            fixed.formUnion(grown)
        }
        var widths = (0..<count).map { fixed.contains($0) ? floors[$0] : share }
        let remainder = available.rounded(.down) - widths.reduce(0, +)
        let receiver = (0..<count).last { !fixed.contains($0) } ?? count - 1
        widths[receiver] += max(0, remainder)
        var frames: [CGRect] = []
        var x = x0
        for width in widths {
            guard width >= 1 else { return nil }
            frames.append(CGRect(x: x, y: y, width: width, height: height))
            x += width + gap
        }
        return frames
    }

    public static func display(of frame: CGRect, among displays: [TileDisplay]) -> TileDisplay? {
        func area(_ display: TileDisplay) -> CGFloat {
            let overlap = display.visibleFrame.intersection(frame)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        if let best = displays.max(by: { area($0) < area($1) }), area(best) > 0 { return best }
        func distance(_ display: TileDisplay) -> CGFloat {
            let dx = display.visibleFrame.midX - frame.midX, dy = display.visibleFrame.midY - frame.midY
            return dx * dx + dy * dy
        }
        return displays.min { distance($0) < distance($1) }
    }

    public static func plan(windows: [TileWindow], displays: [TileDisplay], count: Int? = nil,
                            minimumWidths: [Int: CGFloat] = [:]) -> TilePlan? {
        guard let front = windows.first, let target = display(of: front.frame, among: displays) else { return nil }
        var chosen: [TileWindow]
        if let count {
            chosen = Array(windows.prefix(count))
        } else {
            chosen = windows.filter { display(of: $0.frame, among: displays)?.id == target.id }
        }
        let fit = capacity(width: target.visibleFrame.width)
        guard fit >= 1, !chosen.isEmpty else { return nil }
        var skipped: [Int] = []
        if chosen.count > fit {
            skipped = chosen[fit...].map(\.id)
            chosen = Array(chosen.prefix(fit))
        }
        let ordered = chosen.enumerated().sorted { a, b in
            let onA = target.visibleFrame.intersects(a.element.frame), onB = target.visibleFrame.intersects(b.element.frame)
            if onA != onB { return onA }
            if onA, a.element.frame.midX != b.element.frame.midX { return a.element.frame.midX < b.element.frame.midX }
            return a.offset < b.offset
        }.map(\.element)
        var row = ordered
        while !row.isEmpty {
            let floors = row.map { minimumWidths[$0.id] ?? 0 }
            if let frames = frames(count: row.count, in: target.visibleFrame, minimumWidths: floors),
               row.count == 1 || frames.allSatisfy({ $0.width >= minimumWidth }) {
                let placements = zip(row, frames).map { TilePlan.Placement(windowID: $0.id, frame: $1) }
                let dropped = ordered.filter { window in !row.contains { $0.id == window.id } }.map(\.id)
                return TilePlan(display: target, placements: placements, skipped: skipped + dropped)
            }
            guard let back = chosen.reversed().first(where: { window in row.contains { $0.id == window.id } }) else { break }
            row.removeAll { $0.id == back.id }
        }
        return nil
    }

    public static func order(windows: [TileWindow], displays: [TileDisplay]) -> [Int] {
        let sortedDisplays = displays.sorted {
            ($0.visibleFrame.minX, $0.visibleFrame.minY, $0.id) < ($1.visibleFrame.minX, $1.visibleFrame.minY, $1.id)
        }
        let rank = Dictionary(uniqueKeysWithValues: sortedDisplays.enumerated().map { ($1.id, $0) })
        return windows.map { window in (window, rank[display(of: window.frame, among: displays)?.id ?? -1] ?? Int.max) }
            .sorted { ($0.1, $0.0.frame.minX, $0.0.frame.minY, $0.0.id) < ($1.1, $1.0.frame.minX, $1.0.frame.minY, $1.0.id) }
            .map(\.0.id)
    }

    public static func neighbor(in order: [Int], from current: Int?, step: Int) -> Int? {
        guard !order.isEmpty else { return nil }
        guard let current, let index = order.firstIndex(of: current) else { return step >= 0 ? order.first : order.last }
        let count = order.count
        return order[((index + step) % count + count) % count]
    }

    public static func match(_ windows: [TileWindow], to keys: [TileWindowKey]) -> [TileWindow] {
        var used = Set<Int>()
        return keys.compactMap { key in
            guard let window = windows.first(where: { window in
                !used.contains(window.id) && window.owner == key.owner
                    && abs(window.frame.minX - key.frame.minX) <= 2 && abs(window.frame.minY - key.frame.minY) <= 2
                    && abs(window.frame.width - key.frame.width) <= 2 && abs(window.frame.height - key.frame.height) <= 2
            }) else { return nil }
            used.insert(window.id)
            return window
        }
    }

    public static func isDisjoint(_ frames: [CGRect]) -> Bool {
        for i in frames.indices {
            for j in frames.indices where j > i {
                let overlap = frames[i].intersection(frames[j])
                if !overlap.isNull, overlap.width > 0.5, overlap.height > 0.5 { return false }
            }
        }
        return true
    }
}

public struct WindowTilingSuggester: Sendable {
    public var window: TimeInterval
    public var minimumSwitches: Int
    public var minimumDistinct: Int
    public var cooldown: TimeInterval
    private var events: [(key: String, at: Date)] = []
    private var lastSuggestion: Date?

    public init(window: TimeInterval = 90, minimumSwitches: Int = 6, minimumDistinct: Int = 3, cooldown: TimeInterval = 900) {
        self.window = window; self.minimumSwitches = minimumSwitches; self.minimumDistinct = minimumDistinct; self.cooldown = cooldown
    }

    public mutating func note(_ key: String, at now: Date, overlapping: Bool) -> Int? {
        if events.last?.key != key { events.append((key, now)) }
        events.removeAll { now.timeIntervalSince($0.at) > window }
        if let lastSuggestion, now.timeIntervalSince(lastSuggestion) < cooldown { return nil }
        let distinct = Set(events.map(\.key)).count
        guard events.count >= minimumSwitches, distinct >= minimumDistinct, overlapping else { return nil }
        lastSuggestion = now
        events.removeAll()
        return min(distinct, WindowRow.maximumPerRow)
    }

    public var recentKeys: [String] {
        var seen = Set<String>()
        return events.reversed().compactMap { seen.insert($0.key).inserted ? $0.key : nil }
    }

    public static func message(count: Int) -> String {
        "창 \(count)개를 오가고 있네요. ‘나란히 놔줘’라고 하거나 ⌃⌘↓를 누르면 한 줄로 놓아 드려요."
    }
}
