import Foundation
import DarvisCore
import DarvisChrome

public enum SecureFormRole: String, Sendable, Equatable {
    case username, email, password, otp, payment, other
    public var isSecret: Bool { self == .password || self == .otp }
}

public struct SecureFormField: Sendable, Identifiable, Equatable {
    public let id: Int
    public let role: SecureFormRole
    public let label: String
    public init(id: Int, role: SecureFormRole, label: String) { self.id = id; self.role = role; self.label = label }
}

public struct SecureFormPrompt: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let host: String
    public let title: String
    public let fields: [SecureFormField]
    public let offersOnePassword: Bool
    public init(id: UUID = UUID(), host: String, title: String, fields: [SecureFormField], offersOnePassword: Bool) {
        self.id = id; self.host = host; self.title = title; self.fields = fields; self.offersOnePassword = offersOnePassword
    }
}

public struct SecureFormEntry: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: Int
    public let value: String
    public init(id: Int, value: String) { self.id = id; self.value = value }
    public var description: String { "SecureFormEntry(id: \(id), value hidden)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["id": id], displayStyle: .struct) }
}

public enum SecureFormAction: Sendable { case fill([SecureFormEntry]), onePassword, cancel }
public enum SecureFormPhase: Sendable, Equatable { case editing, onePassword }

@MainActor public protocol SecureFormPresenting: AnyObject {
    func show(_ prompt: SecureFormPrompt, onAction: @escaping @MainActor (SecureFormAction) -> Void)
    func setPhase(_ phase: SecureFormPhase, for id: UUID)
    func close(_ id: UUID)
}

public enum SecureForm {
    @MainActor public static var presenter: SecureFormPresenting?
    nonisolated(unsafe) public static var broker = OnePasswordBroker.system

    public static let filledMessage = "로그인 칸을 채웠어요. 로그인 버튼은 직접 눌러 주세요." // copy:voice
    public static let pageChangedMessage = "페이지가 바뀌었어요. 다시 요청해 주세요." // copy:voice
    public static let onePasswordTimeoutMessage = "1Password 입력을 확인하지 못했어요" // copy:voice
    public static let paymentMessage = "결제 정보 입력은 지원하지 않아요" // copy:voice
    public static let onePasswordHint = "1Password에서 로그인을 고르고 승인해 주세요 (⌘\\)" // copy:voice
    static let unsupportedMessage = "비밀번호·인증 입력 화면에서는 자동 조작하지 않아요." // copy:voice
    public static func partialMessage(filled: Int, of total: Int) -> String { "일부만 채웠어요 (\(filled)/\(total))" } // copy:voice
    static func waitingProgress(host: String) -> String { "Mac에서 로그인 입력 기다리는 중 · \(host)" }

    static func site(_ origin: String) -> (origin: String, host: String)? {
        guard origin.utf8.count <= 300, let url = URL(string: origin), url.scheme == "https", url.user == nil, url.password == nil,
              url.path.isEmpty, url.query == nil, url.fragment == nil, let host = url.host, !host.isEmpty,
              host.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 }) else { return nil }
        let port = url.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        return (origin, host.lowercased() + port)
    }
}

actor SecureFormSession {
    static let watchInterval: Duration = .seconds(1)
    static let watchDeadline: Duration = .seconds(1)

    private let portName: String
    private let broker: OnePasswordBroker
    private let onWaiting: @Sendable (String) async -> Void
    private let onEnd: @Sendable (ChromeInteractionEvent) async -> Void
    private var prompt: SecureFormPrompt?
    private var origin = ""
    private var token = ""
    private var ended = false
    private var busy = false
    private var poll: Task<Void, Never>?
    private var watch: Task<Void, Never>?

    init(portName: String, broker: OnePasswordBroker, onWaiting: @escaping @Sendable (String) async -> Void,
         onEnd: @escaping @Sendable (ChromeInteractionEvent) async -> Void) {
        self.portName = portName; self.broker = broker; self.onWaiting = onWaiting; self.onEnd = onEnd
    }

    func start() async {
        do {
            let hasPresenter = await MainActor.run { SecureForm.presenter != nil }
            guard hasPresenter else { await end(.failed(SecureForm.unsupportedMessage)); return }
            let reply = try await SecureFormWire.send(.list(), portName: portName)
            guard !ended else { return }
            guard reply.error == nil, let token = reply.token, UUID(uuidString: token) != nil,
                  let origin = reply.origin, let site = SecureForm.site(origin),
                  let url = reply.url, url.utf8.count <= 8192, let page = URL(string: url), let scheme = page.scheme, let host = page.host,
                  SecureForm.site("\(scheme)://\(host)\(page.port.map { ":\($0)" } ?? "")")?.host == site.host,
                  let listed = reply.fields, !listed.isEmpty, listed.count <= 40, Set(listed.map(\.id)).count == listed.count else {
                throw DarvisError.unsupported(SecureForm.pageChangedMessage)
            }
            let fields = try listed.map { field -> SecureFormField in
                guard let raw = field.role, let role = SecureFormRole(rawValue: raw) else { throw DarvisError.unsupported(SecureForm.pageChangedMessage) }
                return SecureFormField(id: field.id, role: role, label: String((field.label ?? "").prefix(120)))
            }
            guard fields.contains(where: { $0.role != .payment }) else { throw DarvisError.unsupported(SecureForm.paymentMessage) }
            self.token = token; self.origin = site.origin
            let offers = fields.contains { $0.role == .password } && broker.isInstalled()
            let prompt = SecureFormPrompt(host: site.host, title: String((reply.title ?? "").prefix(300)), fields: fields, offersOnePassword: offers)
            self.prompt = prompt
            await onWaiting(site.host)
            guard !ended else { return }
            let shown = await MainActor.run { () -> Bool in
                guard let presenter = SecureForm.presenter else { return false }
                presenter.show(prompt) { [weak self] action in Task { await self?.handle(action) } }
                return true
            }
            if !shown { await end(.failed(SecureForm.unsupportedMessage)) }
            else if !ended, !busy { watch = Task { [weak self] in await self?.watchTab() } }
        } catch { await end(.failed(error.localizedDescription)) }
    }

    func cancel() async { await end(.cancelled) }

    private func handle(_ action: SecureFormAction) async {
        guard !ended, let prompt else { return }
        if case .cancel = action { await end(.cancelled); return }
        guard !busy else { return }
        if case .onePassword = action, !prompt.offersOnePassword { return }
        busy = true
        watch?.cancel(); watch = nil
        switch action {
        case .fill(let entries): await fill(entries)
        case .onePassword:
            await MainActor.run { SecureForm.presenter?.setPhase(.onePassword, for: prompt.id) }
            poll = Task { [weak self] in await self?.runOnePassword() }
        case .cancel: break
        }
    }

    private func fill(_ entries: [SecureFormEntry]) async {
        guard let prompt else { return }
        let chosen = entries.filter { !$0.value.isEmpty }
        let roles = Dictionary(uniqueKeysWithValues: prompt.fields.map { ($0.id, $0.role) })
        guard !chosen.isEmpty, Set(chosen.map(\.id)).count == chosen.count, chosen.allSatisfy({ roles[$0.id] != nil }),
              chosen.allSatisfy({ $0.value.utf16.count <= 2000 }) else { await end(.failed(SecureForm.pageChangedMessage)); return }
        guard chosen.allSatisfy({ roles[$0.id] != .payment }) else { await end(.failed(SecureForm.paymentMessage)); return }
        do {
            let status = try await SecureFormWire.send(.status(token: token), portName: portName)
            guard !ended else { return }
            guard status.error == nil, status.origin == origin else { await end(.failed(SecureForm.pageChangedMessage)); return }
            let reply = try await SecureFormWire.send(.fill(token: token, origin: origin, values: chosen.map { ($0.id, $0.value) }),
                                                      portName: portName)
            guard !ended else { return }
            switch reply.error {
            case nil:
                let filled = Set(reply.filledIDs ?? [])
                if filled == Set(chosen.map(\.id)) { await end(.completed(SecureForm.filledMessage)) }
                else { await end(.failed(SecureForm.partialMessage(filled: filled.count, of: chosen.count))) }
            case "partial"?:
                await end(.failed(SecureForm.partialMessage(filled: reply.filledCount ?? 0, of: reply.total ?? chosen.count)))
            case "payment"?: await end(.failed(SecureForm.paymentMessage))
            default: await end(.failed(SecureForm.pageChangedMessage))
            }
        } catch { await end(.failed(error.localizedDescription)) }
    }

    private func watchTab() async {
        let clock = ContinuousClock()
        var next = clock.now
        while true {
            next += Self.watchInterval
            do { try await Task.sleep(until: next, clock: clock) } catch { return }
            guard !ended, !busy, !Task.isCancelled else { return }
            let reply = await Self.status(token: token, portName: portName, within: Self.watchDeadline)
            guard !ended, !busy, !Task.isCancelled else { return }
            let waiting = reply?.error == "wrong_tab" || (reply != nil && reply?.error == nil && reply?.origin == origin)
            if !waiting { await end(.failed(SecureForm.pageChangedMessage)); return }
        }
    }

    private static func status(token: String, portName: String, within deadline: Duration) async -> SecureFormReply? {
        await withCheckedContinuation { (continuation: CheckedContinuation<SecureFormReply?, Never>) in
            let first = FirstReply(continuation)
            let timer = Task { try? await Task.sleep(for: deadline); first.resume(nil) }
            Task {
                first.resume(try? await SecureFormWire.send(.status(token: token), portName: portName))
                timer.cancel()
            }
        }
    }

    private func runOnePassword() async {
        guard let prompt, let target = prompt.fields.first(where: { $0.role == .username || $0.role == .email })
                ?? prompt.fields.first(where: { $0.role == .password }) else { await end(.failed(SecureForm.pageChangedMessage)); return }
        let passwords = Set(prompt.fields.filter { $0.role == .password }.map(\.id))
        let outcome = await broker.run(
            focus: { [weak self] in await self?.focus(target.id) ?? false },
            passwordChanged: { [weak self] in await self?.passwordChanged(passwords) ?? nil })
        switch outcome {
        case .filled: await end(.completed(SecureForm.filledMessage))
        case .timedOut: await end(.failed(SecureForm.onePasswordTimeoutMessage))
        case .pageChanged: await end(.failed(SecureForm.pageChangedMessage))
        case .stopped: break
        }
    }

    private func focus(_ field: Int) async -> Bool {
        guard !ended, let reply = try? await SecureFormWire.send(.focus(token: token, field: field), portName: portName) else { return false }
        return reply.error == nil && reply.focused == true
    }

    private func passwordChanged(_ passwords: Set<Int>) async -> Bool? {
        guard !ended, let reply = try? await SecureFormWire.send(.status(token: token), portName: portName),
              reply.error == nil, reply.origin == origin, let fields = reply.fields else { return nil }
        return fields.contains { passwords.contains($0.id) && $0.filled == true && $0.changed == true }
    }

    private func end(_ event: ChromeInteractionEvent) async {
        guard !ended else { return }
        ended = true
        poll?.cancel(); poll = nil
        watch?.cancel(); watch = nil
        token = ""
        if let id = prompt?.id { await MainActor.run { SecureForm.presenter?.close(id) } }
        await onEnd(event)
    }
}

private final class FirstReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SecureFormReply?, Never>?
    init(_ continuation: CheckedContinuation<SecureFormReply?, Never>) { self.continuation = continuation }
    func resume(_ reply: SecureFormReply?) {
        lock.lock(); let waiting = continuation; continuation = nil; lock.unlock()
        waiting?.resume(returning: reply)
    }
}
