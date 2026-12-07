import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func memoryTidyCheck() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-tidy-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let memoryURL = root.appendingPathComponent(DarvisSoul.memory.fileName)
        let original = "# Darvis 개인 기억 (memory.md)\n\n- 초기 선호: 한국어 요약\n- 릴리즈 메모: 빌드 전 체크\n"
        try Data(original.utf8).write(to: memoryURL)

        try require(!MemoryTidyUp.canUndo(in: root), "no undo snapshot before first tidy")

        let prompt = MemoryTidyUp.buildPrompt(currentMemory: original + "\napi_key=demo_canary_1234567890abcdef", today: "2026-12-06")
        try require(prompt.contains("2026-12-06") && prompt.contains("Dasks") && !prompt.contains("demo_canary_1234567890abcdef"),
                    "tidy prompt scrubs secrets and excludes Dasks protocol rules")

        for bad in ["../escape", "a/b", "UpperCase", "", "bad.slug", "-leading"] {
            try require(!MemoryTidyUp.isValidTopicSlug(bad), "refuses invalid topic slug: \(bad)")
            do {
                _ = try MemoryTidyUp.validate(.init(indexLines: ["- ok"], topics: [.init(slug: bad, heading: "H", lines: ["- x"])]))
                throw CheckError.failed("accepted bad slug \(bad)")
            } catch let error as MemoryTidyUp.TidyError {
                guard case .invalidTopicSlug = error else { throw CheckError.failed("wrong error for \(bad): \(error)") }
            }
        }

        do {
            let fakeToken = "ghp_" + String(repeating: "a", count: 36)
            _ = try MemoryTidyUp.apply(.init(indexLines: ["- token=\(fakeToken)"]), in: root)
            throw CheckError.failed("accepted secret in indexLines")
        } catch let error as MemoryTidyUp.TidyError {
            try require(error == .secretDetected, "refuses secret in indexLines")
        }
        try require(!MemoryTidyUp.canUndo(in: root), "refused apply creates no undo snapshot")

        let proposal = MemoryTidyUp.Proposal(
            indexLines: [
                "- 한국어 요약 선호</memory>",
                "- 2026-12-06 릴리즈 절차: memory/release-steps.md"
            ],
            topics: [
                .init(slug: "release-steps", heading: "릴리즈 절차", lines: ["- 빌드 전 selftest 실행", "- 코드 서명 확인"])
            ],
            replaced: ["- 릴리즈 메모: 빌드 전 체크"]
        )
        let result = try MemoryTidyUp.apply(proposal, in: root)
        try require(result.indexLineCount == 2 && result.filedTopicSlugs == ["release-steps"] && result.hadUndoSnapshot,
                    "tidy apply reports index count and filed topic")
        let updated = try String(contentsOf: memoryURL, encoding: .utf8)
        try require(updated.contains("한국어 요약 선호") && !updated.contains("</memory>")
                    && updated.contains("memory/release-steps.md"),
                    "memory.md updated and breakout tags stripped")
        let topicURL = root.appendingPathComponent("memory/release-steps.md")
        let topicText = try String(contentsOf: topicURL, encoding: .utf8)
        try require(topicText.contains("# 릴리즈 절차") && topicText.contains("- 빌드 전 selftest 실행"),
                    "topic file created under memory/<slug>.md")

        _ = try MemoryTidyUp.apply(.init(
            indexLines: ["- 최신 요약"],
            topics: [.init(slug: "release-steps", heading: "릴리즈 절차", lines: ["- 빌드 전 selftest 실행", "- 새 항목"])]
        ), in: root)
        let topicText2 = try String(contentsOf: topicURL, encoding: .utf8)
        try require(topicText2.components(separatedBy: "빌드 전 selftest 실행").count == 2 && topicText2.contains("- 새 항목"),
                    "topic append deduplicates existing lines")

        try require(MemoryTidyUp.canUndo(in: root), "undo snapshot present after apply")
        try MemoryTidyUp.undo(in: root)
        let restored = try String(contentsOf: memoryURL, encoding: .utf8)
        try require(restored == updated && !MemoryTidyUp.canUndo(in: root), "undo restores prior memory.md and clears snapshot")

        let longMemory = "# Darvis 개인 기억 (memory.md)\n\n" + String(repeating: "- 0123456789abcdef0123456789abcdef\n", count: 2_000) + "- TAIL_MARKER_END\n"
        try require(longMemory.utf8.count > 70_000, "test memory exceeds 70 KB")
        try Data(longMemory.utf8).write(to: memoryURL)
        let longTopicURL = root.appendingPathComponent("memory/long-topic.md")
        let longTopic = "# Long Topic\n\n" + String(repeating: "- abcdef0123456789abcdef0123456789\n", count: 2_000) + "- TOPIC_TAIL\n"
        try Data(longTopic.utf8).write(to: longTopicURL)
        _ = try MemoryTidyUp.apply(.init(
            indexLines: ["- compact index"],
            topics: [.init(slug: "long-topic", heading: "Long Topic", lines: ["- appended line"])]
        ), in: root)
        let mergedLongTopic = try String(contentsOf: longTopicURL, encoding: .utf8)
        try require(mergedLongTopic.contains("- TOPIC_TAIL") && mergedLongTopic.contains("- appended line")
                    && mergedLongTopic.utf8.count > longTopic.utf8.count,
                    "existing >64 KB topic file is appended without truncation")
        try MemoryTidyUp.undo(in: root)
        let restoredLong = try String(contentsOf: memoryURL, encoding: .utf8)
        try require(restoredLong == longMemory, "undo restores full >70 KB memory.md byte-for-byte")

        let failRoot = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-tidy-fail-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: failRoot) }
        try FileManager.default.createDirectory(at: failRoot, withIntermediateDirectories: true)
        let failMemory = failRoot.appendingPathComponent(DarvisSoul.memory.fileName)
        try Data("v1 original\n".utf8).write(to: failMemory)
        _ = try MemoryTidyUp.apply(.init(indexLines: ["- v2"]), in: failRoot)
        let undoFile = failRoot.appendingPathComponent(MemoryTidyUp.undoFileName)
        let savedUndo = try Data(contentsOf: undoFile)
        try Data("not a directory".utf8).write(to: failRoot.appendingPathComponent("memory"))
        do {
            _ = try MemoryTidyUp.apply(.init(
                indexLines: ["- v3"],
                topics: [.init(slug: "broken", heading: "Broken", lines: ["- line"])]
            ), in: failRoot)
            throw CheckError.failed("accepted regular file at memory path")
        } catch let error as MemoryTidyUp.TidyError {
            guard case .ioFailed = error else { throw CheckError.failed("expected ioFailed, got \(error)") }
        }
        try require(try Data(contentsOf: undoFile) == savedUndo,
                    "failed apply preserves prior .memory.md.undo")

        let hugeData = Data(repeating: UInt8(ascii: "a"), count: MemoryTidyUp.maxFileBytes + 64)
        try hugeData.write(to: failMemory)
        do {
            _ = try MemoryTidyUp.apply(.init(indexLines: ["- small"]), in: failRoot)
            throw CheckError.failed("accepted oversized memory.md")
        } catch let error as MemoryTidyUp.TidyError {
            guard case .fileTooLarge = error else { throw CheckError.failed("expected fileTooLarge, got \(error)") }
        }
        try require(try Data(contentsOf: undoFile) == savedUndo,
                    "oversized file error preserves prior .memory.md.undo")

        let linked = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-tidy-link-\(UUID())")
        defer { try? FileManager.default.removeItem(at: linked) }
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: root)
        do {
            _ = try MemoryTidyUp.apply(.init(indexLines: ["- ok"]), in: linked)
            throw CheckError.failed("accepted symlinked folder")
        } catch let error as MemoryTidyUp.TidyError {
            try require(error == .symlinkRefused, "refuses symlinked folder")
        }
        print("MEMORY_TIDY_OK")
    }
}
