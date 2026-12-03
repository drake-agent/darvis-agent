import AppKit
import ApplicationServices
import DarvisCore

public enum NativeAppAccess {
    public static var isTrusted: Bool { AXIsProcessTrusted() }
    public static let guidance = "이 Mac에서 Darvis의 손쉬운 사용 권한이 필요해요. Darvis 설정 → 권한 → 손쉬운 사용에서 권한을 켜 주세요."
    @MainActor public static func openSettings() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor enum NativeAppController {
    private static var active = false

    static func openDocument(at file: URL, expected: String, gate: AppLaunchGate) async throws {
        guard NativeAppAccess.isTrusted else { throw DarvisError.unsupported(NativeAppAccess.guidance) }
        guard !active else { throw DarvisError.unsupported("다른 앱 조작 진행 중 · 끝난 뒤 다시") }
        active = true; defer { active = false }
        guard file.isFileURL, !expected.isEmpty,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LaunchableApp.textEdit.bundleID) else { throw DarvisError.invalidRequest }
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            guard gate.step({
                NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: configuration) { app, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let app { continuation.resume(returning: app) }
                    else { continuation.resume(throwing: DarvisError.transport("문서 연 앱 확인 실패")) }
                }
            }) else { continuation.resume(throwing: cancelled); return }
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        for _ in 0..<40 {
            try check(app, target: .textEdit, gate: gate)
            try Task.checkCancellation()
            let matching = windows(root).filter { window in
                guard let value = string(window, kAXDocumentAttribute), let url = URL(string: value) else { return false }
                return url.standardizedFileURL == file.standardizedFileURL
            }
            if matching.count == 1 {
                let areas = textAreas(matching[0])
                if areas.count == 1, string(areas[0], kAXValueAttribute) == expected { return }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DarvisError.transport("파일 저장됨 · TextEdit 표시 확인 실패 · 같은 파일 유지")
    }

    static func perform(_ command: AppControlCommand, gate: AppLaunchGate) async throws -> String {
        guard NativeAppAccess.isTrusted else { throw DarvisError.unsupported(NativeAppAccess.guidance) }
        guard !active else { throw DarvisError.unsupported("다른 앱 조작이 진행 중이에요. 끝난 뒤 다시 요청해 주세요.") } // copy:prompt
        active = true
        defer { active = false }
        guard let target = command.app, [.calculator, .textEdit].contains(target) else { throw DarvisError.invalidRequest }
        let app = try await open(target, gate: gate)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        try check(app, target: target, gate: gate)
        switch command.operation {
        case .calculate:
            guard target == .calculator, let expression = command.payload,
                  let expected = try CalculationCommand.parse(expression + " 계산해 줘") else { throw DarvisError.invalidRequest }
            let window = try await waitForWindow(root, app: app, target: target, gate: gate)
            let parts = expression.split(separator: " ").map(String.init)
            guard parts.count == 3 else { throw DarvisError.invalidRequest }
            let operations = ["+": ["+", "add", "더하기"], "-": ["−", "-", "subtract", "빼기"],
                              "*": ["×", "multiply", "곱하기"], "/": ["÷", "divide", "나누기"]]
            guard let operation = operations[parts[1]] else { throw DarvisError.invalidRequest }
            let clear = ["AC", "all clear", "모두 지우기", "clear", "C", "지우기"]
            var keys: [[String]] = [clear, clear]
            for character in parts[0] { keys.append(character == "." ? [".", "decimal", "소수점"] : [String(character)]) }
            keys.append(operation)
            for character in parts[2] { keys.append(character == "." ? [".", "decimal", "소수점"] : [String(character)]) }
            keys.append(["=", "equals", "equal", "등호", "결과"])
            for key in keys { _ = try button(key, in: window) }
            for (index, key) in keys.enumerated() {
                try check(app, target: target, gate: gate)
                try press(try button(key, in: window), gate: gate)
                try await Task.sleep(for: .milliseconds(60))
                if index == 1 {
                    var reset = false
                    for _ in 0..<30 {
                        try check(app, target: target, gate: gate)
                        if calculatorValues(window).contains(where: { equivalentNumber($0, "0") }) { reset = true; break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard reset else { throw DarvisError.transport("계산기 초기화를 확인하지 못해 숫자를 입력하지 않았어요. Mac의 계산기를 확인해 주세요.") } // copy:prompt
                }
            }
            for _ in 0..<30 {
                try check(app, target: target, gate: gate)
                if calculatorValues(window).contains(where: { equivalentNumber($0, expected.value) }) {
                    return "\(expression) = \(expected.value)\n\nCalculator 버튼을 눌러 계산하고 화면의 결과를 확인했어요."
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw DarvisError.transport("계산기 버튼을 눌렀지만 표시 결과를 확인하지 못했어요. 다시 실행하기 전에 Mac의 계산기 화면을 확인해 주세요.") // copy:prompt
        case .newDocument, .writeText:
            guard target == .textEdit else { throw DarvisError.invalidRequest }
            let newDocument = try await waitForMenuItem("n", in: root, app: app, target: target, gate: gate)
            let before = windows(root)
            try press(newDocument, gate: gate)
            var created: AXUIElement?
            for _ in 0..<30 {
                try check(app, target: target, gate: gate)
                let added = windows(root).filter { candidate in !before.contains(where: { CFEqual($0, candidate) }) }
                if added.count == 1, !textAreas(added[0]).isEmpty { created = added[0]; break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let created else { throw DarvisError.transport("새 문서를 확인하지 못해 입력하지 않았어요. TextEdit의 파일 선택창이나 대화상자를 확인해 주세요.") } // copy:prompt
            guard command.operation == .writeText else { return "TextEdit의 새 문서 메뉴를 선택하고 빈 문서가 열린 것을 확인했어요." }
            guard let payload = command.payload else { throw DarvisError.invalidRequest }
            let areas = textAreas(created)
            guard areas.count == 1, string(areas[0], kAXValueAttribute) == "" else {
                throw DarvisError.transport("새 문서의 빈 입력란을 확인하지 못해 입력하지 않았어요.") // copy:prompt
            }
            try check(app, target: target, gate: gate)
            var outcome = AXError.failure
            guard gate.step({ outcome = AXUIElementSetAttributeValue(areas[0], kAXValueAttribute as CFString, payload as CFString) }) else { throw cancelled }
            guard outcome == .success else { throw DarvisError.transport("새 문서를 열었지만 글 입력을 완료하지 못했어요. Mac에서 문서를 확인해 주세요.") } // copy:prompt
            for _ in 0..<20 {
                try check(app, target: target, gate: gate)
                if string(areas[0], kAXValueAttribute) == payload {
                    return "TextEdit의 새 문서에 입력하고 글이 일치하는 것을 확인했어요. 파일로 저장하지는 않았어요.\n\n" + payload
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw DarvisError.transport("새 문서에 입력을 요청했지만 글이 일치하는지 확인하지 못했어요. 다시 실행하기 전에 Mac에서 확인해 주세요.") // copy:prompt
        case .selectAll:
            guard target == .textEdit else { throw DarvisError.invalidRequest }
            let window = try await waitForWindow(root, app: app, target: target, gate: gate)
            let areas = textAreas(window)
            guard areas.count == 1, let value = string(areas[0], kAXValueAttribute), !value.isEmpty,
                  let focused = attribute(root, kAXFocusedUIElementAttribute), CFEqual(focused, areas[0]) else {
                throw DarvisError.unsupported("TextEdit 문서의 글 입력란을 먼저 선택해 주세요.") // copy:prompt
            }
            try press(try menuItem("a", in: root), gate: gate)
            for _ in 0..<20 {
                try check(app, target: target, gate: gate)
                if let selected = attribute(areas[0], kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID() {
                    var range = CFRange()
                    if AXValueGetValue(unsafeBitCast(selected, to: AXValue.self), .cfRange, &range),
                       range.location == 0, range.length == value.utf16.count {
                        return "TextEdit의 모두 선택 메뉴를 실행하고 선택 범위를 확인했어요. 글은 바꾸지 않았어요."
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw DarvisError.transport("모두 선택을 요청했지만 선택 범위를 확인하지 못했어요.") // copy:prompt
        default: throw DarvisError.invalidRequest
        }
    }

    private static func open(_ target: LaunchableApp, gate: AppLaunchGate) async throws -> NSRunningApplication {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleID) else { throw DarvisError.unsupported("앱이 설치되어 있지 않아요.") } // copy:prompt
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
        return try await withCheckedThrowingContinuation { continuation in
            guard gate.step({
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let app { continuation.resume(returning: app) }
                    else { continuation.resume(throwing: DarvisError.transport("앱을 확인하지 못했어요.")) } // copy:prompt
                }
            }) else { continuation.resume(throwing: cancelled); return }
        }
    }

    private static func check(_ app: NSRunningApplication, target: LaunchableApp, gate: AppLaunchGate) throws {
        guard !gate.isCancelled else { throw cancelled }
        guard !app.isTerminated, app.bundleIdentifier == target.bundleID else { throw DarvisError.transport("대상 앱이 닫혀 조작을 멈췄어요.") } // copy:prompt
        guard NativeAppAccess.isTrusted else { throw DarvisError.unsupported(NativeAppAccess.guidance) }
    }
    private static var cancelled: DarvisError { .unsupported("앱 조작을 중단했어요. 이미 눌린 버튼이나 새 문서는 되돌리지 않았어요.") }
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }
    private static func windows(_ root: AXUIElement) -> [AXUIElement] { attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
    private static func descendants(_ root: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = [], queue = [root], index = 0
        while index < queue.count, result.count < 400 {
            let element = queue[index]; index += 1
            if result.contains(where: { CFEqual($0, element) }) { continue }
            result.append(element)
            queue.append(contentsOf: attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [])
        }
        return result
    }
    private static func textAreas(_ window: AXUIElement) -> [AXUIElement] {
        descendants(window).filter { string($0, kAXRoleAttribute) == kAXTextAreaRole }
    }
    private static func waitForWindow(_ root: AXUIElement, app: NSRunningApplication, target: LaunchableApp, gate: AppLaunchGate) async throws -> AXUIElement {
        for _ in 0..<30 {
            try check(app, target: target, gate: gate)
            if let value = attribute(root, kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
                return unsafeBitCast(value, to: AXUIElement.self)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DarvisError.transport("앱 창을 확인하지 못했어요.") // copy:prompt
    }
    private static func menuItem(_ shortcut: String, in root: AXUIElement) throws -> AXUIElement {
        guard let bar = attribute(root, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { throw DarvisError.transport("앱 메뉴를 찾지 못했어요.") } // copy:prompt
        let matches = descendants(unsafeBitCast(bar, to: AXUIElement.self)).filter {
            string($0, kAXRoleAttribute) == kAXMenuItemRole && string($0, kAXMenuItemCmdCharAttribute)?.lowercased() == shortcut &&
            (attribute($0, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue == 0 &&
            (attribute($0, kAXEnabledAttribute) as? Bool) == true
        }
        guard matches.count == 1 else { throw DarvisError.unsupported("사용할 수 있는 앱 메뉴를 정확히 찾지 못했어요.") } // copy:prompt
        return matches[0]
    }
    private static func waitForMenuItem(_ shortcut: String, in root: AXUIElement, app: NSRunningApplication, target: LaunchableApp, gate: AppLaunchGate) async throws -> AXUIElement {
        for _ in 0..<30 {
            try check(app, target: target, gate: gate)
            if let item = try? menuItem(shortcut, in: root) { return item }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try menuItem(shortcut, in: root)
    }
    private static func button(_ labels: [String], in window: AXUIElement) throws -> AXUIElement {
        let matches = descendants(window).filter { element in
            guard string(element, kAXRoleAttribute) == kAXButtonRole, (attribute(element, kAXEnabledAttribute) as? Bool) != false else { return false }
            return [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute].contains { name in
                guard let value = string(element, name)?.lowercased() else { return false }
                return labels.map { $0.lowercased() }.contains(value)
            }
        }
        guard matches.count == 1 else { throw DarvisError.unsupported("계산기 버튼을 정확히 찾지 못했어요. 기본 계산기 화면으로 전환한 뒤 다시 요청해 주세요.") } // copy:prompt
        return matches[0]
    }
    private static func press(_ element: AXUIElement, gate: AppLaunchGate) throws {
        var result = AXError.failure
        guard gate.step({ result = AXUIElementPerformAction(element, kAXPressAction as CFString) }) else { throw cancelled }
        guard result == .success else { throw DarvisError.transport("앱이 버튼 또는 메뉴 조작을 확인하지 못했어요. Mac 화면을 확인해 주세요.") } // copy:prompt
    }
    private static func calculatorValues(_ window: AXUIElement) -> [String] {
        let labels = ["result", "results", "display", "결과", "계산 결과", "calculatorresult", "calculatorresults"]
        let text = descendants(window).filter { [kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole].contains(string($0, kAXRoleAttribute) ?? "") }
        let displays = text.filter { element in
            return [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute].contains { name in
                labels.contains(string(element, name)?.lowercased() ?? "")
            }
        }
        if displays.count == 1 { return [string(displays[0], kAXValueAttribute)].compactMap { $0 } }
        guard displays.isEmpty, (1...2).contains(text.count), text.allSatisfy({ string($0, kAXRoleAttribute) == kAXStaticTextRole }) else { return [] }
        let numbers = text.compactMap { string($0, kAXValueAttribute) }.filter { calculatorNumber($0) != nil }
        return numbers.count == 1 ? numbers : []
    }
    private static func calculatorNumber(_ observed: String) -> Decimal? {
        let clean = observed.replacingOccurrences(of: "\u{200E}", with: "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "−", with: "-")
        guard clean.range(of: #"^-?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: clean, locale: Locale(identifier: "en_US_POSIX"))
    }
    private static func equivalentNumber(_ observed: String, _ expected: String) -> Bool {
        guard var value = calculatorNumber(observed), let expected = Decimal(string: expected, locale: Locale(identifier: "en_US_POSIX")) else { return false }
        var rounded = Decimal(); NSDecimalRound(&rounded, &value, 12, .plain)
        return rounded == expected
    }
}
