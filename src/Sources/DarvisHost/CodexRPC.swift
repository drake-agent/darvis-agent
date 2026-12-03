import Foundation
import DarvisCore

enum RPCRequestKey: Hashable, Sendable {
    case number(Int), text(String)
    init?(_ value: Any?) {
        if let text = value as? String { self = .text(text) }
        else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { self = .number(number.intValue) }
        else { return nil }
    }
    var json: Any { switch self { case .number(let value): return value; case .text(let value): return value } }
}

enum CodexRPC {
    static func request(id: Int, method: String, params: [String: Any]) -> [String: Any] {
        ["id": id, "method": method, "params": params]
    }

    static var initialized: [String: Any] { ["method": "initialized", "params": [:]] }

    static func interrupt(id: Int, thread: String, turn: String) -> [String: Any] {
        request(id: id, method: "turn/interrupt", params: ["threadId": thread, "turnId": turn])
    }

    static func reply(_ key: RPCRequestKey, _ body: [String: Any]) -> [String: Any] {
        body.merging(["id": key.json]) { current, _ in current }
    }

    static func write(_ message: [String: Any], to input: FileHandle, trace: UUID?, source: String) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        if let trace {
            TraceRecorder.shared.record(.init(trace: trace, kind: .wireOut, source: source, name: message["method"] as? String,
                                              text: String(decoding: data, as: UTF8.self)))
        }
        data.append(0x0a)
        try ChildPipe.write(input, data)
    }

    static func nextLine(_ buffer: inout Data) -> Data? {
        guard let newline = buffer.firstIndex(of: 0x0a) else { return nil }
        let line = Data(buffer[..<newline])
        buffer.removeSubrange(...newline)
        return line
    }

    static func replyID(_ message: [String: Any]) -> Int? {
        message["method"] == nil ? message["id"] as? Int : nil
    }
}
