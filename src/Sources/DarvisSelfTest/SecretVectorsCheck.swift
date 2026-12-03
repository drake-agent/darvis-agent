import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

private let vectorsFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures", isDirectory: true).appendingPathComponent("secret-redaction-vectors.json")

extension SelfTest {
    @MainActor static func secretVectorsCheck() async throws {
        var failures: [String] = []
        func check(_ ok: Bool, _ label: String) {
            if ok { print("PASS: \(label)") } else { print("FAIL: \(label)"); failures.append(label) }
        }

        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: vectorsFile)) as? [String: Any]
        let cases = object?["cases"] as? [[String: Any]] ?? []
        try require(cases.count == 29, "the vectors file has its 29 cases")
        var failedIDs: [String] = []
        for item in cases {
            let id = item["id"] as? String ?? "?"
            let template = item["template"] as? String ?? ""
            let keep = item["keep"] as? [String] ?? []
            let ok: Bool
            if let parts = item["secret_parts"] as? [String] {
                let value = parts.joined()
                let output = SecretText.scrub(template.replacingOccurrences(of: "{S}", with: value))
                ok = !value.isEmpty && !output.contains(value) && keep.allSatisfy(output.contains)
            } else {
                ok = SecretText.scrub(template) == template
            }
            if !ok { failedIDs.append(id) }
        }
        for id in failedIDs { print("FAIL vector: \(id)") }
        check(failedIDs.isEmpty, "all 29 vectors meet the file's rule (\(failedIDs.count) fail\(failedIDs.isEmpty ? "" : ": " + failedIDs.joined(separator: ", ")))")

        let tail = "tail" + "SECRET" + "77"
        let longToken = String(repeating: "q", count: 300)
        let bearer = "abcd" + "+EFgh" + "/1234=="
        for (label, text, gone, keep) in [
            ("single quote inside a JSON value", #"{"password":"abc123'"# + tail + #"", "user": "bob"}"#, tail, [#""user": "bob""#]),
            ("escaped quote inside a JSON value", #"{"password":"abc123\""# + tail + #"", "user": "bob"}"#, tail, [#""user": "bob""#]),
            ("quoted token past 256 characters", #"{"token":""# + longToken + #"", "n": 1}"#, String(longToken.suffix(44)), [#""n": 1"#]),
            ("Bearer value with + / =", "Authorization: Bearer " + bearer, bearer, ["Authorization:"])] {
            let output = SecretText.scrub(text)
            check(!output.contains(gone) && keep.allSatisfy(output.contains), "review case: \(label)")
            check(!XAIKey.redact(text).contains(gone), "review case through XAIKey.redact: \(label)")
        }

        let xai = "xa" + "i-" + "Vq7Lm2" + "Np9Rt4" + "Wx8Yz3"
        func password(_ tag: String) -> String { "pw" + tag + "Q8z" + "rT5k" }
        func nested(_ value: String) -> String { "fetch http://proxy.local/?to=https://bob:" + value + "@h2.local/x done" }
        func folder(_ value: String) -> String { "/Users/x/clone of https://bob:" + value + "@github.com/x/y" }

        let storeRoot = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-secret-vectors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        do {
            let store = try TaskStore(directory: storeRoot)
            let task = try await store.submit(.init(kind: .codex, prompt: "vectors", target: "Codex", projectPath: storeRoot.path))
            _ = try await store.update(task.id, generation: 0, status: .running)
            let (pendingNested, pendingFolder, historyNested, historyFolder) = (password("a1"), password("a2"), password("a3"), password("a4"))
            let pending = CodexApprovalRequest(kind: .command, command: "curl -H 'x: \(xai)' -s", cwd: folder(pendingFolder),
                                               reason: nested(pendingNested))
            try pending.validate()
            try await store.awaitApproval(task.id, generation: 0, approval: pending)
            let past = CodexApprovalRequest(kind: .command, command: "git push \(xai)", cwd: folder(historyFolder), reason: "push")
            try await store.recordAutomaticApproval(task.id, generation: 0, approval: past, decision: .decline, note: nested(historyNested))
            let disk = String(decoding: try Data(contentsOf: storeRoot.appendingPathComponent("tasks.json")), as: UTF8.self)
            for (label, value) in [("xai key", xai), ("pending nested URL credential", pendingNested), ("pending cwd credential", pendingFolder),
                                   ("history nested URL credential", historyNested), ("history cwd credential", historyFolder)] {
                check(!disk.contains(value), "tasks.json on disk holds no \(label)")
            }
            check(disk.contains(SecretText.mark) && disk.contains("@github.com"), "tasks.json keeps the mark and the host after it (JSON escapes the slashes)")
        }

        let traceRoot = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-secret-vectors-trace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: traceRoot) }
        do {
            let recorder = TraceRecorder()
            recorder.configure(directory: traceRoot, enabled: true)
            let (traceNested, traceFolder) = (password("b1"), password("b2"))
            let trace = UUID()
            recorder.record(.init(trace: trace, kind: .wireOut, source: "check", project: folder(traceFolder), name: "call \(xai)",
                                  text: #"{"input":"\#(nested(traceNested)) with \#(xai)"}"#))
            recorder.record(.init(trace: trace, kind: .approvalAwait, source: "check", text: "cwd \(folder(traceFolder))"))
            recorder.flush()
            let written = String(decoding: (try? Data(contentsOf: recorder.file(for: trace))) ?? Data(), as: UTF8.self)
            check(!written.isEmpty, "the trace file was written")
            for (label, value) in [("xai key", xai), ("nested URL credential", traceNested), ("cwd credential", traceFolder)] {
                check(!written.contains(value), "the trace file holds no \(label)")
            }
            recorder.configure(directory: nil, enabled: nil)
        }

        do {
            let logNested = password("d1")
            let echoed = XAIKey.redact("invalid key \(xai) from \(nested(logNested))")
            let body = XAIKey.errorBody(Data(#"{"error":"bad key \#(xai) via \#(nested(logNested))"}"#.utf8), key: nil)
            var request = URLRequest(url: URL(string: "https://bob:" + logNested + "@api.x.ai/v1/stt")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(xai)", forHTTPHeaderField: "Authorization")
            request.setValue(xai, forHTTPHeaderField: "X-Echo")
            let line = XAIKey.logLine(request)
            for (label, text) in [("redact", echoed), ("errorBody", body), ("logLine", line)] {
                check(!text.contains(xai) && !text.contains(logNested), "XAIKey.\(label) holds no xai key and no URL credential")
            }
            check(line.contains("Authorization: Bearer ***"), "XAIKey.logLine still names the Authorization header")
        }

        fflush(stdout)
        guard failures.isEmpty else { throw CheckError.failed("secret vectors: \(failures.count) failed: \(failures.joined(separator: "; "))") }
        print("SECRET_VECTORS_OK")
    }
}
