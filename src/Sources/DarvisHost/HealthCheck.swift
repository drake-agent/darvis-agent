import Foundation
import DarvisCore

public enum HealthState: String, Codable, Sendable { case ok, blocked, unknown }

public struct HealthItem: Codable, Equatable, Sendable {
    public static let detailLimit = 160
    public static let fixLimit = 120
    public static let hidden = "(가림)"

    public let machine: String
    public let id: String
    public let title: String
    public let state: HealthState
    public let detail: String
    public let fix: String?

    public init(machine: String, id: String, title: String, state: HealthState, detail: String, fix: String?) {
        self.machine = machine; self.id = id; self.title = title; self.state = state
        self.detail = Self.safe(detail, limit: Self.detailLimit)
        self.fix = fix.map { Self.safe($0, limit: Self.fixLimit) }
    }

    static func safe(_ text: String, limit: Int) -> String {
        let cut = String(text.prefix(limit))
        return SecretText.isSecret(text) || SecretText.isSecret(cut) ? hidden : cut
    }
}

public struct HealthReport: Codable, Equatable, Sendable {
    public static let schemaName = "darvis.health/1"
    public let schema: String
    public let asOf: String
    public let items: [HealthItem]

    public init(asOf: Date = Date(), items: [HealthItem]) {
        schema = Self.schemaName
        self.asOf = ISO8601DateFormatter().string(from: asOf)
        self.items = items
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }

    public func item(_ machine: String, _ id: String) -> HealthItem? { items.first { $0.machine == machine && $0.id == id } }

    public var counts: (ok: Int, blocked: Int, unknown: Int) {
        (items.filter { $0.state == .ok }.count, items.filter { $0.state == .blocked }.count, items.filter { $0.state == .unknown }.count)
    }
}

public enum HealthPermission: String, Sendable { case granted, notDetermined, denied, restricted }
public enum HealthCalendar: String, Sendable { case fullAccess, writeOnly, notDetermined, denied, restricted }
public typealias HealthEngine = CodingAgent
public enum HealthLogin: String, Sendable {
    case installed, missing
    public init(installed: Bool) { self = installed ? .installed : .missing }
}
public struct HealthLogins: Sendable {
    public let codex: HealthLogin
    public let claude: HealthLogin
    public let antigravity: HealthLogin?
    public init(codex: HealthLogin, claude: HealthLogin, antigravity: HealthLogin? = nil) {
        self.codex = codex; self.claude = claude; self.antigravity = antigravity
    }
}
public enum HealthDialog: Sendable, Equatable { case clear, untrusted, securityAgent, app(name: String, dialog: String) }
public struct HealthKeys: Sendable {
    public let chatGPT: Bool
    public let grok: Bool
    public init(chatGPT: Bool, grok: Bool) { self.chatGPT = chatGPT; self.grok = grok }
}
public struct HealthSettings: Sendable {
    public let conversation: ModelPreferences.Conversation
    public let speechUsesRemote: Bool
    public init(conversation: ModelPreferences.Conversation, speechUsesRemote: Bool) {
        self.conversation = conversation; self.speechUsesRemote = speechUsesRemote
    }
}

public protocol HealthProbes: Sendable {
    var thisMacIsModelMachine: Bool { get }
    func settings() async -> HealthSettings
    func accessibility() async -> HealthPermission
    func screen() async -> HealthPermission
    func microphone() async -> HealthPermission
    func speech() async -> HealthPermission
    func calendar() async -> HealthCalendar
    func dialogs() async -> HealthDialog
    func logins() async -> HealthLogins
    func keys() async -> HealthKeys
    func studio() async -> Set<String>
    func acpWorkers() async -> [HealthACPWorker]
}

public enum HealthCheck {
    public static let defaultBudget: Duration = .seconds(45)
    public static let lateDetail = "시간 안에 확인하지 못했어요"
    static let lateFix = "잠시 후 전체 점검을 다시 실행해 주세요"
    static let notChecked = "설치돼 있어요. 로그인은 확인하지 않아요"
    static let notCheckedFix = "로그인이 안 돼 있으면 요청할 때 오류로 알려 드려요"
    public static let studioMarkers: Set<String> = ["up", "whisper", "ds4", "qwen-python", "qwen-model", "codex-bin", "claude-bin"]
    public static let studioTimedOut = "timeout"
    public static let remoteKey = "remote"
    public static let defaultMachineName = "로컬 모델 컴퓨터"

    public static func run(probes: HealthProbes, budget: Duration = defaultBudget, guest: Bool = DarvisProfile.isGuest,
                           remote: Machine? = MachineRegistry.machine(for: .localModel)) async -> HealthReport {
        let deadline = ContinuousClock.now + budget
        async let settingsRaw = within(deadline) { await probes.settings() }
        async let accessibilityRaw = within(deadline) { await probes.accessibility() }
        async let screenRaw = within(deadline) { await probes.screen() }
        async let microphoneRaw = within(deadline) { await probes.microphone() }
        async let speechRaw = within(deadline) { await probes.speech() }
        async let calendarRaw = within(deadline) { await probes.calendar() }
        async let dialogRaw = within(deadline) { await probes.dialogs() }
        async let loginRaw = within(deadline) { await probes.logins() }
        async let keysRaw = within(deadline) { await probes.keys() }
        async let studioRaw = studioMarkers(probes, skip: remote == nil, deadline: deadline)
        let isThisMac = remote != nil && probes.thisMacIsModelMachine
        let settings = await settingsRaw, logins = await loginRaw, markers = answered(await studioRaw), keys = await keysRaw
        var items = [permission("perm.accessibility", await accessibilityRaw), permission("perm.screen", await screenRaw),
                     permission("perm.microphone", await microphoneRaw),
                     speech(await speechRaw, usesRemote: (!guest || remote != nil) && settings?.speechUsesRemote == true,
                            machine: remote?.name ?? MachineRegistry.fallbackName),
                     calendar(await calendarRaw), dialog(await dialogRaw),
                     login(.codex, logins?.codex), login(.claude, logins?.claude)]
        items.append(settings.map { conversation($0.conversation, codex: logins?.codex, claude: logins?.claude, antigravity: logins?.antigravity, studio: remote == nil ? nil : markers, machine: remote?.name) }
                     ?? late("local", "engine.conversation", "대화 엔진"))
        items += [key(.chatGPT, saved: keys?.chatGPT), key(.grok, saved: keys?.grok)]
        items += (await within(deadline) { await probes.acpWorkers() } ?? []).map(acpRow)
        if let remote {
            items += studio(markers, isThisMac: isThisMac, name: remote.name, host: remote.sshHost).filter { !guest || $0.id != "studio.qwen" }
        }
        return HealthReport(items: items)
    }

    static func answered(_ markers: Set<String>?) -> Set<String>? {
        guard let markers, !(markers.contains(studioTimedOut) && !markers.contains("up")) else { return nil }
        return markers
    }

    private static func studioMarkers(_ probes: HealthProbes, skip: Bool, deadline: ContinuousClock.Instant) async -> Set<String>? {
        guard !skip else { return nil }
        return await within(deadline) { await probes.studio() }
    }

    static func within<T: Sendable>(_ deadline: ContinuousClock.Instant, _ work: @escaping @Sendable () async -> T) async -> T? {
        let box = FirstAnswer<T>()
        return await withCheckedContinuation { continuation in
            box.arm(continuation)
            let worker = Task { box.resume(await work()) }
            box.timer = Task {
                try? await Task.sleep(until: deadline, clock: .continuous)
                if box.resume(nil) { worker.cancel() }
            }
        }
    }

    private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        var timer: Task<Void, Never>? {
            get { lock.withLock { storedTimer } }
            set { lock.withLock { storedTimer = newValue } }
        }
        private var storedTimer: Task<Void, Never>?
        func arm(_ continuation: CheckedContinuation<T?, Never>) { lock.withLock { self.continuation = continuation } }
        @discardableResult func resume(_ value: T?) -> Bool {
            let (waiting, timer): (CheckedContinuation<T?, Never>?, Task<Void, Never>?) = lock.withLock {
                defer { continuation = nil }
                return (continuation, value == nil ? nil : storedTimer)
            }
            guard let waiting else { return false }
            timer?.cancel()
            waiting.resume(returning: value)
            return true
        }
    }

    static func late(_ machine: String, _ id: String, _ title: String) -> HealthItem {
        HealthItem(machine: machine, id: id, title: title, state: .unknown, detail: lateDetail, fix: lateFix)
    }

    private static func local(_ id: String, _ title: String, _ state: HealthState, _ detail: String, _ fix: String? = nil) -> HealthItem {
        HealthItem(machine: "local", id: id, title: title, state: state, detail: detail, fix: state == .ok ? nil : fix)
    }

    private static let permissionNames: [String: (title: String, pane: String)] = [
        "perm.accessibility": ("손쉬운 사용 권한", "손쉬운 사용"), "perm.screen": ("화면 기록 권한", "화면 및 시스템 오디오 녹음"),
        "perm.microphone": ("마이크 권한", "마이크")]

    public static func permission(_ id: String, _ raw: HealthPermission?) -> HealthItem {
        let names = permissionNames[id] ?? (id, "개인정보 보호 및 보안")
        guard let raw else { return late("local", id, names.title) }
        switch raw {
        case .granted: return local(id, names.title, .ok, "켜져 있어요")
        case .notDetermined: return local(id, names.title, .blocked, "아직 켜지 않았어요", "Darvis 설정 → 권한에서 켜 주세요")
        case .denied, .restricted:
            return local(id, names.title, .blocked, "꺼져 있어요", "시스템 설정 → 개인정보 보호 및 보안 → \(names.pane)에서 Darvis를 켜 주세요")
        }
    }

    public static func speech(_ raw: HealthPermission?, usesRemote: Bool, machine: String = MachineRegistry.fallbackName) -> HealthItem {
        let id = "perm.speech", title = "음성 인식 권한"
        guard let raw else { return late("local", id, title) }
        if raw != .granted, usesRemote { return local(id, title, .ok, "\(machine) 받아쓰기를 써서 필요 없어요") }
        switch raw {
        case .granted: return local(id, title, .ok, "켜져 있어요")
        case .notDetermined: return local(id, title, .blocked, "아직 허용하지 않았어요", "처음 말할 때 뜨는 창에서 허용해 주세요")
        case .denied, .restricted:
            return local(id, title, .blocked, "꺼져 있어요", "시스템 설정 → 개인정보 보호 및 보안 → 음성 인식에서 Darvis를 켜 주세요")
        }
    }

    public static func calendar(_ raw: HealthCalendar?) -> HealthItem {
        let id = "perm.calendar", title = "캘린더 권한"
        guard let raw else { return late("local", id, title) }
        switch raw {
        case .fullAccess: return local(id, title, .ok, "일정을 읽을 수 있어요")
        case .notDetermined: return local(id, title, .blocked, "아직 연결하지 않았어요", "설정 → 일반 → 캘린더에서 연결을 눌러 주세요")
        case .writeOnly, .denied, .restricted:
            return local(id, title, .blocked, raw == .writeOnly ? "쓰기만 허용돼 있어요" : "꺼져 있어요",
                         "시스템 설정 → 개인정보 보호 및 보안 → 캘린더에서 Darvis를 전체 접근으로 켜 주세요")
        }
    }

    public static func dialog(_ raw: HealthDialog?) -> HealthItem {
        let id = "dialog.blocking", title = "화면을 막는 확인 창"
        guard let raw else { return late("local", id, title) }
        switch raw {
        case .clear: return local(id, title, .ok, "떠 있는 확인 창이 없어요")
        case .untrusted:
            return local(id, title, .unknown, "손쉬운 사용 권한이 없어 확인 못 했어요", "Darvis 설정 → 권한에서 손쉬운 사용을 켜 주세요")
        case .securityAgent:
            return local(id, title, .blocked, "키체인 암호 창이 떠 있어요", "그 창에 먼저 답해 주세요. Darvis는 남의 창을 누르지 않아요")
        case .app(let name, let dialog):
            let shown = SecretText.containsCredentials(dialog) ? HealthItem.hidden : String(dialog.prefix(60))
            return local(id, title, .blocked, "\(name)에 확인 창이 떠 있어요 (\(shown))",
                         "그 창에 먼저 답해 주세요. Darvis는 남의 창을 누르지 않아요")
        }
    }

    public static func login(_ engine: HealthEngine, _ raw: HealthLogin?) -> HealthItem {
        let id = "engine.\(engine.rawValue).login", title = "\(engine.title) 로그인"
        guard let raw else { return late("local", id, title) }
        switch raw {
        case .installed: return local(id, title, .unknown, notChecked, notCheckedFix)
        case .missing:
            return local(id, title, .blocked, "이 Mac에서 CLI를 찾지 못했어요",
                         "\(engine.title) CLI 설치가 필요해요")
        }
    }

    public static func conversation(_ choice: ModelPreferences.Conversation, codex: HealthLogin?, claude: HealthLogin?,
                                    antigravity: HealthLogin? = nil, studio: Set<String>?,
                                    machine: String? = defaultMachineName) -> HealthItem {
        let id = "engine.conversation", title = "대화 엔진 (\(choice.title))"
        switch choice {
        case .gpt:
            switch codex {
            case .installed?: return local(id, title, .unknown, "Codex로 GPT와 대화해요. 로그인은 확인하지 않아요", notCheckedFix)
            case .missing?: return local(id, title, .blocked, "대화는 Codex CLI가 필요해요", "Codex CLI 설치가 필요해요")
            case nil: return local(id, title, .unknown, "Codex를 확인하지 못했어요", lateFix)
            }
        case .claude:
            let covers = codex == .installed ? " · 지금은 GPT가 대신 답함" : ""
            switch claude {
            case .installed?: return local(id, title, .unknown, "Claude 구독으로 대화해요. 로그인은 확인하지 않아요", notCheckedFix)
            case .missing?: return local(id, title, .blocked, "Claude Code CLI가 필요해요." + covers, "Claude Code CLI 설치가 필요해요")
            case nil: return local(id, title, .unknown, "Claude Code를 확인하지 못했어요", lateFix)
            }
        case .antigravity:
            switch antigravity {
            case .installed?: return local(id, title, .unknown, "Antigravity(agy) 로그인으로 대화해요. 로그인은 확인하지 않아요", notCheckedFix)
            case .missing?: return local(id, title, .blocked, "Antigravity CLI(agy)가 필요해요", "agy 설치와 Google 로그인이 필요해요")
            case nil: return local(id, title, .unknown, "Antigravity(agy)를 확인하지 못했어요", lateFix)
            }
        case .local:
            guard let machine else { return local(id, title, .blocked, "로컬 모델 컴퓨터 없음", "설정 → 컴퓨터에서 추가") }
            guard let studio else { return local(id, title, .unknown, "\(machine) 로컬 모델을 확인하지 못했어요", lateFix) }
            if studio.contains("ds4") { return local(id, title, .ok, "\(machine) 로컬 모델(DS4)이 답해요") }
            return studio.contains("up")
                ? local(id, title, .blocked, "\(machine) 로컬 모델(DS4)이 응답하지 않아요", "\(machine)에서 DS4 서버(:8093)를 켜 주세요")
                : local(id, title, .blocked, "\(machine)에 연결하지 못했어요", "설정 → 컴퓨터의 ssh 주소 · Tailscale · 잠자기 확인")
        }
    }

    public static func key(_ provider: AgentProvider, saved: Bool?) -> HealthItem {
        let id = "engine.key.\(provider.rawValue)", title = "\(provider.title) API 키"
        guard let saved else { return late("local", id, title) }
        return saved ? local(id, title, .ok, "키 저장됨")
            : local(id, title, .unknown, "저장된 키가 없어요", "필요하면 에이전트 연결에서 키를 연결해 주세요")
    }

    public static func studio(_ markers: Set<String>?, isThisMac: Bool, name: String = defaultMachineName,
                              host: String = "") -> [HealthItem] {
        let target = host.isEmpty ? "설정 → 컴퓨터의 ssh" : "ssh \(host)"
        let rows: [(String, String)] = [("studio.ssh", "\(name) 연결"), ("studio.whisper", "\(name) 받아쓰기"), ("studio.ds4", "\(name) 로컬 모델 (DS4)"),
                                        ("studio.qwen", "\(name) Qwen 목소리"), ("studio.codex.login", "\(name) Codex 로그인"),
                                        ("studio.claude.login", "\(name) Claude Code 로그인"), ("studio.permissions", "\(name) 권한")]
        guard let markers = answered(markers) else { return rows.map { late(remoteKey, $0.0, $0.1) } }
        let seen = markers.intersection(studioMarkers)
        func row(_ index: Int, _ state: HealthState, _ detail: String, _ fix: String? = nil) -> HealthItem {
            HealthItem(machine: remoteKey, id: rows[index].0, title: rows[index].1, state: state, detail: detail, fix: state == .ok ? nil : fix)
        }
        guard seen.contains("up") else {
            return [row(0, .blocked, "\(name)에 연결하지 못했어요", "\(target) 연결을 확인해 주세요 (Tailscale, 잠자기)")]
                + rows.indices.dropFirst().map { row($0, .unknown, "\(name)에 연결되지 않아 확인 못 했어요", "\(name) 연결을 먼저 고쳐 주세요") }
        }
        func cli(_ index: Int, _ tool: String) -> HealthItem {
            seen.contains("\(tool)-bin") ? row(index, .unknown, notChecked, notCheckedFix)
                : row(index, .blocked, "\(name)에서 \(tool) CLI를 찾지 못했어요", "\(name)에 \(tool) 설치가 필요해요")
        }
        let qwen: HealthItem
        switch (seen.contains("qwen-python"), seen.contains("qwen-model")) {
        case (true, true): qwen = row(3, .ok, "MLX 파이썬과 Qwen3-TTS 모델이 있어요")
        case (false, true): qwen = row(3, .blocked, "MLX 파이썬이 없어요", "\(name)에 MLX 파이썬을 설치하고 설정 → 컴퓨터에 Python 폴더를 적어 주세요")
        case (true, false): qwen = row(3, .blocked, "Qwen3-TTS 모델이 없어요", "\(name)에서 Qwen3-TTS-12Hz-1.7B-Base-bf16 모델을 받아 주세요")
        case (false, false): qwen = row(3, .blocked, "MLX 파이썬과 Qwen3-TTS 모델이 없어요", "\(name)에 MLX 파이썬과 Qwen3-TTS 모델을 설치해 주세요")
        }
        return [row(0, .ok, isThisMac ? "이 Mac이 바로 그 컴퓨터예요" : "ssh로 연결돼요"),
                seen.contains("whisper") ? row(1, .ok, "받아쓰기 서버가 켜져 있어요")
                    : row(1, .blocked, "받아쓰기 서버가 꺼져 있어요", "\(name)에서 Darvis 받아쓰기 서버를 켜 주세요"),
                seen.contains("ds4") ? row(2, .ok, "DS4가 응답해요") : row(2, .blocked, "DS4가 응답하지 않아요", "\(name)에서 DS4 서버(:8093)를 켜 주세요"),
                qwen,
                cli(4, "codex"),
                cli(5, "claude"),
                isThisMac ? row(6, .ok, "이 Mac이 바로 그 컴퓨터라 위의 권한 줄이 그 컴퓨터의 권한이에요")
                    : row(6, .unknown, "다른 Mac에서는 \(name)의 권한을 읽을 수 없어요", "\(name)에서 darvis --health-check 를 실행해 주세요")]
    }
}
