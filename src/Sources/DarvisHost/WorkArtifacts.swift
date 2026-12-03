import Foundation
import Darwin
import DarvisCore

public struct WorkArtifacts: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory.standardizedFileURL }

    public func location(step: Int) -> URL { directory.appendingPathComponent("step-\(step).txt") }

    public func save(_ text: String, step: Int) throws -> WorkArtifact {
        guard step > 0, !text.isEmpty, text.utf8.count <= 32_000,
              !SecretText.containsCredentials(text) else { throw DarvisError.invalidRequest }
        try safeDirectory()
        let target = location(step: step), data = Data(text.utf8)
        let receipt = WorkArtifact(path: target.path, sha256: Self.digest(data))
        if FileManager.default.fileExists(atPath: target.path) {
            try verify(receipt, step: step)
            return receipt
        }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        guard link(temporary.path, target.path) == 0 || errno == EEXIST else {
            throw DarvisError.transport("문서 파일 저장 실패 · 기존 파일 그대로")
        }
        try verify(receipt, step: step)
        return receipt
    }

    public func verify(_ receipt: WorkArtifact, step: Int) throws {
        let target = location(step: step)
        guard receipt.path == target.path,
              target.resolvingSymlinksInPath().path == target.path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 32_000,
              let data = try? Data(contentsOf: target), Self.digest(data) == receipt.sha256 else {
            throw DarvisError.unsupported("저장한 문서 확인 실패 · 덮어쓰기 안 함 · \(target.path)")
        }
    }

    public func verifyScreen(_ receipt: WorkArtifact) throws {
        let target = URL(fileURLWithPath: receipt.path)
        guard target.deletingLastPathComponent().path == directory.path,
              target.lastPathComponent.hasPrefix("screen-"), target.pathExtension == "png",
              target.resolvingSymlinksInPath().path == target.path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 12_000_000,
              let data = try? Data(contentsOf: target), Self.digest(data) == receipt.sha256 else {
            throw DarvisError.unsupported("근거 화면 파일 없음 또는 바뀜 · 원본 다시 읽기")
        }
    }

    public func saveScreen(_ data: Data, step: Int) throws -> WorkArtifact {
        guard step > 0, !data.isEmpty, data.count <= 12_000_000 else { throw DarvisError.invalidRequest }
        try safeDirectory()
        let target = directory.appendingPathComponent("screen-\(step)-\(UUID().uuidString).png")
        try data.write(to: target, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let receipt = WorkArtifact(path: target.path, sha256: Self.digest(data))
        try verifyScreen(receipt)
        return receipt
    }

    private func safeDirectory() throws {
        guard directory.isFileURL, directory.path == directory.resolvingSymlinksInPath().path else { throw DarvisError.invalidRequest }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.path == directory.resolvingSymlinksInPath().path else { throw DarvisError.invalidRequest }
    }
    private static func digest(_ data: Data) -> String { data.sha256Hex }
}

public struct WorkStepOutput: Sendable {
    public var text: String
    public var artifact: WorkArtifact?
    public var draftCheck: WorkDraftCheck?
    public var screenEvidence: ScreenEvidence?
    public init(_ text: String, artifact: WorkArtifact? = nil, draftCheck: WorkDraftCheck? = nil, screenEvidence: ScreenEvidence? = nil) {
        self.text = text; self.artifact = artifact; self.draftCheck = draftCheck; self.screenEvidence = screenEvidence
    }
}

package struct WorkStepFailure: Error, Sendable {
    package let output: WorkStepOutput
    package let message: String
    package let needsReview: Bool
    package init(output: WorkStepOutput, message: String, needsReview: Bool = false) {
        self.output = output; self.message = message; self.needsReview = needsReview
    }
}

package struct WorkApprovalStop: Error, Sendable, LocalizedError {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var errorDescription: String? { message }
}

public struct WorkTextGenerator: Sendable {
    public typealias Generate = @Sendable (String, String) async throws -> String
    private let generate: Generate
    public init(generate: @escaping Generate) { self.generate = generate }
    public func complete(system: String, input: String) async throws -> String {
        guard !SecretText.containsCredentials(input) else {
            throw DarvisError.unsupported("인증키·비밀번호로 보이는 내용 · 모델에 안 보냄")
        }
        return try await generate(system, input)
    }
    public static func codex(executable: URL?, logDirectory: URL) -> Self {
        Self { system, input in
            guard let executable else { throw DarvisError.unsupported("Mac의 Codex 로그인 필요") }
            let server = CodexConversationServer(executable: executable, logDirectory: logDirectory, textInstructions: system)
            do {
                let output = try await server.turn(chain: UUID(), prompt: input, history: [], effort: "low", onDelta: { _ in })
                await server.stop()
                return output
            } catch { await server.stop(); throw error }
        }
    }
    public static let unavailable = Self { _, _ in throw DarvisError.unsupported("초안 모델 없음") }
}
