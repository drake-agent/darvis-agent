import Foundation
import CoreGraphics

public struct PointingAttachment: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case stroke, pointer }
    public var number: Int
    public var kind: Kind
    public var path: String
    public var seconds: Double?
    public var screenRect: PointingRect
    public var text: String?
    public var id: Int { number }

    public init(number: Int, kind: Kind, path: String, seconds: Double?, screenRect: PointingRect, text: String? = nil) {
        self.number = number; self.kind = kind; self.path = path; self.seconds = seconds; self.screenRect = screenRect; self.text = text
    }

    public func marker(english: Bool) -> String { PointingMarkers.marker(number, english: english) }

    public static func validate(_ attachments: [PointingAttachment]) throws {
        let numbers = attachments.map(\.number)
        guard attachments.count <= StrokeDetector.maximumStrokes,
              numbers.allSatisfy({ (1...StrokeDetector.maximumStrokes).contains($0) }), zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 }),
              attachments.allSatisfy({ $0.path.hasPrefix("/") && $0.path.hasSuffix(".png") && $0.path.utf8.count <= 1024
                  && !$0.path.contains("/../") && $0.screenRect.isFinite && ($0.text?.count ?? 0) <= 4000 }),
              attachments.filter({ $0.kind == .pointer }).count <= 1,
              !attachments.contains(where: { $0.kind == .pointer }) || attachments.count == 1 else {
            throw DarvisError.invalidRequest
        }
    }
}

public struct PointingRect: Codable, Sendable, Equatable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(_ rect: CGRect) { x = rect.minX; y = rect.minY; width = rect.width; height = rect.height }
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var isFinite: Bool { [x, y, width, height].allSatisfy(\.isFinite) && width >= 0 && height >= 0 }
}

public struct StrokeDetector: Sendable {
    public static let minimumLength: CGFloat = 60
    public static let restRadius: CGFloat = 8
    public static let restSeconds: TimeInterval = 0.3
    public static let maximumStrokes = 5

    public struct Stroke: Sendable, Equatable {
        public let points: [CGPoint]
        public let endTime: TimeInterval
        public init(points: [CGPoint], endTime: TimeInterval) { self.points = points; self.endTime = endTime }
        public var bounds: CGRect {
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    public enum Event: Sendable, Equatable {
        case stroke(Stroke)
        case ignored
    }

    public private(set) var path: [CGPoint] = []
    public private(set) var strokeCount = 0
    private var length: CGFloat = 0
    private var restAnchor: CGPoint?
    private var restSince: TimeInterval = 0

    public init() {}

    public mutating func add(_ point: CGPoint, at time: TimeInterval) -> Event? {
        if let last = path.last, hypot(point.x - last.x, point.y - last.y) < 0.5, restAnchor != nil { return restCheck(at: time) }
        path.append(point)
        guard let anchor = restAnchor else { restAnchor = point; restSince = time; return nil }
        let hop = hypot(point.x - anchor.x, point.y - anchor.y)
        guard hop > Self.restRadius else { return restCheck(at: time) }
        length += hop
        restAnchor = point
        restSince = time
        return nil
    }

    private mutating func restCheck(at time: TimeInterval) -> Event? {
        guard length >= Self.minimumLength, time - restSince >= Self.restSeconds else { return nil }
        return end(at: restSince, keep: path.count)
    }

    public mutating func release(at time: TimeInterval) -> Event? {
        guard length >= Self.minimumLength else { return nil }
        return end(at: time, keep: path.count)
    }

    private mutating func end(at time: TimeInterval, keep: Int) -> Event {
        let points = Array(path.prefix(max(1, keep)))
        let start = path.last ?? .zero
        path = [start]; length = 0; restAnchor = start; restSince = time
        strokeCount += 1
        guard strokeCount <= Self.maximumStrokes else { return .ignored }
        return .stroke(Stroke(points: points, endTime: time))
    }
}

public enum PointingGeometry {
    public static let minimumPadding: CGFloat = 120
    public static let minimumSize = CGSize(width: 400, height: 300)
    public static let maximumLongEdge = 1280

    public static func crop(around box: CGRect, in display: CGRect) -> CGRect {
        let padX = max(minimumPadding, box.width * 0.5), padY = max(minimumPadding, box.height * 0.5)
        var rect = box.insetBy(dx: -padX, dy: -padY)
        if rect.width < minimumSize.width { rect = rect.insetBy(dx: -(minimumSize.width - rect.width) / 2, dy: 0) }
        if rect.height < minimumSize.height { rect = rect.insetBy(dx: 0, dy: -(minimumSize.height - rect.height) / 2) }
        rect.size.width = min(rect.width, display.width)
        rect.size.height = min(rect.height, display.height)
        rect.origin.x = min(max(rect.minX, display.minX), display.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, display.minY), display.maxY - rect.height)
        return rect.integral.intersection(display)
    }

    public static func outputSize(points: CGSize, scale: CGFloat) -> CGSize {
        let width = points.width * scale, height = points.height * scale
        let factor = min(1, CGFloat(maximumLongEdge) / max(1, max(width, height)))
        return CGSize(width: (width * factor).rounded(), height: (height * factor).rounded())
    }
}

public enum PointingMarkers {
    public static func marker(_ number: Int, english: Bool) -> String { english ? "[image \(number)]" : "[이미지 \(number)]" }

    public static func insert(into transcript: String, attachments: [PointingAttachment], duration: TimeInterval, english: Bool) -> String {
        let words = transcript.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !attachments.isEmpty else { return transcript }
        var boundaries = [0]
        for word in words { boundaries.append(boundaries.last! + word.count + (boundaries.count == 1 ? 0 : 1)) }
        let total = boundaries.last ?? 0
        var after: [Int: [String]] = [:]
        for attachment in attachments.sorted(by: { $0.number < $1.number }) {
            let marker = attachment.marker(english: english)
            guard let seconds = attachment.seconds, attachment.kind == .stroke, duration > 0 else {
                after[words.count, default: []].append(marker); continue
            }
            let target = Double(total) * min(1, max(0, seconds / duration))
            let index = boundaries.indices.min { abs(Double(boundaries[$0]) - target) < abs(Double(boundaries[$1]) - target) } ?? words.count
            after[index, default: []].append(marker)
        }
        var parts: [String] = after[0] ?? []
        for (index, word) in words.enumerated() {
            parts.append(word)
            parts += after[index + 1] ?? []
        }
        return parts.joined(separator: " ")
    }

    public static func isDeictic(_ transcript: String) -> Bool {
        transcript.range(of: #"이거|이것|이건|이걸|여기|저거|저기|그거|이 사람|이 부분|\b(?:this|that|here|these|those)\b"#,
                         options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func markers(in text: String) -> [(number: Int, range: Range<String.Index>)] {
        guard let expression = try? NSRegularExpression(pattern: #"\[(?:이미지|image) (\d)\]"#) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), let numberRange = Range(match.range(at: 1), in: text),
                  let number = Int(text[numberRange]) else { return nil }
            return (number, range)
        }
    }
}

public enum PointingStore {
    public static let maximumAge: TimeInterval = 7 * 24 * 3600
    public static let maximumFiles = 200

    public static func directory(base: URL) -> URL { base.appendingPathComponent("pointing", isDirectory: true) }

    @discardableResult
    public static func prune(base: URL, now: Date = Date()) -> Int {
        let manager = FileManager.default, root = directory(base: base)
        guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return 0 }
        var files: [(url: URL, date: Date)] = []
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true {
            for file in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where file.lastPathComponent.hasPrefix("ref-") && file.pathExtension == "png" {
                files.append((file, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast))
            }
        }
        files.sort { $0.date > $1.date }
        var removed = 0
        for (index, file) in files.enumerated() where now.timeIntervalSince(file.date) > maximumAge || index >= maximumFiles {
            if (try? manager.removeItem(at: file.url)) != nil { removed += 1 }
        }
        for folder in folders where ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? ["x"]).isEmpty {
            try? manager.removeItem(at: folder)
        }
        return removed
    }
}

public final class PointingFolder: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var cancelled = false

    public init(base: URL, session: UUID = UUID()) {
        url = PointingStore.directory(base: base).appendingPathComponent(session.uuidString.lowercased(), isDirectory: true)
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }

    public func save(_ data: Data, number: Int, kind: PointingAttachment.Kind, seconds: Double?, rect: CGRect) throws -> PointingAttachment {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = url.appendingPathComponent("ref-\(number).png")
            guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw DarvisError.transport("가리킨 곳 그림 저장 실패")
            }
            return PointingAttachment(number: number, kind: kind, path: file.path, seconds: seconds, screenRect: PointingRect(rect))
        }
    }

    public func cancel() {
        lock.withLock {
            cancelled = true
            try? FileManager.default.removeItem(at: url)
        }
    }
}
