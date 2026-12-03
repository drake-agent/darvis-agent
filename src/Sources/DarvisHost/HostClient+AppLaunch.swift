import Foundation
import AppKit
import DarvisCore

extension HostClient {
    @MainActor static func openApp(bundleID: String, gate: AppLaunchGate) async throws -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw DarvisError.unsupported("이 Mac에 해당 앱이 설치되어 있지 않아요.") } // copy:prompt
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            let dispatched = gate.dispatch {
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let app { continuation.resume(returning: app) }
                    else { continuation.resume(throwing: DarvisError.transport("앱 실행을 확인하지 못했어요.")) } // copy:prompt
                }
            }
            if !dispatched { continuation.resume(throwing: DarvisError.unsupported("앱을 열기 전에 중단했어요.")) } // copy:prompt
        }
        guard !app.isTerminated, app.bundleIdentifier == bundleID else { throw DarvisError.transport("올바른 앱 실행을 확인하지 못했어요.") } // copy:prompt
        await SystemComputerDriver.bringForward(app.processIdentifier)
        return app.localizedName ?? "앱"
    }

    @MainActor static func openBrowser(_ action: BrowserAction, gate: AppLaunchGate) async throws {
        let destination = try action.destinationURL()
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: action.browser.bundleID) else {
            throw DarvisError.unsupported("이 Mac에 \(action.browser.title)이 설치되어 있지 않아요.") // copy:prompt
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            let dispatched = gate.dispatch {
                NSWorkspace.shared.open([destination], withApplicationAt: application, configuration: configuration) { app, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let app { continuation.resume(returning: app) }
                    else { continuation.resume(throwing: DarvisError.transport("브라우저에 요청을 전달하지 못했어요.")) } // copy:prompt
                }
            }
            if !dispatched { continuation.resume(throwing: DarvisError.unsupported("브라우저에 전달하기 전에 중단했어요.")) } // copy:prompt
        }
        guard !app.isTerminated, app.bundleIdentifier == action.browser.bundleID else {
            throw DarvisError.transport("요청을 받은 브라우저를 확인하지 못했어요.") // copy:prompt
        }
        await SystemComputerDriver.bringForward(app.processIdentifier)
    }
}
