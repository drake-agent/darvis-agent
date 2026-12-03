import Foundation

public struct CanvasElementEdit: Equatable, Sendable {
    public static let properties = ["color", "background-color", "font-size", "font-weight", "padding", "border-radius"]
    public static let textLimit = 400
    public static let selectorLimit = 300
    public static let valueLimit = 80
    public static let noteLimit = 1_000
    public static let notSentLine = "요소 변경 보내기 실패 · 카드 그대로"

    public let pick = UUID()
    public let app: UUID
    public let selector: String
    public let tag: String
    public let text: String?
    public let original: [String: String]
    public let rect: CGRect
    public var page: String?

    public var edits: [String: String] = [:]
    public var note: String = ""

    public init?(app: UUID, selector: String, tag: String, text: String?, original: [String: String], rect: CGRect) {
        let tag = tag.lowercased()
        guard let steps = Self.steps(selector), steps.last?.hasPrefix(tag + ":") == true else { return nil }
        self.app = app
        self.selector = (["body"] + steps).joined(separator: " > ")
        self.tag = tag
        self.text = text.map { String($0.prefix(Self.textLimit)) }
        self.original = original.filter { Self.properties.contains($0.key) }.mapValues { String($0.prefix(Self.valueLimit)) }
        self.rect = rect
    }

    public static func picked(_ body: Any, app: UUID) -> CanvasElementEdit? {
        guard let message = body as? [String: Any], let selector = message["selector"] as? String,
              let tag = message["tag"] as? String else { return nil }
        let styles = (message["styles"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        let box = message["rect"] as? [String: Any] ?? [:]
        func number(_ key: String) -> CGFloat { CGFloat((box[key] as? NSNumber)?.doubleValue ?? 0) }
        return CanvasElementEdit(app: app, selector: selector, tag: tag, text: message["text"] as? String, original: styles,
                                 rect: CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height")))
    }

    static func steps(_ selector: String) -> [String]? {
        let parts = selector.components(separatedBy: " > ")
        guard selector.count <= selectorLimit, parts.first == "body", parts.count > 1,
              let step = try? NSRegularExpression(pattern: #"^[a-z][a-z0-9-]{0,31}:nth-of-type\([1-9][0-9]{0,4}\)$"#) else { return nil }
        let rest = Array(parts.dropFirst())
        for part in rest where step.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)) == nil { return nil }
        return rest
    }

    public static func cleanValue(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= valueLimit, !trimmed.contains(where: \.isNewline) else { return nil }
        let lowered = trimmed.lowercased()
        guard !["{", "}", ";", "<", ">", "\\"].contains(where: { lowered.contains($0) }),
              !lowered.contains("url("), !lowered.contains("/*"), !lowered.contains("expression(") else { return nil }
        return trimmed
    }

    @discardableResult
    public mutating func set(_ key: String, _ value: String) -> Bool {
        if key == "text" {
            guard text != nil else { return false }
            let capped = String(value.prefix(Self.textLimit))
            if capped == text { edits["text"] = nil } else { edits["text"] = capped }
            return true
        }
        guard Self.properties.contains(key) else { return false }
        if value.trimmingCharacters(in: .whitespaces).isEmpty || value == original[key] { edits[key] = nil; return true }
        guard let clean = Self.cleanValue(value) else { return false }
        edits[key] = clean
        return true
    }

    public var isEmpty: Bool { edits.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var changeLines: [String] {
        var lines = Self.properties.compactMap { key in edits[key].map { "- \(key) → \($0)" } }
        if let new = edits["text"] { lines.append("- text → " + Self.quoted(new)) }
        return lines
    }

    public static func address(_ page: URL) -> String? {
        if page.isFileURL { return page.path.isEmpty ? nil : fileAddress }
        guard let parts = URLComponents(url: page, resolvingAgainstBaseURL: false), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let raw = parts.percentEncodedHost?.lowercased() else { return nil }
        var host = raw
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, host.count <= 253 else { return nil }
        if host.contains(":") {
            guard host.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") }) else { return nil }
            host = "[" + host + "]"
        } else {
            guard host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else { return nil }
        }
        var port = ""
        if let number = parts.port {
            guard (1...65_535).contains(number) else { return nil }
            if number != (scheme == "http" ? 80 : 443) { port = ":\(number)" }
        }
        return scheme + "://" + host + port
    }

    public static let fileAddress = "file://"

    public func prompt(page: URL, english: Bool = false) -> String? {
        guard let address = Self.address(page) else { return nil }
        let note = String(self.note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.noteLimit))
        guard ([note] + edits.values).allSatisfy({ SecretText.scrub($0) == $0 }) else { return nil }
        var lines: [String] = []
        if english {
            lines.append("On the canvas I picked one element of the app at \(address) and changed it in place. Make the same change in the source code that renders it (not inline styles in the built page), keeping the rest of the page as it is.")
        } else {
            lines.append("캔버스에서 \(address) 화면의 요소 하나를 골라 그 자리에서 바꿨어요. 이 요소를 그리는 소스 코드에 같은 변경을 넣어 주세요 (빌드된 페이지에 인라인 스타일을 넣지 말고, 나머지는 그대로).") // copy:prompt
        }
        lines.append("")
        lines.append("element: <\(tag)> \(selector)")
        let changes = changeLines
        if !changes.isEmpty {
            lines.append(english ? "changes:" : "바꾼 것:") // copy:prompt
            lines.append(contentsOf: changes)
        }
        if !note.isEmpty { lines.append((english ? "also: " : "더 바꿀 것: ") + note) } // copy:prompt
        return lines.joined(separator: "\n")
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\n", with: " ") + "\""
    }
}
