import SwiftUI

package struct AnswerText: View, Equatable {
    let text: String
    package init(_ text: String) { self.text = text }

    package var body: some View {
        switch AnswerTextCache.rendered(text) {
        case .inline(let attributed):
            Text(attributed)
        case .blocks(let blocks):
            MarkdownBlocks(blocks: blocks)
        }
    }

    package static func containsBlockMarkup(_ text: String) -> Bool {
        if !text.contains("```") {
            return proseHasBlockMarkup(text)
        }
        let parts = fencedParts(text)
        for (index, part) in parts.enumerated() where index.isMultiple(of: 2) {
            if proseHasBlockMarkup(part) { return true }
        }
        return false
    }

    private static func proseHasBlockMarkup(_ part: String) -> Bool {
        for line in part.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            guard let first = trimmed.first else { continue }
            if first == ">" { return true }
            if first == "#" {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                if (1...6).contains(hashes.count), let next = trimmed.dropFirst(hashes.count).first, next.isWhitespace { return true }
            }
            if first == "-" || first == "*" || first == "+" {
                if let next = trimmed.dropFirst().first, next.isWhitespace { return true }
            } else if first.isASCII && first.isNumber {
                let digits = trimmed.prefix(while: { $0.isASCII && $0.isNumber })
                let after = trimmed.dropFirst(digits.count)
                if let punct = after.first, (punct == "." || punct == ")"),
                   let sp = after.dropFirst().first, sp.isWhitespace { return true }
            }
            if trimmed.contains("|") { return true }
        }
        return false
    }

    package static func attributed(_ text: String) -> AttributedString {
        if let cached = AnswerTextCache.attributed(for: text) {
            return cached
        }
        let built: AttributedString
        if !text.contains("```") {
            built = inline(text)
        } else {
            var result = AttributedString()
            let parts = fencedParts(text)
            for (index, part) in parts.enumerated() {
                if index.isMultiple(of: 2) {
                    if index > 0, !part.isEmpty { result += AttributedString("\n") }
                    result += inline(part)
                } else {
                    if !result.characters.isEmpty { result += AttributedString("\n") }
                    var code = AttributedString(part)
                    code.font = .system(.body, design: .monospaced)
                    result += code
                }
            }
            built = result
        }
        AnswerTextCache.storeAttributed(built, for: text)
        return built
    }

    static func fencedParts(_ text: String) -> [String] {
        guard text.contains("```") else { return [text] }
        var parts: [String] = [], prose: [Substring] = [], code: [Substring] = []
        var inCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let fence = line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
            if fence && !inCode {
                inCode = true; code = []
            } else if fence && inCode {
                parts.append(prose.joined(separator: "\n")); parts.append(code.joined(separator: "\n"))
                prose = []; inCode = false
            } else if inCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if inCode { prose.append("```"); prose += code }
        parts.append(prose.joined(separator: "\n"))
        return parts
    }

    private static func mayContainInlineMarkup(_ text: String) -> Bool {
        for byte in text.utf8 {
            switch byte {
            case 0x2A,
                 0x5F,
                 0x60,
                 0x5B,
                 0x5D,
                 0x7E,
                 0x5C,
                 0x3C,
                 0x26,
                 0x3A:
                return true
            default:
                continue
            }
        }
        return false
    }

    private static let inlineOptions = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible)

    private static func inline(_ text: String) -> AttributedString {
        guard !text.isEmpty else { return AttributedString() }
        guard mayContainInlineMarkup(text) else { return AttributedString(text) }
        guard var result = try? AttributedString(markdown: escapingArithmetic(text), options: inlineOptions) else {
            return AttributedString(text)
        }
        for run in result.runs {
            guard let url = run.link else { continue }
            if !["http", "https"].contains(url.scheme?.lowercased() ?? "") { result[run.range].link = nil }
        }
        return result
    }

    private static let codeSpanRegex = try! NSRegularExpression(pattern: "(`+)[\\s\\S]*?\\1")
    private static let arithmeticRegex = try! NSRegularExpression(pattern: #"(?<=\d)\*(?=\d)"#)

    static func escapingArithmetic(_ text: String) -> String {
        guard text.utf8.contains(0x2A) else { return text }
        func escape(_ piece: String) -> String {
            guard piece.utf8.contains(0x2A) else { return piece }
            let bytes = Array(piece.utf8)
            var needsRegex = false
            var hasMatch = false
            for i in 0..<bytes.count where bytes[i] == 0x2A {
                if i > 0, i + 1 < bytes.count {
                    let prev = bytes[i - 1], next = bytes[i + 1]
                    if prev >= 0x80 || next >= 0x80 {
                        needsRegex = true; break
                    }
                    if prev >= 0x30 && prev <= 0x39 && next >= 0x30 && next <= 0x39 {
                        hasMatch = true
                    }
                }
            }
            if needsRegex {
                let range = NSRange(location: 0, length: (piece as NSString).length)
                return arithmeticRegex.stringByReplacingMatches(in: piece, range: range, withTemplate: #"\\*"#)
            }
            guard hasMatch else { return piece }
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count + 8)
            for i in 0..<bytes.count {
                let b = bytes[i]
                if b == 0x2A, i > 0, i + 1 < bytes.count,
                   bytes[i - 1] >= 0x30 && bytes[i - 1] <= 0x39,
                   bytes[i + 1] >= 0x30 && bytes[i + 1] <= 0x39 {
                    out.append(0x5C)
                }
                out.append(b)
            }
            return String(decoding: out, as: UTF8.self)
        }
        guard text.utf8.contains(0x60) else { return escape(text) }
        let source = text as NSString
        var output = "", cursor = 0
        for match in codeSpanRegex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += escape(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            output += source.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        return output + escape(source.substring(from: cursor))
    }
}

private enum AnswerTextCache {
    enum Rendered {
        case inline(AttributedString)
        case blocks([RenderedMarkdownBlock])
    }

    private final class RenderedBox: NSObject {
        let value: Rendered
        init(_ value: Rendered) { self.value = value }
    }

    private final class AttributedBox: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    nonisolated(unsafe) private static let renderedCache: NSCache<NSString, RenderedBox> = {
        let cache = NSCache<NSString, RenderedBox>()
        cache.countLimit = 512
        return cache
    }()

    nonisolated(unsafe) private static let attributedCache: NSCache<NSString, AttributedBox> = {
        let cache = NSCache<NSString, AttributedBox>()
        cache.countLimit = 2_048
        return cache
    }()

    static func rendered(_ text: String) -> Rendered {
        let key = text as NSString
        if let hit = renderedCache.object(forKey: key) {
            return hit.value
        }
        let value: Rendered
        if AnswerText.containsBlockMarkup(text) {
            value = .blocks(MarkdownBlock.parse(text).map(RenderedMarkdownBlock.init))
        } else {
            value = .inline(AnswerText.attributed(DisplaySoftBreak.text(text)))
        }
        renderedCache.setObject(RenderedBox(value), forKey: key)
        return value
    }

    static func attributed(for text: String) -> AttributedString? {
        attributedCache.object(forKey: text as NSString)?.value
    }

    static func storeAttributed(_ value: AttributedString, for text: String) {
        attributedCache.setObject(AttributedBox(value), forKey: text as NSString)
    }
}

package enum DisplaySoftBreak {
    private static let tokenExpression = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|https?://\S+|www\.\S+"#)
    private static let protectedExpressions: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"```[\s\S]*?```"#),
        try! NSRegularExpression(pattern: #"`[^`\n]+`"#),
        try! NSRegularExpression(pattern: #"\]\([^)]*\)"#),
    ]

    nonisolated(unsafe) private static let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 2_048
        return c
    }()

    package static func text(_ source: String) -> String {
        guard source.contains("@") || source.contains("://") || source.contains("www.") else { return source }
        let key = source as NSString
        if let hit = cache.object(forKey: key) { return hit as String }
        let ns = source as NSString
        let full = NSRange(location: 0, length: ns.length)
        let matches = tokenExpression.matches(in: source, range: full)
        guard !matches.isEmpty else {
            cache.setObject(key, forKey: key)
            return source
        }
        let protected = protectedRanges(in: source, full: full)
        var result = ""
        var cursor = 0
        for match in matches {
            if !protected.isEmpty, protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
            let start = match.range.location
            let end = start + match.range.length
            result += ns.substring(with: NSRange(location: cursor, length: start - cursor))
            result += broken(ns.substring(with: match.range))
            cursor = end
        }
        if cursor == 0 {
            cache.setObject(key, forKey: key)
            return source
        }
        result += ns.substring(from: cursor)
        cache.setObject(result as NSString, forKey: key)
        return result
    }

    private static func protectedRanges(in source: String, full: NSRange) -> [NSRange] {
        let hasTick = source.utf8.contains(0x60)
        let hasLink = source.contains("](")
        guard hasTick || hasLink else { return [] }
        var ranges: [NSRange] = []
        if hasTick {
            ranges += protectedExpressions[0].matches(in: source, range: full).map(\.range)
            ranges += protectedExpressions[1].matches(in: source, range: full).map(\.range)
        }
        if hasLink {
            ranges += protectedExpressions[2].matches(in: source, range: full).map(\.range)
        }
        return ranges
    }

    private static func broken(_ token: String) -> String {
        var output = ""
        let characters = Array(token)
        for (index, character) in characters.enumerated() {
            output.append(character)
            let last = index + 1 == characters.count
            if last || character == ":" { continue }
            if ".-@".contains(character), characters[index + 1] != "\u{200B}" {
                output.append("\u{200B}")
            }
        }
        return output
    }
}

private enum RenderedMarkdownBlock {
    case prose(AttributedString)
    case heading(Int, AttributedString)
    case quote(AttributedString)
    case item(String, AttributedString)
    case code(String)
    case table(header: [AttributedString], rows: [[AttributedString]])

    init(_ block: MarkdownBlock) {
        switch block {
        case .prose(let body): self = .prose(AnswerText.attributed(DisplaySoftBreak.text(body)))
        case .heading(let level, let body): self = .heading(level, AnswerText.attributed(DisplaySoftBreak.text(body)))
        case .quote(let body): self = .quote(AnswerText.attributed(DisplaySoftBreak.text(body)))
        case .item(let marker, let body): self = .item(marker, AnswerText.attributed(DisplaySoftBreak.text(body)))
        case .code(let body): self = .code(body)
        case .table(let header, let rows):
            self = .table(
                header: header.map { AnswerText.attributed(DisplaySoftBreak.text($0)) },
                rows: rows.map { row in row.map { AnswerText.attributed(DisplaySoftBreak.text($0)) } }
            )
        }
    }
}

private struct MarkdownBlocks: View {
    let blocks: [RenderedMarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    @ViewBuilder private func blockView(_ block: RenderedMarkdownBlock) -> some View {
        switch block {
        case .prose(let body):
            Text(body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let body):
            Text(body)
                .font(level <= 2 ? .headline : .callout.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .quote(let body):
            HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.5)).frame(width: 2)  // design-ok:
                Text(body)
                    .foregroundStyle(.darvisSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .item(let marker, let body):
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(verbatim: marker).foregroundStyle(.darvisSecondary).fixedSize()
                Text(body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let body):
            Text(verbatim: body)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .table(let header, let rows):
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRow(header, header: true)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        tableRow(row, header: false)
                    }
                }
            }
        }
    }

    private func tableRow(_ cells: [AttributedString], header: Bool) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                Text(cell)
                    .font(header ? .callout.weight(.medium) : .callout)
                    .lineLimit(2)
                    .frame(minWidth: 72, alignment: .leading)
            }
        }
        .darvisPadding(.vertical, .tight)
    }
}

private enum MarkdownBlock {
    case prose(String)
    case heading(Int, String)
    case quote(String)
    case item(String, String)
    case code(String)
    case table(header: [String], rows: [[String]])

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let parts = AnswerText.fencedParts(text)
        for (index, part) in parts.enumerated() {
            if index.isMultiple(of: 2) {
                blocks.append(contentsOf: prose(part))
            } else if !part.isEmpty {
                blocks.append(.code(part))
            }
        }
        return blocks
    }

    private static func prose(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraph = []
            if !joined.isEmpty { blocks.append(.prose(joined)) }
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flush(); index += 1; continue }
            if isTableLine(trimmed) {
                flush()
                var tableLines: [String] = []
                while index < lines.count, isTableLine(lines[index].trimmingCharacters(in: .whitespaces)) {
                    tableLines.append(lines[index])
                    index += 1
                }
                if let table = table(from: tableLines) { blocks.append(table) }
                continue
            }
            if let heading = heading(trimmed) {
                flush(); blocks.append(heading); index += 1; continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                var quotes: [String] = []
                while index < lines.count {
                    let line = lines[index].trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix(">") else { break }
                    quotes.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                let body = quotes.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty { blocks.append(.quote(body)) }
                continue
            }
            if let item = listItem(trimmed) {
                flush(); blocks.append(item); index += 1; continue
            }
            paragraph.append(raw)
            index += 1
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        guard line.first == "#" else { return nil }
        let hashes = line.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = line[hashes.endIndex...]
        guard let first = rest.first, first.isWhitespace else { return nil }
        let body = rest.drop(while: { $0.isWhitespace })
        return .heading(hashes.count, String(body))
    }

    private static func listItem(_ line: String) -> MarkdownBlock? {
        guard let first = line.first else { return nil }
        if first == "-" || first == "*" || first == "+" {
            let rest = line.dropFirst()
            guard let sp = rest.first, sp.isWhitespace else { return nil }
            return .item(String(first), String(rest.drop(while: { $0.isWhitespace })))
        }
        guard first.isASCII && first.isNumber else { return nil }
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        let afterDigits = line[digits.endIndex...]
        guard let punct = afterDigits.first, (punct == "." || punct == ")") else { return nil }
        let afterPunct = afterDigits.dropFirst()
        guard let sp = afterPunct.first, sp.isWhitespace else { return nil }
        return .item(String(digits) + String(punct), String(afterPunct.drop(while: { $0.isWhitespace })))
    }

    private static func isTableLine(_ line: String) -> Bool { line.contains("|") }

    private static func cells(_ line: String) -> [String] {
        var parts = line.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if parts.first?.isEmpty == true { parts.removeFirst() }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }

    private static func isSeparator(_ cells: [String]) -> Bool {
        !cells.isEmpty && cells.allSatisfy { cell in
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && trimmed.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func table(from lines: [String]) -> MarkdownBlock? {
        var rows = lines.map(cells).filter { !$0.isEmpty }
        if rows.count >= 2, isSeparator(rows[1]) { rows.remove(at: 1) }
        rows.removeAll(where: isSeparator)
        guard let header = rows.first, !header.isEmpty else { return nil }
        return .table(header: header, rows: Array(rows.dropFirst()))
    }
}
