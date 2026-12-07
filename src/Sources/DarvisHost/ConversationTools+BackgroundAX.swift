import Foundation
import DarvisCore

extension ConversationTools {
    static var backgroundAXDefinitions: [[String: Any]] {
        let app: [String: Any] = ["type": "string", "description": "앱 이름이나 번들 ID. 맨 앞 앱이면 빈 문자열"]
        return [
            tool("set_element_value",
                 "앱의 입력 칸에 손쉬운 사용(AXValue)으로 백그라운드에서 바로 글을 채운다. 창을 앞으로 가져오거나 마우스를 움직이지 않는다. 줄바꿈과 비밀번호 칸은 거부한다.",
                 ["app": app,
                  "role": ["type": "string", "description": "textfield, textarea, searchfield, combobox 같은 역할. 모르면 빈 문자열"],
                  "title": ["type": "string", "description": "입력 칸의 이름(list_elements 기준). index를 쓰면 빈 문자열 가능"],
                  "index": ["type": "integer", "description": "list_elements의 [#번호]. 이름으로 찾으면 -1"],
                  "text": ["type": "string", "description": "입력할 글(한 줄, 제어 문자 제외)"],
                  "diff": ["type": "boolean", "description": "true이면 입력 후 창 요소 변화(diff)를 함께 돌려준다"]]),
            tool("wait_for_element",
                 "앱 창에서 특정 요소나 글자가 나타나거나 활성화될 때까지 백그라운드에서 기다린다(최대 15초). 창을 앞으로 가져오지 않는다.",
                 ["app": app,
                  "title": ["type": "string", "description": "기다릴 요소 이름(부분 일치). 필요 없으면 빈 문자열"],
                  "role": ["type": "string", "description": "button, textfield 등 요소 역할. 상관없으면 빈 문자열"],
                  "text": ["type": "string", "description": "창 안에 나타나길 기다릴 글자(부분 일치). 필요 없으면 빈 문자열"],
                  "enabled": ["type": "string", "enum": ["", "true", "false"], "description": "요소의 활성 상태 조건. 상관없으면 빈 문자열"],
                  "timeout": ["type": "number", "description": "기다릴 최대 시간(초, 0.2–15, 기본 5)"]])
        ]
    }

    static func parseBackgroundAX(_ tool: String, object: [String: Any], invalid: (String) -> Error) throws -> ConversationToolCall {
        func only(_ keys: Set<String>) throws {
            guard Set(object.keys).isSubset(of: keys) else { throw invalid(tool) }
        }
        func text(_ key: String, limit: Int, required: Bool = true) throws -> String {
            let value: String
            if let raw = object[key] {
                guard let str = raw as? String else { throw invalid(tool) }
                value = str
            } else {
                guard !required else { throw invalid(tool) }
                value = ""
            }
            guard value.utf8.count <= limit,
                  value.rangeOfCharacter(from: .controlCharacters) == nil,
                  value.rangeOfCharacter(from: .newlines) == nil,
                  !required || !value.trimmingCharacters(in: .whitespaces).isEmpty else { throw invalid(tool) }
            return value
        }
        func optionalApp() throws -> String? {
            let name = try text("app", limit: 100, required: false).trimmingCharacters(in: .whitespaces)
            guard !name.contains("/") else { throw invalid(tool) }
            return name.isEmpty ? nil : name
        }
        func optionalBool(_ key: String, default fallback: Bool = false) throws -> Bool {
            guard let raw = object[key] else { return fallback }
            guard let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { throw invalid(tool) }
            return num.boolValue
        }
        func optionalIndex() throws -> Int? {
            guard let raw = object["index"] else { return nil }
            guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { throw invalid(tool) }
            let d = num.doubleValue
            guard d.isFinite, d == d.rounded(), d >= -1, d <= 10_000 else { throw invalid(tool) }
            let value = Int(d)
            if value == -1 { return nil }
            return value
        }

        switch tool {
        case "list_elements":
            try only(["app", "diff"])
            let app = try optionalApp()
            let diff = try optionalBool("diff", default: false)
            return .computer(diff ? .listElementsDiff(app: app) : .listElements(app: app))

        case "press_element":
            try only(["app", "role", "title", "index", "diff"])
            let app = try optionalApp()
            let roleRaw = try text("role", limit: 40, required: false).trimmingCharacters(in: .whitespaces)
            let role = roleRaw.isEmpty ? nil : roleRaw
            let index = try optionalIndex()
            let diff = try optionalBool("diff", default: false)
            let titleRaw = try text("title", limit: 200, required: index == nil)
            let title = titleRaw.trimmingCharacters(in: .whitespaces)
            if index == nil && !diff {
                return .computer(.pressElement(app: app, role: role, title: titleRaw))
            }
            return .computer(.pressElementBackground(app: app, index: index, role: role,
                                                     title: title.isEmpty ? nil : title, diff: diff))

        case "open_any_app":
            try only(["name", "background"])
            let name = try text("name", limit: 100).trimmingCharacters(in: .whitespaces)
            guard !name.contains("/") else { throw invalid(tool) }
            let background = try optionalBool("background", default: false)
            return .computer(background ? .openAppBackground(name) : .openApp(name))

        case "set_element_value":
            try only(["app", "role", "title", "index", "text", "diff"])
            let app = try optionalApp()
            let roleRaw = try text("role", limit: 40, required: false).trimmingCharacters(in: .whitespaces)
            let role = roleRaw.isEmpty ? nil : roleRaw
            let titleRaw = try text("title", limit: 200, required: false).trimmingCharacters(in: .whitespaces)
            let index = try optionalIndex()
            let payload = try text("text", limit: 2_000)
            guard !SecretText.containsCredentials(payload) else {
                throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 입력하지 않아요.") // copy:prompt
            }
            let diff = try optionalBool("diff", default: false)
            return .computer(.setElementValue(app: app, index: index, role: role,
                                              title: titleRaw.isEmpty ? nil : titleRaw, text: payload, diff: diff))

        case "wait_for_element":
            try only(["app", "title", "role", "text", "enabled", "timeout"])
            let app = try optionalApp()
            let titleRaw = try text("title", limit: 200, required: false).trimmingCharacters(in: .whitespaces)
            let roleRaw = try text("role", limit: 40, required: false).trimmingCharacters(in: .whitespaces)
            let textRaw = try text("text", limit: 200, required: false).trimmingCharacters(in: .whitespaces)
            let enabledRaw = try text("enabled", limit: 8, required: false).trimmingCharacters(in: .whitespaces).lowercased()
            let enabled: Bool?
            switch enabledRaw {
            case "": enabled = nil
            case "true": enabled = true
            case "false": enabled = false
            default: throw invalid(tool)
            }
            guard !titleRaw.isEmpty || !roleRaw.isEmpty || !textRaw.isEmpty else { throw invalid(tool) }
            let timeout: Double
            if let raw = object["timeout"] {
                guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(),
                      num.doubleValue.isFinite, (0.2...15.0).contains(num.doubleValue) else { throw invalid(tool) }
                timeout = num.doubleValue
            } else {
                timeout = 5.0
            }
            return .computer(.waitForElement(app: app,
                                             text: textRaw.isEmpty ? nil : textRaw,
                                             title: titleRaw.isEmpty ? nil : titleRaw,
                                             role: roleRaw.isEmpty ? nil : roleRaw,
                                             enabled: enabled,
                                             timeoutSeconds: timeout))

        default:
            throw DarvisError.unsupported(unregisteredTool)
        }
    }
}
