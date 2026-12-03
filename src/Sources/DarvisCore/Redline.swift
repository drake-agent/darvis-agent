import Foundation
import CoreGraphics

public enum Redline {
    public static let maximumMarks = 40
    public static let maximumSeconds: TimeInterval = 15 * 60
    public static let dotLength: CGFloat = 6
    public static let holdSeconds: TimeInterval = 2.5
    public static let fadeSeconds: TimeInterval = 0.8
    public static let maximumLongEdge: CGFloat = 1600

    public static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "dev.warp.Warp",
        "com.github.wez.wezterm", "org.alacritty", "net.kovidgoyal.kitty", "co.zeit.hyper", "com.raphaelamorim.rio",
    ]

    public static func pastesPictures(bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return !terminalBundleIDs.contains(bundleID)
    }

    public static func marker(_ number: Int, english: Bool) -> String { english ? "[image \(number)]" : "[사진 \(number)]" }

    public static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    public static func isDot(_ points: [CGPoint]) -> Bool { length(points) < dotLength }
}

public struct RedlineMark: Sendable, Equatable {
    public var number: Int
    public var wordIndex: Int
    public var path: String
    public init(number: Int, wordIndex: Int, path: String) { self.number = number; self.wordIndex = wordIndex; self.path = path }
}

public struct RedlineTranscript: Sendable, Equatable {
    public private(set) var finished: [String] = []
    public private(set) var current = ""

    public init() {}

    public mutating func partial(_ text: String) { current = text }

    public mutating func commit(_ text: String? = nil) {
        let piece = (text ?? current).trimmingCharacters(in: .whitespacesAndNewlines)
        if !piece.isEmpty { finished.append(piece) }
        current = ""
    }

    public var text: String {
        (finished + [current]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var wordCount: Int { Self.words(text).count }

    public func caption(limit: Int = 60) -> String {
        let all = text
        guard all.count > limit else { return all }
        let tail = String(all.suffix(limit))
        if let space = tail.firstIndex(of: " "), tail.distance(from: tail.startIndex, to: space) < 15 {
            return "…" + tail[tail.index(after: space)...]
        }
        return "…" + tail
    }

    static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    public static func compose(_ text: String, marks: [RedlineMark], english: Bool) -> String {
        let words = words(text)
        var after: [Int: [String]] = [:]
        for mark in marks.sorted(by: { $0.number < $1.number }) {
            after[min(max(0, mark.wordIndex), words.count), default: []].append(Redline.marker(mark.number, english: english))
        }
        var parts = after[0] ?? []
        for (index, word) in words.enumerated() {
            parts.append(word)
            parts += after[index + 1] ?? []
        }
        if words.isEmpty { parts.insert(english ? "(no words, pictures only)" : "(말 없음, 사진만)", at: 0) }
        let message = parts.joined(separator: " ")
        guard !marks.isEmpty else { return message }
        let heading = english ? "Pictures (Darvis redline):" : "사진 (Darvis 리드라인):"
        let lines = marks.sorted { $0.number < $1.number }.map { "\(Redline.marker($0.number, english: english)) \($0.path)" }
        return message + "\n\n" + heading + "\n" + lines.joined(separator: "\n")
    }
}

extension RedlineTranscript {
    public static func singleLine(_ message: String) -> String {
        message.replacingOccurrences(of: "\n\n", with: " — ").replacingOccurrences(of: "\n", with: " ")
    }
}

public enum RedlineFreeze {
    public struct Window: Sendable, Equatable {
        public var id: UInt32
        public var pid: Int32
        public var layer: Int
        public var frame: CGRect
        public init(id: UInt32, pid: Int32, layer: Int, frame: CGRect) { self.id = id; self.pid = pid; self.layer = layer; self.frame = frame }
    }

    public static func target(_ windows: [Window], own: Int32) -> Window? {
        windows.first { $0.layer == 0 && $0.pid != own && $0.frame.width >= 80 && $0.frame.height >= 60 }
    }

    public static func usesFrozen(mark: [CGPoint], frozen: CGRect?) -> Bool {
        guard let frozen else { return false }
        return mark.contains { frozen.contains($0) }
    }

    public enum Source: Sendable, Equatable { case live, frozen, both }

    public static func source(mark: [CGPoint], frozen: CGRect?) -> Source {
        guard usesFrozen(mark: mark, frozen: frozen), let frozen else { return .live }
        return mark.allSatisfy { frozen.contains($0) } ? .frozen : .both
    }

    public static func crop(mark: [CGPoint], frozen: CGRect, display: CGRect) -> CGRect {
        let xs = mark.map(\.x), ys = mark.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return frozen }
        let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if source(mark: mark, frozen: frozen) == .frozen { return RedlineFrame.crop(markBounds: bounds, window: frozen, display: frozen) }
        return RedlineFrame.crop(markBounds: bounds, window: frozen, display: display)
    }

    public static func displays(mark: [CGPoint], frozen: CGRect, among displays: [CGRect]) -> [CGRect] {
        let xs = mark.map(\.x), ys = mark.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return [] }
        let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let area = frozen.union(bounds).insetBy(dx: -RedlineFrame.padding, dy: -RedlineFrame.padding)
        let touched = displays.filter { $0.intersects(area) }
        if !touched.isEmpty { return touched }
        return displays.first { $0.contains(CGPoint(x: bounds.midX, y: bounds.midY)) }.map { [$0] } ?? Array(displays.prefix(1))
    }

    public static func crossingCrop(mark: [CGPoint], frozen: CGRect, displays: [CGRect]) -> CGRect {
        crop(mark: mark, frozen: frozen, display: displays.reduce(frozen) { $0.union($1) })
    }

    public struct Desktops: Sendable, Equatable {
        public private(set) var changes = 0
        public init() {}
        public mutating func changed() { changes += 1 }

        public func keeps(_ source: Source, since mark: Int, frozenOnScreen: Bool?) -> Bool {
            source != .both || (changes == mark && frozenOnScreen == true)
        }
    }

    public struct Capture: Sendable, Equatable {
        private var next = 0
        private var current: Int?
        public init() {}

        public var isPending: Bool { current != nil }

        public mutating func start() -> Int {
            next += 1
            current = next
            return next
        }

        public mutating func cancel() { current = nil }

        public mutating func finish(_ ticket: Int) -> Bool {
            guard current == ticket else { return false }
            current = nil
            return true
        }
    }
}

public enum RedlineFrame {
    public static let padding: CGFloat = 12

    public static func crop(markBounds: CGRect, window: CGRect?, display: CGRect) -> CGRect {
        guard let window, !window.isNull, window.width >= 80, window.height >= 60 else { return display }
        let area = window.union(markBounds).insetBy(dx: -padding, dy: -padding).intersection(display)
        return area.isNull || area.isEmpty ? display : area.integral
    }

    public static func outputSize(points: CGSize, scale: CGFloat) -> CGSize {
        let width = points.width * scale, height = points.height * scale
        let factor = min(1, Redline.maximumLongEdge / max(1, max(width, height)))
        return CGSize(width: max(1, (width * factor).rounded()), height: max(1, (height * factor).rounded()))
    }
}
