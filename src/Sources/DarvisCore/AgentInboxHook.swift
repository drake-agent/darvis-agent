#if os(macOS)
import Foundation
import Darwin

extension AgentInbox {
    public static func runHook(_ arguments: [String]) {
        signal(SIGALRM) { _ in _exit(0) }
        alarm(3)
        signal(SIGPIPE, SIG_IGN)

        var agent: Agent?
        var endpointFile = endpointURL()
        var then: [String] = []
        var rest: [String] = []
        var queue = arguments[...]
        while let argument = queue.popFirst() {
            switch argument {
            case "--agent": agent = queue.popFirst().flatMap(Agent.init(rawValue:))
            case "--endpoint": if let path = queue.popFirst() { endpointFile = URL(fileURLWithPath: path) }
            case "--then": then = Array(queue); queue = []
            default: rest.append(argument)
            }
        }

        let payload: Data
        switch agent {
        case .claude:
            payload = FileHandle.standardInput.readData(ofLength: 1_048_576)
        case .codex:
            payload = Data(((then.last ?? rest.last) ?? "").utf8)
            if !then.isEmpty, !then[0].isEmpty { spawnDetached(then) }
        case .agy, nil:
            return
        }
        if agent == .claude, let request = claudePermission(payload) {
            alarm(UInt32(askWait) + 4)
            if let endpoint = readEndpoint(endpointFile), let decision = ask(request, to: endpoint) {
                FileHandle.standardOutput.write(claudeHookOutput(decision))
            }
            return
        }
        let event = agent == .claude ? claudeEvent(payload) : codexEvent(payload)
        let endpoint = readEndpoint(endpointFile)
        var result: PostResult?
        if let event, let endpoint { result = post(event, to: endpoint, timeout: 1) }
        if ProcessInfo.processInfo.environment["DARVIS_AGENT_HOOK_DEBUG"] == "1" {
            let line = "darvis-agent-hook: payload \(payload.count) B, event \(event?.state.rawValue ?? "none"), "
                + "endpoint \(endpoint == nil ? "none" : "ok"), post \(result.map { "\($0)" } ?? "skipped")\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    static func spawnDetached(_ command: [String]) {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        let argv = command.map { strdup($0) } + [nil]
        var pid: pid_t = 0
        _ = posix_spawnp(&pid, command[0], &actions, &attributes, argv, environ)
        argv.forEach { free($0) }
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attributes)
    }
}
#endif
