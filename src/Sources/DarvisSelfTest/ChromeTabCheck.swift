import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func chromeTabCheck() async throws {
        do {
            let pipe = Pipe()
            defer { try? pipe.fileHandleForReading.close() }

            let first = Data("한글".utf8)
            let frames = Data([6, 0, 0, 0])
                + first
                + Data([1, 0, 0, 0, 0x7B])

            for byte in frames {
                try pipe.fileHandleForWriting.write(contentsOf: Data([byte]))
            }
            try pipe.fileHandleForWriting.close()

            let decodedFirst = try ChromeNativeBridge.readFrame(
                from: pipe.fileHandleForReading
            )
            let decodedSecond = try ChromeNativeBridge.readFrame(
                from: pipe.fileHandleForReading
            )
            let end = try ChromeNativeBridge.readFrame(
                from: pipe.fileHandleForReading
            )
            try require(
                decodedFirst == first
                    && decodedSecond == Data([0x7B])
                    && end == nil,
                "native framing preserves UTF-8 bytes, consecutive messages and clean EOF"
            )

            let malformed: [(Data, Int)] = [
                (Data([1, 0]), 3),
                (Data([3, 0, 0, 0]), 2),
                (Data([3, 0, 0, 0, 0x41]), 3),
                (Data([0, 0, 0, 0]), 2),
                (Data([1, 232, 3, 0]), 2)
            ]

            for (bytes, code) in malformed {
                let broken = Pipe()
                defer { try? broken.fileHandleForReading.close() }

                try broken.fileHandleForWriting.write(contentsOf: bytes)
                try broken.fileHandleForWriting.close()

                do {
                    _ = try ChromeNativeBridge.readFrame(
                        from: broken.fileHandleForReading
                    )
                    throw CheckError.failed("malformed native frame was accepted")
                } catch {
                    let failure = error as NSError
                    try require(
                        failure.domain == "DarvisChrome" && failure.code == code,
                        "invalid native frames report the framing error"
                    )
                }
            }
        }
        for text in ["크롬 현재 탭 읽어 줘", "크롬에서 지금 탭을 읽어주세요", "read the current chrome tab"] {
            try require(ChromeTabCommand.matches(text), "tab command: \(text)")
        }
        for text in ["크롬 현재 탭 읽어 주고 결제해", "크롬 현재 탭 읽지 마", "크롬\n현재 탭 읽어 줘"] {
            try require(!ChromeTabCommand.matches(text), "unsupported or negative command is not a tab read")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-tab-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "app.darvis.check.\(UUID().uuidString)"
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], chromePortName: name, approvalDirectory: root,
                              chromeTabConfirmationWindow: 3)
        let request = TaskRequest(kind: .readChromeTab, prompt: "크롬 현재 탭 읽어 줘", target: "Chrome")
        for forged in [TaskRequest(kind: .readChromeTab, prompt: "다른 내용", target: "Chrome"),
                       TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome", pageURL: URL(string: "https://example.com")!),
                       TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome", projectPath: "/tmp")] {
            let data = try await HostRPC.handle(JSONEncoder().encode(HostCall.submit(forged)), client: host)
            guard case .failure = try JSONDecoder().decode(HostReply.self, from: data) else { throw CheckError.failed("forged tab read accepted") }
        }
        try require(await store.all().isEmpty, "forged tab requests rejected before persistence")
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--chrome-native-fixture", name]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.standardError
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        guard let ready = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading),
              String(data: ready, encoding: .utf8)?.contains("ready") == true else { throw CheckError.failed("native port did not start") }

        let frames = TabFrameCount()
        let responder = Task.detached {
            for index in 0..<3 {
                let frame = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading)
                await frames.bump()
                guard let frame,
                      let request = try JSONSerialization.jsonObject(with: frame) as? [String: String],
                      let id = request["id"], request["operation"] == "readCurrentTab" else { throw CheckError.failed("bad native request") }
                let wrong: [String: Any] = ["id": UUID().uuidString, "error": "permission"]
                try ChromeNativeBridge.writeFrame(JSONSerialization.data(withJSONObject: wrong), to: input.fileHandleForWriting)
                if index == 1 { try await Task.sleep(for: .milliseconds(500)) }
                let reply: [String: Any] = index == 2 ? ["id": id, "error": "wrong_tab"] : [
                    "id": id, "title": "연결한 탭", "url": "https://www.keychron.com/products/fixture", "text": "합성 상품 본문. 외부 전송 없음.",
                    "capturedAt": Date().timeIntervalSince1970 * 1000, "truncated": false,
                    "product": ["title": "Fixture keyboard", "displayedPrice": "$84.99", "availabilityText": "Sold out",
                                "options": [["name": "Version", "value": "White Backlight"]]]]
                try ChromeNativeBridge.writeFrame(JSONSerialization.data(withJSONObject: reply), to: input.fileHandleForWriting)
            }
        }
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Darvis tab check") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            let first = try await remote.submit(request)
            let asked = try await waitForTabApproval(first.id, store: store)
            let sentBeforeAccept = await frames.value
            try require(sentBeforeAccept == 0 && ChromeTabConsent.isRead(asked.pendingApproval!) && asked.pendingApproval?.standing == nil
                        && asked.pendingApproval?.offersStandingDecisions(conversation: false) == false,
                        "a remote tab read shows its read confirmation before any readCurrentTab frame")
            _ = try await remote.decideApproval(first.id, submission: .init(approval: asked.pendingApproval!, decision: .accept))
            let completed = try await waitForTab(first.id, store: store)
            try require(completed.status == .completed && completed.page?.title == "연결한 탭" && completed.page?.sourceURL.path == "/products/fixture"
                        && completed.page?.product?.displayedPrice == "$84.99" && completed.page?.product?.availabilityText == "Sold out"
                        && completed.page?.product?.options.first?.value == "White Backlight",
                        "TLS RPC → local message port → native frames → page result")
            let replay = try await remote.submit(request)
            try require(replay.id == first.id && replay.page == completed.page, "replay preserves original tab content and time")
            let restored = try TaskStore(directory: root)
            try require(await restored.get(first.id)?.page == completed.page, "tab result survives reload")
            let sentAfterAccept = await frames.value
            try require(sentAfterAccept == 1, "the accepted read sent one readCurrentTab frame")

            for phone in [true, false] {
                let place = phone ? "phone" : "Mac"
                let ask = TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome")
                let declined = phone ? try await remote.submit(ask) : try await host.submit(ask)
                let card = try await waitForTabApproval(declined.id, store: store)
                let no = CodexApprovalSubmission(approval: card.pendingApproval!, decision: .decline)
                _ = phone ? try await remote.decideApproval(declined.id, submission: no) : try await host.decideApproval(declined.id, submission: no)
                let ended = try await waitForTab(declined.id, store: store)
                try await Task.sleep(for: .milliseconds(300))
                var sent = await frames.value
                try require(ended.status != .completed && ended.page == nil && ended.error?.contains("거절") == true && sent == 1,
                            "a declined \(place) tab read ends not completed, stores no page and sends no readCurrentTab frame")
                let yes = CodexApprovalSubmission(approval: card.pendingApproval!, decision: .accept)
                let late = phone ? try? await remote.decideApproval(declined.id, submission: yes) : try? await host.decideApproval(declined.id, submission: yes)
                try await Task.sleep(for: .milliseconds(200))
                let after = await store.get(declined.id)
                sent = await frames.value
                try require(late?.status != .completed && after?.page == nil && after?.status == ended.status && sent == 1,
                            "a late accept after the \(place) decline releases no read")
            }

            let lapsed = try await remote.submit(TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome"))
            _ = try await waitForTabApproval(lapsed.id, store: store)
            let expired = try await waitForTab(lapsed.id, store: store)
            let sentAfterExpiry = await frames.value
            try require(expired.status == .failed && expired.page == nil && expired.error?.contains("시간 지남") == true && sentAfterExpiry == 1,
                        "an expired tab-read confirmation reads nothing")

            let stopped = try await remote.submit(TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome"))
            let stoppedCard = try await waitForTabApproval(stopped.id, store: store)
            _ = try await remote.cancel(stopped.id)
            let stoppedEnd = try await waitForTab(stopped.id, store: store)
            _ = try? await remote.decideApproval(stopped.id, submission: .init(approval: stoppedCard.pendingApproval!, decision: .accept))
            try await Task.sleep(for: .milliseconds(300))
            let stoppedAfter = await store.get(stopped.id)
            let sentAfterStop = await frames.value
            try require(stoppedEnd.status == .cancelled && stoppedAfter?.page == nil && stoppedAfter?.status == .cancelled && sentAfterStop == 1,
                        "cancel while the confirmation shows reads nothing, and a later accept releases nothing")

            let cancelled = try await remote.submit(TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome"))
            let cancelledCard = try await waitForTabApproval(cancelled.id, store: store)
            _ = try await remote.decideApproval(cancelled.id, submission: .init(approval: cancelledCard.pendingApproval!, decision: .accept))
            try await Task.sleep(for: .milliseconds(100))
            _ = try await remote.cancel(cancelled.id)
            try await Task.sleep(for: .milliseconds(600))
            let settled = await store.get(cancelled.id)
            try require(settled?.status == .cancelled && settled?.page == nil,
                        "cancel fences a late native reply")
            let wrongTab = try await remote.submit(TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome"))
            let wrongCard = try await waitForTabApproval(wrongTab.id, store: store)
            _ = try await remote.decideApproval(wrongTab.id, submission: .init(approval: wrongCard.pendingApproval!, decision: .accept))
            let failed = try await waitForTab(wrongTab.id, store: store)
            try require(failed.status == .failed && failed.page == nil && failed.error?.contains("현재 탭") == true, "tab mismatch produces actionable error without content")
            try await responder.value
            await listener.stop()
        } catch { responder.cancel(); await listener.stop(); throw error }
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let disconnected = try await host.submit(TaskRequest(kind: .readChromeTab, prompt: request.prompt, target: "Chrome"))
        let offlineCard = try await waitForTabApproval(disconnected.id, store: store)
        _ = try await host.decideApproval(disconnected.id, submission: .init(approval: offlineCard.pendingApproval!, decision: .accept))
        let offline = try await waitForTab(disconnected.id, store: store)
        try require(offline.status == .failed && offline.error?.contains("연결이 꺼져") == true, "missing extension has setup guidance")
        let id = UUID(), now = Date()
        for overrides: [String: Any] in [["url": "javascript:alert(1)"], ["capturedAt": 0], ["text": String(repeating: "가", count: 12001)], ["id": UUID().uuidString]] {
            var object: [String: Any] = ["id": id.uuidString, "title": "Title", "url": "https://example.com", "text": "Text", "capturedAt": now.timeIntervalSince1970 * 1000, "truncated": false]
            object.merge(overrides) { _, new in new }
            let reply = try JSONDecoder().decode(ChromeTabReply.self, from: JSONSerialization.data(withJSONObject: object))
            do { _ = try reply.page(requestID: id, startedAt: now); throw CheckError.failed("invalid native content accepted") }
            catch is CheckError { throw CheckError.failed("invalid native content accepted") }
            catch {}
        }
        print("PASS: stale, oversized, miscorrelated and unsafe-scheme replies rejected")
        let legacy = WebPageContent(title: "Old page", sourceURL: URL(string: "https://example.com")!, text: "Old text")
        let legacyData = try JSONEncoder().encode(legacy)
        try require(try JSONDecoder().decode(WebPageContent.self, from: legacyData).product == nil, "legacy page without product decodes")
        let validProduct: [String: Any] = ["title": "Fixture keyboard", "displayedPrice": "$84.99", "availabilityText": "Sold out",
                                            "options": [["name": "Version", "value": "White Backlight"]]]
        var object: [String: Any] = ["id": id.uuidString, "title": "Title", "url": "https://www.keychron.com/products/fixture", "text": "Text",
                                   "capturedAt": now.timeIntervalSince1970 * 1000, "truncated": false, "product": validProduct]
        let good = try JSONDecoder().decode(ChromeTabReply.self, from: JSONSerialization.data(withJSONObject: object))
        try require(try good.page(requestID: id, startedAt: now).product?.displayedPrice == "$84.99", "bounded product reply accepted")
        for override: [String: Any] in [["url": "https://keychron.com.evil.test/products/fixture"], ["url": "https://www.keychron.com/account"],
                                      ["product": validProduct.merging(["displayedPrice": String(repeating: "x", count: 121)]) { _, value in value }],
                                      ["product": validProduct.merging(["availabilityText": "Sold\n out"]) { _, value in value }],
                                      ["product": validProduct.merging(["options": Array(repeating: ["name": "Version"], count: 9)]) { _, value in value }],
                                      ["product": validProduct.merging(["options": [["name": "Version"], ["name": "Version"]]]) { _, value in value }]] {
            let badObject = object.merging(override) { _, value in value }
            do {
                let reply = try JSONDecoder().decode(ChromeTabReply.self, from: JSONSerialization.data(withJSONObject: badObject))
                _ = try reply.page(requestID: id, startedAt: now)
                throw CheckError.failed("unsafe product reply accepted")
            } catch is CheckError { throw CheckError.failed("unsafe product reply accepted") } catch {}
        }
        object["product"] = ["title": "Fixture keyboard", "options": [["name": "Version"]]]
        let missing = try JSONDecoder().decode(ChromeTabReply.self, from: JSONSerialization.data(withJSONObject: object))
        let missingPage = try missing.page(requestID: id, startedAt: now)
        try require(missingPage.product?.displayedPrice == nil && missingPage.product?.options.first?.value == nil, "missing facts remain unavailable")
        object.removeValue(forKey: "product")
        let oldReply = try JSONDecoder().decode(ChromeTabReply.self, from: JSONSerialization.data(withJSONObject: object))
        try require(try oldReply.page(requestID: id, startedAt: now).product == nil, "old extension reply still accepted")
        print("PASS: product source, bounds, missing fields, legacy compatibility, TLS/store round trip")
        print("DARVIS_CHROME_TAB_OK")
    }

    private static func waitForTabApproval(_ id: UUID, store: TaskStore) async throws -> TaskRecord {
        for _ in 0..<240 {
            if let record = await store.get(id), record.status == .awaitingApproval, record.pendingApproval != nil { return record }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw CheckError.failed("tab read did not ask before reading")
    }

    private static func waitForTab(_ id: UUID, store: TaskStore) async throws -> TaskRecord {
        for _ in 0..<240 {
            if let record = await store.get(id), record.status.isTerminal { return record }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CheckError.failed("tab read did not finish")
    }
}

private actor TabFrameCount {
    private(set) var value = 0
    func bump() { value += 1 }
}
