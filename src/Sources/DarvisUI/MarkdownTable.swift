import Foundation

package enum MarkdownTable {
    package static func first(in markdown: String) -> (header: [String], rows: [[String]])? {
        for (index, part) in AnswerText.fencedParts(markdown).enumerated() where index.isMultiple(of: 2) {
            let lines = part.split(separator: "\n", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            for start in lines.indices where start + 1 < lines.count && lines[start].contains("|") {
                guard isSeparator(lines[start + 1]) else { continue }
                var rows: [[String]] = []
                var next = start + 2
                while next < lines.count, lines[next].contains("|") {
                    rows.append(cells(lines[next]))
                    next += 1
                }
                return (cells(lines[start]), rows)
            }
        }
        return nil
    }

    static func cells(_ line: String) -> [String] {
        var parts: [String] = [], current = ""
        var escaped = false
        for char in line {
            if escaped {
                current += char == "|" ? "|" : "\\\(char)"
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "|" {
                parts.append(current); current = ""
            } else {
                current.append(char)
            }
        }
        if escaped { current += "\\" }
        parts.append(current)
        parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.first?.isEmpty == true { parts.removeFirst() }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }

    static func isSeparator(_ line: String) -> Bool {
        let cells = cells(line)
        return !cells.isEmpty && line.contains("-") && cells.allSatisfy { cell in
            !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }
}
