import SwiftUI

package struct AnswerText: View {
    let text: String
    package init(_ text: String) { self.text = text }

    package var body: some View {
        if Self.containsBlockMarkup(text) {
            MarkdownBlocks(text: text)
        } else {
            Text(Self.attributed(DisplaySoftBreak.text(text)))
        }
    }

    package static func containsBlockMarkup(_ text: String) -> Bool {
        let parts = fencedParts(text)
        for (index, part) in parts.enumerated() where index.isMultiple(of: 2) {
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
        }
        return false
    }

    package static func attributed(_ text: String) -> AttributedString {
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
        return result
    }

    static func fencedParts(_ text: String) -> [String] {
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

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard var result = try? AttributedString(markdown: escapingArithmetic(text), options: options) else {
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
            let range = NSRange(location: 0, length: (piece as NSString).length)
            return arithmeticRegex.stringByReplacingMatches(in: piece, range: range, withTemplate: #"\\*"#)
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

package enum DisplaySoftBreak {
    private static let tokenExpression = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|https?://\S+|www\.\S+"#)
    private static let protectedExpressions: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"```[\s\S]*?```"#),
        try! NSRegularExpression(pattern: #"`[^`\n]+`"#),
        try! NSRegularExpression(pattern: #"\]\([^)]*\)"#),
    ]

    package static func text(_ source: String) -> String {
        guard source.contains("@") || source.contains("://") || source.contains("www.") else { return source }
        let ns = source as NSString
        let full = NSRange(location: 0, length: ns.length)
        let matches = tokenExpression.matches(in: source, range: full)
        guard !matches.isEmpty else { return source }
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
        if cursor == 0 { return source }
        result += ns.substring(from: cursor)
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

private struct MarkdownBlocks: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    @ViewBuilder private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .prose(let body):
            Text(AnswerText.attributed(DisplaySoftBreak.text(body)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let body):
            Text(AnswerText.attributed(DisplaySoftBreak.text(body)))
                .font(level <= 2 ? .headline : .callout.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        case .quote(let body):
            HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.5)).frame(width: 2)  // design-ok:
                Text(AnswerText.attributed(DisplaySoftBreak.text(body)))
                    .foregroundStyle(.darvisSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .item(let marker, let body):
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(verbatim: marker).foregroundStyle(.darvisSecondary).fixedSize()
                Text(AnswerText.attributed(DisplaySoftBreak.text(body)))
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

    private func tableRow(_ cells: [String], header: Bool) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                Text(AnswerText.attributed(DisplaySoftBreak.text(cell)))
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
        guard let match = line.range(of: #"^(#{1,6})\s+"#, options: .regularExpression) else { return nil }
        let marks = line[match].filter { $0 == "#" }.count
        return .heading(marks, String(line[match.upperBound...]))
    }

    private static func listItem(_ line: String) -> MarkdownBlock? {
        guard let match = line.range(of: #"^([-*+]|\d+[.)])\s+"#, options: .regularExpression) else { return nil }
        let marker = String(line[match]).trimmingCharacters(in: .whitespaces)
        return .item(marker, String(line[match.upperBound...]))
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
