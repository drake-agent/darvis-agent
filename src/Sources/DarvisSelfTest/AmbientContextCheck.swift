#if os(macOS)
import Foundation
import Network
import DarvisCore
import DarvisHost

private final class FakeAmbientProvider: @unchecked Sendable {
    let token = "tok-\(UUID().uuidString)"
    let instance = "inst-\(UUID().uuidString)"
    private let listener: NWListener
    private let queue = DispatchQueue(label: "darvis.selftest.ambient")
    private let lock = NSLock()
    private var _answer: [String: Any] = [:]
    private var _delay: TimeInterval = 0
    private var _requests: [String] = []
    private var _mode = ""
    var mode: String { get { lock.withLock { _mode } } set { lock.withLock { _mode = newValue } } }
    var answer: [String: Any] { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
    var delay: TimeInterval { get { lock.withLock { _delay } } set { lock.withLock { _delay = newValue } } }
    var requests: [String] { lock.withLock { _requests } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if once.take() { done.resume(returning: Int(listener.port?.rawValue ?? 0)) }
                case .failed(let error): if once.take() { done.resume(throwing: error) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").compactMap { line -> Int? in
                    let parts = line.split(separator: ":", maxSplits: 1)
                    return parts.count == 2 && parts[0].lowercased() == "content-length" ? Int(parts[1].trimmingCharacters(in: .whitespaces)) : nil
                }.first ?? 0
                if buffer.count - end.upperBound >= length { self.reply(connection, head: head); return }
            }
            if complete || error != nil { connection.cancel(); return }
            self.receive(connection, buffer: buffer)
        }
    }

    private func reply(_ connection: NWConnection, head: String) {
        lock.withLock { _requests.append(head) }
        let lines = head.lowercased()
        let status: String, body: Data
        if lines.contains("\norigin:") {
            status = "403 Forbidden"; body = Data()
        } else if !head.contains("Authorization: Bearer \(token)") {
            status = "401 Unauthorized"; body = Data()
        } else if mode == "redirect" {
            status = "307 Temporary Redirect\r\nLocation: http://127.0.0.1:9/elsewhere"; body = Data()
        } else if mode == "huge" {
            status = "200 OK"; body = Data(repeating: 0x20, count: 3_000_000)
        } else {
            status = "200 OK"
            let text = String(decoding: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data(), as: UTF8.self)
            let result: [String: Any] = ["jsonrpc": "2.0", "id": mode == "wrong-id" ? 999 : 1, "result": ["resultType": "complete", "contents": [
                ["uri": "ambient://current", "mimeType": "application/json", "text": text]]]]
            body = (try? JSONSerialization.data(withJSONObject: result)) ?? Data()
        }
        let send = { [queue] in
            let response = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            _ = queue
        }
        let wait = delay
        if wait > 0 { queue.asyncAfter(deadline: .now() + wait, execute: send) } else { send() }
    }
}

extension Optional {
    func ambientValue(_ label: String) throws -> Wrapped {
        guard let self else { throw CheckError.failed("missing: \(label)") }
        return self
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

private struct AmbientProbes: MomentProbing {
    let app: MomentApp
    let reader: AmbientContextReader
    func frontApp() async -> MomentApp? { app }
    func focus(pid: Int32) async -> MomentFocus? { MomentFocus(windowTitle: "demo-checklist.md", selectedText: nil, secure: false) }
    func clipboard() async -> String? { nil }
    func nextEvent(within: TimeInterval) async -> MomentEvent? { nil }
    func ambient(bundleID: String, pid: Int32) async -> AmbientRead? {
        guard let reading = await reader.read(bundleID: bundleID, pid: pid) else { return nil }
        return AmbientRead(answer: reading.answer, secondHand: reading.descriptor.forAppID != nil)
    }
}

extension SelfTest {
    static func ambientContextCheck() async throws {
        let provider = try FakeAmbientProvider()
        let port = try await provider.start()
        defer { provider.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-ambient-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let me = getpid(), bundle = "com.example.paper"
        provider.answer = paperAnswer(instance: provider.instance)
        let reader = AmbientContextReader(folder: folder, timeout: 0.12)

        func write(_ name: String, pid: Int32 = me, appID: String = bundle, endpoint: String? = nil, token: String? = nil,
                   instance: String? = nil, version: String = "0.2.4", helperFor: (String, Int32)? = nil, mode: Int = 0o600) throws {
            var object: [String: Any] = ["protocol": version, "app": ["id": appID, "name": "Paper", "version": "1.0"], "pid": Int(pid),
                                         "instance": instance ?? provider.instance, "endpoint": endpoint ?? "http://127.0.0.1:\(port)/mcp",
                                         "token": token ?? provider.token, "started": "2026-11-22T00:00:00Z"]
            if let helperFor { object["for"] = ["id": helperFor.0, "pid": Int(helperFor.1)] }
            let url = folder.appendingPathComponent(name)
            try JSONSerialization.data(withJSONObject: object).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        func clear() throws {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
        let own = "\(bundle).\(me).json"

        try write(own)
        let reading = try await reader.read(bundleID: bundle, pid: me).ambientValue("reading from the editor's provider")
        try require(reading.answer.focusPath.map { $0.id } == ["win-1", "doc-1", "line-6"] && reading.answer.selected(limit: 5).map { $0.id } == ["line-6"],
                    "ambient: the provider's focus path and selection are read with their ids")
        let head = try provider.requests.last.ambientValue("request head")
        try require(head.hasPrefix("POST /mcp HTTP/1.1") && head.contains("Mcp-Method: resources/read") && head.contains("Mcp-Name: ambient://current")
                    && head.contains("MCP-Protocol-Version: 2026-07-28") && !head.lowercased().contains("\norigin:"),
                    "ambient: the read is one POST with the MCP headers and no Origin header")

        let context = MomentContext(probes: AmbientProbes(app: MomentApp(name: "Paper", bundleID: bundle, pid: me), reader: reader),
                                    ownBundleID: "app.darvis", enabled: { true })
        let snapshot = try await context.capture().ambientValue("moment with ambient")
        let ambient = try (snapshot.payload["ambient"] as? [String: Any]).ambientValue("moment.ambient")
        let selected = (ambient["selected"] as? [[String: Any]])?.first
        try require(selected?["id"] as? String == "line-6" && selected?["text"] as? String == "Sirius sees what you are working on."
                    && ambient["display"] as? String == "demo-checklist.md · line 6" && ambient["via"] == nil,
                    "ambient: moment.ambient carries the selection, its id and the app's own display line")
        try require(snapshot.plainLine.contains("앱에서 선택한 것"), "ambient: DS4's line names the app's selection")

        var secret = paperAnswer(instance: provider.instance)
        secret["root"] = tree(selectedText: "token sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJ")
        provider.answer = secret
        let cleaned = try await context.capture().ambientValue("moment with secret selection")
        let item = (cleaned.payload["ambient"] as? [String: Any]).flatMap { ($0["selected"] as? [[String: Any]])?.first }
        try require(item?["id"] as? String == "line-6" && item?["text"] == nil, "ambient: a credential in the app's selection is not sent")

        var sensitive = paperAnswer(instance: provider.instance); sensitive["sensitive"] = true
        provider.answer = sensitive
        try require(try await context.capture().ambientValue("moment, sensitive").ambient == nil, "ambient: a sensitive answer is not sent")
        provider.answer = paperAnswer(instance: provider.instance)

        var keyed = paperAnswer(instance: provider.instance)
        keyed["root"] = ["id": "app", "role": "Application", "children": [["id": "win-1", "role": "Window", "focused": true, "children": [
            ["id": "sk-abcdefghijklmnopqrstuvwxyz123456", "role": "Text", "selected": true, "focused": true, "title": "key row"]]]]]
        provider.answer = keyed
        let keyedMoment = try await context.capture().ambientValue("moment, secret id")
        try require(keyedMoment.ambient?.selected.isEmpty ?? true && keyedMoment.ambient?.focusPath.map(\.id) ?? ["win-1"] == ["win-1"],
                    "ambient: an element whose id looks like a secret is not sent")
        var stringly = paperAnswer(instance: provider.instance); stringly["sensitive"] = "true"
        provider.answer = stringly
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: a non-boolean sensitive mark refuses the answer")
        provider.answer = paperAnswer(instance: provider.instance)
        for (mode, label) in [("redirect", "a redirect is not followed"), ("wrong-id", "a reply to another request id is ignored"),
                              ("huge", "a body over the size limit is dropped")] {
            provider.mode = mode
            try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: \(label)")
        }
        provider.mode = ""
        try require(AmbientDescriptor.parse(Data(#"{"protocol":"0.2.4","app":{"id":"x"},"pid":4294967338,"instance":"i","endpoint":"http://127.0.0.1:5/mcp","token":"t"}"#.utf8)) == nil
                    && !AmbientContextProtocol.supports("0..2.4") && !AmbientContextProtocol.supports("0.2.-1") && !AmbientContextProtocol.supports("0.2.4\u{FE0F}") && AmbientContextProtocol.supports("0.2.9"),
                    "ambient: a pid that would wrap and malformed versions are refused")

        try clear(); try write(own, instance: "inst-old")
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: an answer from another instance is ignored")
        try clear(); try write(own, token: "wrong")
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: a refused token gives no context")

        try clear(); try write(own, mode: 0o644)
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: a descriptor others can read is ignored")
        try clear(); try write(own, endpoint: "http://localhost:\(port)/mcp")
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: an endpoint other than 127.0.0.1 is ignored")
        try clear(); try write(own, endpoint: "http://127.0.0.1:1/mcp")
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: a port the named process does not listen on is ignored")
        try clear(); try write(own, appID: "com.example.other")
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: a descriptor whose app id is not the front app is ignored")
        try clear(); try write(own, version: "0.1.0")
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: an unsupported protocol version is ignored")
        try clear(); try write(own)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try require(await reader.read(bundleID: bundle, pid: me) == nil, "ambient: a folder others can enter is not read")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)

        try clear()
        let browser = getppid(), chrome = "com.google.Chrome"
        try write("\(chrome).\(browser).for.\(me).json", appID: "io.example.chrome-helper", helperFor: (chrome, browser))
        let helped = try await reader.read(bundleID: chrome, pid: browser).ambientValue("reading through a helper")
        try require(helped.descriptor.forAppID == chrome, "ambient: a helper started by the front app answers for it")
        try require(await reader.read(bundleID: chrome, pid: browser + 100_000) == nil, "ambient: a helper not started by the front app is ignored")
        try clear()
        for dead in [11, 12, 13] { try write("\(chrome).\(browser).for.\(dead).json", pid: Int32(dead), appID: "io.example.chrome-helper", helperFor: (chrome, browser)) }
        try write("\(chrome).\(browser).for.\(me).json", appID: "io.example.chrome-helper", helperFor: (chrome, browser))
        try require(await reader.read(bundleID: chrome, pid: browser) != nil, "ambient: stale helper files do not use up the helper limit")
        try write("\(chrome).\(browser).json", appID: chrome, helperFor: nil)
        try require(await reader.read(bundleID: chrome, pid: browser) == nil,
                    "ambient: when the front app has a descriptor of its own (even one it ignores), helpers are not asked")

        try clear(); try write(own)
        provider.delay = 0.6
        let started = ContinuousClock.now
        let late = try await context.capture().ambientValue("moment, slow provider")
        let waited = ContinuousClock.now - started
        try require(late.ambient == nil && late.windowTitle == "demo-checklist.md" && waited < .milliseconds(450),
                    "ambient: a slow provider is dropped and the moment still comes within its budget")
        provider.delay = 0
        print("DARVIS_AMBIENT_CONTEXT_OK")
    }

    private static func tree(selectedText: String) -> [String: Any] {
        ["id": "app", "role": "Application", "title": "Paper", "children": [
            ["id": "win-1", "role": "Window", "focused": true, "children": [
                ["id": "doc-1", "role": "Document", "subrole": "markdown", "title": "demo-checklist.md", "focused": true, "children": [
                    ["id": "line-5", "role": "Text", "content": [["type": "text", "text": "Set the ambience"]]],
                    ["id": "line-6", "role": "Text", "selected": true, "focused": true, "content": [["type": "text", "text": selectedText]]],
                    ["id": "bad id!", "role": "Text", "selected": true]]]]]]]
    }

    private static func paperAnswer(instance: String) -> [String: Any] {
        ["protocol": "0.2.4", "instance": instance, "display": ["title": "demo-checklist.md", "detail": "line 6"],
         "root": tree(selectedText: "Sirius sees what you are working on.")]
    }
}
#endif
