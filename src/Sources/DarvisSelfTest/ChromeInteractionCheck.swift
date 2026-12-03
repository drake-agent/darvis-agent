import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func chromeInteractionCheck() async throws {
        setbuf(stdout, nil)
        let prompt = "크롬에서 ‘Search’에 ‘synthetic check’ 입력하고 ‘Go’ 클릭해 줘"
        let action = try BrowserCommand.parse(prompt)!
        try require(action.operation == .interact && (try ChromeInteractionCommand.parse(prompt))?.count == 2, "two explicit Chrome steps route together")
        for invalid in ["크롬에서 아무거나 클릭해 줘", "크롬에서 ‘Go’ 클릭하고", "크롬에서 ‘Go’ 클릭하고 결제해"] {
            do { _ = try BrowserCommand.parse(invalid); throw CheckError.failed("ambiguous Chrome command accepted") }
            catch is CheckError { throw CheckError.failed("ambiguous Chrome command accepted") } catch {}
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-chrome-actions-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let port = "app.darvis.test." + UUID().uuidString
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], chromePortName: port, approvalDirectory: root)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--chrome-native-fixture", port]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        defer { try? input.fileHandleForWriting.close(); if process.isRunning { process.terminate() }; process.waitUntilExit() }
        _ = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading)
        let count = ChromeActionCount()
        let responder = Task.detached {
            while let frame = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading) {
                let request = try JSONSerialization.jsonObject(with: frame) as! [String: Any]
                let operation = request["operation"] as! String
                var reply: [String: Any] = ["id": request["id"]!]
                if operation == "snapshot" {
                    reply.merge(["token": UUID().uuidString, "url": "https://example.com/form", "capturedAt": Date().timeIntervalSince1970 * 1000,
                        "elements": [["id": 0, "label": "Search", "tag": "input", "disabled": false, "readOnly": false],
                                     ["id": 1, "label": "Go", "tag": "button", "disabled": false, "readOnly": false]]]) { _, new in new }
                } else {
                    await count.record(operation)
                    if operation == "type" { try require(request["value"] as? String == "synthetic check", "wire preserves approved text") }
                    reply["executed"] = true
                }
                try ChromeNativeBridge.writeFrame(JSONSerialization.data(withJSONObject: reply), to: input.fileHandleForWriting)
            }
        }
        for mode in ["accept", "decline", "cancel"] {
            let task = try await host.submit(.init(kind: .browser, prompt: prompt, target: "Chrome", browserAction: action))
            let before = await count.operations.count
            var approvals = 0
            var finished: TaskRecord?
            for _ in 0..<500 {
                let record = await store.get(task.id)!
                if let approval = record.pendingApproval {
                    try require(await count.operations.count == before + approvals, "each Chrome step waits for its own approval")
                    if mode == "cancel" { _ = try await host.cancel(task.id) }
                    else {
                        _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: mode == "decline" ? .decline : .accept))
                        approvals += 1
                    }
                }
                if record.status.isTerminal { finished = record; break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(finished?.status == (mode == "accept" ? .completed : .cancelled), "Chrome \(mode) settles correctly")
            try require(await count.operations.count == before + (mode == "accept" ? 2 : 0), "Chrome \(mode) dispatch count")
        }
        try input.fileHandleForWriting.close(); process.waitUntilExit()
        try await responder.value
        try require(await count.operations == ["type", "click"], "only approved steps reached native bridge, in order")
        print("DARVIS_CHROME_INTERACTION_OK")
    }
}

private actor ChromeActionCount {
    var operations: [String] = []
    func record(_ operation: String) { operations.append(operation) }
}
