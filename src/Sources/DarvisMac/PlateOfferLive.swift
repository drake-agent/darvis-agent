import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor enum PlateOfferLive {
    private static var loop: Task<Void, Never>?

    static func start(follow: TaskPRFollowWatch, client: HostClient, run: @escaping ChildProcess.Run) {
        guard !DarvisProfile.isGuest, loop == nil else { return }
        let desk = PlateOfferDesk.shared
        let dasks = DasksTurnsModel.shared
        dasks.startIdleRefresh()
        desk.open = { dasks.openAll() }
        desk.start = { planned in
            let origins = await Self.origins(await client.allowedProjectPaths(), run: run)
            guard PlateOfferRule.projects(origins: origins)[planned.repo.lowercased()] == planned.projectPath,
                  planned.request.kind == .codex, planned.request.agentMode == AgentMode.plan.rawValue else {
                throw DarvisError.unsupported("허용된 프로젝트 폴더 없음")
            }
            _ = try await client.submitCodex(planned.request)
        }
        var updating = false
        let update: @MainActor () -> Void = {
            guard !updating else { return }
            updating = true
            Task { @MainActor in
                defer { updating = false }
                let records = follow.records
                let hasRed = records.contains { $0.events.contains { if case .checkFailed = $0 { true } else { false } } }
                let origins = hasRed ? await Self.origins(await client.allowedProjectPaths(), run: run) : [:]
                desk.update(PlateOfferSignals(records: records, waitingCount: dasks.loaded ? dasks.turns.count : 0,
                                              workMode: UserDefaults.standard.bool(forKey: AgentWork.enabledKey),
                                              estate: !DarvisProfile.isGuest, projects: PlateOfferRule.projects(origins: origins),
                                              tasks: follow.tasks()))
            }
        }
        let previous = follow.onChange
        follow.onChange = { previous(); update() }
        loop = Task { @MainActor in
            while !Task.isCancelled {
                update()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private static func origins(_ paths: [String], run: ChildProcess.Run) async -> [String: String?] {
        var result: [String: String?] = [:]
        for path in paths {
            let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", path, "remote", "get-url", "origin"],
                                               environment: GitHubCLI.commandEnvironment(), input: Data())
            let output = await run(command, AgentPRReturn.readTimeout)
            result[path] = output.status == 0 ? AgentPRReturn.githubRepo(remote: output.output) : nil
        }
        return result
    }
}
