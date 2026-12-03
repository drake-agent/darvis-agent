import Foundation

public enum ProtectedPaths {
    static let folders: Set<String> = [".git", ".claude", ".codex", ".ssh", ".env"]
    static let files: Set<String> = ["claude.md", "agents.md", "agents.override.md", "claude.local.md", ".mcp.json", ".envrc"]

    public static func contains(_ paths: String...) -> Bool { contains(paths) }

    public static func contains(_ paths: [String]) -> Bool {
        paths.contains { path in
            let components = path.split(separator: "/").map { $0.lowercased() }
            return components.contains { folders.contains($0) || $0.hasPrefix(".env.") }
                || components.last.map(files.contains) == true
        }
    }

    public static func contains(_ paths: [String], below roots: [String]) -> Bool {
        contains(paths.map { path in
            guard let root = roots.first(where: { !$0.isEmpty && path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) else { return path }
            if !isCodexWorktree(root), contains(root) { return path }
            return String(path.dropFirst(root.count))
        })
    }

    static func isCodexWorktree(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        guard let index = parts.firstIndex(of: ".codex"), index + 2 < parts.count,
              parts[index + 1] == "worktrees" else { return false }
        let id = parts[index + 2]
        guard id != "." && id != ".." else { return false }
        let rest = parts.enumerated().filter { $0.offset != index }.map(\.element)
        if rest.contains(where: { folders.contains($0) || $0.hasPrefix(".env.") || $0 == ".." }) { return false }
        if let last = rest.last, files.contains(last) { return false }
        return true
    }
}
