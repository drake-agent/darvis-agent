import SwiftUI
import AppKit
import DarvisCore
import DarvisUI

struct AgentInstallActions: View {
    var item: ConnectionItem
    var loggedOut = false

    struct Line: Equatable { var label: String; var command: String }

    static func lines(_ item: ConnectionItem, guest: Bool = DarvisProfile.isGuest) -> [Line] {
        guard !guest else { return [] }
        switch item {
        case .codex: return [Line(label: "설치", command: "brew install --cask codex"), Line(label: "로그인", command: "codex login")]
        case .claude: return [Line(label: "설치", command: "curl -fsSL https://claude.ai/install.sh | bash"),
                              Line(label: "로그인", command: "claude")]
        default: return []
        }
    }

    static func download(_ item: ConnectionItem, guest: Bool = DarvisProfile.isGuest) -> (title: String, url: URL)? {
        switch (item, guest) {
        case (.codex, true): return ("ChatGPT 받기", URL(string: "https://chatgpt.com/download")!)
        case (.claude, true): return ("Claude Code 받기", URL(string: "https://claude.ai/download")!)
        case (.codex, false): return ("설치 안내", URL(string: "https://github.com/openai/codex#readme")!)
        case (.claude, false): return ("설치 안내", URL(string: "https://docs.anthropic.com/en/docs/claude-code/setup")!)
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if loggedOut {
                Text(item == .codex ? (DarvisProfile.isGuest ? "로그인: ChatGPT 앱" : "로그인: 터미널에서 codex login")
                                    : "로그인: 터미널에서 claude 한 번 실행")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                let lines = Self.lines(item)
                if !lines.isEmpty {
                    Text("터미널에 붙여 넣기").font(.caption).foregroundStyle(.darvisSecondary)
                }
                ForEach(lines, id: \.command) { line in TerminalCommandRow(label: line.label, command: line.command) }
                HStack(spacing: DarvisSpace.compact.value) {
                    if let download = Self.download(item) {
                        Button(download.title) { NSWorkspace.shared.open(download.url) }
                    }
                    Text(DarvisProfile.isGuest ? "설치·로그인 후 다시 확인" : "설치·로그인 후 Darvis 다시 열기")
                        .font(.caption).foregroundStyle(.darvisSecondary)
                }
                .controlSize(.small)
            }
        }
        .darvisPadding(.leading, .gutter)
    }
}

struct TerminalCommandRow: View {
    var label: String?
    var command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            if let label { Text(label).font(.caption).foregroundStyle(.darvisSecondary) }
            Text(verbatim: command).font(.callout.monospaced()).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Button(copied ? "복사됨" : "복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
            .buttonStyle(.borderless).controlSize(.small)
        }
    }
}
