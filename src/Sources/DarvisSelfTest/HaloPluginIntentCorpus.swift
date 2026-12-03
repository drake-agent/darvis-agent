import Foundation
import DarvisHost

extension SelfTest {
    struct HaloIntentRow {
        let number: String, phrase: String, plugins: [HaloPluginIntent.Plugin], last: String?, recent: Bool
        let expected: String, head: String
    }

    static let haloIntentCorpusFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/evals/2026-11-11-halo-plugin-intent.md")

    @MainActor static func haloIntentCorpus(_ rig: HaloPluginsRig) async throws {
        let rows = try haloIntentRows(String(contentsOf: haloIntentCorpusFile, encoding: .utf8))
        try require(rows.count >= 40, "the table holds at least 40 phrases (has \(rows.count))")
        let printAll = ProcessInfo.processInfo.environment["HALO_INTENT_CORPUS_PRINT"] == "1"
        var wrong: [String] = []
        for row in rows {
            let got = haloIntentVerdict(HaloPluginIntent.parse(row.phrase, plugins: row.plugins, last: row.last, recent: row.recent))
            if printAll { print("corpus #\(row.number) \(got) | \(row.phrase)") }
            if got != row.expected { wrong.append("#\(row.number) \"\(row.phrase)\": expected \(row.expected), got \(got)") }
            if row.head != row.expected { wrong.append("#\(row.number) head cell \(row.head) is not the expected \(row.expected)") }
        }
        for line in wrong { print("  mismatch \(line)") }
        try require(wrong.isEmpty, "\(wrong.count) corpus mismatch(es) of \(rows.count)")
    }

    static func haloIntentRows(_ markdown: String) throws -> [HaloIntentRow] {
        try markdown.split(separator: "\n").compactMap { line -> HaloIntentRow? in
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 8, let first = cells.dropFirst().first, Int(first) != nil else { return nil }
            var plugins: [HaloPluginIntent.Plugin] = [], last: String?, recent = false
            if cells[3] != "-" {
                for part in cells[3].split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    if part == "recent" { recent = true }
                    else if part.hasPrefix("last=") { last = String(part.dropFirst(5)) }
                    else if part.hasPrefix("plugins=") {
                        for item in part.dropFirst(8).split(separator: ",") {
                            let pair = item.split(separator: "#")
                            guard pair.count == 2 else { throw CheckError.failed("row \(first): bad plugin \(item)") }
                            plugins.append(.init(id: String(pair[1]), name: String(pair[0])))
                        }
                    } else { throw CheckError.failed("row \(first): unknown input \(part)") }
                }
            }
            return HaloIntentRow(number: first, phrase: cells[2], plugins: plugins, last: last, recent: recent,
                                 expected: cells[4], head: cells[6])
        }
    }

    static func haloIntentVerdict(_ intent: HaloPluginIntent?) -> String {
        switch intent {
        case nil: "nil"
        case .build: "build"
        case .fix(let id, _): "fix \(id)"
        case .on(let id): "on \(id)"
        case .off(let id): "off \(id)"
        case .revert: "revert"
        case .list: "list"
        case .polish: "polish"
        case .unclear: "unclear"
        }
    }
}
