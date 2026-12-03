import Foundation

public final class CanvasDiagramBoard: @unchecked Sendable {
    public static let shared = CanvasDiagramBoard()
    public static let drawn = "그렸어요." // copy:prompt
    public static let notDrawn = "그리지 않았어요" // copy:prompt
    public static let needsCall = "구조도는 통화 중에만 그릴 수 있어요. 지금은 통화 중이 아니에요." // copy:prompt

    private let lock = NSLock()
    private var current: (call: UUID, diagram: CanvasDiagram?, root: UUID?, began: Date)?
    private var sent: [(request: UUID, call: UUID)] = []
    static let sentLimit = 512
    private var boundStore: TaskStore?
    private var catalog: BotCatalog?
    private var pages: (@Sendable (String) async -> Bool)?

    public init() {}

    public var call: UUID? { lock.withLock { current?.call } }
    public var diagram: CanvasDiagram? { lock.withLock { current?.diagram } }
    public var began: Date? { lock.withLock { current?.began } }
    public var root: UUID? { lock.withLock { current?.root } }
    public var store: TaskStore? { lock.withLock { boundStore } }
    public var bots: BotCatalog? { lock.withLock { catalog } }

    public func bind(_ store: TaskStore, pages: (@Sendable (String) async -> Bool)? = nil) {
        lock.withLock { boundStore = store; self.pages = pages }
    }

    public func setBots(_ catalog: BotCatalog) { lock.withLock { self.catalog = catalog } }

    public func pageExists(_ id: String) async -> Bool {
        guard let pages = lock.withLock({ pages }) else { return true }
        return await pages(id)
    }

    public func author(of turn: TaskRecord) -> CanvasAuthor? {
        guard let bot = turn.botReference, bot.botID != BotCatalog.darvisID else { return .darvis }
        guard let profile = bots?.profile(id: bot.botID) else { return nil }
        return CanvasAuthor(bot: bot, name: SecretText.scrub(profile.name))
    }

    @discardableResult
    public func begin() -> UUID {
        let id = UUID()
        lock.withLock { current = (id, nil, nil, Date()) }
        return id
    }

    public func end() { lock.withLock { current = nil } }

    @discardableResult
    public func noteSent(_ request: UUID) -> UUID? {
        lock.withLock {
            guard let open = current else { return nil }
            sent.append((request, open.call))
            if sent.count > Self.sentLimit { sent.removeFirst(sent.count - Self.sentLimit) }
            return open.call
        }
    }

    public func sender(of request: UUID) -> UUID? {
        lock.withLock { sent.last { $0.request == request }?.call }
    }

    @discardableResult
    public func adopt(root: UUID, saved: CanvasDiagram?, call: UUID) -> UUID? {
        lock.withLock {
            guard let open = current, open.call == call else { return nil }
            if let root = open.root { return root }
            current = (open.call, saved, root, open.began)
            return root
        }
    }

    public func callRoot(in tasks: [TaskRecord], since: Date) -> TaskRecord? {
        guard let call else { return nil }
        guard var current = tasks.filter({ $0.kind == .conversation && $0.createdAt >= since && sender(of: $0.requestID) == call })
            .min(by: { $0.createdAt < $1.createdAt }) else { return nil }
        for _ in 0..<256 {
            guard let parent = current.parentTaskID else { return current }
            guard let next = tasks.first(where: { $0.id == parent }), next.kind == .conversation else { return nil }
            current = next
        }
        return nil
    }

    public func mirror(_ diagram: CanvasDiagram, root: UUID, call: UUID) {
        lock.withLock {
            guard let open = current, open.call == call, open.root == root,
                  (open.diagram?.revision ?? -1) < (diagram.revision ?? 0) else { return }
            current?.diagram = diagram
        }
    }

    public func replace(with diagram: CanvasDiagram?) {
        lock.withLock {
            guard current != nil else { return }
            current?.diagram = diagram.flatMap { $0.refusal == nil ? $0 : nil }
        }
    }

    public func draw(_ diagram: CanvasDiagram) throws {
        try lock.withLock {
            guard current != nil else { throw DarvisError.unsupported(Self.needsCall) }
            if let reason = diagram.refusal { throw DarvisError.unsupported(reason) }
            current?.diagram = diagram
        }
    }

    public func update(_ update: CanvasDiagramUpdate) throws {
        try lock.withLock {
            guard let open = current else { throw DarvisError.unsupported(Self.needsCall) }
            guard let diagram = open.diagram else { throw DarvisError.unsupported("아직 구조도가 없어요. 먼저 draw로 그리세요.") } // copy:prompt
            current?.diagram = try diagram.applying(update)
        }
    }

    public func pin(_ id: String) throws -> CanvasBoxPin {
        try lock.withLock {
            guard let open = current else { throw DarvisError.unsupported("상자는 통화 중에만 고를 수 있어요.") } // copy:prompt
            guard let diagram = open.diagram else { throw DarvisError.unsupported("이 통화에는 구조도가 없어요. 먼저 canvas_diagram으로 그리세요.") } // copy:prompt
            guard let box = diagram.box(id) else { throw DarvisError.unsupported("구조도에 '\(id.prefix(CanvasDiagram.idLimit))' 상자가 없어요.") } // copy:prompt
            return CanvasBoxPin(id: box.id, label: box.label, call: open.call)
        }
    }

    public func refusal(_ pin: CanvasBoxPin) -> String? {
        lock.withLock {
            guard let open = current, open.call == pin.call else { return "상자를 고른 통화가 끝났어요." } // copy:prompt
            guard let box = open.diagram?.box(pin.id), box.label == pin.label else { return "상자 '\(pin.id)'가 바뀌었거나 없어졌어요." } // copy:prompt
            return nil
        }
    }
}
