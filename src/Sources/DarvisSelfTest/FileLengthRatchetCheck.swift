import Foundation

func fileLengthRatchetCheck() throws {
    var failures = 0
    func check(_ ok: Bool, _ what: String) { if ok { print("PASS: file length: \(what)") } else { failures += 1; print("FAIL: file length: \(what)") } }

    let baseline = """
    # comment
    src/Sources/A/Big.swift 1200
    src/Sources/A/Gone.swift 1500
    exclude src/Sources/Vendor/ vendored
    """
    try withRatchetTree { root in
        try writeLines(1001, to: root, "src/Sources/A/New.swift")
        try writeLines(1200, to: root, "src/Sources/A/Big.swift")
        let result = try FileLengthRatchet.evaluate(repo: root, baselineText: baseline)
        check(result.overLimit.map(\.path) == ["src/Sources/A/New.swift"], "a new 1001-line file fails")
        check(result.overLimit.first.map { $0.lines == 1001 && $0.limit == 1000 } == true, "the failure names its 1000 limit")
        check(FileLengthRatchet.message(result.overLimit[0]).contains("src/Sources/A/New.swift has 1001 lines, limit 1000"),
              "the failure message names file, count and limit")
    }
    try withRatchetTree { root in
        try writeLines(1201, to: root, "src/Sources/A/Big.swift")
        try writeLines(1000, to: root, "src/Sources/A/Edge.swift")
        let result = try FileLengthRatchet.evaluate(repo: root, baselineText: baseline)
        check(result.overLimit.map(\.path) == ["src/Sources/A/Big.swift"], "a baselined file one line over its count fails")
        check(result.overLimit.first?.limit == 1200, "the limit is the baseline count")
    }
    try withRatchetTree { root in
        try writeLines(800, to: root, "src/Sources/A/Big.swift")
        try writeLines(1500, to: root, "src/Sources/A/Gone.swift")
        try writeLines(5000, to: root, "src/Sources/Vendor/Data.swift")
        try writeLines(1500, to: root, "src/Sources/A/notes.txt")
        let result = try FileLengthRatchet.evaluate(repo: root, baselineText: baseline)
        check(result.overLimit.isEmpty, "a shrunk baselined file passes; excluded and non-Swift files are not checked")
        check(result.stale.isEmpty, "nothing is stale while every baselined file exists")
        try writeLines(1200, to: root, "src/Sources/A/Big.swift")
        let regrown = try FileLengthRatchet.evaluate(repo: root, baselineText: baseline)
        check(regrown.overLimit.isEmpty, "the baseline count is not lowered after a shrink")
    }
    try withRatchetTree { root in
        try writeLines(1200, to: root, "src/Sources/A/Big.swift")
        let result = try FileLengthRatchet.evaluate(repo: root, baselineText: baseline)
        check(result.overLimit.isEmpty, "a deleted baselined file passes")
        check(result.stale == ["src/Sources/A/Gone.swift"], "the stale baseline entry is named as a warning")
    }
    check((try? FileLengthRatchet.parse("src/Sources/A/X.swift many")) == nil, "an unreadable baseline line is refused")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
    let baselineText = try String(contentsOf: repo.appendingPathComponent("file-length-baseline.txt"), encoding: .utf8)
    let result = try FileLengthRatchet.evaluate(repo: repo, baselineText: baselineText)
    for path in result.stale {
        print("WARN: file length: baseline lists \(path), which no longer exists; remove its line from file-length-baseline.txt")
    }
    for file in result.overLimit {
        failures += 1
        print("FAIL: file length: " + FileLengthRatchet.message(file))
    }
    fflush(stdout)
    guard failures == 0 else {
        throw CheckError.failed("file length: \(failures) failed: " + result.overLimit.map(FileLengthRatchet.message).joined(separator: " | "))
    }
    print("file length: \(result.scanned) Swift files, none over its limit")
    print("DARVIS_FILE_LENGTH_OK")
    try patternGuardCheck()
}

enum FileLengthRatchet {
    static let defaultLimit = 1000

    struct Baseline: Equatable {
        var limits: [String: Int] = [:]
        var excludes: [String] = []
    }

    struct OverLimit: Equatable {
        let path: String
        let lines: Int
        let limit: Int
    }

    struct Result {
        let overLimit: [OverLimit]
        let stale: [String]
        let scanned: Int
    }

    static func message(_ file: OverLimit) -> String {
        "\(file.path) has \(file.lines) lines, limit \(file.limit). Split the file; "
            + "lower nothing, and ask before raising a number in file-length-baseline.txt (say why in the PR body)."
    }

    static func parse(_ text: String) throws -> Baseline {
        var baseline = Baseline()
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if parts[0] == "exclude" {
                guard parts.count >= 3 else { throw CheckError.failed("file length: exclude needs a path and a reason: \(line)") }
                baseline.excludes.append(parts[1])
            } else {
                guard parts.count == 2, let count = Int(parts[1]), count > 0 else {
                    throw CheckError.failed("file length: unreadable baseline line: \(line)")
                }
                baseline.limits[parts[0]] = count
            }
        }
        return baseline
    }

    static func isExcluded(_ path: String, _ excludes: [String]) -> Bool {
        excludes.contains { $0.hasSuffix("/") ? path.hasPrefix($0) : path == $0 }
    }

    static func lineCount(_ url: URL) throws -> Int {
        try Data(contentsOf: url).reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    static func evaluate(repo: URL, baselineText: String) throws -> Result {
        let baseline = try parse(baselineText)
        let sources = repo.appendingPathComponent("src/Sources", isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw CheckError.failed("file length: cannot read \(sources.path)")
        }
        let prefix = repo.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        var over: [OverLimit] = []
        var scanned = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(prefix) else { continue }
            let path = String(full.dropFirst(prefix.count))
            if isExcluded(path, baseline.excludes) { continue }
            scanned += 1
            let lines = try lineCount(url)
            let limit = baseline.limits[path] ?? defaultLimit
            if lines > limit { over.append(OverLimit(path: path, lines: lines, limit: limit)) }
        }
        let stale = baseline.limits.keys
            .filter { !FileManager.default.fileExists(atPath: repo.appendingPathComponent($0).path) }
            .sorted()
        return Result(overLimit: over.sorted { $0.path < $1.path }, stale: stale, scanned: scanned)
    }
}

private func withRatchetTree(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("darvis-file-length-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

private func writeLines(_ count: Int, to root: URL, _ path: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(String(repeating: "let x = 0\n", count: count).utf8).write(to: url)
}
