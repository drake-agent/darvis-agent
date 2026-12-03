import AppKit
import DarvisCore
import DarvisHost

enum AgentInboxOpener {
    static let claudeBundleID = "com.anthropic.claudefordesktop"

    @MainActor static func open(_ session: AgentInbox.Session) {
        Task.detached {
            let desktop = session.agent == .claude && ClaudeDesktopSessions().hasDesktopSession(cliSessionID: session.sessionID)
            await MainActor.run {
                let workspace = NSWorkspace.shared
                if desktop, let claude = workspace.urlForApplication(withBundleIdentifier: claudeBundleID) {
                    workspace.openApplication(at: claude, configuration: NSWorkspace.OpenConfiguration())
                    return
                }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: session.cwd, isDirectory: &isDirectory), isDirectory.boolValue,
                      let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
                workspace.open([URL(fileURLWithPath: session.cwd, isDirectory: true)], withApplicationAt: terminal,
                               configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }
}
