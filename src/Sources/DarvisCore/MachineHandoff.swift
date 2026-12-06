import Foundation

public struct DasksHandoffDraft: Sendable, Equatable {
    public static let toolName = "dasks_handoff"
    public static let allowedMachines: [String] = ["studio", "remote-1", "remote-2", "eve", "machine-1", "machine-3", "macbook"]

    public let card: String
    public let machine: String
    public let note: String?

    public init(card rawCard: String, machine rawMachine: String, note rawNote: String = "") throws(DasksBoardError) {
        let id = rawCard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard DasksRequests.isTaskID(id) else {
            throw .badText("카드 id가 올바르지 않아요 (예: darvis.t-...).") // copy:prompt
        }
        let targetMachine = rawMachine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.allowedMachines.contains(targetMachine) else {
            throw .badText("대상 머신은 \(Self.allowedMachines.joined(separator: ", ")) 중 하나여야 해요.") // copy:prompt
        }
        let cleanedNote = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedNote: String?
        if cleanedNote.isEmpty {
            validatedNote = nil
        } else {
            guard cleanedNote.count <= 500, cleanedNote.utf8.count <= 1_800,
                  cleanedNote.rangeOfCharacter(from: .newlines) == nil,
                  DasksDraft.plain(cleanedNote, newlines: false) else {
                throw .badText("인계 메모는 한 줄, 500자(1,800바이트) 이하로 써 주세요.") // copy:prompt
            }
            guard !DasksRequests.holdsSecret(cleanedNote), !DasksDraft.splitCredential(cleanedNote, cleanedNote) else {
                throw .badText(DasksRequests.secretRefusal)
            }
            validatedNote = cleanedNote
        }
        self.card = id
        self.machine = targetMachine
        self.note = validatedNote
    }

    public var shown: String {
        var lines = ["Dasks 카드 다른 머신으로 넘기기", "카드: \(card)", "대상 머신: \(machine)"] // copy:prompt
        if let note { lines.append("메모: \(note)") }
        return lines.joined(separator: "\n")
    }
}

public struct CodingHandoffDraft: Sendable, Equatable {
    public static let toolName = "coding_handoff"

    public let target: CodingControlTarget
    public let machine: String
    public let note: String?

    public init(target rawTarget: String, machine rawMachine: String, note rawNote: String = "") throws(CodingControlError) {
        let parsedTarget = try CodingControlTarget(raw: rawTarget)
        let cleanedMachine = rawMachine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedMachine.isEmpty, cleanedMachine.count <= 64, Machine.isValidHost(cleanedMachine) else {
            throw .badText("대상 머신 이름이 올바르지 않아요 (예: remote-1, remote-2, eve).") // copy:prompt
        }
        let cleanedNote = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedNote: String?
        if cleanedNote.isEmpty {
            validatedNote = nil
        } else {
            guard cleanedNote.count <= 500, cleanedNote.utf8.count <= 1_800,
                  cleanedNote.rangeOfCharacter(from: .newlines) == nil,
                  CodingControlText.plain(cleanedNote, newlines: false) else {
                throw .badText("인계 메모는 한 줄, 500자(1,800바이트) 이하로 써 주세요.") // copy:prompt
            }
            guard !SecretText.refusesCodingSend(cleanedNote) else {
                throw .badText(SecretText.codingRefusal)
            }
            validatedNote = cleanedNote
        }
        self.target = parsedTarget
        self.machine = cleanedMachine
        self.note = validatedNote
    }

    public var shown: String {
        var lines = [
            "로컬 코딩 세션 다른 머신으로 넘기기", // copy:prompt
            "대상 작업: \(target.rawValue)",
            "대상 머신: \(machine)"
        ]
        if let note { lines.append("메모: \(note)") }
        return lines.joined(separator: "\n")
    }
}

public struct HandoffConversationTurn: Sendable, Equatable, Codable {
    public let role: String
    public let text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public enum MachineHandoffHelpers {
    public static func claudeProjectSlug(for directory: String) -> String {
        String(directory.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
    }

    public static func makeHandoffID(seed: UUID = UUID()) -> String {
        "ho-" + seed.uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }

    public static func isSensitivePath(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        let base = URL(fileURLWithPath: lower).lastPathComponent
        if base == ".env" || base.hasPrefix(".env.") { return true }
        if base.hasPrefix("id_rsa") || base.hasPrefix("id_ed25519") { return true }
        let exts = [".pem", ".key", ".p12", ".mobileprovision"]
        return exts.contains { base.hasSuffix($0) }
    }

    public static func extractRecentTurns(from jsonl: String, limit: Int = 8, maxCharsPerTurn: Int = 700) -> [HandoffConversationTurn] {
        var turns: [HandoffConversationTurn] = []
        for rawLine in jsonl.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            var role: String?
            var text = ""
            if let type = obj["type"] as? String, (type == "user" || type == "assistant"),
               let msg = obj["message"] as? [String: Any] {
                role = type
                text = extractContentText(msg["content"])
            } else if (obj["type"] as? String) == "response_item",
                      let payload = obj["payload"] as? [String: Any],
                      let r = payload["role"] as? String, (r == "user" || r == "assistant") {
                role = r
                text = extractContentText(payload["content"])
            } else if let r = obj["role"] as? String, (r == "user" || r == "assistant") {
                role = r
                text = extractContentText(obj["content"])
            }
            guard let role, !text.isEmpty else { continue }
            let clean = SecretText.scrub(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let clipped = clean.count > maxCharsPerTurn ? String(clean.prefix(maxCharsPerTurn - 1)) + "…" : clean
            turns.append(HandoffConversationTurn(role: role, text: clipped))
        }
        return Array(turns.suffix(max(1, limit)))
    }

    private static func extractContentText(_ content: Any?) -> String {
        if let str = content as? String { return str.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let blocks = content as? [Any] else { return "" }
        var parts: [String] = []
        for block in blocks {
            if let s = block as? String {
                parts.append(s)
            } else if let dict = block as? [String: Any],
                      let type = dict["type"] as? String,
                      ["text", "input_text", "output_text"].contains(type),
                      let t = dict["text"] as? String {
                parts.append(t)
            }
        }
        return parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func buildNativePrompt(fromMachine: String, toMachine: String, targetWorktree: String,
                                         sourceCwd: String, dirtyPaths: Int, note: String?) -> String {
        var lines = [
            "Machine handoff complete: moved from \(fromMachine) to \(toMachine).",
            "Your workspace path is now \(targetWorktree) (previously \(sourceCwd)).",
            dirtyPaths > 0
                ? "Uncommitted changes (\(dirtyPaths) path(s)) were restored directly into the working tree."
                : "Working tree matches the latest branch HEAD."
        ]
        if let note, !note.isEmpty { lines.append("Handoff note from Alex: \(note)") }
        lines.append("Continue seamlessly from where you left off.")
        return lines.joined(separator: "\n")
    }

    public static func buildFallbackPrompt(fromMachine: String, toMachine: String, targetWorktree: String,
                                           branch: String, headSha: String, dirtyPaths: Int,
                                           note: String?, recentTurns: [HandoffConversationTurn]) -> String {
        var lines = [
            "[Machine Handoff: \(fromMachine) -> \(toMachine)]",
            "Workspace: \(targetWorktree) · Branch: \(branch) · HEAD: \(headSha.isEmpty ? "n/a" : String(headSha.prefix(7)))",
            dirtyPaths > 0
                ? "Uncommitted changes (\(dirtyPaths) path(s)) are restored in the working tree."
                : "Working tree is clean."
        ]
        if let note, !note.isEmpty { lines.append("Handoff note from Alex: \(note)") }
        if !recentTurns.isEmpty {
            lines.append("Recent conversation turns:")
            for turn in recentTurns {
                lines.append("- [\(turn.role)] \(turn.text)")
            }
        }
        lines.append("Continue this task from the restored working tree without redoing completed work.")
        return lines.joined(separator: "\n\n")
    }
}
