import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func appControlCheck() async throws {
        for (prompt, app) in [
            ("계산기 켜줘", LaunchableApp.calculator), ("계산기 좀 켜 줘!", .calculator),
            ("메모 앱을 띄워 주세요.", .notes), ("파인더 실행시켜줘", .finder),
            ("시스템 설정 열어줘", .systemSettings), ("텍스트 편집기 켜줘", .textEdit),
            ("크롬으로 전환해줘", .chrome), ("사파리 앱 앞에 보여줘", .safari),
            ("SWITCH TO Chrome", .chrome), ("open Notes app", .notes),
            ("메모 열어, 아니 계산기 켜줘", .calculator),
            ("메모 숨겨줘 아니 계산기 켜줘", .calculator),
            ("계산기 켜줘".decomposedStringWithCanonicalMapping, .calculator)
        ] {
            try require(try LaunchableApp.parse(prompt) == app && AppControlCommand.parse(prompt) == nil, "launch/switch/correction: \(prompt)")
        }
        for (prompt, expected) in [
            ("메모 숨겨줘", AppControlCommand(operation: .hide, app: .notes)),
            ("hide Safari", .init(operation: .hide, app: .safari)),
            ("계산기 켜줘, 아니 메모 가려줘", .init(operation: .hide, app: .notes)),
            ("현재 앱 알려줘", .init(operation: .frontmost)),
            ("지금 어떤 앱 켜져 있어?", .init(operation: .frontmost)),
            ("지금 무슨 앱이야", .init(operation: .frontmost)),
            ("열린 앱 목록 보여줘", .init(operation: .list)),
            ("실행 중인 앱 보여줘", .init(operation: .list)),
            ("running apps", .init(operation: .list))
        ] {
            try require(try AppControlCommand.parse(prompt) == expected && LaunchableApp.parse(prompt) == nil, "app control: \(prompt)")
        }
        for (prompt, expected) in [
            ("계산기에서 12 더하기 3 계산해줘", AppControlCommand(operation: .calculate, app: .calculator, payload: "12 + 3")),
            ("계산기로 1.5 나누기 2 계산해 줘", .init(operation: .calculate, app: .calculator, payload: "1.5 / 2")),
            ("계산기에서 1 더하기 2 계산해줘, 아니 계산기에서 4 더하기 5 계산해줘", .init(operation: .calculate, app: .calculator, payload: "4 + 5")),
            ("텍스트 편집기에 \"Hello  WORLD\n두 번째 줄\" 입력해줘", .init(operation: .writeText, app: .textEdit, payload: "Hello  WORLD\n두 번째 줄")),
            ("텍스트 편집기에 안녕하세요 입력해줘", .init(operation: .writeText, app: .textEdit, payload: "안녕하세요")),
            ("텍스트 편집기에서 새 문서 만들어줘", .init(operation: .newDocument, app: .textEdit)),
            ("텍스트 편집기에서 모두 선택해줘", .init(operation: .selectAll, app: .textEdit)),
            ("메모 열어, 아니 텍스트 편집기에 MiXeD  Case 입력해줘", .init(operation: .writeText, app: .textEdit, payload: "MiXeD  Case"))
        ] {
            try require(try AppControlCommand.parse(prompt) == expected && LaunchableApp.parse(prompt) == nil, "native action exact payload: \(prompt)")
            let encoded = try JSONEncoder().encode(expected)
            try require(try JSONDecoder().decode(AppControlCommand.self, from: encoded) == expected, "native action payload round trip")
        }
        for prompt in ["계산기에서 1 / 0 계산해줘", "계산기에서 1 + 2 * 3 계산해줘", "텍스트 편집기에서 저장해줘", "텍스트 편집기에서 모두 선택하지 마", "텍스트 편집기에 \"\" 입력해줘", "텍스트 편집기에 \"bad\u{1b}\" 입력해줘"] {
            do { _ = try AppControlCommand.parse(prompt); throw CheckError.failed("unsafe native action accepted") }
            catch is CheckError { throw CheckError.failed("unsafe native action accepted: \(prompt)") }
            catch {}
        }
        let cancelled = AppLaunchGate(); _ = cancelled.cancel()
        try require(!cancelled.step { fatalError("cancelled step executed") }, "cancel before native step")
        let sequence = AppLaunchGate(); var steps = 0
        try require(sequence.step { steps += 1 } && sequence.step { steps += 1 }, "native sequence accepts ordered steps")
        try require(!sequence.cancel() && !sequence.step { steps += 1 } && steps == 2, "cancel stops remaining steps without claiming rollback")
        for prompt in ["계산기 켜지 마", "메모 열지 마", "메모 열고 계산기 켜줘", "메모 열어, 아니 계산기", "메모 열어, 아니 계산기 켜줘, 아니 사파리 열어", "메모", "sudo open Notes", "‘계산기 켜줘’", "메모 열어\n계산기 켜줘", "open Notes; exit", "계산기 " + String(repeating: " ", count: 512) + "켜줘"] {
            do { _ = try LaunchableApp.parse(prompt); throw CheckError.failed("unsafe app phrase accepted: \(prompt.prefix(70))") }
            catch is CheckError { throw CheckError.failed("unsafe app phrase accepted: \(prompt.prefix(70))") }
            catch {}
        }
        try require(try LaunchableApp.parse("로그인 오류 조사해 줘") == nil, "ordinary instruction retains agent route")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-app-control-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        var request = TaskRequest(kind: .appControl, prompt: "메모 숨겨줘", target: "Notes")
        request.appControl = .init(operation: .hide, app: .notes)
        let seeded = try await store.submit(request)
        _ = try await store.update(seeded.id, generation: 0, status: .running)
        _ = try await store.update(seeded.id, generation: 0, status: .completed, result: "Synthetic completed hide")
        try require(try await host.submit(request).id == seeded.id, "completed app request replay has no second action")
        let restored = try TaskStore(directory: directory)
        try require(await restored.get(seeded.id)?.appControl == request.appControl, "typed action survives restart")
        var changed = request
        changed.appControl = .init(operation: .hide, app: .safari)
        do { _ = try await store.submit(changed); throw CheckError.failed("replay accepted changed action") }
        catch DarvisError.replayConflict {}
        var invalid: [TaskRequest] = []
        changed = request; changed.requestID = UUID(); changed.target = "Safari"; invalid.append(changed)
        changed = request; changed.requestID = UUID(); changed.prompt = "메모 숨기지 마"; invalid.append(changed)
        changed = request; changed.requestID = UUID(); changed.appControl = .init(operation: .list); invalid.append(changed)
        changed = .init(kind: .launchApp, prompt: "메모 열어", target: "Calculator"); invalid.append(changed)
        changed = .init(kind: .calculate, prompt: "1 + 1", target: "Darvis 계산"); changed.appControl = request.appControl; invalid.append(changed)
        changed = .init(kind: .appControl, prompt: "텍스트 편집기에 Hello 입력해줘", target: "TextEdit")
        changed.appControl = .init(operation: .writeText, app: .textEdit, payload: "injected"); invalid.append(changed)
        for bad in invalid {
            do { _ = try await host.submit(bad); throw CheckError.failed("forged app request accepted") }
            catch is CheckError { throw CheckError.failed("forged app request accepted") }
            catch {}
        }
        try require(await store.all().count == 1, "host rejects mismatched action, prompt, target and metadata before persistence")
        print("DARVIS_APP_CONTROL_OK")
    }

}
