#if os(macOS)
import Foundation
import Darwin

extension AgentInbox {
    public static let doneHelp = """
    darvis-agent-hook done — 에이전트가 구조화된 작업 완료 보고를 Darvis로 보내기

    사용법
      darvis-agent-hook done --outcome succeeded|failed|blocked --summary "요약"
                             [--files "a.swift,b.swift"] [--file "c.swift"] [--task <id>] [--run <id>]
                             [--agent claude|codex|agy] [--session <id>] [--cwd <폴더>] [--endpoint 파일] [--json]
    --outcome  succeeded | failed | blocked
    --summary  작업 결과 요약 (500자까지, 비밀값 자동 마스킹)
    --files    수정한 파일 경로(쉼표 구분, 최대 32개) · --file 반복 가능
    --task     작업 ID (선택)
    --run      실행(Run) ID (선택)

    종료 코드
      0  접수됨
      1  잘못된 입력 또는 거절됨
      2  Darvis 꺼짐 · 연결 안 됨
    """

    public enum DoneExit: Int32 { case accepted = 0, invalidOrRefused = 1, offline = 2 }

    public struct DoneCommand: Equatable, Sendable {
        public var event: Event
        public var endpoint: URL
        public var json: Bool
    }

    public static func parseDone(_ arguments: [String],
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 cwd: String = FileManager.default.currentDirectoryPath) -> DoneCommand? {
        var outcome: CompletionOutcome?, summary: String?, files: [String] = []
        var taskID: String?, runID: String?, agent = Agent.claude, session: String?, folder = cwd
        var endpoint = endpointURL(), json = false
        var queue = arguments[...]
        while let argument = queue.popFirst() {
            if argument == "--json" { json = true; continue }
            guard let value = queue.popFirst() else { return nil }
            switch argument {
            case "--outcome":
                guard let parsed = CompletionOutcome(rawValue: value.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
                outcome = parsed
            case "--summary": summary = value
            case "--files":
                let split = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                files.append(contentsOf: split)
            case "--file":
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { files.append(trimmed) }
            case "--task": taskID = value
            case "--run": runID = value
            case "--agent":
                guard let named = Agent(rawValue: value.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
                agent = named
            case "--session": session = value
            case "--cwd": folder = value
            case "--endpoint": endpoint = URL(fileURLWithPath: value)
            default: return nil
            }
        }
        guard let outcome, let summary else { return nil }
        guard let report = CompletionReport(outcome: outcome, summary: summary, files: files, taskID: taskID, runID: runID).validated() else {
            return nil
        }
        let sessionID = session ?? environment["DARVIS_SESSION_ID"] ?? "done-\(getppid())"
        let state: State = outcome == .blocked ? .blocked : .done
        guard let event = Event(agent: agent, sessionID: sessionID, cwd: folder, state: state,
                                message: report.previewLine, hook: "done", report: report).validated() else {
            return nil
        }
        return DoneCommand(event: event, endpoint: endpoint, json: json)
    }

    public static func runDone(_ arguments: [String]) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        if arguments == ["-h"] || arguments == ["--help"] {
            FileHandle.standardOutput.write(Data((doneHelp + "\n").utf8))
            return DoneExit.invalidOrRefused.rawValue
        }
        guard let command = parseDone(arguments) else {
            FileHandle.standardError.write(Data((doneHelp + "\n").utf8))
            return DoneExit.invalidOrRefused.rawValue
        }
        guard let encoded = try? JSONEncoder().encode(command.event) else {
            FileHandle.standardError.write(Data("완료 보고 JSON 인코딩에 실패했어요.\n".utf8))
            return DoneExit.invalidOrRefused.rawValue
        }
        if encoded.count > maxBodyBytes {
            FileHandle.standardError.write(Data("완료 보고 크기(\(encoded.count)바이트)가 한도(\(maxBodyBytes)바이트)를 넘었어요. --summary나 --files를 줄여 주세요.\n".utf8))
            return DoneExit.invalidOrRefused.rawValue
        }
        guard let endpoint = readEndpoint(command.endpoint) else {
            return DoneExit.offline.rawValue
        }
        switch post(body: encoded, to: endpoint, token: endpoint.token, timeout: 2) {
        case .accepted:
            if command.json, let report = command.event.report {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                if let data = try? encoder.encode(report) {
                    FileHandle.standardOutput.write(data + Data("\n".utf8))
                }
            } else {
                FileHandle.standardOutput.write(Data("ok\n".utf8))
            }
            return DoneExit.accepted.rawValue
        case .refused:
            return DoneExit.invalidOrRefused.rawValue
        case .unreachable:
            return DoneExit.offline.rawValue
        }
    }
}
#endif
