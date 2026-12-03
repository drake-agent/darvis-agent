import Foundation
import DarvisCore

public struct PlaybookRequest: Sendable, Equatable {
    public var id: String
    public var schedule: String
    public var at: String
    public var weekdays: [Int]
    public var settings: String
    public var replace: Bool
    public init(id: String, schedule: String, at: String, weekdays: [Int], settings: String, replace: Bool) {
        self.id = id; self.schedule = schedule; self.at = at; self.weekdays = weekdays; self.settings = settings; self.replace = replace
    }
}

extension ConversationTools {
    static let playbookNames: Set<String> = ["list_playbooks", "adopt_playbook"]

    static var playbookDefinitions: [[String: Any]] {
        return [
            tool("list_playbooks", "공유 절차서 목록을 본다: id, 이름, 하는 일, 기본 일정, 받는 설정, 채택했는지."),
            tool("adopt_playbook", ConversationPrompting.playbookRule + " 절차서 하나를 루틴으로 채택한다. 이미 채택한 절차서면 거절하고 그 루틴을 알려 준다. 일정이나 설정을 바꾸려면 replace를 true로 한다. 멈추기와 지우기는 루틴 도구로 한다. 돌려받은 한 줄을 그대로 답한다.",
                 ["id": ["type": "string", "description": "절차서 id(list_playbooks에 나온 그대로, 예: morning-brief)"],
                  "schedule": ["type": "string", "enum": ["", "daily", "weekly"], "description": "빈 문자열이면 절차서 기본 일정(replace면 지금 일정 유지)"],
                  "at": ["type": "string", "description": "daily·weekly: HH:mm. 말하지 않았으면 빈 문자열(절차서 기본 시각)"],
                  "weekdays": ["type": "array", "items": ["type": "integer"], "description": "weekly일 때 요일 번호(1 = 일요일, 2 = 월요일 … 7 = 토요일, 평일 = 2–6). 말하지 않았거나 weekly가 아니면 빈 배열"],
                  "settings": ["type": "string", "description": "Alex가 기본과 다르게 원한 것만, 평문 \(Playbook.settingsLimit)자 이하(예: skip: 회의; format: 짧게 다섯 줄). 없으면 빈 문자열(replace면 지금 설정 유지)"],
                  "replace": ["type": "boolean", "description": "이미 채택한 루틴의 일정·설정을 바꿀 때 true"]])
        ]
    }

    static func parsePlaybook(_ tool: String, _ object: [String: Any]) throws -> ConversationToolCall {
        func invalid() -> DarvisError { .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") } // copy:prompt
        func text(_ key: String, limit: Int) throws -> String {
            guard let value = object[key] == nil ? "" : object[key] as? String, value.utf8.count <= limit,
                  value.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n"))) == nil else { throw invalid() }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid() } }
        guard tool == "adopt_playbook" else { try only([]); return .routine(.listPlaybooks) }
        try only(["id", "schedule", "at", "weekdays", "settings", "replace"])
        let weekdays = try (object["weekdays"] as? [Any] ?? []).map { value -> Int in
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 100 else { throw invalid() }
            return number.intValue
        }
        var replace = false
        if let value = object["replace"] {
            guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw invalid() }
            replace = flag.boolValue
        }
        let id = try text("id", limit: 200)
        guard !id.isEmpty else { throw invalid() }
        return .routine(.adoptPlaybook(PlaybookRequest(id: id, schedule: try text("schedule", limit: 16), at: try text("at", limit: 64),
                                                       weekdays: weekdays, settings: try text("settings", limit: 16_000), replace: replace)))
    }

    static func performPlaybook(_ call: RoutineCall, routines: any RoutineControlling, now: Date, zone: TimeZone) async throws -> String {
        func settingsLine(_ routine: Routine) -> String {
            let settings = routine.playbook?.settings ?? ""
            return " · 설정: " + (settings.isEmpty ? "기본대로" : settings) // copy:prompt
        }
        switch call {
        case .adoptPlaybook(let request):
            guard let playbook = PlaybookCatalog.playbook(request.id) else {
                return "그런 절차서가 없어요: \(request.id). list_playbooks로 목록을 보세요." // copy:prompt
            }
            var schedule: RoutineSchedule?
            if !request.schedule.isEmpty {
                var at = request.at, weekdays = request.weekdays
                if case .weekly(let days, let hour, let minute) = playbook.defaultSchedule {
                    if at.isEmpty { at = String(format: "%02d:%02d", hour, minute) }
                    if weekdays.isEmpty { weekdays = days.sorted() }
                }
                let routineRequest = RoutineRequest(title: playbook.title, schedule: request.schedule, at: at, weekdays: weekdays,
                                                    minutes: 0, action: "ask", text: "", project: "", deliver: "")
                schedule = try routineSchedule(routineRequest, now: now, zone: zone)
            }
            switch try await routines.adopt(playbook, schedule: schedule, settings: request.settings.isEmpty ? nil : request.settings,
                                            replace: request.replace) {
            case .created(let routine): return "절차서를 채택했어요: " + routine.summary(in: zone) + settingsLine(routine) // copy:prompt
            case .replaced(let routine): return "절차서 루틴을 바꿨어요: " + routine.summary(in: zone) + settingsLine(routine) // copy:prompt
            case .exists(let routine):
                return "이미 채택한 절차서예요: \(routine.summary(in: zone)) (id \(routine.id.uuidString))\(settingsLine(routine)). " // copy:prompt
                    + "일정이나 설정을 바꾸려면 replace를 true로 다시 호출하세요."
            }
        default:
            let adopted = await routines.routines()
            return limited(PlaybookCatalog.builtIn.map { playbook in
                let settings = playbook.settings.map { "\($0.name)(\($0.meaning))" }.joined(separator: ", ")
                let state = adopted.first { $0.playbook?.id == playbook.id }.map { "채택함(\($0.id.uuidString), \(Routine.whenLine($0.schedule, in: zone)))" } ?? "채택 안 함"
                return "\(playbook.id) · \(playbook.title) · \(playbook.summary) · 기본 일정: \(Routine.whenLine(playbook.defaultSchedule, in: zone)) · 설정: \(settings) · \(state)"
            }.joined(separator: "\n"))
        }
    }
}
