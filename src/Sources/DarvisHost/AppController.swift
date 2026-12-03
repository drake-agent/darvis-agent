import AppKit
import DarvisCore

@MainActor enum AppController {
    static func perform(_ command: AppControlCommand, gate: AppLaunchGate) async throws -> String {
        switch command.operation {
        case .calculate, .writeText, .newDocument, .selectAll:
            return try await NativeAppController.perform(command, gate: gate)
        case .tileWindows, .nextWindow, .previousWindow, .accessibilitySettings:
            guard let windows = command.windowTiling else { throw DarvisError.invalidRequest }
            return try await WindowTiler.shared.perform(windows) { gate.isCancelled }
        case .frontmost:
            guard command.app == nil, !gate.isCancelled else { throw DarvisError.invalidRequest }
            guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else {
                throw DarvisError.transport("현재 앞에 있는 앱을 확인하지 못했어요.") // copy:prompt
            }
            return "현재 앞에 있는 앱: \(app.localizedName ?? app.bundleIdentifier ?? "이름 없는 앱")"
        case .list:
            guard command.app == nil, !gate.isCancelled else { throw DarvisError.invalidRequest }
            let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
            let names = apps.map { "\($0.localizedName ?? $0.bundleIdentifier ?? "이름 없는 앱")\($0.isHidden ? " · 숨김" : "")" }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return names.isEmpty ? "실행 중인 일반 앱이 없어요." : "실행 중인 앱 \(names.count)개\n" + names.joined(separator: "\n")
        case .hide:
            guard let target = command.app else { throw DarvisError.invalidRequest }
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).filter { !$0.isTerminated }
            guard !apps.isEmpty else { throw DarvisError.unsupported("\(target.rawValue) 앱이 실행 중이지 않아요.") } // copy:prompt
            guard gate.dispatch({ apps.forEach { _ = $0.hide() } }) else {
                throw DarvisError.unsupported("앱을 숨기기 전에 중단했어요.") // copy:prompt
            }
            for _ in 0..<20 {
                if apps.allSatisfy({ $0.isHidden && !$0.isTerminated }) {
                    return "\(target.rawValue) 앱을 숨겼어요. 앱은 계속 실행 중이며 다시 열어 앞으로 가져올 수 있어요."
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw DarvisError.transport("숨기기를 요청했지만 실제 상태를 확인하지 못했어요.") // copy:prompt
        }
    }
}
