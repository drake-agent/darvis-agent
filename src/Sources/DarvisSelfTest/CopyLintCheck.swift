import Foundation

// copy:voice
// copy:prompt
func copyLintCheck(writeBaseline: Bool = false) throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../..").standardized
    let baselineURL = repo.appendingPathComponent("design/copy-baseline.tsv")
    let found = try CopyLint.scan(repo: repo)

    if writeBaseline {
        let header = "# Copy lint baseline (design/COPY.md). One line per existing violation: path<TAB>rule<TAB>text.\n"
            + "# This list may only shrink. Regenerate with: darvis-selftest --copy-lint-write-baseline\n"
        try Data((header + found.map(\.baselineLine).sorted().joined(separator: "\n") + "\n").utf8).write(to: baselineURL)
        print("copy lint: wrote \(found.count) baseline lines to design/copy-baseline.tsv")
        return
    }

    var failures = 0
    func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("FAIL: copy lint: \(what)") } }
    check(CopyLint.rules(kind: .button, text: "보내기").isEmpty, "a short action noun passes")
    check(CopyLint.rules(kind: .text, text: "저장했어요").contains("yo"), "a chrome line ending in 요 fails")
    check(CopyLint.rules(kind: .title, text: "지울까요?").isEmpty, "a confirm question keeps 해요체")
    check(CopyLint.rules(kind: .text, text: "권한 필요").isEmpty, "필요 is a noun, not 해요체")
    check(CopyLint.rules(kind: .text, text: "다시 확인해 주세요").contains("please"), "해 주세요 fails")
    check(CopyLint.rules(kind: .text, text: "설정에서 바꿀 수 있어요").contains("can"), "할 수 있어요 fails")
    check(CopyLint.rules(kind: .text, text: "파일을 만들지 못함").contains("clipped"), "the clipped 못함 form fails")
    check(CopyLint.rules(kind: .text, text: "서버 주소").contains("word:서버"), "builder words fail")
    check(CopyLint.rules(kind: .button, text: "숨기기").isEmpty, "숨기기 is not the word 기기")
    check(CopyLint.rules(kind: .button, text: "프로젝트 폴더 선택하기").contains("len>8"), "a long button fails")
    check(CopyLint.rules(kind: .button, text: "\\(name) 열기").isEmpty, "interpolations do not count toward length")
    check(CopyLint.visible(#"확인 \(d.formatted(date: f(x) ? .a : .b, time: .c))"#) == "확인", "nested interpolations are dropped")
    check(CopyLint.rules(kind: .button, text: "Claude Code 받기").isEmpty, "Latin letters count half a glyph")
    check(CopyLint.rules(kind: .button, text: "남은 작업 이어하기").contains("len>8"), "Hangul counts a full glyph")
    check(CopyLint.rules(kind: .title, text: "Claude Code에 Darvis 연결을 추가할까요?").isEmpty, "a confirm question gets the one-line limit")
    check(CopyLint.literals(in: #"Text("자동 · \(v.first ?? "기본") 목소리")"#).map(\.text) == [#"자동 · \(v.first ?? "기본") 목소리"#],
          "a quoted string inside an interpolation stays in its literal")
    let beforeScopeCases = failures
    copyLintScopeCases(check)
    if failures == beforeScopeCases { print("PASS: copy lint: scope cases C1-C7") }

    let baselineText = (try? String(contentsOf: baselineURL, encoding: .utf8)) ?? ""
    check(!baselineText.isEmpty, "design/copy-baseline.tsv is readable")
    var allowed: [String: Int] = [:]
    for line in baselineText.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#") {
        allowed[String(line), default: 0] += 1
    }
    var current: [String: Int] = [:]
    for violation in found { current[violation.baselineLine, default: 0] += 1 }

    var new: [CopyLint.Violation] = []
    var seen: [String: Int] = [:]
    for violation in found {
        seen[violation.baselineLine, default: 0] += 1
        if seen[violation.baselineLine]! > allowed[violation.baselineLine, default: 0] { new.append(violation) }
    }
    for violation in new {
        failures += 1
        print("FAIL: copy lint: \(violation.path):\(violation.line) [\(violation.rules.joined(separator: ","))] \(violation.text)")
    }
    let stale = allowed.filter { current[$0.key, default: 0] < $0.value }
    for (line, _) in stale.sorted(by: { $0.key < $1.key }) {
        failures += 1
        print("FAIL: copy lint: baseline line no longer matches (fixed? remove it): \(line)")
    }
    if !new.isEmpty { print("copy lint: fix the copy per design/COPY.md; mark Darvis's own speech with // copy:voice") }
    if !stale.isEmpty { print("copy lint: shrink the baseline with darvis-selftest --copy-lint-write-baseline") }

    fflush(stdout)
    guard failures == 0 else { throw CheckError.failed("copy lint: \(failures) failed") }
    print("copy lint: \(found.count) baseline violations, no new ones")
    print("DARVIS_COPY_LINT_OK")
}

enum CopyLint {
    enum Kind: String { case button, status, title, label, input, hint, text, hidden }

    struct Violation {
        let path: String
        let line: Int
        let text: String
        let rules: [String]
        var baselineLine: String { "\(path)\t\(rules.joined(separator: ","))\t\(text)" }
    }

    static let roots = ["src/Sources/DarvisMac", "src/Sources/DarvisUI", "src/iOS"]

    static let contexts: [(token: String, kind: Kind)] = [
        ("Text(", .text), ("Button(", .button), ("Menu(", .button), ("Link(", .button),
        ("Label(", .label), ("Toggle(", .label), ("Picker(", .label), ("LabeledContent(", .label), ("label:", .label),
        ("TextField(", .input), ("SecureField(", .input), ("placeholder:", .input), ("prompt:", .input),
        ("Section(", .title), ("DisclosureGroup(", .title), (".navigationTitle(", .title), (".alert(", .title),
        (".confirmationDialog(", .title), ("title:", .title),
        ("ProgressView(", .status),
        (".help(", .hint), ("detail:", .hint), ("hint:", .hint), ("subtitle:", .hint),
        ("keywords:", .hidden),
        (".accessibilityLabel(", .hint), (".accessibilityHint(", .hint), (".accessibilityValue(", .hint),
    ]

    static let limits: [Kind: Int] = [.button: 8, .status: 10, .title: 20, .label: 24]
    static let otherLimit = 40

    private static let hangul = try! NSRegularExpression(pattern: "[가-힣]")
    private static let banned: [(word: String, regex: NSRegularExpression)] =
        ["서버", "기기", "등록", "봇", "토큰", "요청", "조회", "반영", "죄송", "미안"].map { word in
            let pattern = word == "기기" ? "(?<![가-힣])기기" : word == "봇" ? "(?<![가-힣])봇(?![가-힣])" : word
            return (word, try! NSRegularExpression(pattern: pattern))
        }

    static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func visible(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "(" {
                var depth = 1
                i += 2
                while i < chars.count, depth > 0 {
                    if chars[i] == "(" { depth += 1 } else if chars[i] == ")" { depth -= 1 }
                    i += 1
                }
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func width(_ text: String) -> Double {
        text.reduce(0) { $0 + ($1.isASCII ? 0.5 : 1) }
    }

    private static let innerYo = try! NSRegularExpression(pattern: #"(?<![필중개주수])요(?:[.,!]\s|\s·)"#)

    static func rules(kind: Kind, text: String) -> [String] {
        let shown = visible(text)
        var core = shown
        while let last = core.last, ".!…·:) ".contains(last) { core.removeLast() }
        var found: [String] = []
        let nounEnding = ["필요", "중요", "개요", "주요", "수요"].contains { core.hasSuffix($0) }
        if (core.hasSuffix("요") && !nounEnding && !shown.hasSuffix("요?")) || matches(innerYo, shown) { found.append("yo") }
        if shown.contains("주세요") { found.append("please") }
        if shown.contains("수 있어요") || shown.contains("수 있습니다") { found.append("can") }
        if core.hasSuffix("못함") { found.append("clipped") }
        for (word, regex) in banned where matches(regex, shown) { found.append("word:\(word)") }
        let limit = shown.hasSuffix("요?") ? otherLimit : limits[kind] ?? otherLimit
        if width(shown) > Double(limit) { found.append("len>\(limit)") }
        return found
    }

    static func literals(in line: String) -> [(offset: Int, text: String)] {
        let chars = Array(line)
        var result: [(Int, String)] = []
        var i = 0
        while i < chars.count {
            guard chars[i] == "\"" else { i += 1; continue }
            let start = i
            i += 1
            var body = ""
            var depth = 0
            var inner = false
            while i < chars.count {
                let c = chars[i]
                if inner {
                    if c == "\\", i + 1 < chars.count { body.append(c); body.append(chars[i + 1]); i += 2; continue }
                    if c == "\"" { inner = false }
                } else if depth > 0 {
                    if c == "\"" { inner = true } else if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
                } else if c == "\\", i + 1 < chars.count {
                    body.append(c); body.append(chars[i + 1])
                    if chars[i + 1] == "(" { depth = 1 }
                    i += 2
                    continue
                } else if c == "\"" {
                    break
                }
                body.append(c)
                i += 1
            }
            if i < chars.count { result.append((start, body)) }
            i += 1
        }
        return result
    }

    enum Area { case ui, guide, host }

    static let guideFiles = ["src/Sources/DarvisMac/UsageGuide.swift", "src/Sources/DarvisUI/PhoneUsageGuide.swift"]
    static let hostRoots = ["src/Sources/DarvisHost", "src/Sources/DarvisCore"]

    static func area(for path: String) -> Area? {
        if guideFiles.contains(path) { return .guide }
        if roots.contains(where: { path.hasPrefix($0 + "/") }) { return .ui }
        if hostRoots.contains(where: { path.hasPrefix($0 + "/") }) { return .host }
        return nil
    }

    static let hostContexts: [(token: String, kind: Kind)] = [("DarvisError.", .hint), ("fail(", .hint)]

    static let skipMarkers = ["copy:voice", "copy:fixture", "copy:prompt"]

    private static let builtString = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_.])(?:return(?![A-Za-z0-9_])|(?:let|var)\s+[A-Za-z_][A-Za-z0-9_]*\s*(?::[^=]*)?=(?!=)|[A-Za-z_][A-Za-z0-9_.]*\s*\+?=(?!=))"#)

    static func tokens(in line: String, _ contexts: [(token: String, kind: Kind)]) -> [(offset: Int, kind: Kind)] {
        var tokens: [(offset: Int, kind: Kind)] = []
        for (token, kind) in contexts {
            var search = line.startIndex
            while let range = line.range(of: token, range: search..<line.endIndex) {
                let before = range.lowerBound == line.startIndex ? " " : line[line.index(before: range.lowerBound)]
                let needsBoundary = token.hasSuffix(":") || token.first?.isLetter == true
                if !needsBoundary || !(before.isLetter || before.isNumber || before == "_") {
                    tokens.append((line.distance(from: line.startIndex, to: range.lowerBound), kind))
                }
                search = range.upperBound
            }
        }
        return tokens
    }

    @inline(__always)
    private static func hasQuotedHangul(_ line: String) -> Bool {
        guard line.utf8.contains(0x22) else { return false }
        for scalar in line.unicodeScalars where (0xAC00...0xD7A3).contains(scalar.value) { return true }
        return false
    }

    static func lineViolations(path: String, line: String) -> [(text: String, rules: [String])] {
        guard hasQuotedHangul(line), let area = area(for: path) else { return [] }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") || skipMarkers.contains(where: { line.contains($0) }) { return [] }
        var tokens: [(offset: Int, kind: Kind)]
        switch area {
        case .ui, .guide:
            tokens = self.tokens(in: line, contexts)
            for match in builtString.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                if let r = Range(match.range, in: line) { tokens.append((line.distance(from: line.startIndex, to: r.lowerBound), .text)) }
            }
        case .host:
            tokens = self.tokens(in: line, hostContexts)
        }
        if tokens.isEmpty && area != .guide { return [] }
        var result: [(text: String, rules: [String])] = []
        for (start, text) in literals(in: line) {
            guard matches(hangul, text) else { continue }
            let owner = tokens.filter({ $0.offset < start }).max(by: { $0.offset < $1.offset })
            guard let kind = owner?.kind ?? (area == .guide ? .text : nil), kind != .hidden else { continue }
            let isGuideBody = area == .guide && line.prefix(start).hasSuffix("body: ")
            let parts = isGuideBody ? text.components(separatedBy: #"\n"#) : [text]
            for part in parts where matches(hangul, part) {
                let broken = rules(kind: isGuideBody ? .hint : kind, text: part)
                if !broken.isEmpty { result.append((part, broken)) }
            }
        }
        return result
    }

    static func scan(repo: URL) throws -> [Violation] {
        let fm = FileManager.default
        var ordered: [(URL, String)] = []
        for root in roots + hostRoots {
            let base = repo.appendingPathComponent(root)
            var files: [URL] = []
            if root.hasSuffix(".swift") {
                files = [base]
            } else {
                guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: nil) else {
                    throw CheckError.failed("copy lint: cannot read \(root)")
                }
                for case let url as URL in walker where url.pathExtension == "swift" {
                    let path = url.path
                    if path.contains("/Tests/") || url.lastPathComponent.hasSuffix("RenderCheck.swift")
                        || url.lastPathComponent.hasSuffix("Render.swift") { continue }
                    files.append(url)
                }
            }
            for url in files.sorted(by: { $0.path < $1.path }) {
                let relative = String(url.standardized.path.dropFirst(repo.path.count + 1))
                ordered.append((url, relative))
            }
        }
        let lock = NSLock()
        var perFile = [[Violation]](repeating: [], count: ordered.count)
        var firstError: Error?
        DispatchQueue.concurrentPerform(iterations: ordered.count) { fileIndex in
            let (url, relative) = ordered[fileIndex]
            do {
                let source = try String(contentsOf: url, encoding: .utf8)
                var local: [Violation] = []
                for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let s = String(line)
                    for (text, rules) in lineViolations(path: relative, line: s) {
                        local.append(Violation(path: relative, line: index + 1, text: text, rules: rules))
                    }
                }
                if !local.isEmpty { lock.withLock { perFile[fileIndex] = local } }
            } catch {
                lock.withLock { if firstError == nil { firstError = error } }
            }
        }
        if let firstError { throw firstError }
        return perFile.flatMap { $0 }
    }
}
