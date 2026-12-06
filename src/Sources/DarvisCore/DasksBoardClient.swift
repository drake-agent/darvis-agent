import Foundation
import Security

public actor DasksBoardClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public nonisolated let board: URL
    private let transport: Transport
    private let passphrases: DasksPassphraseStore
    private var session: (id: String, csrf: String)?

    public init(board: URL = DasksBoardClient.savedBoard(), passphrases: DasksPassphraseStore? = nil,
                transport: @escaping Transport = DasksBoardClient.urlSession) {
        self.board = board
        self.transport = transport
        self.passphrases = passphrases ?? .keychain(for: board)
    }

    static func estateAllowed() throws(DasksBoardError) {
        guard DarvisProfile.allowsEstate("dasks board") else { throw .badText("이 Darvis에서는 Dasks 보드를 쓰지 않아요.") }
    }

    func allowed() throws(DasksBoardError) {
        try Self.estateAllowed()
        guard board != DasksRequests.unsetBoard else { throw .badText(DasksRequests.unsetText) }
    }

    public static let boardKey = "darvis.dasks.board"
    public static func savedBoard(_ defaults: UserDefaults = .standard) -> URL {
        if let raw = defaults.string(forKey: boardKey), let url = URL(string: raw), url.scheme == "http" || url.scheme == "https",
           url.host?.isEmpty == false { return url }
        return DasksRequests.unsetBoard
    }

    public static func isConfigured(_ defaults: UserDefaults = .standard) -> Bool { savedBoard(defaults) != DasksRequests.unsetBoard }

    public static let urlSession: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DasksBoardError.offline("no HTTP answer") }
        return (data, http)
    }

    public var hasPassphrase: Bool { passphrases.read() != nil }

    public func turns(answered: Set<String> = []) async throws(DasksBoardError) -> [DasksTurn] {
        try allowed()
        let (data, response) = try await send(DasksRequests.tasks(board))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        let cards: [DasksCard]
        do { cards = try DasksTurns.decodeBoard(data) } catch { throw .offline("보드 답을 읽지 못했어요") }
        let (askData, askResponse) = try await send(DasksRequests.asks(board))
        guard askResponse.statusCode == 200, let asks = try? DasksTurns.decodeAsks(askData) else {
            throw .refused(askResponse.statusCode, "질문 목록을 읽지 못했어요: \(Self.errorText(askData))")
        }
        return DasksTurns.turns(cards, asks: asks, answered: answered)
    }

    public func doingCards() async throws(DasksBoardError) -> [DasksDoingCard] {
        DasksTurns.doingCards(try await cards())
    }

    public func cards() async throws(DasksBoardError) -> [DasksCard] {
        try allowed()
        let (data, response) = try await send(DasksRequests.tasks(board))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        do { return try DasksTurns.decodeBoard(data) } catch { throw .offline("보드 답을 읽지 못했어요") }
    }

    public func questions() async throws(DasksBoardError) -> DasksQuestionsDoc {
        try Self.estateAllowed()
        let (data, response) = try await send(DasksRequests.questions(board))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        do { return try JSONDecoder().decode(DasksQuestionsDoc.self, from: data) } catch { throw .offline("질문 답을 읽지 못했어요") }
    }

    public func card(id: String) async throws(DasksBoardError) -> DasksCardProgress {
        try Self.estateAllowed()
        let (data, response) = try await send(DasksRequests.card(board, id: id))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        return try DasksCardProgress.decode(data, id: id)
    }

    public func liveWindow(card: String) async throws(DasksBoardError) -> DasksLiveWindow {
        try allowed()
        let (data, response) = try await send(DasksRequests.live(board, card: card))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        do { return try JSONDecoder().decode(DasksLiveWindow.self, from: data) }
        catch { throw .offline("실시간 진행 답을 읽지 못했어요") }
    }

    public func quotaSummary() async throws(DasksBoardError) -> DasksQuotaSummary {
        try allowed()
        let (data, response) = try await send(DasksRequests.stats(board))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        do { return try DasksQuotaSummary.decodeStats(data) }
        catch { throw .offline("할당량 답을 읽지 못했어요") }
    }

    public func statusText(app: String?) async throws(DasksBoardError) -> String {
        try allowed()
        let (data, response) = try await send(DasksRequests.status(board, app: app))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        return String(decoding: data, as: UTF8.self)
    }

    public func readyLines(app: String?, limit: Int = 15) async throws(DasksBoardError) -> [String] {
        try allowed()
        let (data, response) = try await send(DasksRequests.ready(board, app: app))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        guard let rows = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["ready"] as? [[String: Any]] else {
            throw .offline("보드 답을 읽지 못했어요")
        }
        return rows.prefix(limit).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let title = String(((row["title"] as? String) ?? "").prefix(120))
            let priority = (row["priority"] as? String).map { " · \($0)" } ?? ""
            return "\(id)\(priority) — \(title)"
        }
    }

    public func login(passphrase: String) async throws(DasksBoardError) {
        try allowed()
        try await logIn(passphrase)
        guard passphrases.save(passphrase) else { throw .badText("키체인에 저장하지 못했어요. 다음 탭에서 다시 물어볼게요.") }
    }

    @discardableResult
    public func forget() -> Bool {
        session = nil
        return passphrases.delete()
    }

    @discardableResult
    public func record(_ tap: DasksTap) async throws(DasksBoardError) -> String {
        try allowed()
        if session == nil {
            guard let saved = passphrases.read() else { throw .notLoggedIn }
            try await logIn(saved)
        }
        for attempt in 0..<2 {
            guard let session else { throw .notLoggedIn }
            let request = try DasksRequests.write(board, tap: tap, session: session.id, csrf: session.csrf)
            let (data, response) = try await send(request)
            switch response.statusCode {
            case 200, 201: return "기록했어요"
            case 401 where attempt == 0:
                self.session = nil
                guard let saved = passphrases.read() else { throw .notLoggedIn }
                try await logIn(saved)
            case 401: self.session = nil; throw .notLoggedIn
            case 409:
                if case .decide(let request, let choice, let comment) = tap, Self.sameDecision(data, card: request.card, choice: choice.rawValue) {
                    guard Self.sameComment(data, sent: comment) else { throw .badText(Self.commentNotRecorded) }
                    return "이미 기록돼 있어요"
                }
                if case .answerAsk(let request, let choice, _) = tap, Self.sameDecision(data, card: request.card, choice: choice) { return "이미 기록돼 있어요" }
                throw .changed(Self.errorText(data))
            default: throw .refused(response.statusCode, Self.errorText(data))
            }
        }
        throw .notLoggedIn
    }

    public func create(_ draft: DasksDraft) async throws(DasksBoardError) -> DasksCreated {
        try allowed()
        if session == nil {
            guard let saved = passphrases.read() else { throw .notLoggedIn }
            try await logIn(saved)
        }
        for attempt in 0..<2 {
            guard let session else { throw .notLoggedIn }
            let (data, response) = try await send(DasksRequests.create(board, draft: draft, session: session.id, csrf: session.csrf))
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let replayed = response.value(forHTTPHeaderField: "X-Dasks-Replayed")?.trimmingCharacters(in: .whitespaces).isEmpty == false
            switch response.statusCode {
            case 401 where attempt == 0:
                self.session = nil
                guard let saved = passphrases.read() else { throw .notLoggedIn }
                try await logIn(saved)
                continue
            case 401: self.session = nil; throw .notLoggedIn
            case 201: if let id = Self.cardID(object?["id"]) { return .created(id) }
            case 200 where replayed: if let id = Self.cardID(object?["id"]) { return .replayed(id) }
            case 202: if let id = Self.cardID((object?["idea"] as? [String: Any])?["id"]) { return .idea(id) }
            default: throw .refused(response.statusCode, Self.errorText(data))
            }
            throw .refused(response.statusCode, "보드 답에 id가 없어요")
        }
        throw .notLoggedIn
    }

    public func goals() async throws(DasksBoardError) -> [DasksGoal] {
        try allowed()
        let (data, response) = try await send(DasksRequests.board(board))
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        do { return try DasksGoal.decode(data) } catch { throw .offline("보드 답을 읽지 못했어요") }
    }

    public func message(card: String, requestID: String, text: String) async throws(DasksBoardError) {
        try allowed()
        if session == nil {
            guard let saved = passphrases.read() else { throw .notLoggedIn }
            try await logIn(saved)
        }
        for attempt in 0..<2 {
            guard let session else { throw .notLoggedIn }
            let request = try DasksRequests.message(board, card: card, requestID: requestID, text: text, session: session.id, csrf: session.csrf)
            let (data, response) = try await send(request)
            switch response.statusCode {
            case 200, 201: return
            case 401 where attempt == 0:
                self.session = nil
                guard let saved = passphrases.read() else { throw .notLoggedIn }
                try await logIn(saved)
            case 401: self.session = nil; throw .notLoggedIn
            default: throw .refused(response.statusCode, Self.errorText(data))
            }
        }
        throw .notLoggedIn
    }

    private func signedSend(_ build: (String, String) throws(DasksBoardError) -> URLRequest) async throws(DasksBoardError) -> (Data, HTTPURLResponse) {
        try allowed()
        if session == nil {
            guard let saved = passphrases.read() else { throw .notLoggedIn }
            try await logIn(saved)
        }
        for attempt in 0..<2 {
            guard let session else { throw .notLoggedIn }
            let request = try build(session.id, session.csrf)
            let (data, response) = try await send(request)
            if response.statusCode == 401 {
                self.session = nil
                guard attempt == 0, let saved = passphrases.read() else { throw .notLoggedIn }
                try await logIn(saved)
                continue
            }
            return (data, response)
        }
        throw .notLoggedIn
    }

    public func captainChat(text: String) async throws(DasksBoardError) {
        let (data, response) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
            try DasksRequests.captainChat(board, text: text, session: sid, csrf: csrf)
        }
        guard response.statusCode == 200 || response.statusCode == 201 else {
            throw .refused(response.statusCode, Self.errorText(data))
        }
    }

    private func taskMeta(card: String) async throws(DasksBoardError) -> (status: String, version: Int?, runID: String?, claimedBy: String?) {
        try allowed()
        let request = try DasksRequests.task(board, card: card)
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw .offline("카드 정보를 읽지 못했어요")
        }
        let status = (obj["status"] as? String) ?? ""
        let version = (obj["version"] as? NSNumber)?.intValue
        let rawRun = (obj["run_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let runID = (rawRun?.isEmpty == false) ? rawRun : nil
        let rawClaim = (obj["claimed_by"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let claimedBy = (rawClaim?.isEmpty == false && rawClaim != "-") ? rawClaim : nil
        return (status, version, runID, claimedBy)
    }

    private static func responseStatus(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["status"] as? String
    }

    private static func errorRule(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["rule"] as? String
    }

    public func steer(_ draft: DasksSteerDraft, requestID: String = UUID().uuidString.lowercased()) async throws(DasksBoardError) -> String {
        switch draft.target {
        case .captain:
            try await captainChat(text: draft.text)
            return "Dasks 선장에게 지시를 보냈어요."
        case .card(let card):
            try await message(card: card, requestID: requestID, text: "Alex (Darvis) 지시: \(draft.text)")
            return "\(card) 카드에 지시 메시지를 등록했어요."
        }
    }

    public func stop(_ draft: DasksStopDraft, requestID: String = UUID().uuidString.lowercased()) async throws(DasksBoardError) -> String {
        let meta = try await taskMeta(card: draft.card)
        let verb = draft.action == .pause ? "일시정지" : "중단"
        let stopMessageID = String("stop-\(requestID)".prefix(64))
        var noticeFailed = false
        do {
            try await message(card: draft.card, requestID: stopMessageID, text: "Alex (Darvis) \(verb): \(draft.reason)")
        } catch {
            noticeFailed = true
        }
        let liveNote = meta.claimedBy != nil ? " (실행 중 워커는 다음 체크에서 펜싱돼 종료돼요)" : ""
        let noticeNote = noticeFailed ? " (단, 카드 알림 메시지 전송은 실패했어요)" : ""
        switch draft.action {
        case .pause:
            let note = "Alex (Darvis) 일시정지: \(draft.reason)"
            var fields: [String: Any] = [
                "status": "blocked-on-user",
                "needs_user": "Alex 보류: \(draft.reason)",
                "note": note
            ]
            if let version = meta.version { fields["expected_version"] = version }
            if let runID = meta.runID { fields["job_end"] = runID }
            let (data, response) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
                try DasksRequests.updateTask(board, card: draft.card, fields: fields, session: sid, csrf: csrf)
            }
            guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
            let actualStatus = Self.responseStatus(data) ?? ""
            guard actualStatus == "blocked-on-user" else {
                throw .changed("\(draft.card) 상태가 그사이 바뀌어 보류되지 않았어요 (현재: \(actualStatus.isEmpty ? "알 수 없음" : actualStatus)).")
            }
            if meta.claimedBy != nil {
                let (relData, relResp) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
                    try DasksRequests.release(board, card: draft.card, note: note, force: true, session: sid, csrf: csrf)
                }
                guard relResp.statusCode == 200 else {
                    throw .refused(relResp.statusCode, "\(draft.card) 상태는 보류로 바뀌었지만 담당 해제에 실패했어요: \(Self.errorText(relData))")
                }
            }
            return "\(draft.card) 카드를 보류(blocked-on-user)로 바꿨어요.\(liveNote)\(noticeNote)"
        case .cancel:
            var fields: [String: Any] = [
                "status": "cancelled",
                "note": "Alex (Darvis) 중단: \(draft.reason)"
            ]
            if let version = meta.version { fields["expected_version"] = version }
            if let runID = meta.runID { fields["job_end"] = runID }
            let (data, response) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
                try DasksRequests.updateTask(board, card: draft.card, fields: fields, session: sid, csrf: csrf)
            }
            guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
            let actualStatus = Self.responseStatus(data) ?? ""
            guard actualStatus == "cancelled" else {
                throw .changed("\(draft.card) 상태가 그사이 바뀌어 취소되지 않았어요 (현재: \(actualStatus.isEmpty ? "알 수 없음" : actualStatus)).")
            }
            return "\(draft.card) 카드를 취소(cancelled)로 바꿨어요.\(liveNote)\(noticeNote)"
        }
    }

    public func reprioritize(_ draft: DasksPriorityDraft, requestID: String = UUID().uuidString.lowercased()) async throws(DasksBoardError) -> String {
        var pausedNote = ""
        if let pauseCard = draft.pauseCard {
            _ = try await taskMeta(card: draft.card)
            let stopDraft = try DasksStopDraft(card: pauseCard, action: "pause", reason: "우선순위 교체(\(draft.card) 먼저)")
            _ = try await stop(stopDraft, requestID: "swap-\(requestID)")
            pausedNote = "\(pauseCard)를 보류하고 "
        }
        func prefixPartial(_ err: DasksBoardError) -> DasksBoardError {
            guard let pauseCard = draft.pauseCard else { return err }
            let detail = "\(pauseCard)는 이미 보류됐지만, \(draft.card) 우선순위 변경에 실패했어요: \(err.message)"
            if case .refused(let code, _) = err { return .refused(code, detail) }
            return .offline(detail)
        }
        var fields: [String: Any] = ["priority": draft.priority.rawValue]
        if let note = draft.note { fields["note"] = "Alex (Darvis) 우선순위 변경: \(note)" }
        if draft.push { fields["push"] = true }
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
                try DasksRequests.updateTask(board, card: draft.card, fields: fields, session: sid, csrf: csrf)
            }
        } catch {
            throw prefixPartial(error)
        }
        if response.statusCode == 200 {
            let pushed = draft.push ? " (맨 앞으로 밀기 완료)" : ""
            return "\(pausedNote)\(draft.card) 우선순위를 \(draft.priority.rawValue)로 바꿨어요\(pushed)."
        }
        if draft.push && response.statusCode == 409 && Self.errorRule(data) == "push" {
            fields.removeValue(forKey: "push")
            let retryData: Data, retryResp: HTTPURLResponse
            do {
                (retryData, retryResp) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
                    try DasksRequests.updateTask(board, card: draft.card, fields: fields, session: sid, csrf: csrf)
                }
            } catch {
                throw prefixPartial(error)
            }
            guard retryResp.statusCode == 200 else { throw prefixPartial(.refused(retryResp.statusCode, Self.errorText(retryData))) }
            return "\(pausedNote)\(draft.card) 우선순위를 \(draft.priority.rawValue)로 바꿨어요 (바로 밀기는 현재 보드 상태에서 건너뜀)."
        }
        throw prefixPartial(.refused(response.statusCode, Self.errorText(data)))
    }

    public func handoff(_ draft: DasksHandoffDraft, requestID: String = UUID().uuidString.lowercased()) async throws(DasksBoardError) -> String {
        let meta = try await taskMeta(card: draft.card)
        let msgID = String("handoff-\(requestID)".prefix(64))
        let reasonText = draft.note.map { " (\($0))" } ?? ""
        _ = try? await message(card: draft.card, requestID: msgID, text: "Alex (Darvis) 머신 핸드오프 -> \(draft.machine)\(reasonText)")
        let note = "Alex (Darvis) 머신 핸드오프 -> \(draft.machine)\(reasonText)"
        var fields: [String: Any] = [
            "hold_machine": draft.machine,
            "note": note
        ]
        if let version = meta.version { fields["expected_version"] = version }
        if let runID = meta.runID { fields["job_end"] = runID }
        let (data, response) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
            try DasksRequests.updateTask(board, card: draft.card, fields: fields, session: sid, csrf: csrf)
        }
        guard response.statusCode == 200 else { throw .refused(response.statusCode, Self.errorText(data)) }
        if meta.claimedBy != nil {
            let (relData, relResp) = try await signedSend { (sid: String, csrf: String) throws(DasksBoardError) -> URLRequest in
                try DasksRequests.release(board, card: draft.card, note: note, force: true, session: sid, csrf: csrf)
            }
            guard relResp.statusCode == 200 else {
                throw .refused(relResp.statusCode, "\(draft.card)의 대상 머신은 \(draft.machine)으로 지정했지만 담당 해제에 실패했어요: \(Self.errorText(relData))")
            }
        }
        return "\(draft.card) 카드를 \(draft.machine)으로 인계했어요 (hold_machine=\(draft.machine)). 해당 머신의 러너가 이어받아 실행해요."
    }

    static func cardID(_ value: Any?) -> String? {
        let id = (value as? String) ?? (value as? NSNumber).map { "\($0)" }
        guard let id, (1...200).contains(id.count), id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        return id
    }

    private func logIn(_ passphrase: String) async throws(DasksBoardError) {
        let (data, response) = try await send(DasksRequests.login(board, passphrase: passphrase))
        guard response.statusCode == 200 else {
            if response.statusCode == 401 { _ = passphrases.delete() }
            throw response.statusCode == 401 ? .badText("비밀번호가 맞지 않아요.") : .refused(response.statusCode, Self.errorText(data))
        }
        let csrf = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["csrf"] as? String
        guard let id = DasksRequests.session(fromSetCookie: response.value(forHTTPHeaderField: "Set-Cookie")), let csrf, !csrf.isEmpty else {
            throw .refused(response.statusCode, "로그인 답에 세션이 없어요")
        }
        session = (id, csrf)
    }

    private func send(_ request: URLRequest) async throws(DasksBoardError) -> (Data, HTTPURLResponse) {
        do { return try await transport(request) }
        catch let error as DasksBoardError { throw error }
        catch { throw .offline(error.localizedDescription) }
    }

    static func errorText(_ data: Data) -> String {
        if let e = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String { return String(e.prefix(200)) }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }

    static let commentNotRecorded = "같은 선택이 이미 보드에 있어서 답은 기록되지 않았어요."

    public static func sameComment(_ data: Data, sent: String?) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let decision = object["decision"] as? [String: Any] else { return false }
        let recorded: String
        switch decision["comment"] {
        case nil: recorded = ""
        case let text as String: recorded = text
        default: return false
        }
        return recorded == (sent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    static func sameDecision(_ data: Data, card: String, choice: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let decision = object["decision"] as? [String: Any] else { return false }
        return decision["card"] as? String == card && decision["choice"] as? String == choice
    }
}

public struct DasksPassphraseStore: Sendable {
    public let read: @Sendable () -> String?
    public let save: @Sendable (String) -> Bool
    public let delete: @Sendable () -> Bool

    public init(read: @escaping @Sendable () -> String?, save: @escaping @Sendable (String) -> Bool, delete: @escaping @Sendable () -> Bool) {
        self.read = read; self.save = save; self.delete = delete
    }

    public static var service: String { DarvisProfile.keychainService("app.darvis.dasks") }

    public static func account(for board: URL) -> String { "board-passphrase " + DasksRequests.origin(board) }

    public static func keychain(for board: URL) -> DasksPassphraseStore {
        let account = account(for: board)
        let items = GenericPasswords(service: service, writes: .mayAsk)
        return DasksPassphraseStore(
        read: {
            let read = items.read(account)
            guard read.outcome == .found, let data = read.data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
            return s
        },
        save: { passphrase in items.save(Data(passphrase.utf8), account: account) == errSecSuccess },
        delete: {
            let status = items.delete(account)
            return status == errSecSuccess || status == errSecItemNotFound
        })
    }

    public static func memory(_ initial: String? = nil) -> DasksPassphraseStore {
        let box = Box(initial)
        return DasksPassphraseStore(read: { box.get() }, save: { box.set($0); return true }, delete: { box.set(nil); return true })
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        init(_ value: String?) { self.value = value }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ v: String?) { lock.lock(); value = v; lock.unlock() }
    }
}
