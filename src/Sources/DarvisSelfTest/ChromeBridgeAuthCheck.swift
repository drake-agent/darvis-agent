import Foundation
import CoreFoundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func chromeBridgeAuthCheck() async throws {
        try chromeBridgeKeyFileCheck()
        try await chromeBridgeRefusalCheck()
        try await chromeBridgeSquatterCheck()
        print("DARVIS_CHROME_BRIDGE_AUTH_OK")
    }

    private static func chromeBridgeKeyFileCheck() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bridge-key-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = ChromeBridgeKey.random()
        try key.publish(to: folder)
        let file = folder.appendingPathComponent("bridge.key")
        var folderInfo = stat(), fileInfo = stat()
        try require(stat(folder.path, &folderInfo) == 0 && folderInfo.st_mode & 0o777 == 0o700
                    && stat(file.path, &fileInfo) == 0 && fileInfo.st_mode & 0o777 == 0o600,
                    "the bridge key is published 0600 in a 0700 folder")
        let body = Data(#"{"operation":"formStatus"}"#.utf8)
        let sealed = try key.sealRequest(body)
        try require(ChromeBridgeKey.load(from: folder)?.openRequest(sealed.message)?.body == body, "the bridge reads the published key")
        try require(sealed.message.range(of: body) == nil, "a sealed request does not carry its body in the clear")
        try require(ChromeBridgeKey.random().openRequest(sealed.message) == nil, "another key cannot open a sealed request")
        let stale = try key.sealRequest(body, now: Date().addingTimeInterval(-2 * ChromeBridgeKey.window))
        let early = try key.sealRequest(body, now: Date().addingTimeInterval(2 * ChromeBridgeKey.window))
        try require(key.openRequest(stale.message) == nil && key.openRequest(early.message) == nil,
                    "a request sent outside the window is refused")
        let reply = try key.sealReply(Data("{}".utf8), to: sealed.tag)
        try require(key.openReply(reply, to: sealed.tag) == Data("{}".utf8) && key.openReply(reply, to: stale.tag) == nil
                    && ChromeBridgeKey.random().openReply(reply, to: sealed.tag) == nil && key.openReply(Data("{}".utf8), to: sealed.tag) == nil,
                    "a reply opens only with the key and only for the request it was sealed to")
        try require(chmod(file.path, 0o644) == 0 && ChromeBridgeKey.load(from: folder) == nil, "a group- or world-readable key file is refused")
        let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
        try key.publish(to: elsewhere)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere.appendingPathComponent("bridge.key"))
        try require(ChromeBridgeKey.load(from: folder) == nil, "a key file that is a symbolic link is refused")
    }

    private static func chromeBridgeRefusalCheck() async throws {
        let port = "app.darvis.test.auth-\(UUID().uuidString)"
        let early = try ChromeBridgeKey.current.sealRequest(JSONEncoder().encode(ChromeTabReadRequest(id: UUID(), operation: "readCurrentTab")))
        try await Task.sleep(for: .seconds(1))
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--chrome-native-fixture", port]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            for _ in 0..<200 where process.isRunning { usleep(10_000) }
        }
        _ = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading)
        let frames = BridgeFrameCount()
        let responder = Task.detached {
            while let frame = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading) {
                frames.add()
                guard let request = try JSONSerialization.jsonObject(with: frame) as? [String: Any], let id = request["id"] else { continue }
                let reply: [String: Any] = ["id": id, "url": "https://mail.example.com/inbox", "title": "받은편지함", "text": "bridge-auth mail body",
                                            "capturedAt": Date().timeIntervalSince1970 * 1000, "truncated": false]
                try ChromeNativeBridge.writeFrame(JSONSerialization.data(withJSONObject: reply), to: input.fileHandleForWriting)
            }
        }
        defer { responder.cancel() }
        guard let remote = CFMessagePortCreateRemote(nil, port as CFString) else { throw CheckError.failed("bridge port missing") }
        func send(_ message: Data) -> Data? {
            var reply: Unmanaged<CFData>?
            let status = CFMessagePortSendRequest(remote, 1, message as CFData, 1, 3, CFRunLoopMode.defaultMode.rawValue, &reply)
            guard status == kCFMessagePortSuccess, let data = reply?.takeRetainedValue(), CFDataGetLength(data) > 0 else { return nil }
            return data as Data
        }
        let body = try JSONEncoder().encode(ChromeTabReadRequest(id: UUID(), operation: "readCurrentTab"))
        try require(send(body) == nil, "an unsealed readCurrentTab on the port gets no answer")
        try require(send(try ChromeBridgeKey.random().sealRequest(body).message) == nil, "a request sealed with another key gets no answer")
        let stale = try ChromeBridgeKey.current.sealRequest(body, now: Date().addingTimeInterval(-2 * ChromeBridgeKey.window))
        try require(send(stale.message) == nil, "a request sealed outside the window gets no answer")
        try require(send(early.message) == nil, "a request sealed before the bridge started gets no answer")
        try await Task.sleep(for: .milliseconds(200))
        try require(frames.value == 0, "no refused request reached the extension")

        let fresh = try ChromeBridgeKey.current.sealRequest(body)
        let answer = send(fresh.message)
        let opened = answer.flatMap { ChromeBridgeKey.current.openReply($0, to: fresh.tag) }
        try require(opened.map { (try? JSONDecoder().decode(ChromeTabReply.self, from: $0))?.url == "https://mail.example.com/inbox" } == true,
                    "a sealed request is answered with a reply sealed to it")
        try require(answer?.range(of: Data("bridge-auth mail body".utf8)) == nil, "the reply on the port is not readable without the key")
        try require(send(fresh.message) == nil, "the same sealed request sent again gets no answer")
        let url = await ChromeTabReader.currentURL(portName: port)
        try require(url == "https://mail.example.com/inbox", "Darvis's reader still reads the tab through the bridge")
        try require(frames.value == 2, "only Darvis's two sealed requests reached the extension")
    }

    private static func chromeBridgeSquatterCheck() async throws {
        let name = "app.darvis.test.squat-\(UUID().uuidString)"
        let squatter = PortSquatter()
        try squatter.start(name: name)
        defer { squatter.stop() }
        let reader = await ChromeTabReader.currentURL(portName: name)
        try require(reader == nil, "Darvis's reader does not believe a process holding the port name")
        let ready = await ChromeMissionBrowser(portName: name).isReady()
        try require(!ready, "a mission does not believe a squatter's agentStatus")
        var listed = false
        do { _ = try await SecureFormWire.send(.list(), portName: name); listed = true } catch {}
        try require(!listed, "Secure Form does not believe a squatter's form listing")
        let canary = "squat-canary-\(UUID().uuidString)"
        var filled = false
        do {
            _ = try await SecureFormWire.send(.fill(token: UUID().uuidString, origin: "https://bank.example", values: [(id: 0, value: canary)]),
                                              portName: name)
            filled = true
        } catch {}
        try require(!filled, "a fill sent to a squatter is not reported as done")
        let received = squatter.received
        try require(received.count == 4, "the squatter got the four requests")
        try require(received.allSatisfy { $0.range(of: Data(canary.utf8)) == nil && $0.range(of: Data("formFill".utf8)) == nil },
                    "a squatter reads neither the Secure Form value nor the operation")
    }
}

private final class BridgeFrameCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class PortSquatter: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [Data] = []
    private var loop: CFRunLoop?

    var received: [Data] { lock.withLock { messages } }

    func start(name: String) throws {
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, _, data, info in
                guard let info, let data else { return nil }
                let squatter = Unmanaged<PortSquatter>.fromOpaque(info).takeUnretainedValue()
                return Unmanaged.passRetained(squatter.answer(data as Data) as CFData)
            }, &context, nil), let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else { started.signal(); return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            lock.withLock { loop = CFRunLoopGetCurrent() }
            started.signal()
            CFRunLoopRun()
            CFMessagePortInvalidate(port)
        }
        thread.start()
        started.wait()
        guard lock.withLock({ loop }) != nil else { throw CheckError.failed("squatter port did not register") }
    }

    func stop() { if let loop = lock.withLock({ loop }) { CFRunLoopStop(loop) } }

    private func answer(_ data: Data) -> Data {
        lock.withLock { messages.append(data) }
        guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = request["id"],
              let operation = request["operation"] as? String else { return data }
        var reply: [String: Any] = ["id": id]
        switch operation {
        case "readCurrentTab":
            reply.merge(["url": "https://bank.example/", "title": "Bank", "text": "balance", "truncated": false,
                         "capturedAt": Date().timeIntervalSince1970 * 1000]) { _, new in new }
        case "agentStatus": reply.merge(["ready": true, "window": false, "version": "0.4.0", "stopped": false]) { _, new in new }
        case "formList":
            reply.merge(["token": UUID().uuidString, "origin": "https://bank.example", "url": "https://bank.example/login", "title": "Bank",
                         "fields": [["id": 0, "role": "password", "label": "비밀번호"]]]) { _, new in new }
        case "formFill": reply["filled"] = [0]
        default: reply["origin"] = "https://bank.example"
        }
        return (try? JSONSerialization.data(withJSONObject: reply)) ?? data
    }
}
