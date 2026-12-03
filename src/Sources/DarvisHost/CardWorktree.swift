import Foundation
import DarvisCore

public enum CardWorktree {
    public static let prefix = CanvasCardFixPlan.prefix
    static let timeout: TimeInterval = 120

    public enum Failure: LocalizedError, Equatable {
        case git(String)
        public var errorDescription: String? { if case .git(let why) = self { return "git: \(why)" }; return nil }
    }

    public static func base(_ repo: URL) async -> String {
        if let ref = await git(repo, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"]), ref.hasPrefix("origin/") {
            return String(ref.dropFirst("origin/".count))
        }
        return "main"
    }

    public static func remoteBranchExists(_ repo: URL, _ branch: String) async -> Bool {
        guard let out = await git(repo, ["ls-remote", "--heads", "origin", "refs/heads/\(branch)"]) else { return false }
        return !out.isEmpty
    }

    public static func remote(_ repo: URL) async -> String? { await git(repo, ["remote", "get-url", "origin"]) }

    public static func prepare(repo: URL, plan: CanvasCardFixPlan) async throws -> URL {
        let folder = repo.appendingPathComponent(".worktrees", isDirectory: true).appendingPathComponent(plan.worktree, isDirectory: true)
        guard await AgentWorkspace.exclude(repo) else { throw Failure.git(".worktrees 제외 줄을 쓰지 못했어요") }
        guard await git(repo, ["fetch", "--quiet", "origin", "refs/heads/\(plan.source):refs/remotes/origin/\(plan.source)"]) != nil else {
            throw Failure.git("origin/\(plan.source)을 가져오지 못했어요")
        }
        guard await git(repo, ["-c", "core.hooksPath=/dev/null", "worktree", "add", "-b", plan.localBranch, folder.path, "origin/\(plan.source)"]) != nil,
              AgentWorkspace.exists(folder) else { throw Failure.git("작업 공간을 만들지 못했어요") }
        return folder
    }

    public static func finish(_ folder: URL, plan: CanvasCardFixPlan, message: String) async throws -> String? {
        guard CanvasCardFixPlan.isProtected(plan.pushTo, base: await base(folder)) == false else { throw Failure.git("보호된 브랜치에는 올리지 않아요") }
        if let status = await git(folder, ["status", "--porcelain"]), !status.isEmpty {
            guard await git(folder, ["add", "-A"]) != nil,
                  await git(folder, ["-c", "core.hooksPath=/dev/null", "commit", "--quiet", "-m", message]) != nil else {
                throw Failure.git("커밋하지 못했어요")
            }
        }
        guard let ahead = await git(folder, ["rev-list", "--count", "origin/\(plan.source)..HEAD"]), let count = Int(ahead) else {
            throw Failure.git("새 커밋을 세지 못했어요")
        }
        guard count > 0 else { return nil }
        guard let head = await git(folder, ["rev-parse", "HEAD"]) else { throw Failure.git("커밋을 읽지 못했어요") }
        guard await git(folder, ["-c", "core.hooksPath=/dev/null", "push", "--quiet", "origin", "HEAD:refs/heads/\(plan.pushTo)"]) != nil else {
            throw Failure.git("\(plan.pushTo)에 올리지 못했어요")
        }
        return head
    }

    static func git(_ folder: URL, _ arguments: [String]) async -> String? {
        let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", folder.path] + arguments,
                                           environment: GitHubCLI.commandEnvironment(), input: Data())
        let result = await ChildProcess.executeLocal(command, timeout: timeout)
        return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
}
