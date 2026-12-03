import Foundation

public enum AppPreview {
    static let marker = "DARVIS-PREVIEW:"

    public static let instruction = "만든 것이 화면으로 보이는 것이면, 3문장 요약보다 앞에 `DARVIS-PREVIEW: <대상>` 한 줄을 따로 쓰세요. 대상은 작업 폴더 안 `.html` 파일의 상대 경로(권장: 실행이 끝난 뒤에도 열려요)나 계속 떠 있는 서버의 `http://localhost:<포트>`입니다."

    public static let noteLimit = 120

    static func target(of line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`*"))
        guard trimmed.uppercased().hasPrefix(marker) else { return nil }
        return trimmed.dropFirst(marker.count).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "`*<>\"'")))
    }

    static func isMarkerLine(_ line: String) -> Bool { target(of: line) != nil }

    public static func read(_ text: String?, folder: String?) -> URL? {
        guard let text, let last = text.components(separatedBy: .newlines).last(where: isMarkerLine), let target = target(of: last) else { return nil }
        return resolve(target, folder: folder)
    }

    public static func resolve(_ target: String, folder: String?) -> URL? {
        guard !target.isEmpty else { return nil }
        if target.contains(":") { return loopback(target) }
        guard let folder, !folder.isEmpty else { return nil }
        return file(target, in: folder)
    }

    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    static func loopback(_ target: String) -> URL? {
        guard let components = URLComponents(string: target), components.scheme?.lowercased() == "http",
              let host = components.host?.lowercased(), loopbackHosts.contains(host),
              let port = components.port, (1...65_535).contains(port),
              components.user == nil, components.password == nil,
              let url = components.url else { return nil }
        return url
    }

    static func file(_ path: String, in folder: String) -> URL? {
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\\") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty, !parts.contains(".."), let name = parts.last,
              ["html", "htm"].contains((String(name) as NSString).pathExtension.lowercased()) else { return nil }
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let resolved = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard inside(resolved, root) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return resolved
    }

    public static func inside(_ url: URL, _ root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        return path != base && path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    public static func readableFolder(for url: URL, folder: String?) -> URL? {
        guard url.isFileURL, let folder else { return nil }
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved == url.standardizedFileURL, inside(resolved, root),
              FileManager.default.fileExists(atPath: resolved.path) else { return nil }
        return resolved.deletingLastPathComponent()
    }

    public static func stripped(_ text: String) -> String {
        guard text.uppercased().contains(marker) else { return text }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n").filter { !isMarkerLine($0) }.joined(separator: "\n")
    }

    public static func stripped(_ text: String?) -> String? { text.map { stripped($0) } }

    public static func folder(of task: TaskRecord) -> String? {
        task.buildStart?.directory ?? task.projectPath
    }

    public static func note(_ task: TaskRecord) -> String? {
        for text in [task.narration, task.result] {
            guard let line = text?.components(separatedBy: .newlines)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { !$0.isEmpty && !isMarkerLine($0) && !$0.uppercased().hasPrefix(AgentOutcome.marker) }) else { continue }
            return line.count > noteLimit ? String(line.prefix(noteLimit - 1)) + "…" : line
        }
        return nil
    }
}

extension TaskRecord {
    public var previewURL: URL? {
        guard kind.isCodingAgent, agentConversation != true else { return nil }
        let folder = AppPreview.folder(of: self)
        if status.isTerminal { return AppPreview.read(result, folder: folder) ?? AppPreview.read(narration, folder: folder) }
        return AppPreview.read(narration, folder: folder)
    }
}
