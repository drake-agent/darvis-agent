import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func taskOutputsCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-task-outputs-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo"), outside = root.appendingPathComponent("outside")
        for folder in [repo.appendingPathComponent("shots"), outside] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["shots/a.png", "shots/b.JPG", "demo.mov", "Sources/App.swift", "notes.md"] {
            let file = repo.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("leak.png"))
        try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent("link.png"), withDestinationURL: outside.appendingPathComponent("leak.png"))

        try require(TaskOutputs.kind(of: "a/B.PNG") == .image && TaskOutputs.kind(of: "x.webp") == .image && TaskOutputs.kind(of: "c.m4v") == .video
                    && TaskOutputs.kind(of: "d.swift") == .file && TaskOutputs.kind(of: "noext") == .file, "kinds by extension")

        let changed = ["Sources/App.swift", "shots/a.png", "gone.png", "shots", "link.png", "../outside/leak.png", "/etc/hosts",
                       "notes.md", "demo.mov", "shots/b.JPG"]
        let files = TaskOutputs.files(changed, root: repo)
        try require(files.map(\.name) == ["a.png", "demo.mov", "b.JPG", "App.swift", "notes.md"], "kept and ordered: \(files.map(\.name))")
        try require(files.map(\.kind) == [.image, .video, .image, .file, .file], "kinds: \(files.map(\.kind))")
        let base = repo.resolvingSymlinksInPath().path
        try require(files.allSatisfy { $0.location.hasPrefix(base + "/") }, "every location is absolute and inside the repository")

        for index in 0..<20 { try Data("x".utf8).write(to: repo.appendingPathComponent("shots/\(index).png")) }
        let many = TaskOutputs.files((0..<20).map { "shots/\($0).png" } + ["notes.md"], root: repo)
        try require(many.count == TaskOutputs.limit && many.allSatisfy(\.hasPicture), "at most \(TaskOutputs.limit), pictures first")

        let prs = TaskOutputs.prs(in: "PR 열었어요: https://github.com/alex/darvis/pull/820\n참고: https://github.com/alex/darvis/pull/700")
        try require(prs == [TaskOutput(kind: .pr, location: "https://github.com/alex/darvis/pull/820", name: "PR #820")], "opened PRs: \(prs)")
        let merged = TaskOutputs.merged(files: files, prs: prs)
        try require(merged.map(\.name) == ["a.png", "demo.mov", "b.JPG", "PR #820", "App.swift", "notes.md"], "merged order: \(merged.map(\.name))")
        let split = TaskOutputs.split(merged, shown: 2)
        try require(split.pictures.count == 2 && split.chips.count == 4 && split.more == 0
                    && Set((split.pictures + split.chips).map(\.location)) == Set(merged.map(\.location)), "split: \(split)")
        try require(TaskOutputs.duration(15) == "0:15" && TaskOutputs.duration(3723) == "1:02:03", "durations")

        let storeFolder = root.appendingPathComponent("store")
        let store = try TaskStore(directory: storeFolder)
        let id = try await store.submit(TaskRequest(kind: .codex, prompt: "설정 카드 캡처")).id
        try require(try await store.setOutputs(id, merged) == false, "a queued task keeps no outputs")
        let generation = await store.get(id)?.generation ?? 0
        _ = try await store.update(id, generation: generation, status: .running)
        _ = try await store.finishExecution(id, generation: generation, status: .completed, result: "끝")
        try require(try await store.setOutputs(id, merged), "a finished task keeps its outputs")
        try require(try await store.setOutputs(id, files) == false, "the first outputs stay")
        var refused = false
        do { _ = try await store.setOutputs(UUID(), merged) } catch { refused = true }
        try require(refused, "an unknown task is refused")
        let reopened = try TaskStore(directory: storeFolder)
        let stored = await reopened.get(id)
        try require(stored?.outputs == merged, "the outputs are there after a restart")

        let old = TaskRecord(kind: .codex, title: "옛 작업", prompt: "고치기", target: "Codex", status: .completed)
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        try require(!text.contains("outputs"), "no key on a record without outputs")
        try require(try JSONDecoder().decode(TaskRecord.self, from: Data(text.utf8)).outputs == nil, "an older record decodes")

        try require(stored != nil, "the task is in the reopened store")
        let phone = String(decoding: try JSONEncoder().encode(PhoneTaskFilter.record(stored!)), as: UTF8.self)
        try require(!phone.contains("outputs") && !phone.contains("a.png") && !phone.contains("pull/820"), "the phone copy holds no output")
        print("TASK_OUTPUTS_OK")
    }
}
