import Foundation

public enum TerminalResume {

    public static let notCodingTask = "코딩 작업 아님"
    public static let noSession = "세션 번호 없음"
    public static let badSession = "세션 번호 이상"
    public static let runningHere = "작업 중 · 멈춘 뒤 열기"
    public static let unsettled = "상태 모름 · 터미널 열기 꺼짐"
    public static let heldInTerminal = "터미널에서 쓰는 중 · 터미널 닫은 뒤 다시"
    public static let noFolder = "작업 폴더 없음"
    public static let noTerminal = "터미널 앱 없음"
    public static let noWorkspace = "작업 공간 없음"

    public static func sessionID(_ raw: String?) throws -> String {
        guard let raw, !raw.isEmpty else { throw DarvisError.unsupported(noSession) }
        guard raw.utf8.count == 36, let uuid = UUID(uuidString: raw) else { throw DarvisError.unsupported(badSession) }
        return uuid.uuidString.lowercased()
    }

    public static func arguments(kind: TaskKind, executable: String, session: String) throws -> [String] {
        let id = try sessionID(session)
        switch kind {
        case .claude: return [executable, "--resume", id]
        case .codex: return [executable, "resume", id]
        default: throw DarvisError.unsupported(notCodingTask)
        }
    }

    public static func script(folder: String, arguments: [String], wait: String, run: String) -> String {
        let call = arguments.map(ShellCommand.quoted).joined(separator: " ")
        return """
        #!/bin/sh
        rm -f -- "$0"
        darvis_wait=\(ShellCommand.quoted(wait))
        darvis_run=\(ShellCommand.quoted(run))
        mv -- "$darvis_wait" "$darvis_run" 2>/dev/null || { echo "Darvis: 열기 시간 지남 · Darvis에서 다시 열기"; exit 1; }
        printf '%s\\n' "$$" > "$darvis_run" || { rm -f -- "$darvis_run"; exit 1; }
        trap 'rm -f -- "$darvis_run"' EXIT
        trap 'exit 129' HUP TERM
        cd -- \(ShellCommand.quoted(folder)) || exit 1
        \(call)
        rm -f -- "$darvis_run"
        trap - EXIT HUP TERM
        exec "${SHELL:-/bin/zsh}" -l

        """
    }

    public static func busy(_ record: TaskRecord, in tasks: [TaskRecord], live: Set<UUID> = []) -> Bool {
        let onSession = Set(tasks.filter { sameSession(record, $0) }.map(\.id))
        return tasks.contains { task in
            (onSession.contains(task.id) || task.parentTaskID.map(onSession.contains) == true)
                && (!task.status.isTerminal || task.status == .unknown || live.contains(task.id))
        }
    }

    public static func refusal(_ record: TaskRecord, busy: Bool, held: Bool) -> String? {
        guard record.kind.isCodingAgent, record.kind != .acp else { return notCodingTask }
        do { _ = try sessionID(record.threadID) } catch { return error.localizedDescription }
        if record.status == .unknown { return unsettled }
        if busy || !record.status.isTerminal { return runningHere }
        if held { return heldInTerminal }
        return nil
    }

    public static func sameSession(_ record: TaskRecord, _ other: TaskRecord) -> Bool {
        guard other.kind == record.kind, let mine = record.threadID.flatMap(UUID.init(uuidString:)),
              let theirs = other.threadID.flatMap(UUID.init(uuidString:)) else { return false }
        return mine == theirs
    }

}
