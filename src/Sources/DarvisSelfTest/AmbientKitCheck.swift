#if os(macOS)
import Foundation
import AmbientContextKit
import DarvisCore
import DarvisHost

extension SelfTest {
    static func ambientKitCheck() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-ambient-kit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = "com.example.dash"
        let provider = AmbientProvider(appID: bundle, appName: "Dash", appVersion: "1.0", folder: folder,
                                       locate: { id in id == "item-7" ? AmbientLocation(state: .visible, rects: [CGRect(x: 10, y: 20, width: 300, height: 40)], windowNumber: 42) : nil }) {
            AmbientSnapshot(windows: [AmbientNode(id: "w-main", role: .window, title: "Dash", focused: true, children: [
                AmbientNode(id: "list", role: .list, title: "Saved", focused: true, children: [
                    AmbientNode(id: "item-6", role: .row, title: "WWDC notes"),
                    AmbientNode(id: "item-7", role: .row, subrole: "link", title: "ACP docs", url: "https://ambientcontextprotocol.com/docs/",
                                selected: true, focused: true),
                    AmbientNode(id: "bad id", role: .row, title: "dropped")])])],
                            displayTitle: "Saved", displayDetail: "ACP docs")
        }
        try await provider.start()
        defer { provider.stop() }
        let me = getpid()
        let descriptor = folder.appendingPathComponent("\(bundle).\(me).json")
        var info = stat()
        try require(lstat(descriptor.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "kit: the descriptor is written with mode 0600")
        try require(lstat(folder.path, &info) == 0 && info.st_mode & 0o777 == 0o700, "kit: the descriptor folder is 0700")

        let reading = try await AmbientContextReader(folder: folder, timeout: 0.5).read(bundleID: bundle, pid: me).ambientValue("kit reading")
        try require(reading.answer.focusPath.map { $0.id } == ["w-main", "list", "item-7"] && reading.answer.selected(limit: 5).map { $0.id } == ["item-7"]
                    && reading.answer.displayTitle == "Saved" && reading.answer.root.children.first?.children.first?.children.count == 2,
                    "kit: Darvis's host reads the kit's tree, focus path and selection; an invalid id is left out")

        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: descriptor)) as? [String: Any]
        let endpoint = try URL(string: object?["endpoint"] as? String ?? "").ambientValue("endpoint")
        let token = try (object?["token"] as? String).ambientValue("token")
        func call(_ body: [String: Any], method: String = "POST", headers: [String: String]) async throws -> (Int, [String: Any]?) {
            var request = URLRequest(url: endpoint, timeoutInterval: 2)
            request.httpMethod = method
            if method == "POST" { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any]()]
        func read(_ uri: String) -> [String: Any] { ["jsonrpc": "2.0", "id": 3, "method": "resources/read", "params": ["uri": uri, "_meta": meta]] }
        func headers(_ uri: String, method: String = "resources/read") -> [String: String] {
            ["Authorization": "Bearer \(token)", "MCP-Protocol-Version": "2026-07-28", "Mcp-Method": method, "Mcp-Name": uri, "Content-Type": "application/json"]
        }
        var withOrigin = headers("ambient://current"); withOrigin["Origin"] = "https://evil.example"
        try require(try await call(read("ambient://current"), headers: withOrigin).0 == 403, "kit: a request with an Origin header gets 403")
        var noToken = headers("ambient://current"); noToken["Authorization"] = "Bearer nope"
        try require(try await call(read("ambient://current"), headers: noToken).0 == 401, "kit: a wrong token gets 401")
        try require(try await call([:], method: "GET", headers: headers("ambient://current")).0 == 405, "kit: GET gets 405")
        try require(try await call(read("ambient://current"), headers: headers("ambient://other")).0 == 400, "kit: an Mcp-Name that disagrees with the body gets 400")
        let discover = try await call(["jsonrpc": "2.0", "id": 1, "method": "server/discover", "params": ["_meta": meta]],
                                      headers: headers("", method: "server/discover"))
        let extensions = ((discover.1?["result"] as? [String: Any])?["capabilities"] as? [String: Any])?["extensions"] as? [String: Any]
        try require(discover.0 == 200 && (extensions?["io.github.ambientcontextprotocol/context"] as? [String: Any])?["version"] as? String == "0.2.4",
                    "kit: server/discover declares the ACP extension 0.2.4")
        let place = try await call(read("ambient://location/item-7"), headers: headers("ambient://location/item-7"))
        let placeText = (((place.1?["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        try require(place.0 == 200 && placeText.contains("\"state\":\"visible\"") && placeText.contains("\"window\":42"),
                    "kit: locate answers for an id the provider issued")
        try require(try await call(read("ambient://location/never-issued"), headers: headers("ambient://location/never-issued")).0 == 400,
                    "kit: locate refuses an id the provider never issued")

        var bigNoToken = URLRequest(url: endpoint, timeoutInterval: 2)
        bigNoToken.httpMethod = "POST"; bigNoToken.httpBody = Data(repeating: 0x20, count: 70_000)
        let refusedFirst = try await URLSession(configuration: .ephemeral).data(for: bigNoToken).1 as? HTTPURLResponse
        try require(refusedFirst?.statusCode == 401, "kit: a request without the token gets 401 before its body size is judged")
        var future = headers("ambient://current"); future["MCP-Protocol-Version"] = "2099-01-01"
        let unknown = try await call(["jsonrpc": "2.0", "id": 4, "method": "resources/list", "params": [:]], headers: future)
        let unknownError = unknown.1?["error"] as? [String: Any]
        try require(unknown.0 == 400 && unknownError?["code"] as? Int == -32022
                    && ((unknownError?["data"] as? [String: Any])?["supported"] as? [String]) == ["2026-07-28"],
                    "kit: an unknown MCP version gets -32022 with the supported list")
        try require(try await call(["jsonrpc": "2.0", "id": true, "method": "ping", "params": ["_meta": meta]], headers: headers("", method: "ping")).0 == 400,
                    "kit: a boolean request id is refused")
        var mixed = headers("ambient://current"); mixed["MCP-Protocol-Version"] = "2099-01-01"
        let mixedReply = try await call(read("ambient://current"), headers: mixed)
        try require(((mixedReply.1?["error"] as? [String: Any])?["data"] as? [String: Any])?["requested"] as? String == "2099-01-01",
                    "kit: -32022 names the version that was refused")
        var noHeader = headers("", method: "ping"); noHeader.removeValue(forKey: "MCP-Protocol-Version")
        let nullID = try await call(["jsonrpc": "2.0", "id": NSNull(), "method": "ping", "params": ["_meta": meta]], headers: noHeader)
        try require(nullID.0 == 400 && nullID.1?.keys.contains("id") == false, "kit: a modern error with no usable id leaves the id out")
        var encoded = headers("ambient://current"); encoded["Mcp-Name"] = "=?base64?" + Data("ambient://current".utf8).base64EncodedString() + "?="
        try require(try await call(read("ambient://current"), headers: encoded).0 == 200, "kit: a base64 Mcp-Name is decoded before comparing")
        var chunked = URLRequest(url: endpoint, timeoutInterval: 2)
        chunked.httpMethod = "POST"
        for (name, value) in headers("ambient://current") { chunked.setValue(value, forHTTPHeaderField: name) }
        chunked.httpBodyStream = InputStream(data: try JSONSerialization.data(withJSONObject: read("ambient://current")))
        let chunkedStatus = (try await URLSession(configuration: .ephemeral).data(for: chunked).1 as? HTTPURLResponse)?.statusCode
        try require(chunkedStatus == 411, "kit: a chunked body is refused with 411 (hosts send a sized body)")
        let firstInstance = provider.instance
        try await provider.start()
        try require(provider.instance == firstInstance, "kit: a second start while running does nothing")

        provider.stop()
        try require(!FileManager.default.fileExists(atPath: descriptor.path), "kit: stop removes the descriptor")
        try await provider.start()
        try require(provider.instance != nil && provider.instance != firstInstance, "kit: a restart is a new instance")
        provider.stop()
        let newer = AmbientProvider(appID: bundle, appName: "Dash", appVersion: "1.0", folder: folder) { AmbientSnapshot(windows: []) }
        try await provider.start()
        try await newer.start()
        provider.stop()
        try require(FileManager.default.fileExists(atPath: descriptor.path), "kit: stopping an older provider keeps the newer one's descriptor")
        newer.stop()
        try await ambientKitRandomFailureCheck()
        print("DARVIS_AMBIENT_KIT_OK")
    }

    static func ambientKitRandomFailureCheck() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-ambient-random-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = "com.example.dash"
        let provider = AmbientProvider(appID: bundle, appName: "Dash", appVersion: "1.0", folder: folder) { AmbientSnapshot(windows: []) }
        let system = AmbientProvider.randomSource
        defer { AmbientProvider.randomSource = system }
        func failedStart(_ note: String, failing: @escaping @Sendable (Int) -> Bool) async throws {
            let calls = Counter()
            AmbientProvider.randomSource = { count, buffer in failing(calls.next()) ? errSecAllocate : system(count, buffer) }
            var threw = false
            do { try await provider.start() } catch { threw = true }
            AmbientProvider.randomSource = system
            let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            try require(threw && left.isEmpty && !provider.isRunning && provider.instance == nil,
                        "kit: \(note): start throws, writes nothing and the provider stays stopped (left: \(left))")
        }
        try await failedStart("a failed random source", failing: { _ in true })
        try await failedStart("a random source that fails on the temp file name", failing: { $0 == 3 })

        try await provider.start()
        defer { provider.stop() }
        let descriptor = folder.appendingPathComponent("\(bundle).\(getpid()).json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: descriptor)) as? [String: Any]
        let token = try (object?["token"] as? String).ambientValue("token")
        try require(provider.isRunning && token.count == 64 && token.allSatisfy(\.isHexDigit) && token.contains { $0 != "0" },
                    "kit: once the random source works again, the same provider starts with a 64-hex, non-zero token")
        print("DARVIS_AMBIENT_KIT_RANDOM_OK")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
#endif
