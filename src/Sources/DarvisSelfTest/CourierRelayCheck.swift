import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func courierRelayCheck() async throws {
        let root = URL(fileURLWithPath: "/tmp/dvcourier-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let store = AgentInboxStore(file: AgentInboxStore.defaultFile(support: support))
        let clock = CourierClock()
        let desk = CourierDesk(now: { clock.now })
        let server = AgentInboxServer(support: support, store: store, desk: AgentPermissionDesk(), courier: desk, askWait: 1) { _ in }
        let endpoint = try server.start()
        defer { server.stop() }
        func post(_ path: String, _ body: Data, token: String? = endpoint.token, origin: Bool = false) -> (status: Int, body: Data) {
            var head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.count)\r\n"
            if let token { head += "\(AgentInbox.tokenHeader): \(token)\r\n" }
            if origin { head += "Origin: https://evil.example\r\n" }
            return courierRaw(port: endpoint.port, request: Data((head + "\r\n").utf8) + body)
        }
        func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
        let id = String(repeating: "e", count: 32)
        let expires = Int64(clock.now.timeIntervalSince1970) + 600
        let authority = "BBSpIKjZn6w4ZbRP4bRCTMieCSC0LHJQ2+XSkFWmmqeqFJEgI5knoSQy0BUC2S2jeGMiayiWFkSJOLeO+r3IeUM="
        let ask = json(["v": 1, "kind": "secret", "id": id, "label": "openai-api-key", "name": "OpenAI API 키", "agent": "Claude Code", // copy:fixture
                        "why": "검색 요약 테스트", "source": NSNull(), "aad": Data("aad".utf8).base64EncodedString(), "expiresAt": expires]) // copy:fixture

        try require(post(CourierPhone.askPath, ask, token: nil).status == 401, "no token: 401")
        try require(post(CourierPhone.askPath, ask, token: String(repeating: "0", count: 64)).status == 401, "wrong token: 401")
        try require(post(CourierPhone.askPath, ask, origin: true).status == 403, "a browser (Origin): 403")
        try require(desk.items().isEmpty, "a refused post opens nothing")
        try require(post(CourierPhone.askPath, json(["v": 1, "kind": "secret", "id": id])).status == 400, "a half ask: 400")

        try require(post(CourierPhone.askPath, ask).status == 202, "the ask opens: 202")
        try require(post(CourierPhone.askPath, ask).status == 409, "the same id again: 409")
        let listed = desk.items()
        try require(listed.count == 1 && listed[0].state == .open && listed[0].ask.label == "openai-api-key"
                    && listed[0].ask.aad == Data("aad".utf8).base64EncodedString(), "the phone lists it, label and AAD as sent")

        let started = ContinuousClock.now
        let empty = desk.wait(id, deadline: Deadline(seconds: 1.2))
        try require(empty == .none && ContinuousClock.now - started >= .seconds(1), "no answer yet: none after the wait")
        try require(post(CourierPhone.waitPath, json(["id": String(repeating: "f", count: 32)])).status == 410, "an unknown id: 410")
        try require(post(CourierPhone.waitPath, json(["id": "../x"])).status == 400, "a bad id: 400")

        let answer = json(["v": 1, "id": id, "ciphertext": "AAAA", "authority": ["keyVersion": 1, "ephemeralPublicKey": "AA==", "sealedDEK": "AA=="],
                           "recovery": NSNull(), "digest": "AA==", "signature": "AA=="])
        try require(!desk.answer(id, json(["v": 1, "id": String(repeating: "f", count: 32)])), "an answer for another id is refused")
        try require(!desk.answer(id, json(["v": 2, "id": id])), "an answer of another version is refused")
        let waiter = CourierBox()
        Thread.detachNewThread { waiter.set(post(CourierPhone.waitPath, json(["id": id]))) }
        try await Task.sleep(for: .milliseconds(300))
        try require(desk.answer(id, answer), "the phone's answer is taken")
        try require(!desk.answer(id, answer), "a second answer is refused")
        for _ in 0..<60 where waiter.value == nil { try await Task.sleep(for: .milliseconds(50)) }
        try require(waiter.value?.status == 200 && waiter.value?.body == answer, "the waiting courier gets the answer exactly as sent")
        try require(post(CourierPhone.waitPath, json(["id": id])).status == 410, "taken once: the next wait finds nothing (410)")
        try require(desk.items().first?.state == .answered, "the phone sees it answered")

        try require(post(CourierPhone.resultPath, json(["id": id, "outcome": "bogus"])).status == 410, "an unknown outcome is refused")
        try require(post(CourierPhone.resultPath, json(["id": id, "outcome": "failed:Bad Code"])).status == 410, "a malformed code is refused")
        try require(post(CourierPhone.resultPath, json(["id": id, "outcome": "stored"])).status == 204, "stored: 204")
        try require(desk.items().first?.state == .stored, "the phone sees it stored")

        let late = String(repeating: "a", count: 32)
        var lateAsk = try JSONSerialization.jsonObject(with: ask) as? [String: Any] ?? [:]
        lateAsk["id"] = late
        lateAsk["expiresAt"] = Int64(clock.now.timeIntervalSince1970) + 5
        try require(post(CourierPhone.askPath, json(lateAsk)).status == 202, "a short ask opens")
        clock.advance(6)
        try require(!desk.answer(late, json(["v": 1, "id": late, "declined": true])), "past its time: no answer is taken")
        try require(desk.wait(late, deadline: Deadline(seconds: 0)) == .gone && !desk.items().contains { $0.id == late }, "past its time: gone")
        clock.advance(CourierDesk.keepFinished)
        try require(desk.items().isEmpty, "a finished ask leaves the list after 10 minutes")
        var expired = lateAsk
        expired["id"] = String(repeating: "b", count: 32)
        expired["expiresAt"] = Int64(clock.now.timeIntervalSince1970) - 1
        try require(post(CourierPhone.askPath, json(expired)).status == 400, "an ask already past its time: 400")

        for index in 0..<CourierDesk.maxOpen {
            var row = lateAsk
            row["id"] = String(format: "%032x", index + 1)
            row["expiresAt"] = Int64(clock.now.timeIntervalSince1970) + 60
            _ = post(CourierPhone.askPath, json(row))
        }
        var extra = lateAsk
        extra["id"] = String(format: "%032x", 99)
        extra["expiresAt"] = Int64(clock.now.timeIntervalSince1970) + 60
        try require(post(CourierPhone.askPath, json(extra)).status == 503, "a seventh open ask: 503")

        let call = try JSONDecoder().decode(HostCall.self, from: JSONEncoder().encode(HostCall.courierAnswer(id: id, answer: answer)))
        guard case .courierAnswer(let wireID, let wireAnswer) = call, wireID == id, wireAnswer == answer else { throw CheckError.failed("courierAnswer wire") }
        let items = desk.items()
        let shown = PhoneTaskFilter.reply(.courierAsks(items))
        guard case .courierAsks(let shownItems) = shown, shownItems == items else { throw CheckError.failed("the phone filter keeps courier asks as sent") }
        let listWire = String(decoding: try JSONEncoder().encode(HostReply.courierAsks(items)), as: UTF8.self)
        try require(!listWire.contains("ciphertext") && !listWire.contains("sealedDEK"), "the phone's list never carries an answer")

        let pushed = String(decoding: AgentPush.payload(.courierSecret), as: UTF8.self)
        try require(pushed.contains(AgentPush.courierCategory) && !pushed.contains("openai") && !pushed.contains("OpenAI") && !pushed.contains("검색"),
                    "the alert is a fixed line: \(pushed)")
        let mac = "0123456789abcdef"
        let tapped = try JSONSerialization.jsonObject(with: AgentPush.payload(.courierEnroll, mac: mac)) as? [AnyHashable: Any] ?? [:]
        try require(CourierPhone.pushMac(userInfo: tapped) == mac, "a courier alert names the Mac that sent it, so a tap opens that Mac")
        try require(CourierPhone.pushMac(userInfo: [CourierPhone.pushKey: ["mac": mac, "label": "x"]]) == nil
                    && CourierPhone.pushMac(userInfo: [CourierPhone.pushKey: ["mac": "ZZ"]]) == nil, "an odd courier payload opens nothing")

        try courierEnrollSettleCheck()
        print("COURIER_RELAY_OK")
    }

    private static func courierEnrollSettleCheck() throws {
        let clock = CourierClock()
        let desk = CourierDesk(now: { clock.now })
        func pin(_ second: TimeInterval) -> CourierPhone.Pin {
            CourierPhone.Pin(authorityKey: "A", keyVersion: 1, recoveryKey: nil, phoneKey: Data([UInt8(second)]), phonePublicKey: Data(),
                             enrolledAt: Date(timeIntervalSince1970: second))
        }
        func enrollAsk(_ id: String) -> Data {
            try! JSONSerialization.data(withJSONObject: ["v": 1, "kind": "enroll", "id": id, "expiresAt": Int64(clock.now.timeIntervalSince1970) + 300,
                "authorityKey": "BBSpIKjZn6w4ZbRP4bRCTMieCSC0LHJQ2+XSkFWmmqeqFJEgI5knoSQy0BUC2S2jeGMiayiWFkSJOLeO+r3IeUM=", "keyVersion": 1])
        }
        let first = String(repeating: "1", count: 32), second = String(repeating: "2", count: 32)
        try require(desk.open(enrollAsk(first)) == .opened && desk.open(enrollAsk(second)) == .opened, "two 연결 asks open")
        let rows = [CourierPhone.PendingPin(askID: first, pin: pin(1)), CourierPhone.PendingPin(askID: second, pin: pin(2))]
        var settled = CourierPhone.settle(rows, items: desk.items())
        try require(settled.commit == nil && settled.keep == rows, "answered, not yet stored: the old pin stays, the new key waits")
        _ = desk.answer(first, Data(#"{"v":1,"id":"\#(first)","phoneKey":"x","signature":"y"}"#.utf8))
        try require(desk.result(first, outcome: "failed:enroll_declined"), "the courier reports the refusal")
        settled = CourierPhone.settle(rows, items: desk.items())
        try require(settled.commit == nil && settled.keep == [rows[1]], "refused: the pending key is dropped, no new pin")
        _ = desk.answer(second, Data(#"{"v":1,"id":"\#(second)","phoneKey":"x","signature":"y"}"#.utf8))
        try require(desk.wait(second, deadline: Deadline(seconds: 0)) != .none, "the courier takes the answer")
        clock.advance(300 + 10 * 60)
        try require(desk.items().contains { $0.id == second && $0.state == .answered }, "taken, past expiry: still waits for its result")
        try require(desk.result(second, outcome: "stored"), "the courier reports the 연결 stored")
        clock.advance(6 * 60 * 60)
        settled = CourierPhone.settle(rows, items: desk.items())
        try require(settled.commit == pin(2) && settled.keep.isEmpty, "stored: the new key and pins become current")
        try require(desk.items().first?.id == second, "the last finished ask lists first")
        clock.advance(CourierDesk.keepFinishedEnroll)
        try require(desk.items().isEmpty, "a finished 연결 leaves after a day")
        settled = CourierPhone.settle(rows, items: [])
        try require(settled.commit == nil && settled.keep.isEmpty, "gone from the Mac: the pending keys are dropped")
    }

    private static func courierRaw(port: UInt16, request: Data) -> (status: Int, body: Data) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var limit = timeval(tv_sec: 70, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return (0, Data()) }
        _ = request.withUnsafeBytes { send(fd, $0.baseAddress!, $0.count, 0) }
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let got = recv(fd, &buffer, buffer.count, 0)
            guard got > 0 else { break }
            reply.append(contentsOf: buffer[0..<got])
        }
        guard reply.count > 12, let split = reply.range(of: Data("\r\n\r\n".utf8)) else { return (0, Data()) }
        return (Int(String(decoding: reply[9..<12], as: UTF8.self)) ?? 0, Data(reply[split.upperBound...]))
    }
}

private final class CourierClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date()
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private final class CourierBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (status: Int, body: Data)?
    func set(_ value: (status: Int, body: Data)) { lock.withLock { stored = value } }
    var value: (status: Int, body: Data)? { lock.withLock { stored } }
}
