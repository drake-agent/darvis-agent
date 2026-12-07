import Foundation
import DarvisCore

extension ConversationTools {
    enum RoutineMatch { case none, one(Routine), many([Routine]) }

    static func resolve(_ target: String, in routines: [Routine]) -> RoutineMatch {
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = routines.filter { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
        let matches = byID.isEmpty ? routines.filter { $0.title == name } : byID
        switch matches.count {
        case 0: return .none
        case 1: return .one(matches[0])
        default: return .many(matches)
        }
    }

    static let routineNotFound = "그런 루틴이 없어요"
    public static let iphoneRefusal = "아이폰으로 보내기는 아직 못 해요. 노치나 통화 창으로 알려 드릴게요."

    static func manyLine(_ routines: [Routine]) -> String {
        "같은 이름의 루틴이 \(routines.count)개예요. id로 골라 주세요: " + routines.map { "\($0.id.uuidString) (\($0.summary))" }.joined(separator: "; ")
    }

    static var routineDefinitions: [[String: Any]] {
        let target: [String: Any] = ["type": "string", "description": "루틴 id 또는 정확한 루틴 이름(list_routines에 나온 그대로)"]
        return [
            tool("create_routine", "코딩·프로젝트 일을 정해진 때에 하는 루틴을 만든다(예: 매일 아침 9시 Darvis 셀프테스트 돌리고 알려 줘, 18시에 PR 확인, 30분 뒤 알림). 개인 일정·생활 루틴은 만들지 않는다. 끝이 있는 결과를 끝까지 챙기는 일과 목표 확인은 루틴이 아니라 목표(create_goal)다. 공유 절차서가 있는 일(아침 브리핑, 주간 정리 등 list_playbooks)은 이것 대신 adopt_playbook으로 채택한다. 만든 뒤 돌려받은 한 줄을 그대로 답한다.",
                 ["title": ["type": "string", "description": "짧은 이름(80자 이내), 사용자의 말로"],
                  "schedule": ["type": "string", "enum": ["once", "daily", "weekly", "every"]],
                  "at": ["type": "string", "description": "once: 로컬 시각 2026-10-29T18:00 또는 HH:mm(다음 그 시각). daily·weekly: HH:mm. every: 빈 문자열"],
                  "weekdays": ["type": "array", "items": ["type": "integer"], "description": "weekly일 때 요일 번호(1 = 일요일, 2 = 월요일 … 7 = 토요일). 아니면 빈 배열"],
                  "minutes": ["type": "integer", "description": "every일 때 간격(분, 15–1440). 아니면 0"],
                  "action": ["type": "string", "enum": ["remind", "ask", "agent"], "description": "remind: 글만 알림. ask: 대화 한 턴(질문, PR·웹 확인). agent: 프로젝트 폴더에서 Codex 코딩 에이전트 작업(테스트 돌리기 등)"],
                  "text": ["type": "string", "description": "remind면 알릴 글, ask·agent면 그때 할 요청"],
                  "project": ["type": "string", "description": "agent일 때 허용된 프로젝트 폴더의 절대 경로. 모르면 빈 문자열(허용된 폴더를 알려 준다). 아니면 빈 문자열"],
                  "deliver": ["type": "string", "enum": ["notch", "call", "iphone"], "description": "결과를 알릴 곳. 말이 없으면 notch"]]),
            tool("list_routines", "만든 루틴 목록과 다음 실행 시각을 본다."),
            tool("pause_routine", "루틴을 일시정지한다. 실행 중인 것은 끝까지 간다.", ["routine": target]),
            tool("resume_routine", "일시정지한 루틴을 다시 켠다. 멈춰 있던 동안의 실행은 하지 않는다.", ["routine": target]),
            tool("delete_routine", "루틴을 지운다. 실행 전에 사용자 확인을 받는다.", ["routine": target])
        ] + playbookDefinitions
    }

    static func parseRoutine(_ tool: String, _ object: [String: Any]) throws -> ConversationToolCall {
        if playbookNames.contains(tool) { return try parsePlaybook(tool, object) }
        func invalid() -> DarvisError { .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") }
        func text(_ key: String, limit: Int, required: Bool = true) throws -> String {
            guard let value = object[key] as? String ?? (required ? nil : ""), value.utf8.count <= limit,
                  value.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n"))) == nil else { throw invalid() }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid() } }
        func integer(_ value: Any?) throws -> Int {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 100_000 else { throw invalid() }
            return number.intValue
        }
        switch tool {
        case "create_routine":
            try only(["title", "schedule", "at", "weekdays", "minutes", "action", "text", "project", "deliver"])
            let weekdays = try (object["weekdays"] as? [Any] ?? []).map(integer)
            let minutes = object["minutes"] == nil ? 0 : try integer(object["minutes"])
            return .routine(.create(RoutineRequest(title: try text("title", limit: 800), schedule: try text("schedule", limit: 16),
                                                   at: try text("at", limit: 64, required: false), weekdays: weekdays, minutes: minutes,
                                                   action: try text("action", limit: 16), text: try text("text", limit: 8_000),
                                                   project: try text("project", limit: 4_096, required: false),
                                                   deliver: try text("deliver", limit: 16, required: false))))
        case "list_routines":
            try only([]); return .routine(.list)
        default:
            try only(["routine"])
            let target = try text("routine", limit: 400)
            guard !target.isEmpty else { throw invalid() }
            switch tool {
            case "pause_routine": return .routine(.pause(target))
            case "resume_routine": return .routine(.resume(target))
            default: return .routine(.delete(target))
            }
        }
    }

    static func routineSchedule(_ request: RoutineRequest, now: Date, zone: TimeZone) throws -> RoutineSchedule {
        func clock(_ text: String) -> (Int, Int)? {
            let parts = text.split(separator: ":")
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]), parts[1].count == 2,
                  (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            return (hour, minute)
        }
        let badTime = DarvisError.unsupported("시각을 알아보지 못했어요. HH:mm(예: 09:00)이나 2026-10-29T18:00으로 써 주세요.") // copy:prompt
        switch request.schedule {
        case "once":
            if let (hour, minute) = clock(request.at) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                guard let date = calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime) else { throw badTime }
                return .once(date)
            }
            guard let date = MacPresence.parseDate(request.at, timeZone: zone) else { throw badTime }
            guard date > now else { throw DarvisError.unsupported("지난 시각에는 한 번짜리 루틴을 만들 수 없어요.") } // copy:prompt
            guard date.timeIntervalSince(now) <= 2 * 366 * 86_400 else { throw DarvisError.unsupported("2년 안의 시각으로 정해 주세요.") } // copy:prompt
            return .once(date)
        case "daily":
            guard let (hour, minute) = clock(request.at) else { throw badTime }
            return .daily(hour: hour, minute: minute)
        case "weekly":
            guard let (hour, minute) = clock(request.at) else { throw badTime }
            return .weekly(weekdays: Set(request.weekdays), hour: hour, minute: minute)
        case "every":
            return .every(minutes: request.minutes)
        default:
            throw DarvisError.unsupported("반복 방식은 once, daily, weekly, every 중 하나예요.") // copy:prompt
        }
    }

    static func performRoutine(_ call: RoutineCall, routines: any RoutineControlling,
                               now: Date = Date(), zone: TimeZone = .current) async throws -> String {
        switch call {
        case .create(let request):
            switch request.deliver {
            case "iphone": return iphoneRefusal
            case "", "notch", "call": break
            default: throw DarvisError.unsupported("알릴 곳은 notch(노치)나 call(통화 창)이에요.") // copy:prompt
            }
            let title = request.title
            guard !title.isEmpty, title.count <= Routine.titleLimit else { throw DarvisError.unsupported("루틴 이름은 1–\(Routine.titleLimit)자로 써 주세요.") } // copy:prompt
            guard !request.text.isEmpty, request.text.count <= Routine.textLimit else {
                throw DarvisError.unsupported("할 일(text)은 1–\(Routine.textLimit)자로 써 주세요.") // copy:prompt
            }
            let schedule = try routineSchedule(request, now: now, zone: zone)
            let action: RoutineAction
            switch request.action {
            case "remind": action = .remind(text: request.text)
            case "ask": action = .ask(prompt: request.text)
            case "agent":
                let allowed = await routines.allowedProjects()
                guard !request.project.isEmpty else {
                    throw DarvisError.unsupported(allowed.isEmpty ? "코딩 작업을 할 프로젝트 폴더가 없어요. 설정 → 연결에서 폴더를 먼저 골라 주세요." // copy:prompt
                                                  : "어느 프로젝트에서 할지 알려 주세요. 허용된 폴더: " + allowed.joined(separator: ", "))
                }
                action = .agent(prompt: request.text, projectPath: request.project)
            default: throw DarvisError.unsupported("할 일 종류는 remind, ask, agent 중 하나예요.") // copy:prompt
            }
            let routine = try await routines.create(title: title, schedule: schedule, action: action,
                                                    delivery: request.deliver == "call" ? .callWindow : .notch)
            return routine.summary(in: zone)
        case .list:
            let all = await routines.routines()
            guard !all.isEmpty else { return "루틴이 없어요." }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ko_KR"); formatter.timeZone = zone; formatter.dateFormat = "M월 d일 HH:mm"
            return limited(all.map { routine in
                let state = routine.paused ? "일시정지" : routine.nextFire.map { "다음 " + formatter.string(from: $0) } ?? "끝남"
                return "\(routine.id.uuidString) · \(routine.summary(in: zone)) · \(state)"
            }.joined(separator: "\n"))
        case .pause(let target), .resume(let target):
            switch resolve(target, in: await routines.routines()) {
            case .none: return routineNotFound
            case .many(let matches): return manyLine(matches)
            case .one(let routine):
                if case .pause = call { return "일시정지했어요: " + (try await routines.pause(routine.id)).summary(in: zone) }
                return "다시 켰어요: " + (try await routines.resume(routine.id)).summary(in: zone)
            }
        case .delete(let target):
            return try await deleteRoutine(target, routines: routines, confirm: nil, window: 0, zone: zone)
        case .listPlaybooks, .adoptPlaybook:
            return try await performPlaybook(call, routines: routines, now: now, zone: zone)
        }
    }

    static func deleteRoutine(_ target: String, routines: any RoutineControlling, confirm: Confirm?, window: TimeInterval,
                              now: Date = Date(), zone: TimeZone = .current) async throws -> String {
        let routine: Routine
        switch resolve(target, in: await routines.routines()) {
        case .none: return routineNotFound
        case .many(let matches): return manyLine(matches)
        case .one(let match): routine = match
        }
        var approval = CodexApprovalRequest(kind: .browser, command: "루틴 지우기: \(routine.summary(in: zone))", cwd: "Darvis 루틴",
                                            reason: "Darvis 대화에서 요청한 동작이에요.", expiresAt: now.addingTimeInterval(window))
        approval.irreversible = irreversibleTool(.routine(.delete(target)))
        guard let confirm else {
            noConfirmer(approval)
            throw DarvisError.unsupported("화면에서 확인을 받을 수 없어 지우지 않았어요.") // copy:prompt
        }
        try approval.validate()
        switch try await confirm(approval) {
        case .declined: return declined
        case .expired: return expired
        case .stopped: return stopped
        case .accepted: try Task.checkCancellation()
        }
        do { try await routines.delete(routine.id) }
        catch { if await routines.routines().contains(where: { $0.id == routine.id }) { throw error }; return routineNotFound }
        return "지웠어요: " + routine.summary(in: zone)
    }
}
