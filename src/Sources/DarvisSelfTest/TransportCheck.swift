import Foundation
import Network
import DarvisCore
import DarvisHost

private actor Counter {
    var value = 0
    func increment() { value += 1 }
}

extension SelfTest {
    static func transportCheck() async throws {
        let listener = PairedListener()
        let count = Counter()
        let endpoint = try await startOnFreePort(listener, name: "Synthetic host") { bytes in
            await count.increment()
            return bytes
        }
        let code = try endpoint.pairingCode()
        try require(try PairingEndpoint(pairingCode: code) == endpoint, "pairing code roundtrip without disclosure")
        for host in ["example.com", "http://127.0.0.1", "127.0.0.1/a", "0.0.0.0", "192.168.1.999", "x.local.evil", "local", "100.128.1.1"] {
            do {
                _ = try PairingEndpoint(host: host, port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
                throw CheckError.failed("bad pairing host accepted")
            } catch is CheckError { throw CheckError.failed("bad pairing host accepted") }
            catch {}
        }
        print("PASS: invalid and public endpoints rejected")
        let payload = Data("exact synthetic request\n공백 유지  ".utf8)
        let echo = try await PairedTransport.request(payload, endpoint: endpoint)
        try require(echo == payload, "authenticated TLS request and response preserve bytes")
        let wrongKey = try PairingEndpoint.generate(host: endpoint.host, port: endpoint.port, name: endpoint.name)
        let wrongIdentity = try PairingEndpoint(host: endpoint.host, port: endpoint.port, name: endpoint.name, identity: UUID(), secret: endpoint.secret)
        for invalid in [wrongKey, wrongIdentity] {
            do { _ = try await PairedTransport.request(payload, endpoint: invalid, timeout: 1); throw CheckError.failed("unauthorized connection accepted") }
            catch is CheckError { throw CheckError.failed("unauthorized connection accepted") }
            catch {}
        }
        try require(await count.value == 1, "wrong key and identity never reach handler")
        do { _ = try await PairedTransport.request(Data(repeating: 1, count: 65_537), endpoint: endpoint); throw CheckError.failed("oversized payload accepted") }
        catch is CheckError { throw CheckError.failed("oversized payload accepted") }
        catch { print("PASS: oversized request rejected") }
        let cancelled = Task { try await PairedTransport.request(payload, endpoint: endpoint) }
        cancelled.cancel()
        do { _ = try await cancelled.value; throw CheckError.failed("pre-cancelled request accepted") }
        catch is CheckError { throw CheckError.failed("pre-cancelled request accepted") }
        catch { print("PASS: task cancellation completes") }
        await listener.stop()
        let rotated = try PairingEndpoint.generate(host: endpoint.host, port: endpoint.port, name: endpoint.name)
        try await listener.start(endpoint: rotated, bindHost: "127.0.0.1") { bytes in await count.increment(); return bytes }
        let before = await count.value
        do { _ = try await PairedTransport.request(payload, endpoint: endpoint, timeout: 1); throw CheckError.failed("revoked key accepted") }
        catch is CheckError { throw CheckError.failed("revoked key accepted") }
        catch {}
        try require(await count.value == before, "rotation rejects old credentials")
        try require(try await PairedTransport.request(payload, endpoint: rotated) == payload, "listener restarts with new credential")
        await listener.stop()
        try await listener.start(endpoint: rotated, bindHost: "127.0.0.1") { _ in
            try await Task.sleep(for: .seconds(30)); return payload
        }
        let began = Date()
        do { _ = try await PairedTransport.request(payload, endpoint: rotated, timeout: 0.25); throw CheckError.failed("deadline not enforced") }
        catch is CheckError { throw CheckError.failed("deadline not enforced") }
        catch {}
        try require(Date().timeIntervalSince(began) < 3, "absolute request deadline enforced")
        await listener.stop()

        var steps: [String] = []
        struct ListenFailed: Error {}
        struct SaveFailed: Error {}
        do {
            try await HostShareCommit.run {
                steps.append("listen")
                throw ListenFailed()
            } save: { steps.append("save") } rollback: { steps.append("rollback") }
            throw CheckError.failed("a failed listen was saved")
        } catch is ListenFailed {
            try require(steps == ["listen"], "a listener that does not come up leaves the saved pairing alone")
        } catch is CheckError { throw CheckError.failed("a failed listen was saved") }
        steps = []
        do {
            try await HostShareCommit.run {
                steps.append("listen")
            } save: {
                steps.append("save")
                throw SaveFailed()
            } rollback: { steps.append("rollback") }
            throw CheckError.failed("a failed save kept the listener")
        } catch is SaveFailed {
            try require(steps == ["listen", "save", "rollback"], "a failed save stops the listener and keeps the previous key")
        } catch is CheckError { throw CheckError.failed("a failed save kept the listener") }
        steps = []
        try await HostShareCommit.run { steps.append("listen") } save: { steps.append("save") } rollback: { steps.append("rollback") }
        try require(steps == ["listen", "save"], "the key is saved only after the listener is up")

        try await listener.start(endpoint: rotated, bindHost: "127.0.0.1") { bytes in bytes }
        var raw: [NWConnection] = []
        let rawQueue = DispatchQueue(label: "darvis.transport.raw")
        for _ in 0..<40 {
            let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: rotated.port)!, using: .tcp)
            raw.append(connection)
            connection.start(queue: rawQueue)
        }
        try await Task.sleep(for: .milliseconds(200))
        let flooded = try await PairedTransport.request(payload, endpoint: rotated, timeout: 3)
        try require(flooded == payload, "idle unauthenticated connections lock out neither the handshake nor the authenticated slots")
        for connection in raw { connection.cancel() }
        await listener.stop()
        print("DARVIS_TRANSPORT_OK")
    }
}
