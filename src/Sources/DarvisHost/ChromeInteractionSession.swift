import Foundation
import CoreFoundation
import DarvisCore

public enum ChromeInteractionEvent: Sendable {
    case needsApproval(CodexApprovalRequest), completed(String), failed(String), cancelled
    case waitingOnMac(String)
}

public actor ChromeInteractionSession {
    private let steps: [ChromeInteractionStep]
    private let portName: String
    private let onEvent: @Sendable (ChromeInteractionEvent) async -> Void
    private var index = 0
    private var cancelled = false
    private var finished = false
    private var inFlight = false
    private var pending: (request: ChromeTabReadRequest, approval: CodexApprovalRequest)?
    private var deadline: Task<Void, Never>?
    private var form: SecureFormSession?

    public init(steps: [ChromeInteractionStep], portName: String = ChromeTabReader.portName,
                onEvent: @escaping @Sendable (ChromeInteractionEvent) async -> Void) {
        self.steps = steps; self.portName = portName; self.onEvent = onEvent
    }

    public func start() async { await prepare() }

    public func cancel() async {
        cancelled = true; pending = nil; deadline?.cancel()
        if let form { await form.cancel(); return }
        if !inFlight { await finish(.cancelled) }
    }

    private func prepare() async {
        guard !finished, !cancelled else { return }
        do {
            guard index < steps.count else {
                await finish(.completed("Chrome에서 \(steps.count)단계의 클릭·입력 전달을 확인했어요. 제출·저장 결과는 사이트 화면에서 확인해 주세요.")); return
            }
            let step = steps[index]
            guard !SecretText.containsCredentials(step.value ?? "") else {
                throw DarvisError.unsupported("비밀번호·인증키 입력 거절")
            }
            let snapshot = try await Self.call(.init(id: UUID(), operation: "snapshot"), portName: portName)
            guard !cancelled, !finished else { return }
            guard let token = snapshot.token, UUID(uuidString: token) != nil,
                  let url = snapshot.url, let source = URL(string: url), source.scheme == "https", source.host != nil,
                  source.user == nil, source.password == nil, url.utf8.count <= 8192,
                  let capturedAt = snapshot.capturedAt, capturedAt.isFinite,
                  abs(Date().timeIntervalSince1970 * 1000 - capturedAt) < 10000,
                  let elements = snapshot.elements, elements.count <= 160 else { throw DarvisError.invalidRequest }
            let matches = elements.filter { $0.label == step.label && !$0.disabled &&
                (step.operation != "type" || (["input", "textarea"].contains($0.tag) && !$0.readOnly)) }
            guard matches.count == 1, let element = matches.first else {
                throw DarvisError.unsupported("‘\(step.label)’ 없음 또는 여러 개 · 고유한 버튼·입력칸 이름 필요")
            }
            let expiry = Date(timeIntervalSince1970: capturedAt / 1000).addingTimeInterval(55)
            let command = step.operation == "type" ? "‘\(step.label)’에 입력: \(step.value ?? "")" : "‘\(step.label)’ 클릭"
            let approval = CodexApprovalRequest(kind: .browser, command: command, cwd: url,
                reason: "\(steps.count)단계 중 \(index + 1)번째 동작입니다. 화면이 바뀌거나 55초가 지나면 실행하지 않습니다.", expiresAt: expiry)
            try approval.validate()
            pending = (.init(id: UUID(), operation: step.operation, token: token, element: element.id,
                value: step.value, expiresAt: expiry.timeIntervalSince1970 * 1000), approval)
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
                await self?.expired()
            }
            await onEvent(.needsApproval(approval))
        } catch is SensitivePage { await startSecureForm() }
        catch { await finish(.failed(error.localizedDescription)) }
    }

    private func startSecureForm() async {
        guard !finished, !cancelled, form == nil else { return }
        let form = SecureFormSession(portName: portName, broker: SecureForm.broker,
            onWaiting: { [weak self] host in await self?.waiting(host) },
            onEnd: { [weak self] event in await self?.finish(event) })
        self.form = form
        await form.start()
    }

    private func waiting(_ host: String) async {
        guard !finished else { return }
        await onEvent(.waitingOnMac(host))
    }

    private func expired() async { await finish(.failed("Chrome 실행 확인 시간이 지났어요. 동작을 실행하지 않았습니다.")) }

    public func decideApproval(_ submission: CodexApprovalSubmission, gate: AppLaunchGate) async throws {
        guard !cancelled, !finished, let pending, pending.approval.id == submission.approvalID,
              pending.approval.expiresAt > Date() else { throw DarvisError.staleGeneration }
        self.pending = nil; deadline?.cancel(); deadline = nil
        guard gate.dispatch({ gate.recordDispatch(submission, source: "chrome") }) else { throw DarvisError.staleGeneration }
        if submission.decision == .decline { await finish(.cancelled); return }
        inFlight = true
        Task {
            do {
                let reply = try await Self.call(pending.request, portName: portName)
                inFlight = false
                guard reply.executed == true else { throw DarvisError.invalidRequest }
                if cancelled { await finish(.cancelled); return }
                index += 1
                await prepare()
            } catch is SensitivePage {
                inFlight = false
                if cancelled { await finish(.cancelled) } else { await startSecureForm() }
            } catch {
                inFlight = false
                await finish(.failed(error.localizedDescription))
            }
        }
    }

    private func finish(_ event: ChromeInteractionEvent) async {
        guard !finished else { return }
        finished = true; pending = nil; deadline?.cancel(); deadline = nil
        await onEvent(event)
    }

    private struct SensitivePage: Error {}

    private struct Reply: Decodable, Sendable {
        struct Element: Decodable, Sendable {
            let id: Int; let label: String; let tag: String; let disabled: Bool; let readOnly: Bool
        }
        let id: UUID
        let error: String?
        let token: String?
        let url: String?
        let capturedAt: Double?
        let elements: [Element]?
        let executed: Bool?
    }

    private static func call(_ request: ChromeTabReadRequest, portName: String) async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let port = CFMessagePortCreateRemote(nil, portName as CFString) else {
                        throw DarvisError.unsupported("작업할 Chrome 탭 없음 · Darvis 확장에서 연결")
                    }
                    let data = try JSONEncoder().encode(request)
                    guard let response = ChromeBridgeKey.current.exchange(port, body: data, sendTimeout: 1, receiveTimeout: 10) else {
                        throw DarvisError.transport("Chrome 응답 확인 실패 · 자동으로 다시 안 보냄")
                    }
                    let value = try JSONDecoder().decode(Reply.self, from: response)
                    guard value.id == request.id else { throw DarvisError.invalidRequest }
                    if value.error == "sensitive" { throw SensitivePage() }
                    if let error = value.error {
                        let message: String
                        switch error {
                        case "changed", "wrong_tab": message = "탭이나 화면이 바뀌어 동작을 실행하지 않았어요. 현재 화면에서 다시 요청해 주세요."
                        case "restricted": message = "이 요소는 자동 조작을 지원하지 않아요. 다른 사이트 이동·파일·비밀정보 입력은 직접 진행해 주세요."
                        case "unconfirmed": message = "Chrome 동작 결과를 확인하지 못했어요. 이미 실행됐을 수 있어 자동 재전송하지 않습니다."
                        default: message = "Chrome 연결을 확인해 주세요. 작업할 탭에서 Darvis 확장을 다시 연결해 주세요."
                        }
                        throw DarvisError.unsupported(message)
                    }
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
