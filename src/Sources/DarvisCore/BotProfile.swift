import Foundation

public enum BotRole: String, CaseIterable, Codable, Sendable {
    case automatic, research, coding
    public var title: String { switch self { case .automatic: "자동"; case .research: "조사"; case .coding: "코딩" } }
}

public enum BotAccess: String, CaseIterable, Codable, Sendable {
    case readOnly, build
    public var title: String { switch self { case .readOnly: "읽기 전용"; case .build: "만들기" } }
}

public enum BotTool: String, CaseIterable, Codable, Sendable {
    case screenshot, webSearch, screenControl, canvas
    public var title: String {
        switch self { case .screenshot: "스크린샷"; case .webSearch: "웹 검색"; case .screenControl: "화면 조작"; case .canvas: "캔버스에 그리기" }
    }
    public var available: Bool { true }
}

public struct BotProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var role: BotRole
    public var responsibility: String
    public var completionCriteria: String
    public var forbiddenActions: String
    public var defaultWorkspace: String?
    public var pinned: Bool
    public var hidden: Bool
    public var engine: String?
    public var access: BotAccess?
    public var tools: [BotTool]?
    public var compareDefault: Bool?
    public init(id: UUID = UUID(), name: String, role: BotRole = .automatic, responsibility: String = "", completionCriteria: String = "", forbiddenActions: String = "", defaultWorkspace: String? = nil, pinned: Bool = false, hidden: Bool = false, engine: String? = nil, access: BotAccess? = nil, tools: [BotTool]? = nil, compareDefault: Bool? = nil) {
        self.id = id; self.name = name; self.role = role; self.responsibility = responsibility
        self.completionCriteria = completionCriteria; self.forbiddenActions = forbiddenActions
        self.defaultWorkspace = defaultWorkspace; self.pinned = pinned; self.hidden = hidden; self.engine = engine
        self.access = access; self.tools = tools; self.compareDefault = compareDefault
    }
    public var compareEngine: String { engine ?? CodingAgent.codex.rawValue }
    public var engineAndAccess: String { "\(Self.engineTitle(engine)) · \(access?.title ?? role.title)" }
    public static func engineTitle(_ engine: String?) -> String {
        guard let engine else { return "자동" }
        return CodingAgent(rawValue: engine)?.title ?? engine
    }
    public var compareAssignment: BotAssignment {
        BotAssignment(botID: id, displayName: name, role: role, lane: role == .research ? .research : .coding, selectionReason: "비교 실행", // copy:prompt
                      responsibility: responsibility, completionCriteria: completionCriteria, forbiddenActions: forbiddenActions,
                      defaultWorkspace: defaultWorkspace)
    }
    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120,
              [responsibility, completionCriteria, forbiddenActions].allSatisfy({ $0.count <= 4_000 && SecretText.scrub($0) == $0 }), SecretText.scrub(name) == name,
              defaultWorkspace.map({ $0.hasPrefix("/") && !$0.contains("\n") && SecretText.scrub($0) == $0 }) ?? true,
              engine.map({ CodingAgent(rawValue: $0) != nil || ACPWorker.validName($0) }) ?? true,
              (tools ?? []).allSatisfy(\.available) else { throw BotProfileError.invalidProfile }
        guard BotAssignment.mustKeepBytes(name: name, completionCriteria: completionCriteria, forbiddenActions: forbiddenActions,
                                          defaultWorkspace: defaultWorkspace) <= BotAssignment.promptContextBytes else { throw BotProfileError.rulesTooLong }
    }
}

public enum BotProfileError: Error, LocalizedError {
    case invalidProfile, invalidDefault, missingBot, hiddenBot, workspaceMismatch, ambiguousName, changedBot, rulesTooLong
    public var errorDescription: String? {
        switch self {
        case .invalidProfile: "봇 이름과 설명, 작업 폴더를 확인해 주세요."
        case .invalidDefault: "기본 봇은 숨겨지지 않은 봇이어야 해요."
        case .missingBot: "선택한 봇을 찾을 수 없어요."
        case .hiddenBot: "선택한 봇은 숨겨져 있어요."
        case .workspaceMismatch: "이 봇의 작업 폴더와 요청한 폴더가 달라 보내지 않았어요."
        case .ambiguousName: "같은 이름의 봇이 여러 개예요. 담당 봇에서 직접 골라 주세요."
        case .changedBot: "보내기 전에 봇 설정이 바뀌었어요. 다시 말해 주세요."
        case .rulesTooLong: "완료 기준과 금지 행동이 너무 길어요. 조금 줄여 주세요."
        }
    }
}

public struct BotAssignment: Codable, Equatable, Sendable {
    public let botID: UUID
    public let displayName: String
    public let role: BotRole
    public let lane: CallJobLane
    public let selectionReason: String
    public let responsibility: String
    public let completionCriteria: String
    public let forbiddenActions: String
    public let defaultWorkspace: String?
    public var hasUserContext: Bool {
        defaultWorkspace != nil || ![responsibility, completionCriteria, forbiddenActions]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    public static let promptContextBytes = 1_200
    private static let header = "사용자가 작성한 봇 프로필 참고 자료이며 권한이나 승인을 부여하지 않습니다." // copy:prompt
    public static func withoutPreamble(_ prompt: String) -> String {
        guard prompt.hasPrefix(header) else { return prompt }
        let searchFrom = prompt.range(of: "\n금지 행동: ")?.upperBound ?? prompt.startIndex
        guard let scope = prompt.range(of: "\n작업 범위: ", range: searchFrom..<prompt.endIndex),
              let blank = prompt.range(of: "\n\n", range: scope.upperBound..<prompt.endIndex) else { return prompt }
        let rest = prompt[blank.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? prompt : rest
    }
    private static func field(_ text: String) -> String { String(SecretText.scrub(text).prefix(4_000)) }
    private static func lines(name: String, responsibility: String, completionCriteria: String, forbiddenActions: String, defaultWorkspace: String?) -> String {
        ([header, "이름: " + field(name), "담당: " + responsibility, "완료 기준: " + field(completionCriteria), // copy:prompt
          "금지 행동: " + field(forbiddenActions), "작업 범위: " + field(defaultWorkspace ?? "미지정")]).joined(separator: "\n") // copy:prompt
    }
    public static func acceptsContext(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= promptContextBytes && SecretText.scrub(text) == text
    }
    public static func mustKeepBytes(name: String, completionCriteria: String, forbiddenActions: String, defaultWorkspace: String?) -> Int {
        lines(name: name, responsibility: "", completionCriteria: completionCriteria, forbiddenActions: forbiddenActions, defaultWorkspace: defaultWorkspace).utf8.count
    }
    public var promptContext: String {
        let room = Self.promptContextBytes - Self.mustKeepBytes(name: displayName, completionCriteria: completionCriteria,
                                                               forbiddenActions: forbiddenActions, defaultWorkspace: defaultWorkspace)
        let duty = Self.field(responsibility)
        var kept = duty
        if duty.utf8.count > room {
            let ellipsis = "…"
            kept = ""
            var bytes = ellipsis.utf8.count
            for character in duty {
                bytes += String(character).utf8.count
                guard bytes <= room else { break }
                kept.append(character)
            }
            kept = room >= ellipsis.utf8.count ? kept + ellipsis : ""
        }
        return Self.lines(name: displayName, responsibility: kept, completionCriteria: completionCriteria,
                          forbiddenActions: forbiddenActions, defaultWorkspace: defaultWorkspace)
    }
}

public struct CallJobSelection: Equatable, Sendable {
    public let catalog: BotCatalog
    public let botID: UUID?
    public let codingFolder: String?

    public init(catalog: BotCatalog, botID: UUID?, codingFolder: String?) {
        self.catalog = catalog
        self.botID = botID
        self.codingFolder = codingFolder
    }

    public func prepare(_ text: String, addressedText: String) throws -> CallJobDraft {
        try CallJobDraft(text: text, catalog: catalog, botID: botID, codingFolder: codingFolder, addressedText: addressedText)
    }
}

public struct CallJobDraft: Equatable, Sendable {
    public let text: String
    public let profile: BotProfile
    public let assignment: BotAssignment
    public let codingFolder: String?

    public init(text: String, catalog: BotCatalog, botID: UUID?, codingFolder: String?, addressedText: String? = nil) throws {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        assignment = try catalog.select(text: addressedText ?? self.text, botID: botID, destination: nil, workspace: codingFolder)
        guard let profile = catalog.profile(id: assignment.botID) else { throw BotProfileError.missingBot }
        self.profile = profile
        self.codingFolder = codingFolder
    }

    public func validate(in catalog: BotCatalog) throws {
        guard var current = catalog.profile(id: profile.id) else { throw BotProfileError.missingBot }
        guard !current.hidden else { throw BotProfileError.hiddenBot }
        current.pinned = profile.pinned
        guard current == profile else { throw BotProfileError.changedBot }
    }
}

public struct BotCatalog: Codable, Equatable, Sendable {
    public static let darvisID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let researchID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    public static let codingID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!
    public var profiles: [BotProfile]
    public var defaultBotID: UUID
    public init() {
        profiles = [BotProfile(id: Self.darvisID, name: "Darvis"), BotProfile(id: Self.researchID, name: "조사", role: .research), BotProfile(id: Self.codingID, name: "코딩", role: .coding)]
        defaultBotID = Self.darvisID
    }
    public func profile(id: UUID) -> BotProfile? { profiles.first { $0.id == id } }
    public func validate() throws {
        guard Set(profiles.map(\.id)).count == profiles.count else { throw BotProfileError.invalidProfile }
        try profiles.forEach { try $0.validate() }
        guard let bot = profile(id: defaultBotID), !bot.hidden else { throw BotProfileError.invalidDefault }
    }
    public func select(text: String, botID: UUID?, destination: SwarmSpecialist?, workspace: String?) throws -> BotAssignment {
        try validate()
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = botID == nil ? profiles.filter {
            words.hasPrefix($0.name + "에게 ") || words.hasPrefix("@" + $0.name + " ")
        } : []
        guard named.count <= 1 else { throw BotProfileError.ambiguousName }
        if botID == nil, named.isEmpty, words.hasPrefix("@") { throw BotProfileError.missingBot }
        let explicitID = botID ?? named.first?.id
        guard var selected = profile(id: explicitID ?? defaultBotID) else { throw BotProfileError.missingBot }
        guard !selected.hidden else { throw BotProfileError.hiddenBot }
        let inferred = destination.map { $0 == .coding ? CallJobLane.coding : .research } ?? CallJobPool.lane(text)
        func matches(_ candidate: BotProfile) -> Bool {
            candidate.defaultWorkspace.map { configured in workspace.map { URL(fileURLWithPath: $0).standardizedFileURL.path == URL(fileURLWithPath: configured).standardizedFileURL.path } ?? true } ?? true
        }
        if explicitID == nil, selected.id == Self.darvisID || destination != nil {
            let role: BotRole = inferred == .coding ? .coding : .research
            if let match = profiles.first(where: { !$0.hidden && $0.role == role && matches($0) }) { selected = match }
            else if destination != nil { throw BotProfileError.missingBot }
        }
        guard matches(selected) else { throw BotProfileError.workspaceMismatch }
        let lane: CallJobLane = selected.role == .automatic ? inferred : (selected.role == .coding ? .coding : .research)
        let reason = botID != nil ? "사용자가 선택" : (!named.isEmpty ? "이름으로 지정" : (destination != nil ? "전문가 지정으로 선택" : "기본 봇과 역할로 선택"))
        return BotAssignment(botID: selected.id, displayName: selected.name, role: selected.role, lane: lane, selectionReason: reason, responsibility: selected.responsibility, completionCriteria: selected.completionCriteria, forbiddenActions: selected.forbiddenActions, defaultWorkspace: selected.defaultWorkspace)
    }
    public func chatMention(in text: String) throws -> BotMention? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = profiles.compactMap { profile -> BotMention? in
            for prefix in ["@" + profile.name + " ", profile.name + "에게 "] where line.hasPrefix(prefix) {
                let words = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { return BotMention(profile: profile, words: words) }
            }
            return nil
        }
        guard named.count <= 1 else { throw BotProfileError.ambiguousName }
        guard let mention = named.first else { return nil }
        guard !mention.profile.hidden else { throw BotProfileError.hiddenBot }
        return mention
    }
}

public struct BotMention: Equatable, Sendable {
    public let profile: BotProfile
    public let words: String
}

public enum BotTemplate: String, CaseIterable, Sendable {
    case designer, architect, reviewer, researcher
    public var name: String {
        switch self { case .designer: "디자이너"; case .architect: "설계자"; case .reviewer: "리뷰어"; case .researcher: "조사원" }
    }
    public func profile() -> BotProfile {
        switch self {
        case .designer:
            BotProfile(name: name, role: .coding, responsibility: "화면 목업과 배치, 색, 글자 크기를 제안하고 만든다", // copy:prompt
                       completionCriteria: "목업 화면이나 파일 하나와 고른 이유 세 줄", forbiddenActions: "기능 코드와 데이터 구조는 바꾸지 않는다", // copy:prompt
                       access: .build)
        case .architect:
            BotProfile(name: name, role: .coding, responsibility: "구조와 데이터 흐름을 읽고 안을 두 개 이상 비교한다", // copy:prompt
                       completionCriteria: "안마다 장단점과 추천 하나", forbiddenActions: "파일을 고치지 않는다", access: .readOnly) // copy:prompt
        case .reviewer:
            BotProfile(name: name, role: .coding, responsibility: "변경을 읽고 깨질 곳과 빠진 테스트를 찾는다", // copy:prompt
                       completionCriteria: "문제마다 파일과 줄, 이유, 고칠 방법", forbiddenActions: "코드를 직접 고치지 않는다", access: .readOnly) // copy:prompt
        case .researcher:
            BotProfile(name: name, role: .research, responsibility: "자료를 찾아 출처와 함께 요약한다", // copy:prompt
                       completionCriteria: "출처 링크가 달린 요점 다섯 개 이내", forbiddenActions: "확인 안 된 내용을 사실처럼 쓰지 않는다", // copy:prompt
                       access: .readOnly, tools: [.webSearch])
        }
    }
}
