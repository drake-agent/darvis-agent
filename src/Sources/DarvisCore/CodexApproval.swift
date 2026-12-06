import Foundation
import CryptoKit

public enum CodexApprovalKind: String, Codable, Sendable { case command, fileChange, browser }
public enum CodexApprovalDecision: String, Codable, Sendable {
    case accept, acceptForSession, acceptAlways, decline
    public var title: String {
        switch self {
        case .accept: "이번 한 번 허용"
        case .acceptForSession: "이 작업 동안 허용"
        case .acceptAlways: "항상 허용"
        case .decline: "거절"
        }
    }
}

public struct CodexFileChange: Codable, Sendable, Equatable {
    public var path: String
    public var operation: String
    public var diff: String
    public var movePath: String?
    public init(path: String, operation: String, diff: String, movePath: String? = nil) {
        self.path = path; self.operation = operation; self.diff = diff; self.movePath = movePath
    }
    public var title: String { operation == "add" ? "추가" : operation == "delete" ? "삭제" : operation == "move" ? "이동" : "수정" }
    public static let truncationMark = "… (표시 잘림)"
    public static let cutNote = "일부만 표시된 변경 · 거절만 가능"
    public static let cutRefusal = "잘린 변경 허용 불가 · 거절만 가능"
}

public struct CodexApprovalRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: CodexApprovalKind
    public var command: String?
    public var cwd: String?
    public var reason: String?
    public var files: [CodexFileChange]
    public var expiresAt: Date
    public var standing: String?
    public var irreversible: String?
    public var proposalDigest: String?
    public var canvasBox: CanvasBoxPin?
    public static func == (lhs: CodexApprovalRequest, rhs: CodexApprovalRequest) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.command == rhs.command && lhs.cwd == rhs.cwd
            && lhs.reason == rhs.reason && lhs.files == rhs.files && lhs.expiresAt == rhs.expiresAt
            && lhs.standing == rhs.standing && lhs.irreversible == rhs.irreversible && lhs.canvasBox == rhs.canvasBox
    }
    public func offersStandingDecisions(conversation: Bool) -> Bool {
        !conversation && irreversible == nil && (kind == .command || standingCoversFileChange)
    }
    public var standingCoversFileChange: Bool { kind == .fileChange && !deletesFiles && !touchesBuildInputs && !diffCut }
    public var hidesFieldOnPhone: Bool {
        let hidden = SecretText.Strict.hiddenLine
        return [command, cwd, reason, standing, irreversible].contains(hidden)
            || files.contains { $0.path == hidden || $0.diff == hidden || $0.movePath == hidden }
    }
    public var deletesFiles: Bool { files.contains { $0.operation == "delete" || $0.operation == "move" } }
    public var touchesBuildInputs: Bool {
        files.contains { ProtectedPaths.runsOnBuild($0.path) || $0.movePath.map(ProtectedPaths.runsOnBuild) == true }
    }
    public var diffCut: Bool {
        kind == .fileChange && files.contains { $0.diff.hasSuffix("\n" + CodexFileChange.truncationMark) }
    }
    public var acceptsOnlyWholeDraft: Bool {
        irreversible == DasksDraft.toolName || irreversible == DasksSteerDraft.toolName
            || irreversible == DasksStopDraft.toolName || irreversible == DasksPriorityDraft.toolName
            || irreversible == DasksHandoffDraft.toolName || irreversible == DasksBatchTriageDraft.toolName
            || irreversible == ConversationToolCatalog.dispatchCoding
            || irreversible == CodingFollowUpDraft.toolName || irreversible == CodingStopDraft.toolName
            || irreversible == CodingHandoffDraft.toolName
            || irreversible == T3CodeDispatchDraft.toolName || irreversible == GrokBotSendDraft.toolName
            || irreversible == ConversationToolCatalog.compareAgents || irreversible == ConversationToolCatalog.comparePick
            || irreversible == WorkCodingApproval.cardName
    }
    public init(id: UUID = UUID(), kind: CodexApprovalKind, command: String? = nil, cwd: String? = nil,
                reason: String? = nil, files: [CodexFileChange] = [], expiresAt: Date = Date().addingTimeInterval(600)) {
        self.id = id; self.kind = kind; self.command = command; self.cwd = cwd
        self.reason = reason; self.files = files; self.expiresAt = expiresAt
    }
    public func validate() throws {
        guard expiresAt.timeIntervalSince1970.isFinite, (reason?.utf8.count ?? 0) <= 4000,
              Self.readable(reason ?? ""), (standing?.utf8.count ?? 0) <= 600,
              (irreversible?.utf8.count ?? 0) <= 64,
              canvasBox.map({ CanvasDiagram.validID($0.id) && ($0.label?.count ?? 0) <= CanvasDiagram.labelLimit && Self.readable($0.label ?? "") }) ?? true
        else { throw DarvisError.invalidRequest }
        switch kind {
        case .command, .browser:
            guard let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, command.utf8.count <= 16_000,
                  let cwd, !cwd.isEmpty, cwd.utf8.count <= 4096, files.isEmpty,
                  Self.readable(command), Self.readable(cwd) else { throw DarvisError.invalidRequest }
        case .fileChange:
            guard command == nil, cwd == nil, (1...100).contains(files.count), Set(files.map(\.path)).count == files.count,
                  files.reduce(0, { $0 + $1.diff.utf8.count }) <= 400_000 else { throw DarvisError.invalidRequest }
            for file in files {
                guard !file.path.isEmpty, file.path.utf8.count <= 4096, ["add", "update", "delete", "move"].contains(file.operation), !file.diff.isEmpty,
                      (file.operation == "move") == (file.movePath != nil),
                      (file.movePath?.utf8.count ?? 0) <= 4096,
                      Self.readable(file.path), Self.readable(file.movePath ?? ""), Self.readable(file.diff) else {
                    throw DarvisError.invalidRequest
                }
            }
        }
    }
    func proposalDigest(key: SymmetricKey) throws -> String {
        try validate()
        var bare = self
        bare.proposalDigest = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(HMAC<SHA256>.authenticationCode(for: try encoder.encode(bare), using: key)).hex
    }
    private static func readable(_ text: String) -> Bool {
        !text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (CharacterSet.controlCharacters.contains(scalar) && v != 9 && v != 10) ||
                (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || [0x061C, 0x200E, 0x200F].contains(v)
        }
    }
}

public struct CodexApprovalSubmission: Codable, Sendable, Equatable {
    public var requestID: UUID
    public var approvalID: UUID
    public var decision: CodexApprovalDecision
    public var spoken: Bool?
    public var proposalSHA256: String?
    public var wholeDraft: Bool?
    public var fromPairedDevice: Bool?
    public init(requestID: UUID = UUID(), approvalID: UUID, decision: CodexApprovalDecision, spoken: Bool? = nil) {
        self.requestID = requestID; self.approvalID = approvalID; self.decision = decision; self.spoken = spoken
    }
    public init(requestID: UUID = UUID(), approval: CodexApprovalRequest, decision: CodexApprovalDecision, spoken: Bool? = nil) {
        self.init(requestID: requestID, approvalID: approval.id, decision: decision, spoken: spoken)
        self.proposalSHA256 = approval.proposalDigest
    }
}

public enum AutomaticBasis: String, Codable, Sendable {
    case rule
    case taskGrant
    case agent
}

public struct CodexApprovalExchange: Codable, Sendable, Equatable, Identifiable {
    public static let mayHaveBeenDelivered = "결정이 전달됐을 수 있어요. 다시 보내지 않아요."
    public var id: UUID { submission.requestID }
    public var approval: CodexApprovalRequest
    public var submission: CodexApprovalSubmission
    public var sentAt: Date?
    public var automatic: Bool?
    public var basis: AutomaticBasis?
    public var note: String?
    public var unconfirmed: Bool?
    public var lapsed: Bool?
    public static let lapsedNote = "보내기 전에 확인이 닫혔어요."
}
