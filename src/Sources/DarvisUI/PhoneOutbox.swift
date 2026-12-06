import Foundation
import DarvisCore

public struct PhoneOutboxItem: Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let followUpTaskID: UUID?
    public let createdAt: Date
    public var held: Bool?
    public var editText: String?
    public var attempted: Bool?
    public var composerMode: ComposerMode?
    public init(id: UUID = UUID(), text: String, followUpTaskID: UUID?, createdAt: Date = Date(),
                composerMode: ComposerMode? = nil) {
        self.id = id; self.text = text; self.followUpTaskID = followUpTaskID; self.createdAt = createdAt
        self.composerMode = composerMode
    }
    func edited(_ words: String) -> PhoneOutboxItem {
        PhoneOutboxItem(id: id, text: words, followUpTaskID: followUpTaskID, createdAt: createdAt, composerMode: composerMode)
    }
}

public struct PhoneOutbox: Sendable {
    public static let maxItems = 20
    public static let maxBytes = 3_000
    let key: String
    private let defaultsName: String?

    public init(endpoint: PairingEndpoint, suiteName: String? = nil) {
        key = "darvis.phone.outbox.\(endpoint.identity.uuidString)"
        defaultsName = suiteName
    }

    private var defaults: UserDefaults { defaultsName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public var items: [PhoneOutboxItem] {
        guard let data = defaults.data(forKey: key) else { return [] }
        do { return try JSONDecoder().decode([PhoneOutboxItem].self, from: data) } catch { return [] }
    }

    @discardableResult public func append(_ item: PhoneOutboxItem) -> Bool {
        var list = items
        guard list.count < Self.maxItems, item.text.utf8.count <= Self.maxBytes else { return false }
        list.append(item)
        return save(list)
    }

    public var first: PhoneOutboxItem? { items.first }

    public func remove(_ id: UUID) { _ = save(items.filter { $0.id != id }) }

    public var isHeld: Bool { items.contains { $0.held == true } }

    @discardableResult public func setHeld(_ id: UUID, _ held: Bool) -> Bool {
        var list = items
        guard let index = list.firstIndex(where: { $0.id == id }), !held || list[index].attempted != true else { return false }
        list[index].held = held ? true : nil
        list[index].editText = nil
        return save(list)
    }

    public func keepEditText(_ id: UUID, _ words: String) {
        var list = items
        guard let index = list.firstIndex(where: { $0.id == id }), list[index].held == true else { return }
        list[index].editText = words
        _ = save(list)
    }

    public func markAttempted(_ id: UUID) -> Bool {
        var list = items
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        if list[index].attempted == true { return true }
        list[index].attempted = true
        return save(list)
    }

    @discardableResult public func saveEdit(_ id: UUID, text: String) -> Bool {
        var list = items
        guard let index = list.firstIndex(where: { $0.id == id }), list[index].attempted != true else { return false }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.utf8.count <= Self.maxBytes else { return false }
        if words.isEmpty { list.remove(at: index) } else { list[index] = list[index].edited(words) }
        return save(list)
    }

    private func save(_ list: [PhoneOutboxItem]) -> Bool {
        guard !list.isEmpty else { defaults.removeObject(forKey: key); return true }
        do { defaults.set(try JSONEncoder().encode(list), forKey: key); return true } catch { return false }
    }
}

extension DarvisViewModel {
    package var outbox: PhoneOutbox? {
        (client as? RemoteClient).map { PhoneOutbox(endpoint: $0.endpoint, suiteName: outboxSuiteName) }
    }

    package var canQueueOffline: Bool { !isDemo && client is RemoteClient }

    package var outboxItems: [PhoneOutboxItem] { _ = outboxRevision; return outbox?.items ?? [] }

    @discardableResult package func holdOutboxLine(_ id: UUID) -> Bool {
        guard id != outboxInFlight, let outbox, outbox.setHeld(id, true) else { return false }
        outboxRevision += 1
        return true
    }

    @discardableResult package func finishOutboxEdit(_ id: UUID, text: String?) -> Bool {
        guard let outbox else { return false }
        let done = text.map { outbox.saveEdit(id, text: $0) } ?? outbox.setHeld(id, false)
        outboxRevision += 1
        if outbox.items.isEmpty, errorMessage?.hasPrefix("Mac 끊김 · 연결되면") == true { errorMessage = nil }
        drainOutbox()
        return done
    }

    package func keepOutboxEditText(_ id: UUID, _ words: String) { outbox?.keepEditText(id, words) }

    package static func outboxNotice(_ count: Int) -> String { "Mac 끊김 · 연결되면 \(count)건 보내기" }

    func queueWhileDisconnected(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isDemo, let outbox,
              outbox.append(PhoneOutboxItem(text: words, followUpTaskID: followUpTaskID, composerMode: composerMode)) else { return false }
        draft = ""
        followUpTaskID = nil
        errorMessage = Self.outboxNotice(outbox.items.count)
        outboxRevision += 1
        return true
    }

    func drainOutbox() {
        let answering = [lastSubmittedTaskID, recentConversationID].contains { id in
            tasks.first { $0.id == id }.map { !$0.status.isTerminal } ?? false
        }
        guard !answering, outboxInFlight == nil, isConnected, !isDemo, !isBusy, !isListening, !showCodexPrompt, !showWorkPlan,
              pendingAttachments.isEmpty, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let outbox, !outbox.isHeld, let item = outbox.first else { return }
        guard outbox.markAttempted(item.id) else { return }
        if errorMessage?.hasPrefix("Mac 끊김 · 연결되면") == true { errorMessage = nil }
        draft = item.text
        followUpTaskID = item.followUpTaskID.flatMap { id in tasks.contains { $0.id == id } ? id : nil }
        send(timingID: UUID(), outboxItem: item)
        if busy == .sending, pendingRequest?.requestID == item.id { outboxInFlight = item.id } else { outbox.remove(item.id) }
        outboxRevision += 1
    }
}
