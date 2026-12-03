import SwiftUI
import AppKit
import DarvisCore
import DarvisUI

@MainActor func renderAgentConnect(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = AgentConnectModel(mock: true, transport: MockPingTransport(delay: .milliseconds(10)))
        model.soundEnabled = false
        var count = 0
        func shot(_ name: String) async throws {
            try await renderAgentConnectImage(model, to: directory.appendingPathComponent("\(name).png"))
            count += 1
        }
        try await shot("01-idle")
        model.tap(.claude)
        try await shot("02-entering-claude")
        model.keyDraft = "sk-ant-mock-0000000000000000wxyz"
        try await shot("03-typed-claude")
        let testing = model.submit()
        try await shot("04-testing-claude")
        await testing?.value
        try await shot("05-connected-claude")
        for (provider, key) in [(AgentProvider.chatGPT, "sk-mock-000000000000000000abcd"), (.grok, "xai-mock-00000000000000000efgh")] {
            model.tap(provider); model.keyDraft = key
            await model.submit()?.value
            model.chatDraft = "안녕?"
            await model.ask()?.value
            try await shot("05b-\(provider.rawValue)-replied")
        }
        try await shot("06-all-connected")
        let failures: [(String, AgentProvider, String)] = [
            ("07-error-bad-key", .claude, "sk-ant-mock-401-00000000000000"),
            ("08-error-rate-limit", .chatGPT, "sk-mock-429-0000000000000000000"),
            ("09-error-offline", .grok, "xai-mock-offline-000000000000"),
            ("10-error-wrong-provider", .chatGPT, "xai-0000000000000000000000000")]
        for (name, provider, key) in failures {
            model.tap(provider)
            if case .connected = model.phase(provider) { model.disconnect(); model.tap(provider) }
            model.keyDraft = key
            await model.submit()?.value
            try await shot(name)
            model.cancel()
        }
        print("RENDER_AGENT_CONNECT_OK: \(count)")
    } catch {
        print("RENDER_AGENT_CONNECT_FAILED: \(error)")
        exit(1)
    }
    NSApp.terminate(nil)
}

@MainActor private func renderAgentConnectImage(_ model: AgentConnectModel, to url: URL) async throws {
    let size = CGSize(width: 600, height: 520)
    let content = Form { AgentConnectSection(model: model) }.formStyle(.grouped).scrollContentBackground(.hidden)
        .frame(width: size.width, height: size.height).background(Color(white: 0.08))
        .environment(\.colorScheme, .dark)
    let hosting = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(1_100))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw AgentConnectRenderFailure.noImage }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw AgentConnectRenderFailure.noImage }
    try png.write(to: url)
    window.orderOut(nil)
}

private enum AgentConnectRenderFailure: Error { case noImage }

@MainActor func showAgentConnectDemo(autoplay: Bool) {
    let model = AgentConnectModel(mock: true)
    model.ignoresMutedOutput = CommandLine.arguments.contains("--record-chime")
    let content = Form { AgentConnectSection(model: model) }.formStyle(.grouped)
        .frame(width: 640, height: 540)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 540),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Darvis · 에이전트 연결 (테스트 모드)"
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = NSHostingView(rootView: content)
    window.center()
    window.isReleasedWhenClosed = false
    NSApp.setActivationPolicy(.regular)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    demoWindow = window
    demoModel = model
    guard autoplay else { return }
    Task { @MainActor in
        try? await Task.sleep(for: .seconds(1.5))
        let keys: [(AgentProvider, String)] = [(.claude, "sk-ant-mock-demo-0000000000a1B2"), (.chatGPT, "sk-mock-demo-00000000000000c3D4"),
                                               (.grok, "xai-mock-demo-0000000000000e5F6")]
        for (provider, key) in keys {
            model.tap(provider)
            try? await Task.sleep(for: .milliseconds(700))
            for character in key {
                model.keyDraft.append(character)
                try? await Task.sleep(for: .milliseconds(22))
            }
            try? await Task.sleep(for: .milliseconds(400))
            await model.submit()?.value
            try? await Task.sleep(for: .seconds(1.3))
            guard AgentConnectModel.hasTestChat(provider) else { continue }
            for character in "안녕?" {
                model.chatDraft.append(character)
                try? await Task.sleep(for: .milliseconds(90))
            }
            await model.ask()?.value
            try? await Task.sleep(for: .seconds(1.6))
        }
        model.selected = nil
        try? await Task.sleep(for: .milliseconds(600))
        model.tap(.claude); model.disconnect(); model.tap(.claude)
        try? await Task.sleep(for: .milliseconds(500))
        model.keyDraft = "sk-ant-mock-401-000000000000000"
        await model.submit()?.value
        try? await Task.sleep(for: .seconds(2.5))
        model.editKey()
        model.keyDraft = "sk-ant-mock-demo-0000000000a1B2"
        try? await Task.sleep(for: .milliseconds(500))
        await model.submit()?.value
        try? await Task.sleep(for: .seconds(2.5))
        print("AGENT_CONNECT_DEMO_DONE")
        if CommandLine.arguments.contains("--quit-after") { NSApp.terminate(nil) }
    }
}

@MainActor private var demoWindow: NSWindow?
@MainActor private var demoModel: AgentConnectModel?
