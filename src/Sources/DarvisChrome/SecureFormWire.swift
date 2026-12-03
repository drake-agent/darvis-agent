import Foundation
import CoreFoundation
import DarvisCore

package struct SecureFormRequest: Encodable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package struct Field: Encodable { let id: Int; let value: String }
    let id = UUID()
    let operation: String
    var token: String?
    var origin: String?
    var field: Int?
    var fields: [Field]?

    package static func list() -> Self { .init(operation: "formList") }
    package static func status(token: String) -> Self { .init(operation: "formStatus", token: token) }
    package static func focus(token: String, field: Int) -> Self { .init(operation: "formFocus", token: token, field: field) }
    package static func fill(token: String, origin: String, values: [(id: Int, value: String)]) -> Self {
        .init(operation: "formFill", token: token, origin: origin, fields: values.map { Field(id: $0.id, value: $0.value) })
    }

    package var description: String { "SecureFormRequest(\(operation), fields: \(fields?.count ?? 0), values hidden)" }
    package var debugDescription: String { description }
    package var customMirror: Mirror { Mirror(self, children: ["operation": operation], displayStyle: .struct) }
}

package struct SecureFormReply: Decodable, Sendable {
    package struct Field: Decodable, Sendable {
        package let id: Int
        package let role: String?
        package let label: String?
        package let filled: Bool?
        package let changed: Bool?
    }
    package let id: UUID
    package let error: String?
    package let token: String?
    package let origin: String?
    package let url: String?
    package let title: String?
    package let fields: [Field]?
    package let filledIDs: [Int]?
    package let filledCount: Int?
    package let total: Int?
    package let focused: Bool?

    private enum Keys: String, CodingKey { case id, error, token, origin, url, title, fields, filled, total, focused }
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = try container.decode(UUID.self, forKey: .id)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        token = try container.decodeIfPresent(String.self, forKey: .token)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        fields = try container.decodeIfPresent([Field].self, forKey: .fields)
        filledIDs = try? container.decodeIfPresent([Int].self, forKey: .filled)
        filledCount = try? container.decodeIfPresent(Int.self, forKey: .filled)
        total = try container.decodeIfPresent(Int.self, forKey: .total)
        focused = try container.decodeIfPresent(Bool.self, forKey: .focused)
    }
}

package enum SecureFormWire {
    package static func send(_ request: SecureFormRequest, portName: String) async throws -> SecureFormReply {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let port = CFMessagePortCreateRemote(nil, portName as CFString) else {
                        throw DarvisError.unsupported("작업할 Chrome 탭 없음 · Darvis 확장에서 연결")
                    }
                    var body = try JSONEncoder().encode(request)
                    defer { body.resetBytes(in: 0..<body.count) }
                    guard let response = ChromeBridgeKey.current.exchange(port, body: body, sendTimeout: 1, receiveTimeout: 10) else {
                        throw DarvisError.transport("Chrome 응답 확인 실패 · 자동으로 다시 안 보냄")
                    }
                    let value = try JSONDecoder().decode(SecureFormReply.self, from: response)
                    guard value.id == request.id else { throw DarvisError.invalidRequest }
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
