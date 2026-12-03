import Foundation
import DarvisCore

public final class LivePageStore: @unchecked Sendable, LivePageService {
    public static let fileName = "live-pages.json"
    public static let personalWindow: TimeInterval = 15 * 60
    public static let damagedMessage = "페이지 파일(live-pages.json)이 손상되어 열지 않았어요. 파일을 옮긴 뒤 앱을 다시 시작하세요."

    struct FileState: Codable { var version = 1; var pages: [LivePage]; var personalRecall: Date? }

    public let file: URL
    let board: LivePageBoard
    let memory: OneMemoryPages?
    let now: @Sendable () -> Date
    let zone: TimeZone
    private let writer: RoutineStore.Writer
    private let lock = NSLock()
    private var current: [LivePage] = []
    private var damaged = false
    private var transient: [String: String] = [:]
    private var onScreen: String?
    private var personalRecall = Date.distantPast
    private var lastAttempt: [String: Date] = [:]
    public var onShow: (@Sendable (String) -> Void)? {
        get { lock.withLock { show } }
        set { lock.withLock { show = newValue } }
    }
    private var show: (@Sendable (String) -> Void)?

    public init(directory: URL, board: LivePageBoard = LivePageBoard(), memory: OneMemoryPages? = OneMemoryPages(),
                now: @escaping @Sendable () -> Date = { Date() }, zone: TimeZone = .current, writer: RoutineStore.Writer? = nil) {
        file = directory.appendingPathComponent(Self.fileName)
        self.board = board; self.memory = memory; self.now = now; self.zone = zone
        self.writer = writer ?? { data, url in try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { damaged = true; return }
        let data: Data
        switch StoreFileRead.read(file) {
        case .missing: return
        case .unreadable: damaged = true; return
        case .read(let bytes): data = bytes
        }
        guard data.count <= LivePage.maxPages * LivePage.maxPageBytes + 16_384,
              let decoded = try? JSONDecoder().decode(FileState.self, from: data), decoded.version == 1,
              decoded.pages.count <= LivePage.maxPages, Set(decoded.pages.map(\.id)).count == decoded.pages.count,
              decoded.pages.allSatisfy({ LivePage.validID($0.id) && $0.storedSize <= LivePage.maxPageBytes }) else {
            damaged = true; return
        }
        current = decoded.pages
        if let recall = decoded.personalRecall { personalRecall = recall }
        else { for index in current.indices { Self.markDarvis(&current[index]) } }
    }

    public var isDamaged: Bool { lock.withLock { damaged } }

    public func pages() -> [LivePage] {
        lock.withLock { current.map { page in var page = page; if let note = transient[page.id] { page.saveNote = note }; return page } }
    }

    public func page(_ id: String) -> LivePage? { pages().first { $0.id == id } }

    public func setOnScreen(_ id: String?) { lock.withLock { onScreen = id } }
    public var pageOnScreen: String? { lock.withLock { onScreen } }

    @discardableResult
    func apply<T>(recall: Date? = nil, _ change: (inout [LivePage]) throws -> T) throws -> T {
        defer { Self.announce() }
        return try lock.withLock {
            guard !damaged else { throw LivePageError(Self.damagedMessage) }
            var next = current
            let result = try change(&next)
            guard next.count <= LivePage.maxPages || next.count < current.count else {
                throw LivePageError("페이지는 \(LivePage.maxPages)개까지예요. 안 쓰는 페이지를 지운 뒤 다시 해 주세요.")
            }
            for page in next where page.storedSize > LivePage.maxPageBytes {
                throw LivePageError("'\(page.title.prefix(40))' 페이지가 64KB를 넘어 바꾸지 않았어요.")
            }
            let nextRecall = recall ?? personalRecall
            let data: Data
            do { data = try LivePage.encoder.encode(FileState(pages: next, personalRecall: nextRecall)) } catch { throw LivePageError("페이지를 저장하지 못했어요.") }
            do { try writer(data, file) } catch { throw LivePageError("페이지 파일을 쓰지 못했어요. 바뀐 것은 없어요.") }
            current = next; personalRecall = nextRecall
            return result
        }
    }

    static func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: LivePages.changed, object: nil) }
    }

    private static func index(_ id: String, _ pages: [LivePage]) throws -> Int {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { throw LivePageError("그 페이지를 찾지 못했어요.") }
        return index
    }

    public func open(_ kind: LivePageKind) async throws -> LivePage {
        guard DarvisProfile.allowsEstate("live pages") else { throw LivePageError("이 Darvis에는 페이지가 없어요.") }
        if case .note = kind { throw LivePageError("메모 페이지는 제목과 글로 만들어요.") }
        if let card = kind.cardID, !LivePage.isDarvisCard(card) { throw LivePageError(LivePageBoard.notDarvis(card)) }
        let id: String = try {
            if let existing = lock.withLock({ current.first { $0.kind == kind } }) { return existing.id }
            let stamp = now()
            let page = LivePage(title: LivePageBoard.title(kind), kind: kind, created: stamp, updated: stamp)
            try apply { $0.append(page) }
            return page.id
        }()
        return try await refreshKeeping(id)
    }

    public func openNote(title: String, markdown: String, byDarvis: Bool) throws -> LivePage {
        guard DarvisProfile.allowsEstate("live pages") else { throw LivePageError("이 Darvis에는 페이지가 없어요.") }
        let stamp = now()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return try apply { pages in
            var page = LivePage(title: trimmed.isEmpty ? "메모" : trimmed, kind: .note,
                                blocks: [LiveBlock(key: (byDarvis ? "darvis:" : "alex:") + UUID().uuidString.lowercased(), content: .markdown(markdown),
                                                   edited: !byDarvis, added: !byDarvis)],
                                created: stamp, updated: stamp)
            if abs(stamp.timeIntervalSince(personalRecall)) < Self.personalWindow { Self.markDarvis(&page) }
            pages.append(page)
            return page
        }
    }

    public func notePersonalRecall() throws {
        guard !isDamaged else { return }
        let stamp = now()
        try apply(recall: stamp) { pages in
            for index in pages.indices where abs(pages[index].created.timeIntervalSince(stamp)) < Self.personalWindow { Self.markDarvis(&pages[index]) }
        }
    }

    private static func markDarvis(_ page: inout LivePage) {
        for index in page.blocks.indices where page.blocks[index].key.hasPrefix("darvis:") {
            page.blocks[index].personal = true; page.titlePersonal = true
        }
    }

    public func refresh(_ id: String) async throws -> LivePage { try await refreshKeeping(id) }

    private func refreshKeeping(_ id: String) async throws -> LivePage {
        guard let page = page(id) else { throw LivePageError("그 페이지를 찾지 못했어요.") }
        guard page.kind.isDasks else { return page }
        lock.withLock { lastAttempt[id] = now() }
        let built: Result<(blocks: [LiveBlock], missing: Bool), LivePageError>
        do { built = .success(try await board.build(page.kind, now: now(), zone: zone)) }
        catch let error as LivePageError { built = .failure(error) }
        catch { built = .failure(LivePageError("페이지를 새로 고치지 못했어요.")) }
        let stamp = now()
        try apply { pages in
            let index = try Self.index(id, pages)
            switch built {
            case .success(let fresh) where fresh.missing && pages[index].blocks.contains(where: { !$0.key.hasSuffix(":missing") && !$0.added }):
                pages[index].refreshError = "보드에서 이 카드를 찾지 못했어요."; pages[index].refreshErrorAt = stamp
            case .success(let fresh):
                pages[index].blocks = LivePage.merge(old: pages[index].blocks, fresh: fresh.blocks)
                pages[index].refreshedAt = stamp; pages[index].refreshError = nil; pages[index].refreshErrorAt = nil
                pages[index].updated = stamp
            case .failure(let error):
                pages[index].refreshError = error.message; pages[index].refreshErrorAt = stamp
            }
        }
        return self.page(id)!
    }

    public func tick() async {
        let stamp = now()
        let due = lock.withLock {
            current.filter { page in
                guard page.kind.isDasks, let minutes = page.backgroundMinutes else { return false }
                let last = lastAttempt[page.id] ?? page.refreshedAt ?? .distantPast
                return stamp.timeIntervalSince(last) >= Double(minutes) * 60
            }.map(\.id)
        }
        for id in due { _ = try? await refreshKeeping(id) }
    }

    public func edit(_ id: String, key: String, content: LiveBlockContent) throws -> LivePage {
        try apply { pages in
            let index = try Self.index(id, pages)
            guard pages[index].edit(key: key, content: content) else { throw LivePageError("그 블록을 찾지 못했어요.") }
            pages[index].updated = now()
        }
        return page(id)!
    }

    public func add(_ id: String, content: LiveBlockContent) throws -> LivePage {
        try apply { pages in
            let index = try Self.index(id, pages)
            _ = pages[index].add(content)
            pages[index].updated = now()
        }
        return page(id)!
    }

    public func rename(_ id: String, title: String) throws -> LivePage {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { throw LivePageError("제목은 1–200자로 써 주세요.") }
        try apply { pages in
            let index = try Self.index(id, pages)
            pages[index].title = trimmed; pages[index].titlePersonal = false; pages[index].updated = now()
        }
        return page(id)!
    }

    public func setBackground(_ id: String, minutes: Int?) throws -> LivePage {
        if let minutes, !LivePage.backgroundMinutes.contains(minutes) { throw LivePageError("백그라운드 새로 고침은 15–1440분 사이로 정해 주세요.") }
        try apply { pages in pages[try Self.index(id, pages)].backgroundMinutes = minutes }
        return page(id)!
    }

    public func delete(_ id: String) throws {
        try apply { pages in pages.remove(at: try Self.index(id, pages)) }
    }

    public func insert(_ page: LivePage) throws {
        try apply { pages in
            guard !pages.contains(where: { $0.id == page.id }) else { throw LivePageError("같은 페이지가 이미 있어요.") }
            pages.append(page)
        }
    }

    public func save(_ id: String) async -> String { await saveResult(id).line }

    public func saveResult(_ id: String) async -> OneMemoryPageResult {
        guard let memory else { return .refused("이 Darvis에서는 one-memory에 저장하지 않아요.") }
        guard let page = page(id) else { return .refused("그 페이지를 찾지 못했어요.") }
        do { try apply { _ in } } catch { return .refused("이 Mac의 페이지 파일을 쓰지 못해 저장하지 않았어요. 앱 데이터 폴더의 권한과 디스크 공간을 확인해 주세요.") }
        let source = page.kind.isDasks ? board.board().absoluteString : "darvis://live-page/\(page.id)"
        let result = await memory.save(page, last: page.saved, source: source, mayWrite: { [self] in
            lock.withLock { current.first { $0.id == id }?.personalParts.isEmpty == true }
        })
        switch result.kind {
        case .saved:
            do {
                try apply { pages in
                    let index = try Self.index(id, pages)
                    pages[index].saved = result.saved; pages[index].saveNote = nil
                }
                lock.withLock { transient[id] = nil }
            } catch {
                let note = "one-memory에는 저장됐지만 이 Mac의 기록은 실패했어요. 다음 저장 전에 다시 열어 주세요."
                lock.withLock { transient[id] = note }
                Self.announce()
                return .init(kind: .saved, line: note, saved: result.saved, page: nil)
            }
        case .unconfirmed:
            _ = try? apply { pages in pages[try Self.index(id, pages)].saveNote = result.line }
        default: break
        }
        return result
    }

    public func reopen(record: String, replace: Bool) async -> OneMemoryPageResult {
        guard let memory else { return .refused("이 Darvis에서는 one-memory 페이지를 열지 않아요.") }
        let result = await memory.reopen(record: record)
        guard result.kind == .reopened, let restored = result.page else { return result }
        do {
            let line: String? = try apply { pages in
                if let index = pages.firstIndex(where: { $0.id == restored.id }) {
                    guard replace else { return "이 Mac에 같은 페이지가 있어요. one-memory 저장본으로 이 Mac의 글을 바꾸려면 \"바꿔서 다시 열어\"라고 해 주세요." }
                    pages[index] = restored
                } else if restored.kind.isDasks, pages.contains(where: { $0.kind == restored.kind }) {
                    throw LivePageError("이 Mac에 같은 종류의 페이지가 이미 있어요. 그 페이지를 지운 뒤 다시 열어 주세요.")
                } else {
                    pages.append(restored)
                }
                return nil
            }
            if let line { return .refused(line) }
        } catch let error as LivePageError { return .refused(error.message) }
        catch { return .refused("페이지를 이 Mac에 넣지 못했어요.") }
        lock.withLock { transient[restored.id] = nil; lastAttempt[restored.id] = now() }
        return .init(kind: .reopened, line: result.line, saved: restored.saved, page: page(restored.id))
    }

    public func present(_ id: String) { onShow?(id) }
}
