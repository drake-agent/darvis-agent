import Foundation
import Observation
import DarvisCore

@MainActor @Observable public final class PhonePairing {
    public private(set) var computers: [PairedComputer] = []
    public private(set) var selectedID: UUID?
    public private(set) var model: DarvisViewModel
    public var isBusy: Bool { operation != nil }
    public var showSettings = false
    public var showGuide = false
    public var showThoughts = false
    public let thoughts = PhoneThoughts()
    public var showPages = false
    public var showBrowser = false
    public let browser = PhoneLiveBrowserModel()
    @ObservationIgnored public var pendingPresentation: (@MainActor () -> Void)?
    public func flushPendingPresentation() {
        guard let next = pendingPresentation else { return }
        pendingPresentation = nil
        next()
    }
    public let pages = PhonePages()
    public let agentPush = PhoneAgentPush()
    public var pushMacs: [PhoneAgentPush.Mac] {
        macs.compactMap { computer in
            (makeClient(computer.endpoint) as? any AgentPushTarget).map { PhoneAgentPush.Mac(key: computer.id, target: $0) }
        }
    }
    public var statusMacs: [MacStatusMac] {
        macs.map { MacStatusMac(id: $0.id, name: $0.name, source: makeClient($0.endpoint) as? any MacStatusSource) }
    }
    public let taskActivity = PhoneTaskActivity()
    public func activityTarget(_ id: UUID) -> (any TaskActivityTarget)? {
        macs.first { $0.id == id }.flatMap { makeClient($0.endpoint) as? any TaskActivityTarget }
    }
    public var error: String?
    public var canChangeComputer: Bool { !isBusy && model.canChangeComputer }
    public var selectedComputer: PairedComputer? { computers.first { $0.id == selectedID } }
    public var agentHub: PairedComputer? { computers.first { $0.isAgentHub == true } }
    public var macs: [PairedComputer] { computers.filter { $0.isAgentHub != true } }
    @ObservationIgnored private let repository: PhonePairingRepository
    @ObservationIgnored private let makeClient: (PairingEndpoint) -> any DarvisClient
    @ObservationIgnored private let makeModel: @MainActor () -> DarvisViewModel
    @ObservationIgnored private var models: [UUID: DarvisViewModel] = [:]
    private var restored = false
    public var needsRestore: Bool { !restored }
    public var mayPublishWidget: Bool { !model.isDemo && !needsRestore }
    private var operation: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored package var thoughtsBase: URL = DarvisProfile.supportDirectory

    public convenience init() {
        self.init(storage: PhonePairingKeychain(), makeClient: { RemoteClient(endpoint: $0) })
    }

    package init(storage: any PhonePairingStorage,
                 makeClient: @escaping (PairingEndpoint) -> any DarvisClient,
                 makeModel: @escaping @MainActor () -> DarvisViewModel = {
                     let model = DarvisViewModel(); model.offersConversationEngines = true; return model
                 }) {
        self.repository = PhonePairingRepository(storage: storage)
        self.makeClient = makeClient; self.makeModel = makeModel
        self.model = makeModel()
    }

    public var voiceRepliesEnabled: Bool {
        get { model.voiceRepliesEnabled }
        set {
            model.voiceRepliesEnabled = newValue
            for session in models.values where session !== model { session.voiceRepliesEnabled = newValue }
        }
    }

    public var speaksOpeningOnly: Bool {
        get { model.speaksOpeningOnly }
        set {
            model.speaksOpeningOnly = newValue
            for session in models.values where session !== model { session.speaksOpeningOnly = newValue }
        }
    }

    public func restore() {
        guard !restored, !isBusy else { return }
        do {
            let saved = try repository.load()
            computers = saved.computers; selectedID = saved.selectedID
            restored = true; error = nil
            activateSelection()
        } catch { self.error = "저장된 컴퓨터 읽기 실패 · iPhone 잠금 해제 필요" }
    }

    @discardableResult public func select(_ id: UUID) -> Bool {
        guard readyToChange(), computers.contains(where: { $0.id == id && $0.isAgentHub != true }) else { return false }
        do {
            try repository.save(PairedComputers(computers: computers, selectedID: id))
            selectedID = id; error = nil
            activateSelection()
            return true
        } catch { self.error = "선택 저장 실패 · 기존 컴퓨터 유지"; return false }
    }

    public func pair(code: String) {
        guard readyToChange() else { return }
        do {
            let endpoint = try PairingEndpoint(pairingCode: code.trimmingCharacters(in: .whitespacesAndNewlines))
            if let same = computers.first(where: { $0.endpoint == endpoint }) { _ = select(same.id); return }
            guard !computers.contains(where: { $0.endpoint.identity == endpoint.identity ||
                ($0.endpoint.host == endpoint.host && $0.endpoint.port == endpoint.port) }) else {
                error = "이미 저장된 연결 · 코드가 바뀌었으면 목록에서 지운 뒤 추가"
                return
            }
            guard computers.count < 32 else { error = "컴퓨터는 32대까지 · 안 쓰는 연결 지우기 필요"; return }
            connect(endpoint)
        }
        catch { self.error = "연결 코드 읽기 실패 · Mac에서 새 코드 복사·스캔" }
    }

    public func cancelPairing() {
        generation += 1; operation?.cancel(); operation = nil
    }

    @discardableResult public func remove(_ id: UUID) -> Bool {
        guard readyToChange(), let old = computers.first(where: { $0.id == id }) else { return false }
        guard models[old.id]?.canChangeComputer != false else { error = "입력 중 · 끝난 뒤 지우기"; return false }
        let remaining = computers.filter { $0.id != id }
        let nextID = selectedID == id ? nil : selectedID
        if let target = makeClient(old.endpoint) as? any AgentPushTarget {
            agentPush.forget(PhoneAgentPush.Mac(key: old.id, target: target))
        }
        do {
            try repository.save(PairedComputers(computers: remaining, selectedID: nextID))
            models.removeValue(forKey: id)?.disconnect()
            computers = remaining; selectedID = nextID; error = nil
            activateSelection()
            PhoneThoughtCache(base: thoughtsBase, computer: old.endpoint.identity).removeAll()
            PhoneTaskCache(base: thoughtsBase, computer: old.endpoint.identity).remove()
            PairedTransport.dropPool(for: old.endpoint)
            RemoteClient.invalidateCachedInfo(for: old.endpoint)
            return true
        } catch { self.error = "연결 지우기 실패 · 기존 목록 유지"; return false }
    }

    private func readyToChange() -> Bool {
        if !restored { restore() }
        guard restored else { return false }
        guard canChangeComputer else { error = "녹음·전송·프롬프트 확인 중 · 끝난 뒤 컴퓨터 바꾸기"; return false }
        return true
    }

    private func attachThoughts() {
        guard let computer = selectedComputer, computer.isAgentHub != true else {
            showThoughts = false; showPages = false
            thoughts.attach(computer: nil, source: nil)
            pages.attach(source: nil)
            return
        }
        thoughts.attach(computer: computer.endpoint.identity, source: makeClient(computer.endpoint) as? any ThoughtSource, base: thoughtsBase)
        pages.attach(source: makeClient(computer.endpoint) as? any PageSource)
    }

    private func activateSelection() {
        defer { attachThoughts() }
        guard let computer = selectedComputer else { model.stopSpeaking(); model = makeModel(); return }
        if let existing = models[computer.id] {
            if model !== existing { model.stopSpeaking() }
            model = existing
            model.refresh()
        } else {
            let session = makeModel()
            session.configure(client: makeClient(computer.endpoint), label: computer.name)
            session.attachTaskCache(PhoneTaskCache(base: thoughtsBase, computer: computer.endpoint.identity))
            session.macStatusMacs = { [weak self] in self?.statusMacs ?? [] }
            models[computer.id] = session
            model.stopSpeaking()
            model = session
        }
    }

    private func connect(_ endpoint: PairingEndpoint) {
        generation += 1
        let attempt = generation
        error = nil
        operation = Task {
            defer { if generation == attempt { operation = nil } }
            do {
                let client = makeClient(endpoint)
                guard let info = try await client.hostInfo() else { throw DarvisError.unpaired }
                try Task.checkCancellation()
                guard attempt == generation else { return }
                guard model.canChangeComputer else { throw DarvisError.invalidRequest }
                let computer = PairedComputer(endpoint: endpoint)
                let next = computers + [computer]
                do { try repository.save(PairedComputers(computers: next, selectedID: computer.id)) }
                catch { self.error = "Mac 연결 저장 실패 · 기존 선택 유지"; return }
                let session = makeModel()
                session.configure(client: client, label: computer.name, projectPath: info.projectPath ?? "")
                session.attachTaskCache(PhoneTaskCache(base: thoughtsBase, computer: computer.endpoint.identity))
                session.macStatusMacs = { [weak self] in self?.statusMacs ?? [] }
                computers = next; selectedID = computer.id
                model.stopSpeaking()
                models[computer.id] = session; model = session
                attachThoughts()
            } catch {
                guard attempt == generation, !Task.isCancelled else { return }
                self.error = "Mac 연결 실패 · 같은 네트워크와 Mac ‘휴대폰 연결’ 확인"
            }
        }
    }
}
