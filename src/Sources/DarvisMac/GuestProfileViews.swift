import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct GuestNameStep: View {
    @Bindable var draft: GuestProfileDraft

    var body: some View {
        Text("뭐라고 부를까요?").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
        TextField("이름", text: $draft.name)
            .textFieldStyle(.roundedBorder)
            .font(.title3)
            .accessibilityLabel("부를 이름")
    }
}

struct GuestTasteStep: View {
    @Bindable var draft: GuestProfileDraft

    var body: some View {
        Text("어떻게 답하면 좋을까요?").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            row("답 길이", selection: $draft.taste.length)
            row("말투", selection: $draft.taste.tone)
            row("답 언어", selection: $draft.taste.language)
            row("형식", selection: $draft.taste.format)
            row("먼저 제안하기", selection: $draft.taste.proactive)
        }
    }

    private func row<Value: Hashable & RawRepresentable & CaseIterable>(_ title: String, selection: Binding<Value>) -> some View
    where Value.RawValue == String, Value.AllCases: RandomAccessCollection {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(title).font(.body.weight(.medium))
            Picker(title, selection: selection) {
                ForEach(Value.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

struct GuestInstructionsView: View {
    @State private var session: GuestInstructionsSession
    @Bindable var draft: GuestProfileDraft
    var onDone: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    init(draft: GuestProfileDraft, session: GuestInstructionsSession? = nil, onDone: @escaping () -> Void) {
        _session = State(initialValue: session ?? WorkHistoryLearnCenter.shared.makeInstructionsSession(ownName: draft.name))
        self.draft = draft
        self.onDone = onDone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            Text("내가 에이전트에게 써 둔 지침을 읽어 볼까요?").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            switch session.phase {
            case .consent, .skipped, .cancelled: consent
            case .summarizing:
                ProgressView().controlSize(.small)
                Text("\(session.engineName ?? "모델")로 정리하는 중…").foregroundStyle(.darvisSecondary)
                HStack { Spacer(); Button("취소") { session.cancel(); onDone() } }
            case .done(let section):
                skippedNotice
                Text(section)
                    .darvisPadding(.regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("빼기") { draft.workingStyle = nil; onDone() }
                    Button("넣기") { draft.workingStyle = section; onDone() }.buttonStyle(.borderedProminent)
                }
            case .failed(let message):
                skippedNotice
                Text(message).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("다음") { onDone() }.buttonStyle(.borderedProminent) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { session.cancel() }
    }

    @ViewBuilder private var skippedNotice: some View {
        ForEach(session.skippedFiles, id: \.self) { name in
            Label("\(name) 건너뜀 · 비밀값 같은 줄", systemImage: "lock.trianglebadge.exclamationmark")
                .font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var consent: some View {
        if session.found.isEmpty {
            Label("CLAUDE.md·AGENTS.md 없음", systemImage: "doc.questionmark")
                .foregroundStyle(.darvisSecondary)
            HStack { Spacer(); Button("다음") { session.skip(); onDone() }.buttonStyle(.borderedProminent) }
        } else {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                ForEach(session.found, id: \.name) { file in
                    let note = file.tooLarge ? " · 64 KB 넘어 건너뜀" : (session.otherProvider.contains(file) ? " · \(file.provider.only)" : "")
                    Label("\(file.name) (\(size(file.bytes))\(note))", systemImage: "doc.text")
                        .foregroundStyle(note.isEmpty ? .primary : .secondary)
                }
            }
            Text("읽기만 · 비밀번호·키·연락처·건강·돈·계정 줄은 빼고 "
                 + (session.engineName.map { "\($0)에만 한 번 보냄" } ?? "보냄"))
                .font(.callout).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            if session.engineName == nil {
                Text("정리할 모델 없음 · ChatGPT·Claude Code 로그인 필요").font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            HStack {
                Spacer()
                Button("건너뛰기") { session.skip(); onDone() }
                Button("읽고 정리하기") { session.start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!session.canStart)
            }
        }
    }

    private func size(_ bytes: Int) -> String {
        bytes < 1024 ? "\(bytes) B" : String(format: "%.1f KB", Double(bytes) / 1024)
    }
}

struct GuestProfileEditor: View {
    @Binding var text: String
    var title: String
    var saveHelp: String
    var laterTitle = "나중에"
    var onSaved: () -> Void
    var onLater: () -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .darvisPadding(.compact)
                .frame(minHeight: 320, maxHeight: .infinity)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                .accessibilityLabel("내 프로필 문서")
            HStack {
                let bytes = text.utf8.count
                Text("\(bytes.formatted()) / \(GuestProfileDocument.maxBytes.formatted()) 바이트")
                    .font(.caption).foregroundStyle(bytes > GuestProfileDocument.maxBytes ? .red : .secondary)
                Spacer()
                Button(laterTitle) { onLater() }
                Button("저장") { save() }
                    .buttonStyle(.borderedProminent)
                    .help(saveHelp)
                    .disabled(bytes > GuestProfileDocument.maxBytes)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
    }

    private func save() {
        guard let store = WorkHistoryLearnCenter.shared.store else { error = "저장 위치 없음 · Darvis 다시 열기 후 저장"; return }
        do { try store.save(text); error = nil; onSaved() } catch { self.error = "저장 실패 · 다시 저장 · \(error.localizedDescription)" }
    }
}

struct GuestProfileSettingsPage: View {
    @State private var text: String
    var onClose: () -> Void

    init(initialText: String? = nil, onClose: @escaping () -> Void) {
        _text = State(initialValue: initialText ?? WorkHistoryLearnCenter.shared.store?.load()
                      ?? GuestProfileDocument.compose(name: GuestProfileDraft.suggestedName, taste: GuestTaste(), workingStyle: nil, learned: []))
        self.onClose = onClose
    }

    var body: some View {
        GuestProfileEditor(text: $text, title: "나에 대해",
                           saveHelp: "대화에 쓰는 내 소개 · 이 Mac에만 저장 · 다음 대화부터 적용",
                           laterTitle: "닫기", onSaved: onClose, onLater: onClose)
    }
}
