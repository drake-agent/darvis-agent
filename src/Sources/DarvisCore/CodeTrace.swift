import Foundation
import CoreGraphics

public enum CodeTrace {
    static let keywords = ["어디서 나와", "어디서 나오", "왜 이래", "왜 이렇게", "뭐로 만든", "어느 코드", "무슨 코드", "where does", "why is this"]

    public static func asks(_ words: String) -> Bool {
        let text = words.lowercased()
        return keywords.contains { text.contains($0) }
    }

    public static let maxEntries = 3
    public static let snippetLines = 12
    public static let snippetBytes = 4_096
    public static let margin: CGFloat = 12
    public static let notFound = "못 찾았어요"
    public static let noPicture = "아직 화면을 못 찍었어요" // copy:voice

    public static func crop(mark: CGRect, node: CGRect, bar: CGFloat, imageSize: CGSize) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, node.height > bar else { return nil }
        let body = CGRect(x: node.minX, y: node.minY + bar, width: node.width, height: node.height - bar)
        let marked = mark.standardized.intersection(body)
        guard !marked.isNull, marked.width > 0 || marked.height > 0 else { return nil }
        let area = marked.insetBy(dx: -margin, dy: -margin).intersection(body)
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
        let scale = max(body.width / imageSize.width, body.height / imageSize.height)
        let offsetX = (body.width - imageSize.width * scale) / 2
        let pixels = CGRect(x: (area.minX - body.minX - offsetX) / scale, y: (area.minY - body.minY) / scale,
                            width: area.width / scale, height: area.height / scale)
            .intersection(CGRect(origin: .zero, size: imageSize)).integral
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return nil }
        return pixels
    }

    public static let instruction = "Code trace mode: the user circled part of an app's screen (the picture they attach) and asks where it comes from. Find, by reading this folder's source files, the lines that make that part, committed or not. Do not review a diff, do not change any file and do not run commands that change anything. Reply with at most 3 entries, each a line `CODE: <path relative to this folder>:<line>` followed by a line `WHY: <one sentence>`."

    public static func prompt(words: String, url: URL, picture: String, brief: String? = nil) -> String {
        let address = url.isFileURL ? url.lastPathComponent : url.absoluteString
        let lead = brief.flatMap { $0.hasPrefix(CanvasBoardBrief.heading) && $0.utf8.count <= CanvasBoardBrief.blockLimit ? $0 + "\n\n" : nil } ?? ""
        return lead + """
        Alex가 앱 화면(\(address))의 일부에 동그라미를 치고 물었어요: "\(words.trimmingCharacters(in: .whitespacesAndNewlines))"
        동그라미 친 부분의 사진: \(picture)
        이 폴더의 코드에서 그 부분을 만드는 곳을 찾으세요. 파일은 하나도 바꾸지 마세요.
        답은 최대 3개, 각각 두 줄로 쓰세요:
        CODE: <이 폴더 기준 상대 경로>:<줄 번호>
        WHY: <그 줄이 그 부분을 만드는 이유 한 문장>
        """ // copy:prompt
    }

    public struct Entry: Sendable, Equatable {
        public var path: String
        public var line: Int
        public var why: String
        public init(path: String, line: Int, why: String) { self.path = path; self.line = line; self.why = why }
    }

    public static func parse(_ reply: String) -> [Entry] {
        let lines = reply.components(separatedBy: .newlines).map(clean)
        var entries: [Entry] = []
        for (index, line) in lines.enumerated() where line.uppercased().hasPrefix("CODE:") {
            let target = String(line.dropFirst("CODE:".count)).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            guard let colon = target.lastIndex(of: ":"), let number = Int(target[target.index(after: colon)...]), number >= 1 else { continue }
            let path = String(target[..<colon]).trimmingCharacters(in: .whitespaces)
            guard relative(path) else { continue }
            let why = lines.dropFirst(index + 1).first { !$0.isEmpty }.flatMap { next -> String? in
                next.uppercased().hasPrefix("WHY:") ? String(next.dropFirst("WHY:".count)).trimmingCharacters(in: .whitespaces) : nil
            } ?? ""
            entries.append(Entry(path: path, line: number, why: why))
            if entries.count == maxEntries { break }
        }
        return entries
    }

    static func clean(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        for prefix in ["- ", "* ", "• "] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "*`")).trimmingCharacters(in: .whitespaces)
    }

    static func relative(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\\") else { return false }
        return !path.split(separator: "/").contains("..")
    }

    public static func snippet(folder: URL, path: String, line: Int) -> CodeTraceSnippet.Text? {
        guard relative(path), line >= 1 else { return nil }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let file = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard file.path.hasPrefix(base),
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? .max) <= 2_000_000,
              let data = try? Data(contentsOf: file), !data.contains(0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        guard line <= lines.count else { return nil }
        let end = min(lines.count, max(line + snippetLines / 2, snippetLines))
        let start = max(1, end - snippetLines + 1)
        let body = lines[(start - 1)..<end].joined(separator: "\n")
        guard body.utf8.count <= snippetBytes else { return nil }
        return CodeTraceSnippet.Text(start: start, text: body)
    }
}

public struct CodeTraceSnippet: Codable, Sendable, Equatable {
    public struct Text: Sendable, Equatable {
        public var start: Int
        public var text: String
    }
    public var path: String
    public var line: Int
    public var start: Int
    public var snippet: String
    public var why: String
    public init(path: String, line: Int, start: Int, snippet: String, why: String) {
        self.path = path; self.line = line; self.start = start; self.snippet = snippet; self.why = why
    }
}

public struct CodeTraceRequest: Codable, Sendable, Equatable {
    public var app: UUID
    public var words: String
    public var picture: PointingAttachment
    public var requestID: UUID
    public var url: URL?
    public var brief: String?
    public init(app: UUID, words: String, picture: PointingAttachment, requestID: UUID, url: URL? = nil, brief: String? = nil) {
        self.app = app; self.words = words; self.picture = picture; self.requestID = requestID; self.url = url; self.brief = brief
    }
}

extension TaskStore {
    public func setCodeTrace(_ id: UUID, snippets: [CodeTraceSnippet]) throws {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].traceOf != nil else { return }
        var next = records
        next[index].codeTrace = snippets
        try persist(next)
        records = next
    }
}
