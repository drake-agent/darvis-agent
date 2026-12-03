import Foundation
import DarvisCore

public struct MacFolderEntry: Sendable, Equatable {
    public var path: String
    public var size: Int64
    public var modified: Date
    public var isFile: Bool
    public init(path: String, size: Int64, modified: Date, isFile: Bool = true) {
        self.path = path; self.size = size; self.modified = modified; self.isFile = isFile
    }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

public struct MacCalendarInfo: Sendable, Equatable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

public struct MacCalendarItem: Sendable, Equatable {
    public var id: String
    public var title: String
    public var start: Date
    public var modified: Date?
    public init(id: String, title: String, start: Date, modified: Date?) {
        self.id = id; self.title = title; self.start = start; self.modified = modified
    }
}

public enum MacPRRead: Sendable, Equatable {
    case open(PRState)
    case closed
    case failed
}

public struct MacCardRow: Sendable, Equatable {
    public var id: String
    public var title: String
    public var status: String
    public var updated: String
    public var actor: String?
    public init(id: String, title: String, status: String, updated: String, actor: String? = nil) {
        self.id = id; self.title = title; self.status = status; self.updated = updated; self.actor = actor
    }

    public static func decode(_ data: Data) -> [MacCardRow]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        guard let list = (object as? [Any]) ?? ((object as? [String: Any])?["tasks"] as? [Any]) else { return nil }
        return list.compactMap { item in
            guard let row = item as? [String: Any], let id = row["id"] as? String, !id.isEmpty else { return nil }
            let actor = ["updated_by", "last_actor", "actor"].lazy.compactMap { row[$0] as? String }.first { !$0.isEmpty }
            return MacCardRow(id: id, title: (row["title_ko"] as? String) ?? (row["title"] as? String) ?? id,
                              status: row["status"] as? String ?? "", updated: row["updated"] as? String ?? "", actor: actor)
        }
    }
}

public struct TriggerSources: Sendable {
    public var folder: @Sendable (String) -> [MacFolderEntry]?
    public var entry: @Sendable (String) -> MacFolderEntry?
    public var calendarAccess: @Sendable () -> Bool
    public var calendars: @Sendable () -> [MacCalendarInfo]
    public var calendarEvents: @Sendable (String, Date, Date) -> [MacCalendarItem]
    public var darvisSavedEvent: @Sendable (String) -> Bool
    public var readPR: @Sendable (String, Int) async -> MacPRRead
    public var readBoard: @Sendable () async -> [MacCardRow]?

    public init(folder: @escaping @Sendable (String) -> [MacFolderEntry]?, entry: @escaping @Sendable (String) -> MacFolderEntry?,
                calendarAccess: @escaping @Sendable () -> Bool, calendars: @escaping @Sendable () -> [MacCalendarInfo],
                calendarEvents: @escaping @Sendable (String, Date, Date) -> [MacCalendarItem], darvisSavedEvent: @escaping @Sendable (String) -> Bool,
                readPR: @escaping @Sendable (String, Int) async -> MacPRRead, readBoard: @escaping @Sendable () async -> [MacCardRow]?) {
        self.folder = folder; self.entry = entry; self.calendarAccess = calendarAccess; self.calendars = calendars
        self.calendarEvents = calendarEvents; self.darvisSavedEvent = darvisSavedEvent; self.readPR = readPR; self.readBoard = readBoard
    }

    public static func folderListing(_ path: String) -> [MacFolderEntry]? {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
              let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        return names.compactMap { fileEntry((path as NSString).appendingPathComponent($0)) }
    }

    public static func fileEntry(_ path: String) -> MacFolderEntry? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]) else { return nil }
        return MacFolderEntry(path: path, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast,
                              isFile: values.isRegularFile ?? false)
    }

    public static func boardRead(board: @escaping @Sendable () -> URL = { DasksBoardClient.savedBoard() },
                                 transport: @escaping DasksBoardClient.Transport = DasksBoardClient.urlSession) -> @Sendable () async -> [MacCardRow]? {
        { @Sendable in
            guard DarvisProfile.allowsEstate("dasks board") else { return nil }
            let url = board()
            guard url != DasksRequests.unsetBoard else { return nil }
            let request = DasksRequests.tasks(url)
            guard request.httpMethod == nil || request.httpMethod == "GET",
                  let answer = try? await transport(request), answer.1.statusCode == 200 else { return nil }
            return MacCardRow.decode(answer.0)
        }
    }

    public static func prRead(run: ChildProcess.Run? = nil) -> @Sendable (String, Int) async -> MacPRRead {
        let run = run ?? { command, timeout in await ChildProcess.executeEstate(command, timeout: timeout) }
        return { repo, number in
            guard let gh = await GitHubCLI.locateGH() else { return .failed }
            guard let state = await GitHubCLI.read(repo: repo, number: number, gh: gh, run: run) else { return .failed }
            return state.isOpen ? .open(state) : .closed
        }
    }
}

public protocol TriggerControlling: Sendable {
    func create(_ source: MacTriggerSource, routine: String) async throws -> MacTrigger
    func triggers() async -> [MacTrigger]
    func pause(_ id: UUID) async throws -> MacTrigger
    func resume(_ id: UUID) async throws -> MacTrigger
    func delete(_ id: UUID) async throws
}

public struct TriggerSnapshot: Sendable {
    public var triggers: [MacTrigger]
    public var log: [MacTriggerLogEntry]
    public var status: [UUID: String]
    public var waiting: [UUID: Int]
    public init(triggers: [MacTrigger], log: [MacTriggerLogEntry], status: [UUID: String], waiting: [UUID: Int]) {
        self.triggers = triggers; self.log = log; self.status = status; self.waiting = waiting
    }
}

public actor EventTriggers: TriggerControlling {
    public static let pollInterval: TimeInterval = 60
    public static let darvisBoardActor = "darvis"
    public static let boardDown = "보드 연결 실패"
    public static let prDown = "PR 읽기 실패 · gh 확인"

    private let scheduler: RoutineScheduler
    private let sources: TriggerSources
    private let now: @Sendable () -> Date
    private let elapsed: @Sendable () -> TimeInterval
    private let home: String
    private let isSensitive: @Sendable (String) -> Bool
    private var cardStatus: [UUID: [String: String]] = [:]
    private var calendarSnapshot: [UUID: (at: Date, elapsed: TimeInterval, changes: [String: Date])] = [:]
    private var fileKeys: [UUID: [String: String]] = [:]
    private var prBaselined: Set<UUID> = []
    private var lastPoll: [UUID: Date] = [:]
    private var status: [UUID: String] = [:]

    public init(scheduler: RoutineScheduler, sources: TriggerSources, now: @escaping @Sendable () -> Date = { Date() },
                home: String = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path,
                isSensitive: @escaping @Sendable (String) -> Bool = SecretText.Strict.trips,
                elapsed: @escaping @Sendable () -> TimeInterval = EventTriggers.monotonic) {
        self.scheduler = scheduler; self.sources = sources; self.now = now; self.home = home; self.isSensitive = isSensitive
        self.elapsed = elapsed
    }

    public static let monotonic: @Sendable () -> TimeInterval = { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }

    public func launch() async {
        let at = now()
        _ = try? await scheduler.applyTriggers { state, _ in state = MacTriggers.launch(state: state, now: at) }
        let (state, _, _) = await scheduler.triggerState()
        cardStatus = [:]; calendarSnapshot = [:]; fileKeys = [:]; prBaselined = []; lastPoll = [:]
        for trigger in state.triggers { await baseline(trigger, starts: false) }
        await pump()
    }

    private func baseline(_ trigger: MacTrigger, starts: Bool) async {
        let at = now()
        var keys: [String] = []
        switch trigger.source {
        case .folder(let path, let glob):
            for entry in (sources.folder(path) ?? []) where entry.isFile && MacTriggers.folderAccepts(entry.name, glob: glob) {
                let key = MacTriggers.fileKey(path: entry.path, size: entry.size, modified: entry.modified)
                keys.append(key); fileKeys[trigger.id, default: [:]][entry.path] = key
            }
        case .calendar(let id, _, let wantsStarts, let changes):
            if changes { calendarSnapshot[trigger.id] = (at, elapsed(), snapshot(sources.calendarEvents(id, at.addingTimeInterval(-86_400), at.addingTimeInterval(60 * 86_400)))) }
            if starts && wantsStarts {
                keys = sources.calendarEvents(id, at.addingTimeInterval(-86_400), at).filter { $0.start <= at }.map(Self.startKey)
            }
        case .ci, .card:
            break
        }
        guard !keys.isEmpty else { return }
        let id = trigger.id, list = keys
        _ = try? await scheduler.applyTriggers { state, _ in state = MacTriggers.baseline(id, keys: list, state: state, now: at) }
    }

    public func folderChanged(_ paths: [String]) async {
        let (state, _, _) = await scheduler.triggerState()
        var events: [MacTriggerEvent] = []
        for trigger in state.triggers where !trigger.ended {
            guard case .folder(let folder, let glob) = trigger.source else { continue }
            for path in Set(paths) where URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path == folder {
                guard let entry = sources.entry(path), entry.isFile, MacTriggers.folderAccepts(entry.name, glob: glob) else { continue }
                let key = MacTriggers.fileKey(path: entry.path, size: entry.size, modified: entry.modified)
                let earlier = fileKeys[trigger.id]?[entry.path]
                fileKeys[trigger.id, default: [:]][entry.path] = key
                events.append(MacTriggerEvent(triggerID: trigger.id, key: key, kind: .file, text: entry.path, replaces: earlier))
            }
        }
        if !events.isEmpty { _ = await offer(events, quietDuplicate: true) }
    }

    public func rescanFolders() async {
        let (state, _, _) = await scheduler.triggerState()
        var paths: [String] = []
        for trigger in state.triggers { if case .folder(let folder, _) = trigger.source { paths += (sources.folder(folder) ?? []).map(\.path) } }
        await folderChanged(paths)
    }

    public func tickCalendar() async {
        let at = now()
        let (state, _, _) = await scheduler.triggerState()
        var events: [MacTriggerEvent] = []
        for trigger in state.triggers where !trigger.ended {
            guard case .calendar(let id, _, true, _) = trigger.source else { continue }
            let from = max(trigger.createdAt, at.addingTimeInterval(-86_400))
            for item in sources.calendarEvents(id, from, at) where item.start <= at && item.start >= from {
                let key = Self.startKey(item)
                guard !MacTriggers.isSeen(trigger.id, key: key, state: state, now: at) else { continue }
                events.append(MacTriggerEvent(triggerID: trigger.id, key: key, kind: .calendarStart(item.start),
                                              text: item.title + " (" + Self.clock(item.start) + ")", isSelf: sources.darvisSavedEvent(item.id)))
            }
        }
        if !events.isEmpty { _ = await offer(events, quietDuplicate: true) }
    }

    public func calendarChanged() async {
        let at = now(), ticks = elapsed()
        let (state, _, _) = await scheduler.triggerState()
        var events: [MacTriggerEvent] = []
        for trigger in state.triggers where !trigger.ended {
            guard case .calendar(let id, _, _, true) = trigger.source else { continue }
            let items = sources.calendarEvents(id, at.addingTimeInterval(-86_400), at.addingTimeInterval(60 * 86_400))
            let current = snapshot(items)
            defer { calendarSnapshot[trigger.id] = (at, ticks, current) }
            guard let previous = calendarSnapshot[trigger.id] else { continue }
            let covered = previous.at.addingTimeInterval(-86_400)...previous.at.addingTimeInterval(60 * 86_400)
            let editedSince = min(previous.at, at.addingTimeInterval(-max(ticks - previous.elapsed, 0)))
            for item in items {
                let lastChange = previous.changes[Self.occurrence(item)]
                let changed = item.modified ?? item.start
                guard lastChange != changed else { continue }
                guard lastChange != nil || covered.contains(item.start) ||
                    (item.modified.map { $0 > editedSince } ?? false) else { continue }
                events.append(MacTriggerEvent(triggerID: trigger.id, key: "change|\(item.id)|\(Self.millis(changed))", kind: .calendarChange,
                                              text: item.title + " (" + Self.day(item.start) + ")", isSelf: sources.darvisSavedEvent(item.id)))
            }
        }
        if !events.isEmpty { _ = await offer(events, quietDuplicate: true) }
    }

    public func poll(force: Bool = false) async {
        let at = now()
        let (state, _, _) = await scheduler.triggerState()
        var board: [MacCardRow]?? = .none
        var events: [MacTriggerEvent] = []
        for trigger in state.triggers where !trigger.ended {
            switch trigger.source {
            case .folder, .calendar: continue
            case .ci, .card: break
            }
            if !force, let last = lastPoll[trigger.id], at.timeIntervalSince(last) < Self.pollInterval { continue }
            lastPoll[trigger.id] = at
            switch trigger.source {
            case .ci(let repo, let number):
                switch await sources.readPR(repo, number) {
                case .failed:
                    status[trigger.id] = Self.prDown
                case .closed:
                    status[trigger.id] = nil
                    let id = trigger.id
                    _ = try? await scheduler.applyTriggers { state, _ in state = MacTriggers.end(id, detail: "PR 닫힘 · 트리거 끝남", state: state, now: at) }
                case .open(let pr):
                    status[trigger.id] = nil
                    let failed = Self.failedChecks(pr, repo: repo)
                    if !prBaselined.contains(trigger.id) {
                        prBaselined.insert(trigger.id)
                        let id = trigger.id, keys = failed.map(\.key)
                        _ = try? await scheduler.applyTriggers { state, _ in state = MacTriggers.baseline(id, keys: keys, state: state, now: at) }
                    } else {
                        events += failed.map { MacTriggerEvent(triggerID: trigger.id, key: $0.key, kind: .checkFailed(head: pr.headRefOid), text: $0.text) }
                    }
                }
            case .card(let match, let target):
                if case .none = board { board = .some(await sources.readBoard()) }
                guard case .some(.some(let rows)) = board else { status[trigger.id] = Self.boardDown; continue }
                status[trigger.id] = nil
                let mine = rows.filter { MacTriggers.cardMatches(match, id: $0.id) }
                let previous = cardStatus[trigger.id]
                cardStatus[trigger.id] = Dictionary(mine.map { ($0.id, $0.status) }, uniquingKeysWith: { _, last in last })
                let entered = mine.filter { $0.status == target }
                guard let previous else {
                    let id = trigger.id, keys = entered.map(Self.cardKey)
                    _ = try? await scheduler.applyTriggers { state, _ in state = MacTriggers.baseline(id, keys: keys, state: state, now: at) }
                    continue
                }
                for row in entered where previous[row.id] != target {
                    events.append(MacTriggerEvent(triggerID: trigger.id, key: Self.cardKey(row), kind: .card(status: target),
                                                  text: row.id + " — " + row.title, isSelf: row.actor == Self.darvisBoardActor))
                }
            case .folder, .calendar:
                break
            }
        }
        if !events.isEmpty { _ = await offer(events, quietDuplicate: true) }
    }

    public func pump() async {
        var tried: Set<String> = []
        while true {
            let (state, _, busy) = await scheduler.triggerState()
            let due = MacTriggers.due(state, now: now()).filter { !tried.contains($0.id) }
            guard let batch = due.first(where: { batch in
                guard let trigger = state.triggers.first(where: { $0.id == batch.triggerID }) else { return true }
                return !busy.contains(trigger.routineID)
            }) else { return }
            tried.insert(batch.id)
            let routineID = state.triggers.first { $0.id == batch.triggerID }?.routineID ?? UUID()
            if await scheduler.startTriggered(batch: batch.id, routineID: routineID) == .storeFailed { return }
        }
    }

    @discardableResult
    public func offer(_ events: [MacTriggerEvent], quietDuplicate: Bool = false) async -> [MacTriggerVerdict] {
        let at = now(), home = self.home, sensitive = isSensitive
        let verdicts = (try? await scheduler.applyTriggers { state, routines -> [MacTriggerVerdict] in
            var out: [MacTriggerVerdict] = []
            for event in events {
                let (verdict, next) = MacTriggers.offer(event, state: state, routines: routines, now: at, quietDuplicate: quietDuplicate,
                                                        home: home, isSensitive: sensitive)
                state = next
                out.append(verdict)
            }
            return out
        }) ?? events.map { _ in .unknown }
        await pump()
        return verdicts
    }

    public func snapshot() async -> TriggerSnapshot {
        let (state, _, _) = await scheduler.triggerState()
        let open = Set(state.inbox.triggers.filter { $0.status == .open }.map(\.id))
        var waiting: [UUID: Int] = [:]
        for batch in state.batches where open.contains(batch.id) { waiting[batch.triggerID, default: 0] += 1 }
        return TriggerSnapshot(triggers: state.triggers, log: state.log, status: status, waiting: waiting)
    }

    static func notFound() -> DarvisError { .unsupported("그런 트리거가 없어요") }

    public func create(_ source: MacTriggerSource, routine target: String) async throws -> MacTrigger {
        let at = now()
        let (state, routines, _) = await scheduler.triggerState()
        guard state.triggers.count < MacTriggers.maxTriggers else {
            throw DarvisError.unsupported("트리거는 \(MacTriggers.maxTriggers)개까지 만들 수 있어요. 안 쓰는 트리거를 지운 뒤 다시 만들어 주세요.") // copy:prompt
        }
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = routines.filter { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
        let matches = byID.isEmpty ? routines.filter { $0.title == name } : byID
        guard matches.count == 1, let routine = matches.first else {
            if matches.isEmpty { throw DarvisError.unsupported("그런 루틴이 없어요. 트리거는 이미 있는 루틴을 돌려요(list_routines로 이름 확인).") } // copy:prompt
            throw DarvisError.unsupported("같은 이름의 루틴이 \(matches.count)개예요. id로 골라 주세요: " + matches.map(\.id.uuidString).joined(separator: ", ")) // copy:prompt
        }
        let checked = try await validate(source)
        if case .folder(let path, let glob) = checked {
            let existing = (sources.folder(path) ?? []).filter { $0.isFile && MacTriggers.folderAccepts($0.name, glob: glob) }.count
            guard existing < MacTriggers.maxSeen - state.inbox.seen.count else {
                throw DarvisError.unsupported("파일이 너무 많은 폴더예요(\(existing)개). 파일이 적은 폴더를 골라 주세요.") // copy:prompt
            }
        }
        let trigger = MacTrigger(source: checked, routineID: routine.id, routineTitle: routine.title, createdAt: at)
        try await scheduler.applyTriggers { state, routines in
            guard state.triggers.count < MacTriggers.maxTriggers else { throw DarvisError.unsupported("트리거는 \(MacTriggers.maxTriggers)개까지 만들 수 있어요.") } // copy:prompt
            guard routines.contains(where: { $0.id == routine.id }) else { throw DarvisError.unsupported("그런 루틴이 없어요") } // copy:prompt
            state = MacTriggers.add(trigger, to: state)
        }
        await baseline(trigger, starts: true)
        if case .ci(let repo, let number) = checked, case .open(let pr) = await sources.readPR(repo, number) {
            prBaselined.insert(trigger.id)
            lastPoll[trigger.id] = at
            let keys = Self.failedChecks(pr, repo: repo).map(\.key), id = trigger.id
            _ = try? await scheduler.applyTriggers { state, _ in state = MacTriggers.baseline(id, keys: keys, state: state, now: at) }
        }
        return trigger
    }

    private func validate(_ source: MacTriggerSource) async throws -> MacTriggerSource {
        switch source {
        case .folder(let raw, let glob):
            let expanded = raw.hasPrefix("~") ? home + raw.dropFirst() : raw
            guard expanded.hasPrefix("/") else { throw DarvisError.unsupported("폴더는 /나 ~/로 시작하는 경로로 알려 주세요.") } // copy:prompt
            let path = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) || sources.folder(path) != nil else {
                throw DarvisError.unsupported("그 폴더가 없어요: \(MacTriggers.abbreviate(path, home: home))") // copy:prompt
            }
            guard sources.folder(path) != nil else { throw DarvisError.unsupported("폴더가 아니에요: \(MacTriggers.abbreviate(path, home: home))") } // copy:prompt
            let pattern = glob?.trimmingCharacters(in: .whitespaces)
            return .folder(path: path, glob: pattern?.isEmpty == false ? pattern : nil)
        case .calendar(let raw, _, let starts, let changes):
            guard sources.calendarAccess() else {
                throw DarvisError.unsupported("캘린더 전체 접근이 아직 허용되지 않았어요. 시스템 설정 → 개인정보 보호 및 보안 → 캘린더에서 Darvis를 허용한 뒤 다시 만들어 주세요.") // copy:prompt
            }
            guard starts || changes else { throw DarvisError.unsupported("일정 시작, 변경 중 하나 이상을 골라 주세요.") } // copy:prompt
            let all = sources.calendars()
            guard let calendar = all.first(where: { $0.id == raw }) ?? all.first(where: { $0.title == raw }) else {
                throw DarvisError.unsupported("그런 캘린더가 없어요. 있는 캘린더: " + (all.isEmpty ? "없음" : all.map(\.title).joined(separator: ", "))) // copy:prompt
            }
            return .calendar(id: calendar.id, name: calendar.title, starts: starts, changes: changes)
        case .ci(let repo, let number):
            let parts = repo.split(separator: "/")
            guard parts.count == 2, number > 0, repo.allSatisfy({ $0.isLetter || $0.isNumber || "-_./".contains($0) }) else {
                throw DarvisError.unsupported("PR은 owner/repo#번호로 알려 주세요(예: example-org/darvis#12).") // copy:prompt
            }
            switch await sources.readPR(repo, number) {
            case .open: return .ci(repo: repo, number: number)
            case .closed: throw DarvisError.unsupported("\(repo)#\(number)는 열린 PR이 아니에요.") // copy:prompt
            case .failed: throw DarvisError.unsupported("\(repo)#\(number) PR을 읽지 못했어요. gh 로그인과 PR 번호를 확인해 주세요.") // copy:prompt
            }
        case .card(let raw, let status):
            let match = raw.trimmingCharacters(in: .whitespaces)
            guard !match.isEmpty, match.count <= 120, !match.contains(where: \.isWhitespace) else {
                throw DarvisError.unsupported("카드 id나 앞부분(예: darvis.)을 알려 주세요.") // copy:prompt
            }
            guard MacTriggers.statuses.contains(status) else {
                throw DarvisError.unsupported("상태는 " + MacTriggers.statuses.joined(separator: ", ") + " 중 하나예요.") // copy:prompt
            }
            return .card(match: match, status: status)
        }
    }

    public func triggers() async -> [MacTrigger] { await scheduler.triggerState().0.triggers }

    public func pause(_ id: UUID) async throws -> MacTrigger {
        let at = now()
        return try await scheduler.applyTriggers { state, _ -> MacTrigger in
            guard state.triggers.contains(where: { $0.id == id }) else { throw Self.notFound() }
            state = MacTriggers.pause(id, state: state, now: at)
            return state.triggers.first { $0.id == id }!
        }
    }

    public func resume(_ id: UUID) async throws -> MacTrigger {
        let at = now()
        return try await scheduler.applyTriggers { state, _ -> MacTrigger in
            guard state.triggers.contains(where: { $0.id == id }) else { throw Self.notFound() }
            state = MacTriggers.resume(id, state: state, now: at)
            return state.triggers.first { $0.id == id }!
        }
    }

    public func delete(_ id: UUID) async throws {
        let at = now()
        try await scheduler.applyTriggers { state, _ in
            guard state.triggers.contains(where: { $0.id == id }) else { throw Self.notFound() }
            state = MacTriggers.remove({ $0.id == id }, state: state, now: at)
        }
        cardStatus[id] = nil; calendarSnapshot[id] = nil; fileKeys[id] = nil; prBaselined.remove(id); lastPoll[id] = nil; status[id] = nil
    }

    static func startKey(_ item: MacCalendarItem) -> String { "start|\(item.id)|\(millis(item.start))" }
    static func occurrence(_ item: MacCalendarItem) -> String { "\(item.id)|\(millis(item.start))" }
    static func cardKey(_ row: MacCardRow) -> String { "card|\(row.id)|\(row.status)|\(row.updated)" }
    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    private func snapshot(_ items: [MacCalendarItem]) -> [String: Date] {
        Dictionary(items.map { (Self.occurrence($0), $0.modified ?? $0.start) }, uniquingKeysWith: { first, _ in first })
    }

    static func failedChecks(_ pr: PRState, repo: String) -> [(key: String, text: String)] {
        var seen: Set<String> = []
        return pr.checks.compactMap { check in
            guard check.isFailed, let conclusion = check.conclusion else { return nil }
            let key = "ci|\(repo)#\(pr.number)|\(pr.headRefOid)|\(check.name)"
            guard seen.insert(key).inserted else { return nil }
            return (key, "\(check.name) (\(conclusion))")
        }
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR"); formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR"); formatter.dateFormat = "M월 d일 HH:mm"
        return formatter.string(from: date)
    }
}

#if os(macOS)
import CoreServices
import EventKit
import AppKit

extension TriggerSources {
    public static var live: TriggerSources {
        TriggerSources(folder: { folderListing($0) }, entry: { fileEntry($0) },
                       calendarAccess: { MacCalendar.hasFullAccess },
                       calendars: {
                           guard MacCalendar.hasFullAccess else { return [] }
                           return MacCalendar.store.calendars(for: .event).map { MacCalendarInfo(id: $0.calendarIdentifier, title: $0.title) }
                       },
                       calendarEvents: { id, from, to in
                           guard MacCalendar.hasFullAccess, let calendar = MacCalendar.store.calendar(withIdentifier: id), from <= to else { return [] }
                           let predicate = MacCalendar.store.predicateForEvents(withStart: from, end: to, calendars: [calendar])
                           return MacCalendar.store.events(matching: predicate).compactMap { event in
                               guard let start = event.startDate, start >= from, start <= to else { return nil }
                               return MacCalendarItem(id: event.eventIdentifier ?? event.calendarItemIdentifier, title: event.title ?? "(제목 없음)",
                                                      start: start, modified: event.lastModifiedDate)
                           }
                       },
                       darvisSavedEvent: { MacCalendar.isDarvisSaved($0) },
                       readPR: prRead(), readBoard: boardRead())
    }
}

#endif
