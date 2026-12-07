import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct EmptyConversation: View {
    var model: DarvisViewModel
    var canListen: Bool
    #if os(iOS)
    var onCall: (() -> Void)? = nil
    #endif

    var body: some View {
        if !model.showsDisconnected {
            #if os(iOS)
            VStack(spacing: DarvisSpace.loose.value) {
                DarvisTiltCharacter(model: model, diameter: 96)
                Text("무엇을 도와드릴까요?").font(.title2.weight(.medium))
                if model.reachesMac && !model.isDemo && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: DarvisSpace.compact.value) {
                        starterChip("오늘 일정", icon: "calendar") { model.draft = "오늘 일정 알려 줘"; model.focusComposer() }
                        starterChip("작업 현황", icon: "checklist") { model.draft = "진행 중인 작업 알려 줘"; model.focusComposer() }
                        if let onCall {
                            starterChip("통화", icon: "phone.fill", action: onCall)
                        }
                    }
                    .darvisPadding(.horizontal, .regular)
                }
            }
            #else
            VStack(spacing: DarvisSpace.loose.value) {
                DarvisCharacter(state: model.characterState, diameter: 72, color: DarvisCharacterColor.body(colorHex))
                    .frame(width: 72, height: 72) // design-ok:
                    .accessibilityHidden(true)
                Text("무엇을 도와드릴까요?").font(.title2.weight(.medium))
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    example("이 프로젝트의 구조를 조사해 줘")
                    example("조용한 키보드 검색해서 비교해 줘")
                }
                .darvisPadding(.top, .compact)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
        } else {
            ContentUnavailableView {
                Label("Mac 끊김", systemImage: "laptopcomputer.slash")
                    .symbolRenderingMode(.hierarchical)
            } description: {
                EmptyView()
            } actions: {
                Button { model.openSettings(page: .connections) } label: {
                    Label("Mac 연결하기", systemImage: "laptopcomputer").darvisPadding(.horizontal, .compact)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .tint(DarvisTheme.accent(for: scheme))
                .foregroundStyle(DarvisTheme.onAccent(for: scheme))
            }
        }
    }

    @Environment(\.colorScheme) private var scheme

    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String

    #if os(iOS)
    private func starterChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .darvisPadding(.horizontal, .regular)
                .frame(minHeight: 36)  // design-ok:
                .background(Capsule().fill(DarvisTheme.cardFill(for: scheme)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(DarvisOpacity.edge.value)))
        }
        .buttonStyle(.darvisPress)
    }
    #endif

    private func example(_ prompt: String) -> some View {
        Button { model.draft = prompt } label: {
            Label(prompt, systemImage: "arrow.turn.down.right").font(.callout).foregroundStyle(.darvisSecondary)
                .darvisPadding(.vertical, .compact).darvisPadding(.horizontal, .regular)
                .contentShape(Rectangle())
        }
        .buttonStyle(.darvisPress)
        .accessibilityIdentifier("conversation-suggestion")
    }
}

struct NotchEmptyState: View {
    var model: DarvisViewModel
    var showsStarterChips: Bool = false

    var body: some View {
        Group {
            if !model.showsDisconnected {
                VStack(spacing: DarvisSpace.tight.value) {
                    ContentUnavailableView {
                        Text("무엇을 도와드릴까요?")
                    }
                    if showsStarterChips && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        NotchStarterChipsRow(model: model)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Mac 끊김", systemImage: "laptopcomputer.slash")
                } description: {
                    EmptyView()
                } actions: {
                    Button("연결 설정 열기") { model.openSettings(page: .connections) }
                        .buttonStyle(.bordered).controlSize(.large)
                }
            }
        }
        .symbolRenderingMode(.hierarchical)
        .darvisPadding(.vertical, .roomy)
        .frame(maxWidth: .infinity)
    }
}
