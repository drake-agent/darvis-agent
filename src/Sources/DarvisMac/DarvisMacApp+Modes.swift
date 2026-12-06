import SwiftUI
import AppKit
import DarvisHost
import DarvisUI

struct FolderMode {
    let flag: String
    let run: @MainActor (URL) async -> Void

    static func check(_ flag: String, _ failure: String, _ body: @escaping @MainActor (URL) async throws -> Void) -> FolderMode {
        FolderMode(flag: flag) { folder in
            do { try await body(folder) } catch { print("\(failure): \(error)"); exit(1) }
            NSApp.terminate(nil)
        }
    }

    static func render(_ flag: String, _ body: @escaping @MainActor (URL) async -> Void) -> FolderMode {
        FolderMode(flag: flag, run: body)
    }
}

struct DebugMode {
    let flag: String
    let run: @MainActor (_ arguments: [String]) async -> Bool

    static func status(_ flag: String, args count: Int = 0, usage: String? = nil,
                       _ body: @escaping @MainActor ([String]) async -> Int32) -> DebugMode {
        DebugMode(flag: flag) { arguments in
            guard arguments.count >= count else {
                guard let usage else { return false }
                print(usage); exit(2)
            }
            let status = await body(arguments)
            fflush(stdout)
            exit(status)
        }
    }

    static func check(_ flag: String, args count: Int = 0, _ failure: String,
                      _ body: @escaping @MainActor ([String]) async throws -> Void) -> DebugMode {
        DebugMode(flag: flag) { arguments in
            guard arguments.count >= count else { return false }
            do { try await body(arguments) } catch { print("\(failure): \(error)"); exit(1) }
            NSApp.terminate(nil)
            return true
        }
    }

    static func timed(_ flag: String, _ marker: String, _ open: @escaping @MainActor (DarvisViewModel) async -> Void) -> DebugMode {
        DebugMode(flag: flag) { arguments in
            guard let seconds = arguments.first.flatMap(Double.init) else { return false }
            let preview = DarvisViewModel()
            preview.isDemo = true
            await open(preview)
            print("\(marker) pid=\(ProcessInfo.processInfo.processIdentifier)")
            try? await Task.sleep(for: .seconds(seconds))
            NSApp.terminate(nil)
            return true
        }
    }

    static func run(_ flag: String, args count: Int = 0, _ body: @escaping @MainActor ([String]) async -> Void) -> DebugMode {
        DebugMode(flag: flag) { arguments in
            guard arguments.count >= count else { return false }
            await body(arguments)
            return true
        }
    }
}

extension DarvisMacApp {
    var earlyModes: [DebugMode] {
        [
            .status("--health-check") { _ in await runHealthCheckFlag(CommandLine.arguments) },
            .status("--check-keep-awake", args: 1, usage: "usage: darvis --check-keep-awake <dir>") {
                await checkKeepAwakeLive(to: URL(fileURLWithPath: $0[0]))
            },
            .check("--check-call-realtime", "DARVIS_CALL_REALTIME_CHECK_FAILED") { _ in try await checkCallRealtime() },
            .check("--check-call-steer", "DARVIS_CALL_STEER_CHECK_FAILED") { _ in try await checkCallSteer() },
            .check("--check-element-send", "DARVIS_ELEMENT_SEND_CHECK_FAILED") { _ in try await checkCanvasElementSend() },
        ]
    }

    var debugModes: [DebugMode] {
        var modes: [DebugMode] = [
            .check("--check-choreo", args: 1, "DARVIS_CHOREO_FAILED") {
                if try await !checkChoreo(to: URL(fileURLWithPath: $0[0])) { exit(2) }
            },
            .status("--check-notch-frame-time") { _ in await checkNotchFrameTime(arguments: CommandLine.arguments) },
            .check("--echo-check", "DARVIS_ECHO_CHECK_FAILED") { _ in try await runEchoCheck() },
            .status("--check-canvas-board") { arguments in
                let failures = await CanvasBoardLiveCheck.run(snapshots: optionalFolder(arguments))
                print(failures.isEmpty ? "DARVIS_CANVAS_BOARD_OK" : "DARVIS_CANVAS_BOARD_FAILED \(failures.joined(separator: "; "))")
                return failures.isEmpty ? 0 : 1
            },
            .run("--design-preview", args: 1) { await runDesignPreview(stage: $0[0]) },
            .check("--render-panel-motion", args: 1, "DARVIS_NOTCH_MOTION_FAILED") { try await renderPanelMotion(to: URL(fileURLWithPath: $0[0])) },
            .run("--notch-preview") { _ in await runNotchPreview() },
            .status("--thought-play-check", args: 2) {
                await thoughtPlayCheck(root: URL(fileURLWithPath: $0[0], isDirectory: true), output: URL(fileURLWithPath: $0[1], isDirectory: true))
            },
            .status("--dump-menus", args: 2) {
                SystemFastIntentDriver.dumpMenus(bundleID: $0[0], electron: CommandLine.arguments.contains("--electron-ax"),
                                                 to: URL(fileURLWithPath: $0[1]))
            },
            .status("--print-moment") { _ in await printMoment(); return 0 },
        ]
        return modes
    }

    func runDebugMode(_ modes: [DebugMode]) async -> Bool {
        let arguments = CommandLine.arguments
        for mode in modes {
            guard let position = arguments.firstIndex(of: mode.flag) else { continue }
            if await mode.run(Array(arguments[(position + 1)...])) { return true }
        }
        return false
    }

    private func optionalFolder(_ arguments: [String]) -> URL? {
        arguments.first.flatMap { $0.hasPrefix("-") ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    var folderModes: [FolderMode] {
        var modes: [FolderMode] = [
            .check("--check-adaptive-panel", "DARVIS_ADAPTIVE_PANEL_FAILED") { try await checkAdaptivePanel(to: $0) },
            .check("--check-result-card", "DARVIS_RESULT_CARD_FAILED") { try await checkResultCard(to: $0) },
            .check("--check-attention-live", "DARVIS_ATTENTION_LIVE_FAILED") { try await checkAttentionLive(to: $0) },
            .check("--check-shortcut-recorder", "DARVIS_SHORTCUT_RECORDER_FAILED") { try await checkShortcutRecorder(to: $0, model: model) },
            .check("--check-hotkey-interrupt", "DARVIS_HOTKEY_INTERRUPT_FAILED") { try checkHotKeyInterrupt(to: $0) },
            .check("--render-bluey", "DARVIS_BLUEY_RENDER_FAILED") { try await renderBluey(to: $0) },
            .check("--render-call-lite", "DARVIS_CALL_LITE_RENDER_FAILED") { try renderCallLite(to: $0) },
            .check("--render-redline-call", "DARVIS_REDLINE_CALL_RENDER_FAILED") { try renderRedlineCall(to: $0) },
            .check("--render-dasks", "DARVIS_DASKS_RENDER_FAILED") { try await renderDasks(to: $0) },
            .check("--render-triggers", "DARVIS_TRIGGERS_RENDER_FAILED") { try await renderTriggers(to: $0) },
            .check("--render-routines", "DARVIS_ROUTINES_RENDER_FAILED") { try await renderRoutines(to: $0) },
            .check("--render-goals", "DARVIS_GOALS_RENDER_FAILED") { try await renderGoals(to: $0) },
            .check("--render-home", "DARVIS_HOME_RENDER_FAILED") { try await renderHome(to: $0) },
            .check("--render-call-window", "DARVIS_CALL_WINDOW_RENDER_FAILED") { try await renderCallWindow(to: $0) },
            .check("--render-canvas-browser", "DARVIS_CANVAS_BROWSER_RENDER_FAILED") { try await renderCanvasBrowser(to: $0) },
            .check("--app-preview-live", "DARVIS_APP_PREVIEW_LIVE_FAILED") { try await appPreviewLiveCheck(to: $0) },
            .check("--app-live-pick", "DARVIS_APP_LIVE_PICK_FAILED") { try await appLivePickCheck(to: $0) },
            .check("--render-steer-box", "DARVIS_STEER_BOX_RENDER_FAILED") { try await renderSteerBox(to: $0) },
            .check("--render-mission", "DARVIS_MISSION_RENDER_FAILED") { try await renderMission(to: $0) },
            .check("--render-secure-form", "DARVIS_SECURE_FORM_RENDER_FAILED") { try await renderSecureForm(to: $0) },
            .check("--render-panel", "DARVIS_PANEL_CHECK_FAILED") { try await checkNotchPanel(to: $0) },
            .render("--render-codex-flow") { await renderScreens(to: $0, .codexFlow) },
            .render("--render-task-selection") { await renderScreens(to: $0, .taskSelection) },
            .render("--render-research-followup") { await renderScreens(to: $0, .researchFollowUp) },
            .render("--render-research") { await renderScreens(to: $0, .research) },
            .render("--render-effects") { await renderEffects(to: $0) },
            .render("--render-point-ask") { await renderPointAsk(to: $0) },
            .check("--render-detached", "DARVIS_DETACHED_RENDER_FAILED") { try await renderDetachedConversation(to: $0) },
            .render("--render-text-grab") { await renderTextGrab(to: $0) },
            .check("--check-text-grab-save", "DARVIS_TEXT_GRAB_SAVE_FAILED") { try await checkTextGrabSave(in: $0) },
            .render("--render-thought-memo") { await renderThoughtMemo(to: $0) },
            .render("--render-guide") { await renderUsageGuide(to: $0) },
            .render("--render-agent-connect") { await renderAgentConnect(to: $0) },
            .render("--render-result-strip") { await renderResultStrip(to: $0) },
            .render("--render-agent-ask") { await renderAgentAsk(to: $0) },
            .render("--render-main-convo") { await renderMainConvo(to: $0) },
            .render("--render-settings") { await renderSettings(to: $0) },
            .render("--render-guest-onboarding") { await renderGuestOnboarding(to: $0) },
            .render("--render-approval") { await renderScreens(to: $0, .approval) },
            .render("--render-acp-records") { await renderACPRecords(to: $0) },
            .render("--render-recovery") { await renderScreens(to: $0, .recovery) },
            .render("--render-question") { await renderScreens(to: $0, .question) },
            .render("--render-product") { await renderScreens(to: $0, .product) },
            .render("--render-chrome-tab") { await renderScreens(to: $0, .chromeTab) },
            .render("--render-reader") { await renderScreens(to: $0, .reader) },
            .render("--render-browser") { await renderScreens(to: $0, .browser) },
            .render("--render") { await renderScreens(to: $0) },
        ]
        return modes
    }

    func runFolderMode() async -> Bool {
        let arguments = CommandLine.arguments
        for mode in folderModes {
            if let position = arguments.firstIndex(of: mode.flag), arguments.count > position + 1 {
                await mode.run(URL(fileURLWithPath: arguments[position + 1]))
                return true
            }
        }
        return false
    }
}
