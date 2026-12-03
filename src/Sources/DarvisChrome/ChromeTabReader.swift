import Foundation
import CoreFoundation
import Darwin
import DarvisCore

public struct ChromeTabReply: Codable, Sendable {
    public let id: UUID
    public let title: String?
    public let url: String?
    public let text: String?
    public let capturedAt: Double?
    public let truncated: Bool?
    public let error: String?
    public let product: ProductSnapshot?

    public func page(requestID: UUID, startedAt: Date) throws -> WebPageContent {
        guard id == requestID else { throw DarvisError.invalidRequest }
        if let error {
            let message: String
            switch error {
            case "not_connected": message = "Chrome에서 읽을 탭의 Darvis 확장을 열고 ‘이 탭 연결하기’를 눌러 주세요."
            case "wrong_tab": message = "현재 탭이 연결한 탭과 달라요. 읽을 탭에서 Darvis 확장을 다시 연결해 주세요."
            case "permission": message = "이 페이지의 읽기 권한이 없어요. Chrome의 Darvis 확장에서 이 탭을 다시 연결해 주세요."
            case "changed": message = "읽는 동안 탭이나 페이지가 바뀌었어요. 읽을 페이지를 선택한 뒤 다시 요청해 주세요."
            case "restricted": message = "일반 HTTPS 웹페이지에서만 읽을 수 있어요. 시크릿·설정·파일 페이지는 지원하지 않습니다."
            case "empty": message = "이 탭에서 읽을 글을 찾지 못했어요. 이미지·PDF·입력 칸의 내용은 가져오지 않습니다."
            case "sensitive": message = "비밀번호 입력 화면은 읽지 않아요. 입력을 마친 뒤 읽을 페이지에서 다시 요청해 주세요."
            default: message = "Chrome에서 탭을 읽지 못했어요. 확장을 다시 연결한 뒤 요청해 주세요."
            }
            throw DarvisError.unsupported(message)
        }
        guard let title, title.utf8.count <= 1024, let url, url.utf8.count <= 8192,
              let source = URL(string: url), source.scheme == "https", source.host != nil,
              source.user == nil, source.password == nil, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 64_000, text.utf16.count <= 12_000,
              let capturedAt, capturedAt.isFinite, let truncated else { throw DarvisError.invalidRequest }
        let captured = Date(timeIntervalSince1970: capturedAt / 1000)
        guard captured >= startedAt.addingTimeInterval(-1), captured <= Date().addingTimeInterval(1) else { throw DarvisError.invalidRequest } // pattern-ok:
        try product?.validate(source: source)
        return WebPageContent(title: title.isEmpty ? source.host! : title, sourceURL: source,
                              text: text, fetchedAt: captured, isTruncated: truncated, product: product)
    }
}

package struct ChromeTabReadRequest: Codable {
    package let id: UUID
    package let operation: String
    package var token: String?
    package var element: Int?
    package var value: String?
    package var expiresAt: Double?
    package var url: String?
    package var note: String?
    package var count: Int?
    package var countLabel: String?
    package var quote: String?
    package var label: String?
    package var direction: String?

    package init(id: UUID, operation: String, token: String? = nil, element: Int? = nil, value: String? = nil,
                 expiresAt: Double? = nil, url: String? = nil, note: String? = nil, count: Int? = nil,
                 countLabel: String? = nil, quote: String? = nil, label: String? = nil, direction: String? = nil) {
        self.id = id; self.operation = operation; self.token = token; self.element = element; self.value = value
        self.expiresAt = expiresAt; self.url = url; self.note = note; self.count = count; self.countLabel = countLabel
        self.quote = quote; self.label = label; self.direction = direction
    }
}

public enum ChromeTabReader {
    public static var portName: String { "app.darvis.chrome.\(getuid())" }

    public static func currentURL(portName: String = portName, timeout: CFTimeInterval = 2) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let port = CFMessagePortCreateRemote(nil, portName as CFString),
                      let data = try? JSONEncoder().encode(ChromeTabReadRequest(id: UUID(), operation: "readCurrentTab")) else {
                    continuation.resume(returning: nil); return
                }
                let half = max(0.1, timeout / 2)
                guard let response = ChromeBridgeKey.current.exchange(port, body: data, sendTimeout: half, receiveTimeout: half),
                      let value = try? JSONDecoder().decode(ChromeTabReply.self, from: response), value.error == nil,
                      let url = value.url, url.utf8.count <= 8192, let source = URL(string: url), source.scheme == "https",
                      source.host != nil, source.user == nil, source.password == nil else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: url)
            }
        }
    }

    public static func prLine(portName: String = portName, timeout: CFTimeInterval = 1.5) async -> PRLineNote.PageRead? {
        struct Reply: Decodable { let id: UUID; let url: String?; let row: [String]?; let pointer: String?; let pointed: Bool?; let paths: [String]?; let head: String?; let changed: Bool? }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let id = UUID()
                guard let port = CFMessagePortCreateRemote(nil, portName as CFString),
                      let data = try? JSONEncoder().encode(ChromeTabReadRequest(id: id, operation: "prDiffLine")) else {
                    continuation.resume(returning: nil); return
                }
                let half = max(0.1, timeout / 2)
                guard let response = ChromeBridgeKey.current.exchange(port, body: data, sendTimeout: half, receiveTimeout: half),
                      let value = try? JSONDecoder().decode(Reply.self, from: response), value.id == id else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: PRLineNote.PageRead(url: value.url, row: value.row, pointer: value.pointer, pointed: value.pointed, paths: value.paths, head: value.head, changed: value.changed))
            }
        }
    }

    public static func read(portName: String = portName) async throws -> WebPageContent {
        try Task.checkCancellation()
        let page: WebPageContent = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let start = Date()
                    let id = UUID()
                    guard let port = CFMessagePortCreateRemote(nil, portName as CFString) else {
                        throw DarvisError.unsupported("Chrome 연결이 꺼져 있어요. Mac의 Chrome에서 Darvis 확장을 열고 ‘이 탭 연결하기’를 눌러 주세요.")
                    }
                    let data = try JSONEncoder().encode(ChromeTabReadRequest(id: id, operation: "readCurrentTab"))
                    guard let response = ChromeBridgeKey.current.exchange(port, body: data, sendTimeout: 1, receiveTimeout: 10) else {
                        throw DarvisError.transport("Chrome 연결이 끊겼거나 응답 시간이 지났어요. 확장에서 다시 연결해 주세요.")
                    }
                    let value = try JSONDecoder().decode(ChromeTabReply.self, from: response)
                    continuation.resume(returning: try value.page(requestID: id, startedAt: start))
                } catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        return page
    }
}
