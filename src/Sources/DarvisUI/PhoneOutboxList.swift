import SwiftUI
import DarvisCore

package struct PhoneOutboxList: View {
    let model: DarvisViewModel
    @State private var editingID: UUID?
    @State private var words = ""
    @State private var refusal: String?
    @FocusState private var focused: Bool

    package init(model: DarvisViewModel, editing: PhoneOutboxItem? = nil) {
        self.model = model
        _editingID = State(initialValue: editing?.id)
        _words = State(initialValue: editing?.text ?? "")
    }

    package var body: some View {
        let items = model.outboxItems
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(verbatim: "기다리는 중 · \(items.count)건")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(items, id: \.id) { item in
                if editingID == item.id { editor(item) } else { row(item) }
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius, style: .continuous).fill(.quaternary))
        .onAppear { reopenHeld(items) }
        .onChange(of: model.outboxRevision) { _, _ in
            if let id = editingID, !model.outboxItems.contains(where: { $0.id == id }) { editingID = nil }
        }
        .onChange(of: words) { _, value in if let id = editingID { model.keepOutboxEditText(id, value) } }
    }

    private func row(_ item: PhoneOutboxItem) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(verbatim: item.text).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
            Button("고치기") { open(item) }
                .buttonStyle(.borderless).controlSize(.small)
                .disabled(editingID != nil || item.id == model.outboxInFlight || item.attempted == true)
                .accessibilityHint("고치는 동안 보내기 멈춤")
        }
    }

    private func editor(_ item: PhoneOutboxItem) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            TextField("보낼 말", text: $words, axis: .vertical)
                .font(.callout).lineLimit(1...4).focused($focused)
            if let refusal { Text(verbatim: refusal).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: DarvisSpace.regular.value) {
                Button("버리기", role: .destructive) { finish(item, text: "") }
                Spacer(minLength: 0)
                Button("취소") { finish(item, text: nil) }
                Button("저장") { finish(item, text: words) }
                    .buttonStyle(.borderedProminent)
                    .disabled(words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(.small)
        }
    }

    private func open(_ item: PhoneOutboxItem) {
        guard model.holdOutboxLine(item.id) else { return }
        words = item.text
        editingID = item.id
        focused = true
    }

    private func finish(_ item: PhoneOutboxItem, text: String?) {
        if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count > PhoneOutbox.maxBytes {
            refusal = "저장 안 됨 · 너무 긺"
            return
        }
        guard model.finishOutboxEdit(item.id, text: text) else { refusal = "저장 안 됨 · 다시 시도"; return }
        refusal = nil
        editingID = nil
        focused = false
    }

    private func reopenHeld(_ items: [PhoneOutboxItem]) {
        guard editingID == nil, let held = items.first(where: { $0.held == true }) else { return }
        words = held.editText ?? held.text
        editingID = held.id
    }
}
