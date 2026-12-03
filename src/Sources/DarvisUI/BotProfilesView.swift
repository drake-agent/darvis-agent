#if os(macOS)
import SwiftUI
import DarvisCore

package struct BotProfilesView: View {
    @Bindable var model: DarvisViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var selectedID: UUID?
    @State private var draft: BotProfile?
    @State private var error: String?
    @State private var showHidden = false

    package init(model: DarvisViewModel) { self.model = model }

    private var catalog: BotCatalog { model.callJobs.botCatalog }

    private var profiles: [BotProfile] {
        catalog.profiles.filter { showHidden || !$0.hidden }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack {
                Text("담당").font(.title2.bold())
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: DarvisSpace.roomy.value) {
                sidebar.frame(width: 240) // design-ok:
                Divider()
                detail.frame(maxWidth: .infinity, alignment: .topLeading)
            }
            if let error { Text(error).foregroundStyle(DarvisTheme.error(for: scheme)).textSelection(.enabled) }
        }
        .darvisPadding(.loose).frame(width: 780, height: 560) // design-ok:
        .onAppear { if selectedID == nil { select(profiles.first) } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Menu("새 담당") {
                ForEach(BotTemplate.allCases, id: \.self) { template in
                    Button(template.name) { startNew(template.profile()) }
                }
                Divider()
                Button("빈 담당") { startNew(BotProfile(name: "새 담당")) }
            }
            .fixedSize()
            compareRow
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    ForEach(profiles) { profile in row(profile) }
                }
            }
            Toggle("숨긴 봇도 보기", isOn: $showHidden).font(.caption)
            Picker("직접 맡길 담당", selection: $model.selectedCallBotID) {
                Text("대표 봇에게 맡기기").tag(nil as UUID?)
                ForEach(catalog.profiles.filter { !$0.hidden }) { profile in Text(profile.name).tag(Optional(profile.id)) }
            }
            .font(.caption)
        }
    }

    private var compareRow: some View {
        let bundle = catalog.profiles.filter { $0.compareDefault == true && !$0.hidden }
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text("비교 기본 묶음").font(.caption).foregroundStyle(.secondary)
            if bundle.isEmpty {
                Text("기본 묶음 없음 · 담당에서 켜기").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: DarvisSpace.tight.value) {
                    ForEach(bundle) { profile in BotChip(title: profile.name, selected: true) { select(profile) } }
                }
            }
        }
    }

    private func row(_ profile: BotProfile) -> some View {
        let selected = profile.id == selectedID
        return Button { select(profile) } label: {
            HStack(spacing: DarvisSpace.compact.value) {
                BotInitial(name: profile.name)
                VStack(alignment: .leading, spacing: 0) {
                    Text(profile.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(profile.engineAndAccess).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if profile.id == catalog.defaultBotID { Text("대표").font(.caption).foregroundStyle(.secondary) }
                if profile.hidden { Text("숨김").font(.caption).foregroundStyle(.secondary) }
            }
            .darvisPadding(.regular)
            .background(selected ? DarvisTheme.cardFill(for: scheme) : Color.clear)
            .darvisCorner(.control)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(profile.pinned ? "고정 해제" : "고정") { var changed = profile; changed.pinned.toggle(); save(changed) }
            Button(profile.hidden ? "복원" : "숨기기") { var changed = profile; changed.hidden.toggle(); save(changed) }
                .disabled(profile.id == catalog.defaultBotID)
            Button("대표 봇으로 지정") {
                do { try model.callJobs.setDefaultBot(profile.id); error = nil } catch { self.error = failureMessage(error) }
            }
            .disabled(profile.hidden || profile.id == catalog.defaultBotID)
        }
    }

    @ViewBuilder private var detail: some View {
        if let binding = Binding($draft) {
            BotDetailForm(profile: binding, isNew: catalog.profile(id: binding.wrappedValue.id) == nil,
                          talk: { talk(to: binding.wrappedValue) },
                          revert: { select(catalog.profile(id: binding.wrappedValue.id) ?? profiles.first) },
                          save: { if save(binding.wrappedValue) { selectedID = binding.wrappedValue.id } })
                .id(binding.wrappedValue.id)
        } else {
            Text("담당 없음 · 새 담당 만들기").foregroundStyle(.secondary)
        }
    }

    private func select(_ profile: BotProfile?) {
        selectedID = profile?.id
        draft = profile
        error = nil
    }

    private func startNew(_ profile: BotProfile) {
        selectedID = nil
        draft = profile
        error = nil
    }

    private func talk(to profile: BotProfile) {
        let name = catalog.profile(id: profile.id)?.name ?? profile.name
        model.draft = "@\(name) " + model.draft
        model.focusComposer()
        dismiss()
    }

    @discardableResult private func save(_ profile: BotProfile) -> Bool {
        do {
            try model.callJobs.saveBotProfile(profile)
            if profile.hidden && model.selectedCallBotID == profile.id { model.selectedCallBotID = nil }
            if profile.id == draft?.id { draft = catalog.profile(id: profile.id) }
            error = nil
            return true
        } catch {
            self.error = failureMessage(error)
            return false
        }
    }

    private func failureMessage(_ error: Error) -> String {
        model.callJobs.persistenceError ?? (error as? BotProfileError)?.errorDescription ?? "봇 저장 실패 · 다시 저장"
    }
}

private struct BotDetailForm: View {
    @Binding var profile: BotProfile
    var isNew: Bool
    var talk: () -> Void
    var revert: () -> Void
    var save: () -> Void

    private var engines: [String] {
        let known = CodingAgent.allCases.map(\.rawValue) + ACPWorkers.all().map(\.name)
        return known + (profile.engine.map { known.contains($0) ? [] : [$0] } ?? [])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    BotInitial(name: profile.name)
                    TextField("이름", text: $profile.name).textFieldStyle(.roundedBorder).font(.title3)
                }
                Picker("역할", selection: $profile.role) {
                    ForEach(BotRole.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                field("모델") {
                    BotChip(title: "자동", selected: profile.engine == nil) { profile.engine = nil }
                    ForEach(engines, id: \.self) { engine in
                        BotChip(title: BotProfile.engineTitle(engine), selected: profile.engine == engine) { profile.engine = engine }
                    }
                }
                field("권한") {
                    BotChip(title: "역할대로", selected: profile.access == nil) { profile.access = nil }
                    ForEach(BotAccess.allCases, id: \.self) { access in
                        BotChip(title: access.title, selected: profile.access == access) { profile.access = access }
                    }
                }
                field("도구") {
                    ForEach(BotTool.allCases, id: \.self) { tool in
                        BotChip(title: tool.title, selected: profile.tools?.contains(tool) == true) { toggle(tool) }
                            .disabled(!tool.available)
                    }
                }
                Text("도구는 저장만 됨 · 캔버스는 준비 중").font(.caption).foregroundStyle(.secondary)
                Toggle("비교 기본 묶음에 넣기", isOn: Binding(get: { profile.compareDefault == true },
                                                     set: { profile.compareDefault = $0 ? true : nil }))
                text("담당 업무", $profile.responsibility)
                text("완료 기준", $profile.completionCriteria)
                text("하지 않을 일", $profile.forbiddenActions)
                TextField("기본 작업 폴더 (선택)", text: Binding(get: { profile.defaultWorkspace ?? "" },
                                                         set: { profile.defaultWorkspace = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("말 걸어보기") { talk() }.disabled(isNew)
                    Spacer()
                    Button(isNew ? "취소" : "되돌리기") { revert() }
                    Button("저장") { save() }.keyboardShortcut(.defaultAction)
                }
            }
            .darvisPadding(.trailing, .compact)
        }
    }

    private func toggle(_ tool: BotTool) {
        var picked = profile.tools ?? []
        if let index = picked.firstIndex(of: tool) { picked.remove(at: index) } else { picked.append(tool) }
        profile.tools = picked.isEmpty ? nil : picked
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ chips: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DarvisSpace.tight.value) { chips() }
            }
        }
    }

    private func text(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: value, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
        }
    }
}

private struct BotInitial: View {
    var name: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)))
            .font(.body.weight(.semibold))
            .foregroundStyle(DarvisTheme.onAccent(for: scheme))
            .frame(width: 28, height: 28) // design-ok:
            .background(Circle().fill(DarvisTheme.accent(for: scheme)))
    }
}

private struct BotChip: View {
    var title: String
    var selected: Bool
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(selected ? .medium : .regular))
                .foregroundStyle(selected ? DarvisTheme.onAccent(for: scheme) : .primary)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                .background(Capsule().fill(selected ? DarvisTheme.accent(for: scheme) : DarvisTheme.cardFill(for: scheme)))
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
