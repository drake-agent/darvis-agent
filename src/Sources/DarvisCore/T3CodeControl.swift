import Foundation
import CryptoKit

public enum T3CodeError: Error, Equatable, Sendable, LocalizedError {
    case badText(String)
    case notConfigured
    case failed(String)

    public var message: String {
        switch self {
        case .badText(let text): text
        case .notConfigured: "T3 Code 웹훅 주소가 설정되지 않았어요. T3 Code에서 webhook 스케줄을 만든 뒤 Darvis에 등록해 주세요." // copy:prompt
        case .failed(let text): text
        }
    }
    public var errorDescription: String? { message }
}

public enum T3CodeConfig {
    public static let webhookURLKey = "darvis.t3code.webhookURL"
    public static let webhookURLEnv = "DARVIS_T3CODE_WEBHOOK_URL"
    public static let webhookSecretEnv = "DARVIS_T3CODE_WEBHOOK_SECRET"
    public static let keychainService = "app.darvis.t3code"
    public static let keychainAccount = "webhook-secret"
    public static let appName = "T3 Code (Beta)"
    public static let signatureHeader = "X-Darvis-Signature"
    public static let requestIDHeader = "X-Darvis-Request-Id"

    public static func validateWebhookURL(_ raw: String) throws(T3CodeError) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2_048,
              CodingControlText.plain(trimmed, newlines: false),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil,
              let url = components.url else {
            throw .badText("T3 Code 웹훅 주소 형식이 올바르지 않아요.") // copy:prompt
        }
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "::1"
        if scheme == "http" {
            guard isLoopback else {
                throw .badText("T3 Code 웹훅은 https:// 또는 로컬 loopback(http://127.0.0.1, http://localhost) 주소만 허용해요.") // copy:prompt
            }
            return url
        }
        guard scheme == "https" else {
            throw .badText("T3 Code 웹훅은 https:// 또는 로컬 loopback 주소만 허용해요.") // copy:prompt
        }
        guard !host.hasPrefix("169.254.") else {
            throw .badText("허용되지 않는 웹훅 주소예요.") // copy:prompt
        }
        return url
    }

    public static func loadURL(defaults: UserDefaults = .standard,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let raw = environment[webhookURLEnv]?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? defaults.string(forKey: webhookURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return try? validateWebhookURL(raw)
    }

    public static func loadSecret(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let raw = environment[webhookSecretEnv]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        let store = GenericPasswords(service: keychainService, writes: .mayAsk)
        let result = store.read(keychainAccount)
        guard result.outcome == .found, let data = result.data,
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    public static func saveURL(_ raw: String, defaults: UserDefaults = .standard) throws(T3CodeError) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: webhookURLKey)
            return
        }
        let valid = try validateWebhookURL(trimmed)
        defaults.set(valid.absoluteString, forKey: webhookURLKey)
    }

    public static func saveSecret(_ raw: String) -> OSStatus {
        let store = GenericPasswords(service: keychainService, writes: .mayAsk)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return store.delete(keychainAccount) }
        return store.save(Data(trimmed.utf8), account: keychainAccount)
    }
}

public struct T3CodeDispatchDraft: Sendable, Equatable {
    public static let toolName = "t3_dispatch"
    public static let promptLimit = 4_000

    public enum Mode: String, Sendable, Equatable, CaseIterable {
        case `default`
        case auto

        public var label: String {
            switch self {
            case .default: "기본(승인 확인)"
            case .auto: "자동(auto)"
            }
        }
    }

    public let prompt: String
    public let project: String?
    public let mode: Mode

    public init(prompt rawPrompt: String, project rawProject: String = "", mode rawMode: String = "default") throws(T3CodeError) {
        let cleaned = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.utf8.count <= Self.promptLimit,
              CodingControlText.plain(cleaned, newlines: true) else {
            throw .badText("T3 Code에 보낼 지시는 비어 있지 않고 \(Self.promptLimit)바이트 이하여야 해요.") // copy:prompt
        }
        guard !SecretText.refusesCodingSend(cleaned) else {
            throw .badText(SecretText.codingRefusal)
        }
        let cleanedProject = rawProject.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedProject: String?
        if cleanedProject.isEmpty {
            validatedProject = nil
        } else {
            guard cleanedProject.count <= 200, cleanedProject.rangeOfCharacter(from: .newlines) == nil,
                  CodingControlText.plain(cleanedProject, newlines: false) else {
                throw .badText("프로젝트 이름은 한 줄, 200자 이하여야 해요.") // copy:prompt
            }
            guard !SecretText.refusesCodingSend(cleanedProject) else {
                throw .badText(SecretText.codingRefusal)
            }
            validatedProject = cleanedProject
        }
        let normalizedMode = rawMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parsedMode: Mode
        if normalizedMode.isEmpty {
            parsedMode = .default
        } else if let matched = Mode(rawValue: normalizedMode) {
            parsedMode = matched
        } else {
            throw .badText("mode는 default 또는 auto 중 하나여야 해요.") // copy:prompt
        }
        self.prompt = cleaned
        self.project = validatedProject
        self.mode = parsedMode
    }

    public var shown: String {
        var lines = ["T3 Code로 작업 지시 보내기", "모드: \(mode.label)"] // copy:prompt
        if let project { lines.append("프로젝트: \(project)") }
        lines.append("내용:\n\(prompt)")
        return lines.joined(separator: "\n")
    }
}

public struct T3CodeWebhookClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public let webhookURL: @Sendable () -> URL?
    public let webhookSecret: @Sendable () -> String?
    public let transport: Transport

    public init(webhookURL: @escaping @Sendable () -> URL? = { T3CodeConfig.loadURL() },
                webhookSecret: @escaping @Sendable () -> String? = { T3CodeConfig.loadSecret() },
                transport: Transport? = nil) {
        self.webhookURL = webhookURL
        self.webhookSecret = webhookSecret
        self.transport = transport ?? Self.liveTransport
    }

    public var isConfigured: Bool { webhookURL() != nil }

    public static func signature(for body: Data, secret: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: Data(secret.utf8)))
        return "sha256=" + Data(mac).hex
    }

    public func buildRequest(_ draft: T3CodeDispatchDraft, requestID: String) throws(T3CodeError) -> URLRequest {
        guard let url = webhookURL() else { throw .notConfigured }
        var payload: [String: Any] = [
            "source": "darvis",
            "requestId": requestID,
            "mode": draft.mode.rawValue,
            "prompt": draft.prompt
        ]
        if let project = draft.project { payload["project"] = project }
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            throw .failed("T3 Code 웹훅 본문을 만들지 못했어요.") // copy:prompt
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(requestID, forHTTPHeaderField: T3CodeConfig.requestIDHeader)
        if let secret = webhookSecret(), !secret.isEmpty {
            request.setValue(Self.signature(for: body, secret: secret), forHTTPHeaderField: T3CodeConfig.signatureHeader)
        }
        return request
    }

    public func send(_ draft: T3CodeDispatchDraft, requestID: String = UUID().uuidString.lowercased()) async throws(T3CodeError) -> String {
        let request = try buildRequest(draft, requestID: requestID)
        let response: HTTPURLResponse
        let data: Data
        do {
            (data, response) = try await transport(request)
        } catch {
            throw .failed("T3 Code 웹훅 전송에 실패했어요: \(error.localizedDescription)") // copy:prompt
        }
        guard (200..<300).contains(response.statusCode) else {
            let detail = String(data: data.prefix(200), encoding: .utf8).map { CodingControlText.oneLine($0, limit: 120) } ?? ""
            let suffix = detail.isEmpty ? "" : " (\(detail))"
            throw .failed("T3 Code 웹훅이 HTTP \(response.statusCode)으로 거절했어요\(suffix).") // copy:prompt
        }
        let target = draft.project.map { "\($0) · " } ?? ""
        return "T3 Code로 작업 지시를 보냈어요 (\(target)\(draft.mode.label), id \(requestID.prefix(8)))." // copy:prompt
    }

    private static let liveTransport: Transport = { request in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw T3CodeError.failed("T3 Code 웹훅 응답을 해석하지 못했어요.") // copy:prompt
        }
        return (data, http)
    }
}
