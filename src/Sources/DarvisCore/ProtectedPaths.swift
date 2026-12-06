import Foundation

public enum ProtectedPaths {
    package static let folders: Set<String> = [".git", ".claude", ".codex", ".ssh", ".env"]
    package static let files: Set<String> = ["claude.md", "agents.md", "agents.override.md", "claude.local.md", ".mcp.json", ".envrc"]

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

    package static func isCodexWorktree(_ path: String) -> Bool {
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

    static let buildFolders: Set<String> = [".husky", ".githooks", ".vscode", ".idea", ".cargo", ".devcontainer", ".github",
                                            ".gitlab", ".circleci", ".cursor", ".mvn", ".swiftpm", ".yarn", ".mise", "xcshareddata",
                                            "scripts", "bin"]
    static let buildFiles: Set<String> = [
        "package.swift", "package.resolved", "project.pbxproj", "podfile", "cartfile",
        "makefile", "gnumakefile", "cmakelists.txt", "meson.build", "build.ninja", "justfile", ".justfile",
        "taskfile.yml", "taskfile.yaml", "rakefile", "gemfile", "brewfile", "mise.toml", ".mise.toml",
        "package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "pnpm-workspace.yaml",
        ".pnpmfile.cjs", "bun.lock", "bun.lockb", "bunfig.toml", ".npmrc", ".yarnrc", ".yarnrc.yml", "deno.json", "deno.jsonc",
        "setup.py", "setup.cfg", "pyproject.toml", "conftest.py", "tox.ini", "noxfile.py", "pytest.ini",
        "cargo.toml", "cargo.lock", "build.rs", "go.mod", "build.gradle", "build.gradle.kts", "settings.gradle",
        "settings.gradle.kts", "gradlew", "gradle.properties", "pom.xml",
        ".pre-commit-config.yaml", "lefthook.yml", "lefthook.yaml", ".lefthook.yml", ".lefthook.yaml", ".huskyrc", ".lintstagedrc",
        ".cursorrules", ".windsurfrules", ".clinerules"]
    static let buildSuffixes = [".mk", ".cmake", ".gemspec", ".xcconfig", ".xcscheme",
                                ".sh", ".bash", ".zsh", ".command"]
    static let codeConfigExtensions = ["js", "cjs", "mjs", "ts", "cts", "mts"]

    public static func runsOnBuild(_ path: String) -> Bool {
        let components = path.split(separator: "/").map { $0.lowercased() }
        guard let name = components.last else { return false }
        if components.dropLast().contains(where: buildFolders.contains) || buildFolders.contains(name) { return true }
        if buildFiles.contains(name) || buildSuffixes.contains(where: name.hasSuffix) { return true }
        if name.hasPrefix("package@swift") && name.hasSuffix(".swift") { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count >= 3, let ext = parts.last, codeConfigExtensions.contains(String(ext)),
           parts[parts.count - 2] == "config" || parts[parts.count - 2].hasSuffix("rc") { return true }
        return false
    }
}
