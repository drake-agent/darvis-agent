import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

private struct EffectsRenderFailure: Error {}

@MainActor func renderEffects(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func scene(_ setup: (DarvisViewModel) -> Void) -> DarvisViewModel {
            let model = DarvisViewModel()
            model.isConnected = true
            model.connectionLabel = "이 Mac"
            setup(model)
            return model
        }
        let cases: [(String, DarvisViewModel, Double)] = [
            ("listening", scene { $0.isListening = true; $0.speechText = "내일 오전 회의 정리해서 메모로 남겨 줘" }, 0.75),
            ("working", scene { $0.isBusy = true; $0.draft = "" }, 0),
            ("idle-draft", scene { $0.draft = "서울 날씨 어때?" }, 0),
            ("idle-empty", scene { _ in }, 0)
        ]
        for scheme in [ColorScheme.dark, .light] {
            for (name, model, level) in cases {
                MicLevel.shared.hold(level)
                for (frame, time) in [(0, 1.3), (1, 2.1)] {
                    let view = DarvisConversationView(model: model, showsHeader: false, presentsPrompts: true)
                        .environment(\.darvisNotch, true)
                        .effectsFrozen(at: time)
                        .frame(width: 520, height: 300, alignment: .bottom)
                        .background(scheme == .dark ? DarvisNotchStyle.canvas : Color(white: 0.96))
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 3
                    guard let image = renderer.cgImage else { throw EffectsRenderFailure() }
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    try bitmap.representation(using: .png, properties: [:])?
                        .write(to: directory.appendingPathComponent("\(name)-\(scheme == .dark ? "dark" : "light")-\(frame).png"))
                }
            }
        }
        for (name, model, level) in cases {
            MicLevel.shared.hold(level)
            let hosting = NSHostingView(rootView: DarvisConversationView(model: model, showsHeader: false, presentsPrompts: true)
                .environment(\.darvisNotch, true).frame(width: 520, height: 300, alignment: .bottom)
                .background(DarvisNotchStyle.canvas).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 520, height: 300),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(1200))
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: directory.appendingPathComponent("hosted-\(name).png"))
            }
            window.orderOut(nil)
            print("RENDER_EFFECTS_HOSTED: \(name)")
        }
        for (name, level) in [("notch-listening-loud", 0.85), ("notch-listening-quiet", 0.3)] {
            MicLevel.shared.hold(level)
            let notch = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.3), Color(red: 0.35, green: 0.3, blue: 0.4)],
                               startPoint: .top, endPoint: .bottom)
                Color.black.opacity(0.35).frame(height: 30)
                UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(Color.black)
                    .frame(width: 238, height: 30)
                NotchListeningGlow(listening: true, width: 238 * 1.7).offset(y: 30)
            }
            .frame(width: 600, height: 160).environment(\.colorScheme, .dark).effectsFrozen(at: 1.3)
            let renderer = ImageRenderer(content: notch)
            renderer.scale = 2
            if let image = renderer.cgImage {
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: directory.appendingPathComponent("\(name).png"))
            }
        }
        for (name, level) in [("glass-voice-quiet", 0.2), ("glass-voice-loud", 0.9)] {
            MicLevel.shared.hold(level)
            let glass = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.3), Color(red: 0.35, green: 0.3, blue: 0.4)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                ZStack {
                    DarvisNotchShape().fill(DarvisNotchStyle.canvas.opacity(DarvisNotchStyle.shellOpacity(0.55)))
                    NotchVoiceLight(listening: true)
                    Text("내일 오전 회의 자료 정리해서 클로드한테 넘겨줘").font(.callout).foregroundStyle(.white)
                }
                .frame(width: 520, height: 300)
            }
            .frame(width: 620, height: 340).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: glass)
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw EffectsRenderFailure() }
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("\(name).png"))
        }
        let sendFaces = HStack(spacing: 24) {
            ForEach([true, false], id: \.self) { enabled in
                Button {} label: {
                    MetalSendFace(enabled: enabled, fill: DarvisTheme.accent(for: .dark), diameter: 40) {
                        Image(systemName: "arrow.up").font(.body.weight(.bold))
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(.darvisPress)
                .foregroundStyle(enabled ? DarvisTheme.notchCanvas : Color.primary)
                .disabled(!enabled)
            }
        }
        .padding(20).background(Color(white: 0.16)).environment(\.colorScheme, .dark).effectsFrozen(at: 1.3)
        let sendRenderer = ImageRenderer(content: sendFaces)
        sendRenderer.scale = 4
        if let image = sendRenderer.cgImage {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("send-faces.png"))
        }
        let beam = RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.12))
            .frame(width: 460, height: 68)
            .composerEffects(listening: false, working: true, cornerRadius: 20)
            .effectsFrozen(at: 1.3)
            .padding(30).background(DarvisNotchStyle.canvas).environment(\.colorScheme, .dark)
        let beamRenderer = ImageRenderer(content: beam)
        beamRenderer.scale = 2
        if let image = beamRenderer.cgImage {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("beam-colorful.png"))
        }
        func replica(_ text: String, listening: Bool, working: Bool, canSend: Bool, time: Double) -> some View {
            HStack(spacing: 4) {
                Text(text).font(.body).foregroundStyle(listening || working ? Color.secondary : .primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 4)
                MetalSendFace(enabled: canSend, fill: DarvisTheme.accent(for: .dark), diameter: 36) {
                    Image(systemName: "arrow.up").font(.body.weight(.bold))
                        .foregroundStyle(canSend ? DarvisTheme.notchCanvas : Color.secondary)
                }.frame(width: 44, height: 44)
            }
            .padding(12)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .composerEffects(listening: listening, working: working, cornerRadius: 20)
            .effectsFrozen(at: time)
            .frame(width: 460)
        }
        MicLevel.shared.hold(0.75)
        let sheet = VStack(alignment: .leading, spacing: 14) {
            Text("말하는 중 — 목소리 크기만큼 아래에서 빛이 솟음").font(.caption).foregroundStyle(.darvisSecondary)
            replica("내일 오전 회의 정리해서 메모로 남겨 줘", listening: true, working: false, canSend: false, time: 1.3)
            Text("일하는 중 — 테두리를 빛이 돎 (회전 스피너 대체)").font(.caption).foregroundStyle(.darvisSecondary)
            replica("말하기 또는 입력", listening: false, working: true, canSend: false, time: 1.3)
            replica("말하기 또는 입력", listening: false, working: true, canSend: false, time: 2.6)
            Text("보낼 수 있을 때 — 보내기 버튼이 밝은 원").font(.caption).foregroundStyle(.darvisSecondary)
            replica("서울 날씨 어때?", listening: false, working: false, canSend: true, time: 1.3)
        }
        .padding(24).background(DarvisNotchStyle.canvas).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        if let image = renderer.cgImage {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("preview-sheet.png"))
        }
        MicLevel.shared.reset()
        print("RENDER_EFFECTS_OK: \(directory.path)"); fflush(stdout)
    }
    catch { print("RENDER_EFFECTS_FAILED: \(error)") }
}
