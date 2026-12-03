import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

extension DarvisMacApp {
    func locateGuestAgents() async -> (URL?, URL?) {
        let shellPath = await AgentExecutables.loginShellPath()
        AgentExecutables.mergeLoginShellPath(shellPath)
        let codex = AgentExecutables.locate(.codex, searchPath: shellPath)
        let claude = AgentExecutables.locate(.claude, searchPath: shellPath)
        AgentAvailability.update { $0.codexInstalled = codex != nil; $0.claudeInstalled = claude != nil }
        return (codex, claude)
    }

    func renderPanelMotion(to directory: URL) async throws {
        let preview = DarvisViewModel(); preview.loadPreview(.codexFlow)
        let panel = NotchPanelController()
        panel.configure(model: preview, forceReduceMotion: CommandLine.arguments.contains("--reduce-motion"))
        panel.show(activate: false)
        try await panel.captureMotion(to: directory, recordsImages: !CommandLine.arguments.contains("--geometry-only"))
        panel.hide()
    }

    @MainActor
    func renderScreens(to directory: URL, _ set: ScreenSet = .main) async {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let variants = set.variants
            for (name, stage, width, height, scheme, textSize) in variants {
                let preview = DarvisViewModel()
                preview.loadPreview(stage)
                preview.guideLook = renderGuideLook
                let content = Group {
                    if stage == .codexDraft { CodexPromptSheet(model: preview) }
                    else { DarvisConversationView(model: preview) }
                }
                    .frame(width: width, height: height)
                    .environment(\.colorScheme, scheme)
                    .environment(\.dynamicTypeSize, textSize)
                    .environment(\.darvisReducedTransparency, CommandLine.arguments.contains("--reduce-transparency"))
                let hosting = NSHostingView(rootView: content)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = hosting
                window.setFrameOrigin(NSPoint(x: 120, y: 100))
                window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(400))
                hosting.layoutSubtreeIfNeeded()
                hosting.displayIfNeeded()
                let url = directory.appendingPathComponent("darvis-\(name).png")
                do {
                    try await captureNativeWindow(window, to: url)
                } catch {
                    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw error }
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw error }
                    try png.write(to: url, options: .atomic)
                    print("RENDER_VIEW_DRAW \(url.lastPathComponent): window capture failed (\(error))")
                }
                window.orderOut(nil)
            }
            print("RENDER_OK: \(variants.map { $0.0 }.joined(separator: ", "))")
            NSApp.terminate(nil)
        } catch {
            print("RENDER_FAILED: \(error)")
            NSApp.terminate(nil)
        }
    }
}

var renderGuideLook: Bool { CommandLine.arguments.contains("--guide-look") }

enum ScreenSet {
    case main, browser, reader, chromeTab, product, question, recovery, approval, research, researchFollowUp, codexFlow, taskSelection

    var variants: [(String, PreviewStage, CGFloat, CGFloat, ColorScheme, DynamicTypeSize)] {
        switch self {
        case .taskSelection: [
            ("task-picker", .taskSelectionPicker, 440, 760, .light, .large),
            ("task-picker-dark", .taskSelectionPicker, 440, 760, .dark, .large),
            ("task-picker-compact", .taskSelectionPicker, 375, 667, .light, .xxxLarge),
            ("task-selected", .taskSelection, 375, 667, .light, .large),
            ("task-stale", .taskSelectionStale, 375, 667, .light, .xxxLarge),
            ("task-empty", .taskSelectionEmpty, 375, 667, .light, .large)
        ]
        case .codexFlow: [
            ("codex-draft", .codexDraft, 440, 820, .light, .large),
            ("codex-draft-compact", .codexDraft, 375, 667, .light, .xxxLarge),
            ("codex-flow", .codexFlow, 440, 920, .light, .large),
            ("codex-flow-dark", .codexFlow, 440, 920, .dark, .large),
            ("codex-summary-failed", .codexSummaryFailed, 375, 667, .light, .xxxLarge),
            ("team-run", .teamRun, 440, 820, .light, .large),
            ("team-run-dark", .teamRun, 440, 820, .dark, .large)
        ]
        case .researchFollowUp: [
            ("research-followup", .researchFollowUp, 440, 920, .light, .large),
            ("research-followup-compact", .researchFollowUp, 375, 667, .light, .xxxLarge),
            ("research-followup-dark", .researchFollowUp, 440, 920, .dark, .large)
        ]
        case .research: [
            ("research", .research, 440, 920, .light, .large),
            ("research-compact", .research, 375, 667, .light, .xxxLarge),
            ("research-dark", .researchPartial, 440, 920, .dark, .large)
        ]
        case .approval: [
            ("approval", .approval, 440, 920, .light, .large),
            ("approval-compact", .approval, 375, 667, .light, .xxxLarge),
            ("approval-dark", .fileApproval, 440, 920, .dark, .large),
            ("approval-long", .approvalLong, 440, 920, .light, .large),
            ("approval-irreversible", .irreversibleApproval, 440, 920, .light, .large)
        ]
        case .recovery: [
            ("recovery", .recovery, 440, 860, .light, .large),
            ("recovery-compact", .recovery, 375, 667, .light, .xxxLarge),
            ("recovered-dark", .recovered, 440, 860, .dark, .large),
            ("limit-wait", .limitWait, 440, 860, .light, .large),
            ("limit-wait-compact", .limitWait, 375, 667, .light, .xxxLarge),
            ("limit-wait-dark", .limitWait, 440, 860, .dark, .large)
        ]
        case .question: [
            ("question", .question, 440, 920, .light, .large),
            ("question-compact", .question, 375, 667, .light, .xxxLarge),
            ("question-dark", .question, 440, 920, .dark, .large),
            ("question-many", .questionMany, 440, 920, .light, .large)
        ]
        case .product: [
            ("product", .product, 440, 1020, .light, .large),
            ("product-compact", .product, 375, 667, .light, .xxxLarge),
            ("product-dark", .product, 440, 1020, .dark, .large),
            ("product-missing", .productMissing, 440, 1020, .light, .large)
        ]
        case .chromeTab: [
            ("chrome-tab", .chromeTab, 440, 860, .light, .large),
            ("chrome-tab-compact", .chromeTab, 375, 667, .light, .xxxLarge),
            ("chrome-tab-dark", .chromeTab, 440, 860, .dark, .large)
        ]
        case .reader: [
            ("reader", .reader, 440, 860, .light, .large),
            ("reader-compact", .reader, 375, 667, .light, .xxxLarge),
            ("reader-dark", .reader, 440, 860, .dark, .large)
        ]
        case .browser: [
            ("browser", .browser, 440, 860, .light, .large),
            ("browser-compact", .browser, 375, 667, .light, .xxxLarge),
            ("browser-dark", .browser, 440, 860, .dark, .large)
        ]
        case .main: [
            ("idle", .idle, 390, 844, .light, .large),
            ("running", .running, 390, 844, .light, .large),
            ("result", .result, 390, 844, .light, .large),
            ("compact", .result, 375, 667, .light, .xxxLarge),
            ("dark", .result, 440, 860, .dark, .large)
        ]
        }
    }
}
