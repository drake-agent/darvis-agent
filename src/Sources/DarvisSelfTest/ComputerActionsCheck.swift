import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func computerActionsCheck() async throws {
        for (prompt, expected) in [
            ("12 더하기 3 곱하기 4 계산해 줘", "24"), ("(12 + 3) / 5 계산해줘", "3"),
            ("calculate -2 * (3 + 4)", "-14"), ("0.1 + 0.2", "0.3"),
            ("계산해 줘 7 나누기 2", "3.5"), ("3 − 5", "-2"), ("8 / 2 / 2", "2")
        ] {
            try require(try CalculationCommand.parse(prompt)?.value == expected, "arithmetic: \(prompt)")
        }
        let rounded = try CalculationCommand.parse("1 / 3")
        try require(rounded?.value == "0.333333333333" && rounded?.approximate == true, "repeating division is labelled approximate")
        for prompt in ["1 / 0 계산해 줘", "calculate 1; exit", "calculate 1 + sqrt(4)", "calculate 1,5 + 2", "calculate 2(3)", "calculate 1..2", "calculate ()", "calculate 1 +", "calculate " + String(repeating: "(", count: 30) + "1" + String(repeating: ")", count: 30)] {
            do { _ = try CalculationCommand.parse(prompt); throw CheckError.failed("invalid expression accepted") }
            catch is CheckError { throw CheckError.failed(prompt) }
            catch {}
        }
        try require(try CalculationCommand.parse("로그인 오류 조사해 줘") == nil, "non-calculation stays in its existing route")
        for prompt in ["10/31 일정 정리해 줘", "2026-11-03 회의록 요약해줘", "2-3분 뒤에 알려줘", "1. 로그인 버그 고쳐줘 - 급함", "10/31 모임 회비 얼마야", "3. 배포 체크리스트 만들어줘 - 오늘"] {
            try require(try CalculationCommand.parse(prompt) == nil, "digit-led request is not a calculation: \(prompt)")
        }
        try require(try CalculationCommand.parse("12 더하기 3 얼마야")?.value == "15", "얼마야 arithmetic still calculates")
        do { _ = try CalculationCommand.parse("10/31 일정 정리 계산해 줘"); throw CheckError.failed("marked invalid calculation accepted") }
        catch is CheckError { throw CheckError.failed("10/31 일정 정리 계산해 줘") }
        catch {}
        print("CALC-DIGIT-PREFIX-OK")
        for (prompt, expected) in [("계산기 열어 줘", LaunchableApp.calculator), ("클로드 앱을 실행해 주세요.", .claude), ("OPEN CLAUDE", .claude), ("메모 앱 열어", .notes)] {
            try require(try LaunchableApp.parse(prompt) == expected, "launch: \(prompt)")
        }
        for prompt in ["클로드 코드 열어 줘", "Claude에서 로그인 고쳐 줘", "클로드 열고 지시 보내"] {
            do { _ = try LaunchableApp.parse(prompt); throw CheckError.failed("unsupported targeted action accepted") }
            catch is CheckError { throw CheckError.failed(prompt) }
            catch {}
        }
        try require(try LaunchableApp.parse("계산기에서 1 + 2 계산해 줘") == nil, "calculator button request is not a launch")
        try require(LaunchableApp.named("Claude; command") == nil, "app target cannot contain shell commands")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-actions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Calculation fixture") { try await HostRPC.handle($0, client: host) }
        do {
            let phone = RemoteClient(endpoint: endpoint)
            let request = TaskRequest(kind: .calculate, prompt: "(12 + 3) / 5 계산해 줘", target: "Darvis 계산")
            let queued = try await phone.submit(request)
            let completed = try await awaitAction(queued.id, client: phone)
            try require(completed.status == .completed && completed.result?.contains("= 3") == true && completed.result?.contains("Darvis") == true, "authenticated phone path returns real host calculation without Codex")
            try require(try await phone.submit(request).id == queued.id, "calculation retry reuses the same task")
            var forged = request
            forged.requestID = UUID(); forged.target = "Calculator"
            do { _ = try await phone.submit(forged); throw CheckError.failed("forged calculation target accepted") }
            catch is CheckError { throw CheckError.failed("forged calculation target accepted") }
            catch {}
            let invalid = TaskRequest(kind: .calculate, prompt: "calculate 1 / 0", target: "Darvis 계산")
            do { _ = try await phone.submit(invalid); throw CheckError.failed("zero division accepted") }
            catch is CheckError { throw CheckError.failed("zero division accepted") }
            catch {}
            let pending = try await store.submit(.init(kind: .calculate, prompt: "2 + 2", target: "Darvis 계산"))
            _ = try await store.update(pending.id, generation: 0, status: .running)
            let cancelled = try await phone.cancel(pending.id)
            try require(cancelled.status == .cancelled, "running calculation can be cancelled")
            let reopened = try TaskStore(directory: directory)
            try require(await reopened.get(queued.id)?.result == completed.result, "calculation result survives store restart")
            try require(try await phone.listTasks().count == 2, "invalid requests create no tasks")
            await listener.stop()
        } catch { await listener.stop(); throw error }
        print("DARVIS_COMPUTER_ACTIONS_OK")
    }

    static func appLaunchLiveCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-launch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = HostClient(store: try TaskStore(directory: directory), codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        for app in [LaunchableApp.calculator, .claude] {
            let task = try await host.submit(.init(kind: .launchApp, prompt: "open " + app.rawValue, target: app.rawValue))
            let completed = try await awaitAction(task.id, client: host)
            try require(completed.status == .completed, "live \(app.rawValue) launch: \(completed.result ?? completed.error ?? completed.status.rawValue)")
        }
        print("DARVIS_APP_LAUNCH_LIVE_OK")
    }

    private static func awaitAction(_ id: UUID, client: any DarvisClient) async throws -> TaskRecord {
        for _ in 0..<200 {
            if let record = try await client.listTasks().first(where: { $0.id == id }), record.status.isTerminal { return record }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CheckError.failed("action did not finish")
    }
}
