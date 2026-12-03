import Foundation
import DarvisCore
import DarvisHost

@MainActor
func cardWorktreeCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-card-worktree-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let origin = root.appendingPathComponent("origin.git"), repo = root.appendingPathComponent("halo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    @discardableResult
    func git(_ folder: URL, _ arguments: [String]) async throws -> String {
        let result = await ChildProcess.executeLocal(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", folder.path] + arguments,
                                                           environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 60)
        guard result.status == 0 else { throw CheckError.failed("git \(arguments.joined(separator: " ")) failed") }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    try await git(root, ["init", "--quiet", "--bare", "-b", "main", origin.path])
    try await git(repo, ["init", "--quiet", "-b", "main"])
    try await git(repo, ["config", "user.email", "darvis-check@example.invalid"])
    try await git(repo, ["config", "user.name", "Darvis check"])
    try Data("halo\n".utf8).write(to: repo.appendingPathComponent("README.md"))
    try await git(repo, ["add", "-A"]); try await git(repo, ["commit", "--quiet", "-m", "first"])
    try await git(repo, ["remote", "add", "origin", origin.path])
    try await git(repo, ["push", "--quiet", "origin", "main"])
    try await git(repo, ["push", "--quiet", "origin", "main:refs/heads/human/halo.t-login"])
    try await git(repo, ["remote", "set-head", "origin", "main"])
    let mainBefore = try await git(origin, ["rev-parse", "refs/heads/main"])

    try require(await CardWorktree.base(repo) == "main", "the base is origin's default branch")
    guard let plan = CanvasCardFixPlan.make(card: "halo.t-login", status: "review", claimedBy: nil, prHead: "human/halo.t-login", prOpen: true,
                                            base: "main", stamp: "20261127050000") else { throw CheckError.failed("no plan") }
    let found = await CardWorktree.remoteBranchExists(repo, "human/halo.t-login"), missing = await CardWorktree.remoteBranchExists(repo, "human/none")
    try require(found && !missing, "origin's card branch is found; a missing one is not")
    let folder = try await CardWorktree.prepare(repo: repo, plan: plan)
    try require(CanvasDraft.branch(in: repo.path) == "main" && CanvasDraft.branch(in: folder.path) == plan.localBranch,
                "the branch of a checkout and of a worktree is read from HEAD")
    let allowed: Set<String> = [repo.resolvingSymlinksInPath().standardizedFileURL.path]
    try require(HostClient.allowed(folder.resolvingSymlinksInPath().standardizedFileURL.path, in: allowed),
                "the card worktree inside the allowed repository is a coding folder the host accepts")
    try require(!HostClient.allowed(root.appendingPathComponent("elsewhere").path, in: allowed)
                && !HostClient.allowed(repo.appendingPathComponent(".worktrees/other").path, in: allowed),
                "a folder outside, or a worktree Darvis did not name, is refused")
    try Data("test\n".utf8).write(to: folder.appendingPathComponent("login.test"))
    guard let commit = try await CardWorktree.finish(folder, plan: plan, message: "halo.t-login: 로그인 테스트 추가") else {
        throw CheckError.failed("nothing was pushed")
    }
    try require(try await git(origin, ["rev-parse", "refs/heads/human/halo.t-login"]) == commit, "the commit is on the card's branch at origin")
    try require(try await git(origin, ["rev-parse", "refs/heads/main"]) == mainBefore, "main is untouched")
    try require(try await git(repo, ["status", "--porcelain"]).isEmpty, "the main checkout stays clean (.worktrees is excluded)")
    try require(try await CardWorktree.finish(folder, plan: plan, message: "again") == nil, "nothing new: nothing pushed again")
    print("PASS: canvas-mark a card fix works in a worktree of the card's branch and pushes back to it, never main")
}
