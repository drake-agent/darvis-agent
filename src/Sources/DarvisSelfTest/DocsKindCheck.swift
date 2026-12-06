import Foundation
import DarvisCore

func docsKindCheck() async throws {
    var failures = 0
    func check(_ ok: Bool, _ what: String) {
        if ok { print("PASS: docs kind: \(what)") } else { failures += 1; print("FAIL: docs kind: \(what)") }
    }

    check(DocsKind.violations(["docs/features/x.md"]) == ["docs/features/x.md"], "a new docs features folder fails by name")
    check(DocsKind.violations(["docs/impact/card.md", "docs/notes.txt"]) == ["docs/impact/card.md", "docs/notes.txt"],
          "a docs impact folder and a loose docs file fail")
    check(DocsKind.violations(["PLAN.md"]) == ["PLAN.md"], "a root PLAN.md fails by name")
    check(DocsKind.violations(["design/NOTES.md"]) == ["design/NOTES.md"], "a design note fails")
    check(DocsKind.violations(["design/statecharts/luna-ok-card/APPROVAL-SPEC.md"]).count == 1,
          "a spec beside a statechart fails; the folder keeps only README.md and report.md")
    check(DocsKind.violations(["scripts/deploy-status.log"]) == ["scripts/deploy-status.log"], "a status log under scripts fails")
    check(DocsKind.violations(["src/Sources/DarvisCore/ADR-0001-store.md", "scripts/release/spec.md",
                               "src/docs/status/today.txt", "scripts/IMPACT_MAP.markdown"]).count == 4,
          "ADR, spec, status and impact names under src and scripts fail")
    let allowed = ["README.md", "AGENTS.md", "CLAUDE.md", "FLAKY.md", "THIRD_PARTY_NOTICES.md", "DARVIS-SOUL.md",
                   "llms.txt", "llms-full.txt",
                   "design/COPY.md", "design/DESIGN.md", "design/copy-baseline.tsv", "design/statecharts/README.md",
                   "design/statecharts/luna-ok-card/report.md", "docs/README.md", "docs/tutorials/getting-started.md",
                   "docs/how-to/connect-coding-agents.md", "docs/reference/index.md",
                   "docs/explanation/architecture.md", "docs/readme/canvas-pen-route.png",
                   "docs/evals/2026-10-01-x.md", "docs/evidence/a/b.md",
                   "docs/release/rollback-drill.md", "scripts/tests/fixtures/release_manifest/PROVENANCE.md", "src/Sources/DarvisCore/TaskStatus.swift",
                   "file-length-baseline.txt", ".claude/skills/verify-darvis/SKILL.md", "assets/voice/README.md"]
    check(DocsKind.violations(allowed).isEmpty, "the root guides, COPY.md, statecharts, Diataxis docs, docs evals/evidence/release, code and skills pass")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
    var command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                       arguments: ["-C", repo.path, "ls-files", "-z"],
                                       environment: ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"], input: Data())
    command.discardsStderr = true
    let listed = await ChildProcess.executeLocal(command, timeout: 60)
    let paths = listed.output.split(separator: "\0").map(String.init)
    check(listed.status == 0 && !paths.isEmpty, "git ls-files listed the tree (status \(listed.status), \(paths.count) files)")
    let found = listed.status == 0 ? DocsKind.violations(paths) : []
    for path in found {
        failures += 1
        print("FAIL: docs kind: \(path) is a banned doc kind (AGENTS.md \"No spec, design or status docs\"); "
              + "put the why in the PR body or a code comment, and delete the file")
    }
    fflush(stdout)
    guard failures == 0 else { throw CheckError.failed("docs kind: \(failures) failed: " + found.joined(separator: " | ")) }
    print("docs kind: \(paths.count) tracked files, no banned doc kind")
    print("DARVIS_DOCS_KIND_OK")
}

enum DocsKind {
    static let rootGuides: Set<String> = ["README.md", "AGENTS.md", "CLAUDE.md", "FLAKY.md", "THIRD_PARTY_NOTICES.md",
                                          "DARVIS-SOUL.md"]
    static let docsRootGuides: Set<String> = ["docs/README.md"]
    static let docsFolders = ["docs/evals/", "docs/evidence/", "docs/release/", "docs/readme/",
                              "docs/tutorials/", "docs/how-to/", "docs/reference/", "docs/explanation/"]
    static let designDocs: Set<String> = ["design/COPY.md", "design/DESIGN.md"]
    static let designFolders = ["design/statecharts/"]
    static let designFolderDocs: Set<String> = ["README.md", "report.md"]
    static let docExtensions: Set<String> = ["md", "markdown", "txt", "rst", "log"]
    static let bannedWords: Set<String> = ["adr", "adrs", "spec", "specs", "plan", "plans", "status", "impact"]

    static func violations(_ paths: [String]) -> [String] {
        paths.filter(isBanned)
    }

    static func isBanned(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if path.hasPrefix("docs/") { return !docsRootGuides.contains(path) && !docsFolders.contains { path.hasPrefix($0) } }
        if !path.contains("/") { return ext == "md" && !rootGuides.contains(path) }
        if path.hasPrefix("design/") {
            guard ext == "md", !designDocs.contains(path) else { return false }
            let inFolder = designFolders.contains { path.hasPrefix($0) }
            return !(inFolder && designFolderDocs.contains((path as NSString).lastPathComponent))
        }
        if path.hasPrefix("src/") || path.hasPrefix("scripts/") {
            guard docExtensions.contains(ext) else { return false }
            let words = path.lowercased().split { !$0.isLetter }.map(String.init)
            return words.contains { bannedWords.contains($0) }
        }
        return false
    }
}
