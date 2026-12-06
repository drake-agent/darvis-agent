import Foundation
import DarvisCore

package enum CodexApprovalParser {
    enum Outcome {
        case request(CodexApprovalRequest)
        case declined(String)
    }
    static func outcome(method: String, params: [String: Any], project: URL,
                        fileItem: [String: Any]?) throws -> Outcome {
        guard canDecline(params) else { throw DarvisError.transport("거절할 수 없는 실행 확인") }
        do { return .request(try parse(method: method, params: params, project: project, fileItem: fileItem)) }
        catch let error as DeclineReason { return .declined(error.message) }
        catch DarvisError.unsupported { return .declined("프로젝트 밖 경로 · 자동 거절") }
        catch DarvisError.invalidRequest { return .declined("읽을 수 없는 내용 · 자동 거절") }
    }
    private struct DeclineReason: Error { let message: String }
    package static func parse(method: String, params: [String: Any], project: URL,
                      fileItem: [String: Any]?) throws -> CodexApprovalRequest {
        let reason = try optionalString(params["reason"])
        let request: CodexApprovalRequest
        switch method {
        case "item/commandExecution/requestApproval":
            guard absent(params["environmentId"]) || params["environmentId"] as? String == "local" else { throw DeclineReason(message: "원격 환경 요청을 거절했어요") }
            guard absent(params["networkApprovalContext"]) else { throw DeclineReason(message: "네트워크 접근 요청을 거절했어요") }
            guard absent(params["additionalPermissions"]) else { throw DeclineReason(message: "추가 권한 요청을 거절했어요") }
            if let kind = params["kind"] { guard kind as? String == "command" else { throw DeclineReason(message: "지원하지 않는 요청 종류를 거절했어요") } }
            guard let command = params["command"] as? String, let cwd = params["cwd"] as? String,
                  cwd.hasPrefix("/") else { throw DarvisError.invalidRequest }
            let resolvedCwd = try containedPath(cwd, project: project, allowRoot: true)
            request = .init(kind: .command, command: command, cwd: resolvedCwd, reason: reason)
        case "item/fileChange/requestApproval":
            guard absent(params["grantRoot"]) else { throw DeclineReason(message: "루트 권한 요청을 거절했어요") }
            guard let item = fileItem, item["type"] as? String == "fileChange",
                  let itemID = params["itemId"] as? String, item["id"] as? String == itemID,
                  let changes = item["changes"] as? [[String: Any]], (1...100).contains(changes.count) else { throw DeclineReason(message: "파일 변경 세부 내용이 없어 거절했어요") }
            let roots = [project.path, try containedPath(project.path, project: project, allowRoot: true)]
            let files = try changes.map { change -> CodexFileChange in
                guard let path = change["path"] as? String, let diff = change["diff"] as? String,
                      let kind = change["kind"] as? [String: Any], let operation = kind["type"] as? String,
                      ["add", "update", "delete", "move"].contains(operation) else { throw DeclineReason(message: "지원하지 않는 요청 종류를 거절했어요") }
                let movePath = kind["move_path"] as? String
                let resolvedMove = try movePath.map { try containedPath($0, project: project, allowRoot: false) }
                let resolvedPath = try containedPath(path, project: project, allowRoot: false)
                guard !ProtectedPaths.contains([path, resolvedPath, movePath ?? "", resolvedMove ?? ""], below: roots) else {
                    throw DeclineReason(message: "보호된 경로(.git·.codex·.env 등)라 거절했어요")
                }
                var bounded = ""
                for character in diff {
                    if bounded.utf8.count + String(character).utf8.count > 31_970 { break }
                    bounded.append(character)
                }
                if bounded != diff { bounded += "\n" + CodexFileChange.truncationMark }
                return .init(path: resolvedPath, operation: operation, diff: bounded, movePath: resolvedMove)
            }
            request = .init(kind: .fileChange, reason: reason, files: files)
        default: throw unsupported
        }
        try request.validate()
        return request
    }

    package static func wireDecision(_ decision: CodexApprovalDecision, method: String, params: [String: Any]) -> String {
        if decision == .acceptAlways { return "accept" }
        if decision == .acceptForSession {
            if method == "item/fileChange/requestApproval" { return "accept" }
            guard let decisions = params["availableDecisions"] as? [Any] else { return "acceptForSession" }
            return decisions.contains(where: { $0 as? String == "acceptForSession" }) ? "acceptForSession" : "accept"
        }
        if decision == .decline, method == "item/commandExecution/requestApproval",
           let decisions = params["availableDecisions"] as? [Any],
           !decisions.contains(where: { $0 as? String == "decline" }),
           decisions.contains(where: { $0 as? String == "cancel" }) {
            return "cancel"
        }
        return decision.rawValue
    }
    static func canDecline(_ params: [String: Any]) -> Bool {
        guard let decisions = params["availableDecisions"] as? [Any] else { return true }
        return decisions.contains(where: { ($0 as? String) == "decline" || ($0 as? String) == "cancel" })
    }

    private static var unsupported: DarvisError {
        .unsupported("이 실행 요청은 Darvis에서 확인할 수 없어요. Codex에서 내용을 직접 확인해 주세요.")
    }
    private static func absent(_ value: Any?) -> Bool { value == nil || value is NSNull }
    private static func optionalString(_ value: Any?) throws -> String? {
        if absent(value) { return nil }
        guard let string = value as? String else { throw DarvisError.invalidRequest }
        return string
    }
    static func containedPath(_ path: String, project: URL, allowRoot: Bool) throws -> String {
        guard !path.isEmpty, path.utf8.count <= 4096,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) ||
                  (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) ||
                  [0x061C, 0x200E, 0x200F].contains($0.value) }) else { throw DarvisError.invalidRequest }
        let root = try resolve(project.path).path
        let resolved = try resolve(path.hasPrefix("/") ? path : project.path + "/" + path).path
        let descendant = resolved.hasPrefix(root == "/" ? "/" : root + "/") && resolved != root
        guard descendant || (allowRoot && resolved == root) else { throw unsupported }
        return resolved
    }

    private static func resolve(_ path: String, remainingLinks: Int = 40) throws -> URL {
        guard remainingLinks > 0 else { throw DarvisError.invalidRequest }
        var result = URL(fileURLWithPath: "/", isDirectory: true)
        for component in path.split(separator: "/") {
            if component == "." { continue }
            if component == ".." { result.deleteLastPathComponent(); continue }
            result.appendPathComponent(String(component))
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: result.path) {
                let destination = target.hasPrefix("/") ? target : result.deletingLastPathComponent().path + "/" + target
                result = try resolve(destination, remainingLinks: remainingLinks - 1)
            }
        }
        return result
    }
}
