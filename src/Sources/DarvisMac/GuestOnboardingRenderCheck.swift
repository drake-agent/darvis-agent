import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func renderGuestOnboarding(to directory: URL) async {
    DarvisProfile.setGuestForTesting(true)
    defer { DarvisProfile.setGuestForTesting(nil) }
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = DarvisViewModel()
        let chrome = ConnectionStatus(state: .missing, detail: "Chrome 연결 프로그램 없음")
        let codexMissing = ConnectionStatus(state: .missing, detail: "ChatGPT 앱이 없어요. chatgpt.com/download 에서 설치하고 로그인한 뒤 다시 확인을 눌러 주세요.")
        let claudeMissing = ConnectionStatus(state: .missing, detail: "Claude Code가 없어요. claude.ai/download 의 안내대로 Claude Code를 설치하고 로그인한 뒤 다시 확인을 눌러 주세요.")
        let codexLoggedOut = ConnectionStatus(state: .missing, detail: "설치돼 있지만 로그인이 필요해요. ChatGPT 앱을 열고 로그인해 주세요.")
        let codexReady = ConnectionStatus(state: .ready, detail: "ChatGPT 계정으로 로그인돼 있어요.")
        let claudeReady = ConnectionStatus(state: .ready, detail: "Claude 계정으로 로그인돼 있어요.")
        func report(_ codex: ConnectionStatus, _ claude: ConnectionStatus, codexInstalled: Bool, claudeInstalled: Bool) -> ConnectionReport {
            ConnectionReport(statuses: [.codex: codex, .claude: claude, .chrome: chrome],
                             availability: ModelAvailability(codex: codex.state == .ready, claude: claude.state == .ready, ds4: false,
                                                             remoteWhisper: false, macSpeech: true,
                                                             codexInstalled: codexInstalled, claudeInstalled: claudeInstalled))
        }
        let states: [(String, ConnectionReport)] = [
            ("neither", report(codexMissing, claudeMissing, codexInstalled: false, claudeInstalled: false)),
            ("codex-logged-out", report(codexLoggedOut, claudeMissing, codexInstalled: true, claudeInstalled: false)),
            ("codex-only", report(codexReady, claudeMissing, codexInstalled: true, claudeInstalled: false)),
            ("both", report(codexReady, claudeReady, codexInstalled: true, claudeInstalled: true))]
        var scenes: [(String, AnyView)] = [
            ("guest-onboarding-1", AnyView(DarvisOnboardingView(step: .hello, model: model, shortcutAvailable: true, onFinish: {}))),
            ("guest-onboarding-5", AnyView(DarvisOnboardingView(step: .done, model: model, shortcutAvailable: true, onFinish: {})))]
        for (name, injected) in states {
            scenes.append(("guest-onboarding-3-\(name)",
                           AnyView(DarvisOnboardingView(step: .connections, model: model, shortcutAvailable: true, injected: injected, onFinish: {}))))
        }
        let facts = [
            LearnedFact(text: "요즘 주로 작업하는 프로젝트: notch-app, blog, dotfiles", category: .records, confidence: 1),
            LearnedFact(text: "주로 21시~3시 사이에 작업한다 (메시지의 64%)", category: .records, confidence: 1),
            LearnedFact(text: "코딩 에이전트는 Claude Code를 더 많이 쓴다 (Claude Code 세션 120개, Codex 세션 18개)", category: .records, confidence: 1),
            LearnedFact(text: "나는 Swift로 macOS 메뉴 막대 앱을 만든다", category: .role, confidence: 0.9),
            LearnedFact(text: "나는 한국어로 묻고 커밋 메시지는 영어로 쓴다", category: .language, confidence: 0.8),
            LearnedFact(text: "SwiftUI와 Swift Package Manager를 쓴다", category: .stack, confidence: 0.8),
            LearnedFact(text: "답은 짧게, 결론부터 듣고 싶다", category: .answers, confidence: 0.9),
            LearnedFact(text: "테스트를 돌려 본 증거 없이 끝났다고 하면 바로잡는다", category: .corrections, confidence: 0.7),
            LearnedFact(text: "큰 작업은 계획을 먼저 보고 고른다", category: .style, confidence: 0.6)]
        let style = "결론부터 짧게 말해 주세요. 바꾼 것은 실제로 돌려 본 결과와 함께 알려 주세요."
        let picked = WorkHistoryLearnSession.preview(phase: .review, facts: facts, style: style)
        picked.selected = Set([facts[3].id, facts[6].id])
        var report = WorkHistorySaver.Report()
        report.stored = 3; report.existing = 1
        let learn: [(String, WorkHistoryLearnSession, CGFloat)] = [
            ("guest-learn-consent", .preview(phase: .consent), 760),
            ("guest-learn-consent-no-engine", .preview(phase: .consent, engineName: nil), 760),
            ("guest-learn-collecting", .preview(phase: .collecting(412)), 760),
            ("guest-learn-summarizing", .preview(phase: .summarizing(2, 4), messages: 600), 760),
            ("guest-learn-review", .preview(phase: .review, facts: facts, style: style), 1_000),
            ("guest-learn-review-picked", picked, 1_000),
            ("guest-learn-saved", .preview(phase: .saved(report)), 760)]
        var heights: [String: CGFloat] = [:]
        for (name, session, height) in learn {
            scenes.append((name, AnyView(DarvisOnboardingView(step: .learn, model: model, shortcutAvailable: true, learnSession: session, onFinish: {}))))
            heights[name] = height
        }
        let draft = GuestProfileDraft(name: "민준")
        draft.taste.length = .short
        draft.taste.format = .lists
        let workingStyle = "- 결론부터 짧게 듣고 싶다\n- 바꾼 것은 실제로 돌려 본 결과와 함께 받고 싶다\n- 큰 작업은 계획을 먼저 보고 고른다"
        let filled = GuestProfileDraft(name: "민준")
        filled.taste = draft.taste
        filled.workingStyle = workingStyle
        filled.learned = ["나는 Swift로 macOS 메뉴 막대 앱을 만든다", "요즘 주로 작업하는 프로젝트: notch-app, blog"]
        let pages: [(String, DarvisOnboardingView.Step, GuestInstructionsSession?, GuestProfileDraft, CGFloat)] = [
            ("guest-profile-name", .name, nil, GuestProfileDraft(name: "민준"), 760),
            ("guest-profile-taste", .taste, nil, draft, 760),
            ("guest-instructions-consent", .instructions, .preview(phase: .consent, found: [("CLAUDE.md", 3_277), (".codex/AGENTS.md", 1_536), (".codex/AGENTS.override.md", 90_000)]), draft, 760),
            ("guest-instructions-none", .instructions, .preview(phase: .consent, found: []), draft, 760),
            ("guest-instructions-summarizing", .instructions, .preview(phase: .summarizing, found: [("CLAUDE.md", 3_277)]), draft, 760),
            ("guest-instructions-done", .instructions, .preview(phase: .done(workingStyle), found: [("CLAUDE.md", 3_277)]), draft, 760),
            ("guest-profile-review", .profile, nil, filled, 900)]
        for (name, step, session, pageDraft, height) in pages {
            scenes.append((name, AnyView(DarvisOnboardingView(step: step, model: model, shortcutAvailable: true, instructionsSession: session,
                                                              draft: pageDraft, onFinish: {}))))
            heights[name] = height
        }
        scenes.append(("guest-settings-about-me", AnyView(GuestProfileSettingsPage(initialText: filled.document, onClose: {}).padding(20))))
        heights["guest-settings-about-me"] = 760
        for (name, view) in scenes {
            let size = CGSize(width: 440, height: heights[name] ?? 760)
            let content = view.frame(width: size.width, height: size.height).background(Color(white: 0.08)).environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(900))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw GuestRenderFailure.noImage }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw GuestRenderFailure.noImage }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
        }
        print("RENDER_GUEST_ONBOARDING_OK: \(scenes.count)")
    } catch {
        print("RENDER_GUEST_ONBOARDING_FAILED: \(error)")
    }
    NSApp.terminate(nil)
}

private enum GuestRenderFailure: Error { case noImage }
